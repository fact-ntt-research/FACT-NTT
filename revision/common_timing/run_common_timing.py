#!/usr/bin/env python3
"""Unified common-endpoint timing & 2-block H-stationary OLA harness across all 4 existing DUTs."""

from __future__ import annotations

import argparse
import csv
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

def _find_vivado_bin() -> Path:
    import os, shutil
    env_v = os.environ.get('VIVADO_BIN')
    if env_v:
        return Path(env_v)
    which_v = shutil.which('vivado') or shutil.which('xvlog')
    if which_v:
        return Path(which_v).resolve().parent
    return Path('vivado_bin_not_set')

MASK32 = 0xFFFFFFFF


def u32(v: int) -> int:
    return v & MASK32


def bounded_hash(idx: int, ch: int, co: int, salt: int, bound: int) -> int:
    pos_bound = bound - 1
    span = bound + pos_bound + 1
    v = (
        0x4D595DF4
        ^ u32(idx * 1103515245)
        ^ u32(ch * 2654435761)
        ^ u32((co + 1) * 1597334677)
        ^ u32(salt * 2246822519)
    )
    v = u32((v ^ (v >> 16)) * 2246822519)
    v = u32((v ^ (v >> 13)) * 3266489917)
    v = u32(v ^ (v >> 16))
    return int(v % span) - bound


def gen_x(idx: int, ch: int, block_id: int, bound: int) -> int:
    return bounded_hash(idx + block_id * 512, ch, 0, 17 + 6 * 193, bound)


def gen_h(idx: int, ch: int, co: int, nh: int, bound: int) -> int:
    if idx >= nh:
        return 0
    return bounded_hash(idx, ch, co, 91 + 6 * 389, bound)


def golden_single_block(cin: int, cout: int, nh: int, bound: int) -> dict[tuple[int, int], int]:
    r, n = 512, 1024
    expected: dict[tuple[int, int], int] = {}
    for co in range(cout):
        acc = [0] * n
        for ch in range(cin):
            xs = [gen_x(i, ch, 0, bound) for i in range(r)]
            hs = [gen_h(j, ch, co, nh, bound) for j in range(nh)]
            for i, xv in enumerate(xs):
                if xv == 0:
                    continue
                for j, hv in enumerate(hs):
                    if hv != 0:
                        acc[i + j] += xv * hv
        for k, val in enumerate(acc):
            expected[(co, k)] = val
    return expected


def golden_two_block_ola(cin: int, cout: int, nh: int, bound: int) -> dict[tuple[int, int], int]:
    """Direct linear convolution of contiguous length-2R (1024) input with length-Nh (511) filter -> 1534 valid outputs."""
    r = 512
    total_x = 2 * r  # 1024
    valid_len = total_x + nh - 1  # 1024 + 511 - 1 = 1534
    expected: dict[tuple[int, int], int] = {}
    for co in range(cout):
        acc = [0] * valid_len
        for ch in range(cin):
            xs = [gen_x(i, ch, 0, bound) for i in range(r)] + [gen_x(i, ch, 1, bound) for i in range(r)]
            hs = [gen_h(j, ch, co, nh, bound) for j in range(nh)]
            for i, xv in enumerate(xs):
                if xv == 0:
                    continue
                for j, hv in enumerate(hs):
                    if hv != 0:
                        acc[i + j] += xv * hv
        for k, val in enumerate(acc):
            expected[(co, k)] = val
    return expected


def read_single_dump(csv_path: Path) -> dict[tuple[int, int], int]:
    out: dict[tuple[int, int], int] = {}
    with csv_path.open("r", newline="") as f:
        for row in csv.DictReader(f):
            out[(int(row["cout"]), int(row["index"]))] = int(row["y"])
    return out


def read_ola_dump(csv_path: Path, cout: int, nh: int) -> tuple[dict[tuple[int, int], int], int, int]:
    """Perform external overlap-add of Block 0 and Block 1 valid supports (overlap = Nh-1 = 510, length = 1534)."""
    r = 512
    support_per_block = r + nh - 1  # 1022
    overlap_len = nh - 1            # 510
    concat_len = 2 * r + nh - 1     # 1534
    raw: dict[tuple[int, int, int], int] = {}
    with csv_path.open("r", newline="") as f:
        for row in csv.DictReader(f):
            raw[(int(row["block"]), int(row["cout"]), int(row["index"]))] = int(row["y"])
    stitched: dict[tuple[int, int], int] = {}
    for co in range(cout):
        # Verify slots beyond R+Nh-1 (indices 1022, 1023) are exact zero in both blocks
        for blk in (0, 1):
            for tail_idx in range(support_per_block, 2 * r):
                if raw[(blk, co, tail_idx)] != 0:
                    raise AssertionError(f"Nonzero tail slot block={blk} co={co} idx={tail_idx}: {raw[(blk, co, tail_idx)]}")
        acc = [0] * concat_len
        for k in range(support_per_block):
            acc[k] += raw[(0, co, k)]
            acc[r + k] += raw[(1, co, k)]
        for k, val in enumerate(acc):
            stitched[(co, k)] = val
    return stitched, overlap_len, concat_len


def get_fact_sources(repo_root: Path) -> list[Path]:
    p520 = [
        "p520_ntt46_mrec_params_pkg.sv",
        "p520_ntt46_mrec_arith_pkg.sv",
        "p520_ntt46_fact_forward_pair_to_product16_stream_bram_r512.sv",
        "p520_ntt46_fact_forward_pair_to_product32_stream_r512.sv",
        "p520_ntt46_fact_forward_pair_to_product64_stream_bram_r512.sv",
        "p520_ntt46_fact_forward64_to_product32_stream_r512.sv",
        "p520_ntt46_fact_lean_ip_int4_axi_lite_core.sv",
        "p520_ntt46_fact_lean_ip_int4_local_core.sv",
        "p520_ntt46_fact_lean_res_bank.sv",
        "p520_ntt46_fact_pair_inverse_terminal_shared_r512.sv",
        "p520_ntt46_fact_runtime_shared_pair_product16_streamed_bram_r512.sv",
        "p520_ntt46_fact_terminal_crt_recombine32_r512.sv",
        "p520_ntt46_fact_top_prod_load16.sv",
        "p520_ntt46_mrec_modmul_j_pipe.sv",
        "p520_ntt46_mrec_modmul_pipe.sv",
        "p520_ntt46_mrec_modmul_tight_pipe.sv",
        "p520_ntt46_zest_batch64_store_r512.sv",
        "p520_ntt46_zest_radix24_bidir_bfly_lane_pipe.sv",
        "p520_ntt46_zest_radix24_bidir_bfly_lane_unified_pipe.sv",
        "p520_ntt46_zest_radix24_lane16_group.sv",
        "p520_ntt46_zest_radix24_lane16_group_unified_probe.sv",
        "p520_ntt46_zest_radix24_step16.sv",
        "p520_ntt46_zest_radix24_twiddle16_rom.sv",
        "p520_ntt46_zest_slot16_store_sameaddr.sv",
    ]
    p254 = [
        "ntt46_mrec_params_pkg.sv",
        "ntt46_mrec_arith_pkg.sv",
        "ntt46_mrec_modmul_pipe.sv",
        "ntt46_mrec_modmul_tight_pipe.sv",
        "ntt46_mrec_modmul_j_pipe.sv",
        "ntt46_zest_batch64_store_r512.sv",
        "ntt46_zest_radix24_twiddle16_rom.sv",
        "ntt46_zest_radix24_bidir_bfly_lane_pipe.sv",
        "ntt46_zest_radix24_lane16_group.sv",
        "ntt46_zest_radix24_bidir_bfly_lane_unified_pipe.sv",
        "ntt46_zest_radix24_lane16_group_unified_probe.sv",
        "ntt46_zest_radix24_step16.sv",
        "ntt46_zest_slot16_store_sameaddr.sv",
        "ntt46_fact_terminal_crt_recombine32_r512.sv",
        "ntt46_fact_pair_inverse_terminal_shared_r512.sv",
        "ntt46_fact_forward_pair_to_product16_stream_bram_r512.sv",
        "ntt46_fact_forward64_to_product32_stream_r512.sv",
        "ntt46_fact_forward_pair_to_product32_stream_r512.sv",
        "ntt46_fact_forward_pair_to_product64_stream_bram_r512.sv",
        "ntt46_fact_runtime_shared_pair_product16_streamed_bram_r512.sv",
        "ntt46_fact_top_prod_load16.sv",
        "ntt46_fact_lean_res_bank.sv",
        "ntt46_fact_lean_ip_int4_local_core.sv",
    ]
    unified = [
        "ntt46_fact_lean_ip_int8_parallel_prime_core.sv",
        "ntt46_fact_lean_ip_int8_axi_lite_core.sv",
        "ntt46_fact_lean_ip_unified_axi_lite_core.sv",
    ]
    files = [repo_root / "rtl" / "p520" / x for x in p520]
    files += [repo_root / "rtl" / "p254" / x for x in p254]
    files.append(repo_root / "rtl" / "common" / "ntt46_fact_ip_v1_crt2_reconstruct.sv")
    files += [repo_root / "rtl" / "unified" / x for x in unified]
    return files


def setup_fact_roms(repo_root: Path, work_dir: Path) -> None:
    pairs = [
        ("rom/p254/zest_schedule", "rom/zest_schedule"),
        ("rom/p254/fact", "rom/fact"),
        ("rom/p520/zest_schedule", "rom_p520/zest_schedule"),
        ("rom/p520/fact", "rom_p520/fact"),
    ]
    for src_rel, dst_rel in pairs:
        dst = work_dir / dst_rel
        dst.mkdir(parents=True, exist_ok=True)
        for mem in (repo_root / src_rel).glob("*.mem"):
            shutil.copy2(mem, dst / mem.name)


def run_cmd(cmd: list[str] | str, cwd: Path, log_file: Path, shell: bool = False) -> None:
    with log_file.open("w", encoding="utf-8") as lf:
        proc = subprocess.run(cmd, cwd=cwd, stdout=lf, stderr=subprocess.STDOUT, text=True, shell=shell)
    if proc.returncode != 0:
        tail = "\n".join(log_file.read_text(errors="replace").splitlines()[-40:])
        cmd_str = cmd if isinstance(cmd, str) else " ".join(cmd)
        raise RuntimeError(f"Command failed ({proc.returncode}): {cmd_str}\n{tail}")


def compile_dut_lib(vivado_bin: Path, tb_dir: Path, work_dir: Path, sources: list[Path], tb_file: Path) -> None:
    work_dir.mkdir(parents=True, exist_ok=True)
    flist = work_dir / "sources.f"
    lines = [f'-i "{tb_dir.as_posix()}"'] + [f'"{p.as_posix()}"' for p in (sources + [tb_file])]
    flist.write_text("\n".join(lines) + "\n", encoding="ascii")
    xvlog = str(vivado_bin / "xvlog.bat")
    run_cmd([xvlog, "-sv", "-f", "sources.f"], work_dir, work_dir / "xvlog.log")


def elab_and_sim(vivado_bin: Path, work_dir: Path, top: str, snapshot: str, generics: dict[str, int]) -> list[str]:
    xelab = str(vivado_bin / "xelab.bat")
    xsim = str(vivado_bin / "xsim.bat")
    gen_args = " ".join(f'-generic_top "{k}={v}"' for k, v in generics.items())
    cmdline = f'{xelab} -timescale 1ns/1ps {top} {gen_args} -s {snapshot}'
    run_cmd(cmdline, work_dir, work_dir / f"xelab_{snapshot}.log", shell=True)
    sim_log = work_dir / f"xsim_{snapshot}.log"
    run_cmd([xsim, snapshot, "-runall"], work_dir, sim_log)
    text = sim_log.read_text(errors="replace")
    if "_TB_PASS" not in text:
        raise RuntimeError(f"Missing PASS marker in {sim_log}:\n{text[-1500:]}")
    return [line.strip() for line in text.splitlines() if line.strip().startswith("TIMING_LOG ")]


def parse_timing_line(line: str) -> dict[str, str]:
    return dict(re.findall(r"([a-zA-Z0-9_]+)=([^\s|]+)", line))


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--stage", choices=["pilot", "full", "ola"], required=True)
    parser.add_argument("--repo-root", type=Path, default=Path(__file__).resolve().parents[2])
    parser.add_argument("--vivado-bin", type=Path, default=_find_vivado_bin())
    parser.add_argument("--skip-compile", action="store_true")
    args = parser.parse_args()

    tb_dir = Path(__file__).resolve().parent
    repo = args.repo_root.resolve()
    vbin = args.vivado_bin.resolve()

    # Prepare isolated work directories per DUT
    w_fact = tb_dir / "work_fact"
    w_pzp = tb_dir / "work_parallel_zp"
    w_czp = tb_dir / "work_compact_zp"
    w_dir = tb_dir / "work_direct"

    if not args.skip_compile:
        setup_fact_roms(repo, w_fact)
        compile_dut_lib(vbin, tb_dir, w_fact, get_fact_sources(repo), tb_dir / "tb_common_fact.sv")

        if args.stage in ("pilot", "full"):
            # Parallel zero-pad
            w_pzp.mkdir(parents=True, exist_ok=True)
            pzp_root = repo / "baselines" / "parallel_zero_pad"
            if (w_pzp / "rom").exists():
                shutil.rmtree(w_pzp / "rom")
            shutil.copytree(pzp_root / "rom", w_pzp / "rom")
            pzp_srcs = [
                pzp_root / line.strip()
                for line in (pzp_root / "sources.f").read_text().splitlines()
                if line.strip() and not line.strip().startswith("tb/")
            ]
            compile_dut_lib(vbin, tb_dir, w_pzp, pzp_srcs, tb_dir / "tb_common_parallel_zp.sv")

            # Compact zero-pad
            czp_srcs = [
                repo / "baselines/zero_pad/rtl/ntt46_zero_pad_radix2_reference_engine.sv",
                repo / "baselines/zero_pad/rtl/ntt46_zero_pad_radix2_residue_conv_core.sv",
                repo / "baselines/zero_pad/rtl/ntt46_zero_pad_radix2_unified_baseline.sv",
            ]
            compile_dut_lib(vbin, tb_dir, w_czp, czp_srcs, tb_dir / "tb_common_compact_zp.sv")

            # Direct MAC
            dir_srcs = [
                repo / "baselines/direct/rtl/ntt46_direct_spatial_parpipe_baseline.sv",
                repo / "baselines/direct/rtl/direct_spatial_parpipe_baseline_top.sv",
            ]
            compile_dut_lib(vbin, tb_dir, w_dir, dir_srcs, tb_dir / "tb_common_direct.sv")

    records: list[dict[str, str]] = []

    if args.stage == "pilot":
        expected = golden_single_block(1, 1, 511, 8)
        dumps: dict[str, dict[tuple[int, int], int]] = {}

        # 1. FACT INT4 (both immediate start and settled start)
        for smode in (0, 1):
            lines = elab_and_sim(
                vbin, w_fact, "tb_common_fact", f"pilot_fact_p4_s{smode}",
                {"DUT_PRECISION": 4, "DUT_CIN": 1, "DUT_COUT": 1, "DUT_NH": 511, "DUT_START_MODE": smode, "DUT_MODE": 0},
            )
            got = read_single_dump(w_fact / "output_dump.csv")
            assert got == expected, f"FACT pilot mismatch (start_mode={smode})"
            dumps[f"FACT_s{smode}"] = got
            records.extend(parse_timing_line(l) for l in lines)

        # 2. Parallel Zero-Pad INT4
        lines = elab_and_sim(vbin, w_pzp, "tb_common_parallel_zp", "pilot_pzp_p4", {"DUT_CIN": 1, "DUT_NH": 511})
        got = read_single_dump(w_pzp / "output_dump.csv")
        assert got == expected, "Parallel ZP pilot mismatch"
        dumps["PARALLEL_ZP"] = got
        records.extend(parse_timing_line(l) for l in lines)

        # 3. Compact Zero-Pad INT4
        lines = elab_and_sim(
            vbin, w_czp, "tb_common_compact_zp", "pilot_czp_p4",
            {"DUT_PRECISION": 4, "DUT_CIN": 1, "DUT_COUT": 1, "DUT_NH": 511},
        )
        got = read_single_dump(w_czp / "output_dump.csv")
        assert got == expected, "Compact ZP pilot mismatch"
        dumps["COMPACT_ZP"] = got
        records.extend(parse_timing_line(l) for l in lines)

        # 4. Direct MAC INT4
        lines = elab_and_sim(
            vbin, w_dir, "tb_common_direct", "pilot_dir_p4",
            {"DUT_PRECISION": 4, "DUT_CIN": 1, "DUT_NH": 511},
        )
        got = read_single_dump(w_dir / "output_dump.csv")
        assert got == expected, "Direct MAC pilot mismatch"
        dumps["DIRECT_MAC"] = got
        records.extend(parse_timing_line(l) for l in lines)

        # Pairwise identity check across all 4 DUTs
        ref_dump = dumps["FACT_s0"]
        for name, d in dumps.items():
            assert d == ref_dump, f"Pairwise mismatch vs FACT_s0: {name}"

        out_json = tb_dir / "pilot_results.json"
        out_json.write_text(json.dumps(records, indent=2) + "\n", encoding="utf-8")
        print("PILOT_ALL_4_DUTS_PASS coefficients_checked=1024 pairwise_mismatches=0")
        for r in records:
            print(json.dumps(r))

    elif args.stage == "full":
        # Expand to Cin=1,2,4 (Cout=1, Nh=511) across INT4 & INT8 + FACT 4x separate runs + FACT 4x4
        for prec in (4, 8):
            bound = 8 if prec == 4 else 128
            for cin in (1, 2, 4):
                expected = golden_single_block(cin, 1, 511, bound)
                # FACT immediate (0) and settled (1)
                for smode in (0, 1):
                    lines = elab_and_sim(
                        vbin, w_fact, "tb_common_fact", f"full_fact_p{prec}_c{cin}o1_s{smode}",
                        {"DUT_PRECISION": prec, "DUT_CIN": cin, "DUT_COUT": 1, "DUT_NH": 511, "DUT_START_MODE": smode, "DUT_MODE": 0},
                    )
                    assert read_single_dump(w_fact / "output_dump.csv") == expected
                    records.extend(parse_timing_line(l) for l in lines)

                # Parallel ZP (INT4 only)
                if prec == 4:
                    lines = elab_and_sim(
                        vbin, w_pzp, "tb_common_parallel_zp", f"full_pzp_p4_c{cin}o1",
                        {"DUT_CIN": cin, "DUT_NH": 511},
                    )
                    assert read_single_dump(w_pzp / "output_dump.csv") == expected
                    records.extend(parse_timing_line(l) for l in lines)

                # Compact ZP
                lines = elab_and_sim(
                    vbin, w_czp, "tb_common_compact_zp", f"full_czp_p{prec}_c{cin}o1",
                    {"DUT_PRECISION": prec, "DUT_CIN": cin, "DUT_COUT": 1, "DUT_NH": 511},
                )
                assert read_single_dump(w_czp / "output_dump.csv") == expected
                records.extend(parse_timing_line(l) for l in lines)

                # Direct MAC
                lines = elab_and_sim(
                    vbin, w_dir, "tb_common_direct", f"full_dir_p{prec}_c{cin}o1",
                    {"DUT_PRECISION": prec, "DUT_CIN": cin, "DUT_NH": 511},
                )
                assert read_single_dump(w_dir / "output_dump.csv") == expected
                records.extend(parse_timing_line(l) for l in lines)

            # FACT 4x separate single-input invocations (returning 4 partial 1024-item vectors)
            exp_c4 = golden_single_block(4, 1, 511, bound)
            lines = elab_and_sim(
                vbin, w_fact, "tb_common_fact", f"full_fact_p{prec}_sep4",
                {"DUT_PRECISION": prec, "DUT_CIN": 4, "DUT_COUT": 1, "DUT_NH": 511, "DUT_START_MODE": 0, "DUT_MODE": 1},
            )
            assert read_single_dump(w_fact / "output_dump.csv") == exp_c4
            records.extend(parse_timing_line(l) for l in lines)

            # FACT Cin=4, Cout=4
            exp_4x4 = golden_single_block(4, 4, 511, bound)
            lines = elab_and_sim(
                vbin, w_fact, "tb_common_fact", f"full_fact_p{prec}_c4o4",
                {"DUT_PRECISION": prec, "DUT_CIN": 4, "DUT_COUT": 4, "DUT_NH": 511, "DUT_START_MODE": 0, "DUT_MODE": 0},
            )
            assert read_single_dump(w_fact / "output_dump.csv") == exp_4x4
            records.extend(parse_timing_line(l) for l in lines)

        out_json = tb_dir / "full_common_timing_results.json"
        out_json.write_text(json.dumps(records, indent=2) + "\n", encoding="utf-8")
        print(f"FULL_MATRIX_PASS total_logged_runs={len(records)} mismatches=0")
        for r in records:
            print(json.dumps(r))

    elif args.stage == "ola":
        ola_summary = []
        for prec in (4, 8):
            bound = 8 if prec == 4 else 128
            for cin, cout in [(1, 1), (4, 1), (4, 4)]:
                lines = elab_and_sim(
                    vbin, w_fact, "tb_common_fact", f"ola_fact_p{prec}_c{cin}o{cout}",
                    {"DUT_PRECISION": prec, "DUT_CIN": cin, "DUT_COUT": cout, "DUT_NH": 511, "DUT_START_MODE": 0, "DUT_MODE": 2},
                )
                stitched, overlap_len, concat_len = read_ola_dump(w_fact / "ola_two_blocks_dump.csv", cout, 511)
                expected = golden_two_block_ola(cin, cout, 511, bound)
                assert stitched == expected, f"2-block OLA mismatch prec={prec} cin={cin} cout={cout}"
                parsed = [parse_timing_line(l) for l in lines]
                records.extend(parsed)
                ola_summary.append({
                    "precision": prec,
                    "cin": cin,
                    "cout": cout,
                    "nh": 511,
                    "overlap_items": overlap_len,
                    "concat_valid_items_per_cout": concat_len,
                    "total_checked_items": concat_len * cout,
                    "mismatches": 0,
                    "block0_cold": parsed[0],
                    "block1_h_stationary": parsed[1],
                })
        out_json = tb_dir / "ola_two_blocks_results.json"
        out_json.write_text(json.dumps(ola_summary, indent=2) + "\n", encoding="utf-8")
        print(f"OLA_TWO_BLOCKS_PASS configs={len(ola_summary)} overlap=510 concat_len=1534 mismatches=0")
        for item in ola_summary:
            print(json.dumps(item))

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
