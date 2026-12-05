#!/usr/bin/env python3
"""Compile, elaborate, simulate, and Python-verify 1x16 Folded N=1024 Zero-Pad NTT."""
from __future__ import annotations

import argparse
import csv
import json
import re
import shutil
import subprocess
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


def u32(x: int) -> int:
    return x & 0xFFFFFFFF


def bounded_hash(idx: int, ch: int, co: int, salt: int, bound: int) -> int:
    pos_bound = bound - 1
    span = bound + pos_bound + 1
    v = u32(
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


def pick_x(idx: int, ch: int, pat: int) -> int:
    if pat == 0:
        return ((idx * 5 + ch * 3 + 7) % 16) - 8
    if pat == 4:
        return (ch + 1) if idx == (17 if ch else 0) else 0
    return bounded_hash(idx, ch, 0, 17 + 6 * 193, 8)


def pick_h(idx: int, ch: int, nh: int, pat: int) -> int:
    if idx >= nh:
        return 0
    if pat == 0:
        return ((idx * 7 + ch * 11 + 5) % 16) - 8
    if pat == 4:
        return (ch + 1) if idx == 0 else 0
    return bounded_hash(idx, ch, 0, 91 + 6 * 389, 8)


def golden(cin: int, nh: int, pat: int) -> list[int]:
    exp = [0] * 1024
    for ch in range(cin):
        x = [pick_x(i, ch, pat) for i in range(512)]
        h = [pick_h(j, ch, nh, pat) for j in range(nh)]
        for i in range(512):
            xi = x[i]
            for j in range(nh):
                exp[i + j] += xi * h[j]
    return exp


def read_dump(csv_path: Path) -> list[int]:
    out = [0] * 1024
    with csv_path.open("r", encoding="utf-8") as f:
        for row in csv.DictReader(f):
            out[int(row["index"])] = int(row["y"])
    return out


def run_cmd(cmd: list[str] | str, cwd: Path, log_file: Path, shell: bool = False) -> None:
    with log_file.open("w", encoding="utf-8") as lf:
        proc = subprocess.run(cmd, cwd=cwd, stdout=lf, stderr=subprocess.STDOUT, text=True, shell=shell)
    if proc.returncode != 0:
        tail = "\n".join(log_file.read_text(errors="replace").splitlines()[-40:])
        cmd_str = cmd if isinstance(cmd, str) else " ".join(cmd)
        raise RuntimeError(f"Command failed ({proc.returncode}): {cmd_str}\n{tail}")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--stage", choices=["gate1", "gate2"], required=True)
    parser.add_argument("--repo-root", type=Path, default=Path(__file__).resolve().parents[2])
    parser.add_argument("--vivado-bin", type=Path, default=_find_vivado_bin())
    parser.add_argument("--skip-compile", action="store_true")
    args = parser.parse_args()

    here = Path(__file__).resolve().parent
    repo = args.repo_root.resolve()
    vbin = args.vivado_bin.resolve()
    common_inc = here.parent / "common_timing"
    work = here / "work_sim"
    work.mkdir(parents=True, exist_ok=True)

    if (work / "rom").exists():
        shutil.rmtree(work / "rom")
    shutil.copytree(here / "rom", work / "rom")

    pzp_rtl = repo / "baselines" / "parallel_zero_pad" / "rtl"
    sources = [
        pzp_rtl / "fact_k520193_alias" / "ntt46_mrec_params_pkg.sv",
        pzp_rtl / "fact_k520193_alias" / "ntt46_mrec_arith_pkg.sv",
        pzp_rtl / "ntt46_mrec_modmul_pipe.sv",
        pzp_rtl / "ntt46_mrec_modmul_j_pipe.sv",
        pzp_rtl / "ntt46_mrec_radix4_bidir_bfly_lane_pipe.sv",
        pzp_rtl / "ntt46_mrec_spectral_mac32_pipe.sv",
        here / "rtl" / "ntt46_mrec_1x16_stores_and_rom.sv",
        here / "rtl" / "ntt46_mrec_radix4_bidir_core16_n1024.sv",
        here / "rtl" / "ntt46_zero_pad_p520_n1024_1x16_folded_local_core.sv",
        here / "tb_folded_1x16.sv",
    ]

    if not args.skip_compile:
        flist = work / "sources.f"
        lines = [f'-i "{common_inc.as_posix()}"'] + [f'"{p.as_posix()}"' for p in sources]
        flist.write_text("\n".join(lines) + "\n", encoding="ascii")
        run_cmd([str(vbin / "xvlog.bat"), "-sv", "-f", "sources.f"], work, work / "xvlog.log")

    cases = (
        [(1, 511, 6), (4, 511, 6)]
        if args.stage == "gate1"
        else [
            (1, 1, 4), (1, 256, 0), (1, 511, 6),
            (2, 1, 4), (2, 256, 0), (2, 511, 6),
            (4, 1, 4), (4, 256, 0), (4, 511, 6),
        ]
    )

    records = []
    for cin, nh, pat in cases:
        snap = f"folded16_c{cin}_nh{nh}_p{pat}"
        cmdline = (
            f'{vbin / "xelab.bat"} -timescale 1ns/1ps tb_folded_1x16 '
            f'-generic_top "DUT_CIN={cin}" -generic_top "DUT_NH={nh}" -generic_top "DUT_PATTERN={pat}" '
            f'-s {snap}'
        )
        run_cmd(cmdline, work, work / f"xelab_{snap}.log", shell=True)
        sim_log = work / f"xsim_{snap}.log"
        run_cmd([str(vbin / "xsim.bat"), snap, "-runall"], work, sim_log)
        txt = sim_log.read_text(errors="replace")
        if "FOLDED_1X16_TB_PASS" not in txt:
            raise RuntimeError(f"Missing PASS in {sim_log}:\n{txt[-1500:]}")
        got = read_dump(work / "output_dump.csv")
        exp = golden(cin, nh, pat)
        assert got == exp, f"Python golden mismatch cin={cin} nh={nh} pat={pat}"
        for line in txt.splitlines():
            if line.strip().startswith("TIMING_LOG "):
                records.append(dict(re.findall(r"([a-zA-Z0-9_]+)=([^\s|]+)", line.strip())))

    out_json = here / f"{args.stage}_results.json"
    out_json.write_text(json.dumps(records, indent=2) + "\n", encoding="utf-8")
    print(f"FOLDED_1X16_{args.stage.upper()}_PASS runs={len(records)} coeffs_checked={len(records)*1024} mismatches=0")
    for r in records:
        print(json.dumps(r))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
