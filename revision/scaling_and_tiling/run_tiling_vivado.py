#!/usr/bin/env python3
"""Run Vivado 2024.2 non-OOC post-route implementation for Tiled-Accum INT4 On-Chip Tiling & Accumulator Wrapper on XCZU9EG."""

from __future__ import annotations

import json
import os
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

VIVADO_BAT = _find_vivado_bin() / ('vivado.bat' if os.name == 'nt' else 'vivado')
REPO_ROOT = Path(__file__).resolve().parents[2]
EXP_DIR = Path(__file__).resolve().parent
IMPL_DIR = EXP_DIR / "impl_zu9eg_2024_2"
TCL = Path(__file__).resolve().parent.parent / 'folded_1x16' / 'implement_common_2023_2.tcl'
TAG = "fact_int4_tiling_accum_n1024_zu9eg_v2024_2"


def get_sources() -> list[Path]:
    p520_frozen = [
        "p520_ntt46_mrec_params_pkg.sv",
        "p520_ntt46_mrec_arith_pkg.sv",
        "p520_ntt46_mrec_modmul_pipe.sv",
        "p520_ntt46_mrec_modmul_tight_pipe.sv",
        "p520_ntt46_mrec_modmul_j_pipe.sv",
        "p520_ntt46_zest_radix24_twiddle16_rom.sv",
        "p520_ntt46_zest_slot16_store_sameaddr.sv",
        "p520_ntt46_zest_batch64_store_r512.sv",
        "p520_ntt46_zest_radix24_bidir_bfly_lane_pipe.sv",
        "p520_ntt46_zest_radix24_bidir_bfly_lane_unified_pipe.sv",
        "p520_ntt46_zest_radix24_lane16_group.sv",
        "p520_ntt46_zest_radix24_lane16_group_unified_probe.sv",
        "p520_ntt46_zest_radix24_step16.sv",
        "p520_ntt46_fact_forward_pair_to_product16_stream_bram_r512.sv",
        "p520_ntt46_fact_forward64_to_product32_stream_r512.sv",
        "p520_ntt46_fact_forward_pair_to_product32_stream_r512.sv",
        "p520_ntt46_fact_forward_pair_to_product64_stream_bram_r512.sv",
        "p520_ntt46_fact_terminal_crt_recombine32_r512.sv",
        "p520_ntt46_fact_pair_inverse_terminal_shared_r512.sv",
        "p520_ntt46_fact_runtime_shared_pair_product16_streamed_bram_r512.sv",
        "p520_ntt46_fact_top_prod_load16.sv",
        "p520_ntt46_fact_lean_res_bank.sv",
        "p520_ntt46_fact_lean_ip_int4_local_core.sv",
    ]
    files = [REPO_ROOT / "rtl" / "p520" / x for x in p520_frozen]
    files.append(EXP_DIR / "rtl" / "ntt46_fact_int4_tiling_accum_wrapper.sv")
    return files


def parse_util(util_rpt: Path) -> dict[str, float | int]:
    txt = util_rpt.read_text(errors="replace")
    def grab(pattern: str) -> float:
        m = re.search(pattern, txt)
        return float(m.group(1)) if m else -1.0
    return {
        "clb_luts": int(grab(r"\|\s*CLB LUTs\*?\s*\|\s*([0-9]+)")),
        "lut_as_logic": int(grab(r"\|\s*LUT as Logic\s*\|\s*([0-9]+)")),
        "lut_as_mem": int(grab(r"\|\s*LUT as Memory\s*\|\s*([0-9]+)")),
        "clb_regs": int(grab(r"\|\s*CLB Registers\s*\|\s*([0-9]+)")),
        "clb_tiles": int(grab(r"\|\s*CLB\s*\|\s*([0-9]+)")),
        "bram_tiles": grab(r"\|\s*Block RAM Tile\s*\|\s*([0-9.]+)"),
        "dsp": int(grab(r"\|\s*DSPs\s*\|\s*([0-9]+)")),
    }


def parse_power(pwr_rpt: Path) -> dict[str, float]:
    txt = pwr_rpt.read_text(errors="replace")
    def grab(pattern: str) -> float:
        m = re.search(pattern, txt)
        return float(m.group(1)) if m else -1.0
    return {
        "total_w": grab(r"\|\s*Total On-Chip Power \(W\)\s*\|\s*([0-9.]+)"),
        "dynamic_w": grab(r"\|\s*Dynamic \(W\)\s*\|\s*([0-9.]+)"),
        "static_w": grab(r"\|\s*Device Static \(W\)\s*\|\s*([0-9.]+)"),
    }


def main() -> None:
    IMPL_DIR.mkdir(parents=True, exist_ok=True)
    for src_rel, dst_rel in [
        ("rom/p520/zest_schedule", "rom_p520/zest_schedule"),
        ("rom/p520/fact", "rom_p520/fact"),
    ]:
        dst = IMPL_DIR / dst_rel
        dst.mkdir(parents=True, exist_ok=True)
        for mem in (REPO_ROOT / src_rel).glob("*.mem"):
            shutil.copy2(mem, dst / mem.name)

    slist = IMPL_DIR / "rtl_sources.txt"
    slist.write_text("\n".join(p.as_posix() for p in get_sources()) + "\n", encoding="ascii")

    env = os.environ.copy()
    env["XILINXD_LICENSE_FILE"] = os.environ.get("XILINXD_LICENSE_FILE", "")
    env["IMPL_TOP"] = "ntt46_fact_int4_tiling_accum_wrapper"
    env["IMPL_TAG"] = TAG
    env["IMPL_SOURCE_LIST"] = str(slist)
    env["IMPL_INIT_PERIOD"] = "4.125"
    env["IMPL_PART"] = "xczu9eg-ffvb1156-2-e"

    log_file = IMPL_DIR / f"vivado_{TAG}.log"
    with log_file.open("w", encoding="utf-8") as lf:
        proc = subprocess.run(
            [str(VIVADO_BAT), "-mode", "batch", "-source", str(TCL), "-notrace"],
            cwd=IMPL_DIR, env=env, stdout=lf, stderr=subprocess.STDOUT, text=True
        )
    if proc.returncode != 0:
        tail = "\n".join(log_file.read_text(errors="replace").splitlines()[-50:])
        raise RuntimeError(f"Vivado Tiled-Accum failed ({proc.returncode}):\n{tail}")

    kv = dict(
        line.split("=", 1)
        for line in (IMPL_DIR / f"{TAG}_summary.txt").read_text(encoding="utf-8").splitlines()
        if "=" in line
    )
    kv["util"] = parse_util(IMPL_DIR / f"{TAG}_util.rpt")
    kv["power"] = parse_power(IMPL_DIR / f"{TAG}_power_vectorless.rpt")
    out_json = IMPL_DIR / "tiling_impl_results.json"
    out_json.write_text(json.dumps(kv, indent=2), encoding="utf-8")
    print("TILING_VIVADO_PASS:", json.dumps(kv, indent=2))


if __name__ == "__main__":
    main()
