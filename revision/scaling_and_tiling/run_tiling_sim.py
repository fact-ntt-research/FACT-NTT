#!/usr/bin/env python3
"""Compile & run Tiled-Accum INT4 On-Chip Output-Stationary Tiling & Accumulator Wrapper (25 combos + R1.4)."""

from __future__ import annotations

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

VIVADO_BIN = _find_vivado_bin()
REPO_ROOT = Path(__file__).resolve().parents[2]
EXP_DIR = Path(__file__).resolve().parent
WORK_DIR = EXP_DIR / "work_sim"


def get_sources() -> list[Path]:
    p520_frozen = [
        "p520_ntt46_mrec_params_pkg.sv",
        "p520_ntt46_mrec_arith_pkg.sv",
        "p520_ntt46_fact_forward_pair_to_product16_stream_bram_r512.sv",
        "p520_ntt46_fact_forward_pair_to_product32_stream_r512.sv",
        "p520_ntt46_fact_forward_pair_to_product64_stream_bram_r512.sv",
        "p520_ntt46_fact_forward64_to_product32_stream_r512.sv",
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
    files = [REPO_ROOT / "rtl" / "p520" / x for x in p520_frozen]
    files += [
        EXP_DIR / "rtl" / "ntt46_fact_int4_tiling_accum_wrapper.sv",
        EXP_DIR / "tb_tiling_accum.sv",
    ]
    return files


def run_cmd(cmd: str, cwd: Path, log_file: Path) -> None:
    with log_file.open("w", encoding="utf-8") as lf:
        proc = subprocess.run(cmd, cwd=cwd, stdout=lf, stderr=subprocess.STDOUT, text=True, shell=True)
    if proc.returncode != 0:
        tail = "\n".join(log_file.read_text(errors="replace").splitlines()[-50:])
        raise RuntimeError(f"Failed ({proc.returncode}): {cmd}\n{tail}")


def main() -> None:
    WORK_DIR.mkdir(parents=True, exist_ok=True)
    for src_rel, dst_rel in [
        ("rom/p520/zest_schedule", "rom_p520/zest_schedule"),
        ("rom/p520/fact", "rom_p520/fact"),
    ]:
        dst = WORK_DIR / dst_rel
        dst.mkdir(parents=True, exist_ok=True)
        for mem in (REPO_ROOT / src_rel).glob("*.mem"):
            shutil.copy2(mem, dst / mem.name)

    flist = WORK_DIR / "files.f"
    flist.write_text("\n".join(str(s).replace("\\", "/") for s in get_sources()) + "\n", encoding="utf-8")
    run_cmd(f'"{VIVADO_BIN / "xvlog.bat"}" -sv -f "{flist}"', WORK_DIR, WORK_DIR / "xvlog.log")
    run_cmd(f'"{VIVADO_BIN / "xelab.bat"}" -timescale 1ns/1ps tb_tiling_accum -s sim_tiling', WORK_DIR, WORK_DIR / "xelab.log")
    xsim_log = WORK_DIR / "xsim_tiling.log"
    run_cmd(f'"{VIVADO_BIN / "xsim.bat"}" sim_tiling -R', WORK_DIR, xsim_log)

    txt = xsim_log.read_text(encoding="utf-8", errors="replace")
    assert "TILING_ALL_27_CASES_PASS" in txt, f"Missing PASS:\n{txt[-1500:]}"

    rows = []
    for line in txt.splitlines():
        if line.startswith("TILING_RESULT "):
            m_case = re.search(r"case=([a-zA-Z0-9_]+)", line)
            row = {"case": m_case.group(1)}
            for m in re.finditer(r"([a-zA-Z0-9_]+)=(-?\d+)", line):
                if m.group(1) != "case":
                    row[m.group(1)] = int(m.group(2))
            assert row["mismatches"] == 0
            rows.append(row)
            print(f"PASS {row['case']:16s}: bypass={row['bypass']} tiles={row['tiles']:2d} accum={row['accum_cyc']:5d} final_full_tx={row['final_full_tx']:6d} checked={row['checked']}")

    out_json = EXP_DIR / "tiling_sim_results.json"
    out_json.write_text(json.dumps(rows, indent=2), encoding="utf-8")
    print(f"ALL {len(rows)} Tiled-Accum CASES PASS! Saved {out_json}")


if __name__ == "__main__":
    main()
