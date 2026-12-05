#!/usr/bin/env python3
"""Bit-exact verification of 1x16 Folded N=1024 radix-4 DIF/DIT schedule + ROM generator."""
from __future__ import annotations

import hashlib
import json
import random
from pathlib import Path

P = 520193
DATA_W = 19
N = 1024
OMEGA = 421701
OMEGA_INV = 475157
J_FWD = pow(OMEGA, N // 4, P)      # omega^256
J_INV = pow(OMEGA_INV, N // 4, P)  # omega_inv^256
N_INV = pow(N, P - 2, P)
LANES = 16
BATCHES = 16  # (1024 // 4) // 16 = 16
STAGES = 5

# Check constants against ntt46_mrec_params_pkg.sv!
print(f"P={P}, OMEGA={OMEGA}, OMEGA_INV={OMEGA_INV}, J_FWD={J_FWD}, J_INV={J_INV}, N_INV={N_INV}")


def pack_word(values: list[int]) -> str:
    word = 0
    for idx, val in enumerate(values):
        assert 0 <= val < P
        word |= val << (idx * DATA_W)
    digits = ((len(values) * DATA_W) + 3) // 4
    return f"{word:0{digits}X}"


def build_twiddle_table(root: int) -> list[list[tuple[int, int, int]]]:
    """Return table[addr][lane] = (w1, w2, w3) for addr = stage*16 + batch."""
    table = []
    for stage in range(STAGES):
        length = N >> (2 * stage)
        quarter = length // 4
        step = N // length
        for batch in range(BATCHES):
            row = []
            for lane in range(LANES):
                bfly = batch * LANES + lane
                offset = bfly % quarter
                w1 = pow(root, 1 * step * offset, P)
                w2 = pow(root, 2 * step * offset, P)
                w3 = pow(root, 3 * step * offset, P)
                row.append((w1, w2, w3))
            table.append(row)
    return table


def dif_bfly(x0: int, x1: int, x2: int, x3: int, w1: int, w2: int, w3: int, j_val: int) -> tuple[int, int, int, int]:
    # Let's check exact butterfly sign convention in ntt46_mrec_radix4_bidir_bfly_lane_pipe.sv!
    s02 = (x0 + x2) % P
    d02 = (x0 - x2) % P
    s13 = (x1 + x3) % P
    d13 = (x1 - x3) % P
    jd13 = (d13 * j_val) % P
    y0 = (s02 + s13) % P
    y1 = ((d02 + jd13) % P * w1) % P
    y2 = ((s02 - s13) % P * w2) % P
    y3 = ((d02 - jd13) % P * w3) % P
    return y0, y1, y2, y3


def dit_bfly(x0: int, x1: int, x2: int, x3: int, w1: int, w2: int, w3: int, j_val: int) -> tuple[int, int, int, int]:
    t0 = x0 % P
    t1 = (x1 * w1) % P
    t2 = (x2 * w2) % P
    t3 = (x3 * w3) % P
    s02 = (t0 + t2) % P
    d02 = (t0 - t2) % P
    s13 = (t1 + t3) % P
    d13 = (t1 - t3) % P
    jd13 = (d13 * j_val) % P
    y0 = (s02 + d02) % P  # wait - let's check exact dit equations from RTL!
    # Standard inverse of DIF above:
    # y0_dif + y2_dif = 2*s02, y0_dif - y2_dif = 2*s13
    # y1_dif + y3_dif = 2*d02, y1_dif - y3_dif = 2*j*d13 => (y1-y3)*j_inv = 2*d13
    u0 = (s02 + d02) % P  # = 2*t0? NO! Wait:
    # Let's write exact inverse of dif_bfly:
    # t0 = A + B, t2 = A - B => A = t0+t2 = s02, B = t0-t2 = d02 (here A=x0+x2, B=x1+x3!)
    # t1 = C + j*D, t3 = C - j*D => C = t1+t3 = s13, j*D = t1-t3 = d13 => D = d13 * j_inv (where C=x0-x2, D=x1-x3!)
    # Therefore:
    # 4*x0 = A + C = s02 + s13
    # 4*x2 = A - C = s02 - s13
    # 4*x1 = B + D = d02 + jd13
    # 4*x3 = B - D = d02 - jd13
    return (s02 + s13) % P, (d02 + jd13) % P, (s02 - s13) % P, (d02 - jd13) % P


def transpose_write_16(store_dst, stage_idx: int, batch_idx: int, y_lanes: list[tuple[int, int, int, int]]) -> None:
    """Exact hardware transpose writer for LANES=16, BATCHES=16."""
    if stage_idx == 0:
        slot_sel = (batch_idx >> 2) & 3
        for p in range(4):
            addr = (p << 2) | (batch_idx & 3)
            for bank in range(16):
                store_dst[bank][addr][slot_sel] = y_lanes[bank][p]
    elif stage_idx == 1:
        slot_sel = batch_idx & 3
        for p in range(4):
            addr = ((batch_idx >> 2) << 2) | p
            for bank in range(16):
                store_dst[bank][addr][slot_sel] = y_lanes[bank][p]
    elif stage_idx == 2:
        for bank in range(16):
            k2 = (bank >> 2) & 3
            d0 = bank & 3
            for slot in range(4):
                src_lane = (slot << 2) | d0
                store_dst[bank][batch_idx][slot] = y_lanes[src_lane][k2]
    else:  # stage_idx == 3
        for bank in range(16):
            k2 = (bank >> 2) & 3
            k3 = bank & 3
            for slot in range(4):
                src_lane = (k2 << 2) | slot
                store_dst[bank][batch_idx][slot] = y_lanes[src_lane][k3]


def run_core_16(store_init, inverse: bool, tw_fwd, tw_inv):
    store0 = [[[store_init[b][a][s] for s in range(4)] for a in range(16)] for b in range(16)]
    store1 = [[[0 for _ in range(4)] for _ in range(16)] for _ in range(16)]
    read_s1 = False
    write_s1 = True
    stages = [4, 3, 2, 1, 0] if inverse else [0, 1, 2, 3, 4]
    for st in stages:
        is_final = (st == 0) if inverse else (st == 4)
        w_stage = (st - 1) if inverse else st
        src = store1 if read_s1 else store0
        dst = store1 if write_s1 else store0
        for batch in range(16):
            tw_row = (tw_inv if inverse else tw_fwd)[st * 16 + batch]
            y_lanes = []
            for bank in range(16):
                x0, x1, x2, x3 = src[bank][batch]
                w1, w2, w3 = tw_row[bank]
                if inverse:
                    y_lanes.append(dit_bfly(x0, x1, x2, x3, w1, w2, w3, J_INV))
                else:
                    y_lanes.append(dif_bfly(x0, x1, x2, x3, w1, w2, w3, J_FWD))
            if is_final:
                for bank in range(16):
                    for s in range(4):
                        dst[bank][batch][s] = y_lanes[bank][s]
            else:
                transpose_write_16(dst, w_stage, batch, y_lanes)
        if not is_final:
            read_s1 = not read_s1
            write_s1 = not write_s1
    return store1 if write_s1 else store0


def vec_to_store(vec: list[int]):
    store = [[[0 for _ in range(4)] for _ in range(16)] for _ in range(16)]
    for n, val in enumerate(vec):
        slot = (n >> 8) & 3
        batch = (n >> 4) & 15
        bank = n & 15
        store[bank][batch][slot] = val % P
    return store


def store_to_vec(store) -> list[int]:
    vec = [0] * N
    for n in range(N):
        slot = (n >> 8) & 3
        batch = (n >> 4) & 15
        bank = n & 15
        vec[n] = store[bank][batch][slot]
    return vec


def main() -> int:
    tw_fwd = build_twiddle_table(OMEGA)
    tw_inv = build_twiddle_table(OMEGA_INV)

    rng = random.Random(20261201)
    for trial in range(5):
        cin = [1, 2, 4, 4, 1][trial]
        nh = [511, 256, 511, 1, 127][trial]
        xs = [[rng.randint(-8, 7) for _ in range(512)] + [0] * 512 for _ in range(cin)]
        hs = [[rng.randint(-8, 7) for _ in range(nh)] + [0] * (1024 - nh) for _ in range(cin)]

        acc = [[[0 for _ in range(4)] for _ in range(16)] for _ in range(16)]
        for c in range(cin):
            sx = run_core_16(vec_to_store(xs[c]), False, tw_fwd, tw_inv)
            sh = run_core_16(vec_to_store(hs[c]), False, tw_fwd, tw_inv)
            for b in range(16):
                for a in range(16):
                    for s in range(4):
                        acc[b][a][s] = (acc[b][a][s] + sx[b][a][s] * sh[b][a][s]) % P

        out_store = run_core_16(acc, True, tw_fwd, tw_inv)
        raw_vec = store_to_vec(out_store)
        got = []
        for v in raw_vec:
            sc = (v * N_INV) % P
            if sc > P // 2:
                sc -= P
            got.append(sc)

        exp = [0] * N
        for c in range(cin):
            for i in range(512):
                for j in range(nh):
                    exp[i + j] += xs[c][i] * hs[c][j]
        assert got == exp, f"Mismatch at trial {trial}!"
    print("PYTHON_1X16_FOLDED_MODEL_PASS all 5 multichannel trials exact!")

    # Write 16-lane twiddle ROMs
    rom_dir = Path(__file__).resolve().parent / "rom" / "zero_pad_p520_1x16_schedule"
    rom_dir.mkdir(parents=True, exist_ok=True)
    for fname, tbl in [("twiddle_fwd_1024_l16.mem", tw_fwd), ("twiddle_inv_1024_l16.mem", tw_inv)]:
        words = []
        for row in tbl:
            packed = []
            for w1, w2, w3 in row:
                packed.extend([w1, w2, w3])
            words.append(pack_word(packed))
        payload = ("\n".join(words) + "\n").encode("ascii")
        (rom_dir / fname).write_bytes(payload)
        print(f"Wrote {rom_dir / fname} depth={len(words)} sha256={hashlib.sha256(payload).hexdigest()[:16]}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
