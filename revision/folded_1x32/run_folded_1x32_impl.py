#!/usr/bin/env python3
"""Run Vivado 2024.2 non-OOC post-route signoff for 1x32 Folded on XCZU9EG."""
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

SCRATCH = Path(__file__).resolve().parents[2]
REPO = Path(__file__).resolve().parents[2]
EXP = Path(__file__).resolve().parent
TCL = Path(__file__).resolve().parent.parent / 'folded_1x16' / 'implement_common_2023_2.tcl'
VIVADO_BAT = _find_vivado_bin() / ('vivado.bat' if os.name == 'nt' else 'vivado')
WORK = EXP / 'work_impl'


def parse_util(rpt: Path) -> dict:
    txt = rpt.read_text(encoding="utf-8", errors="replace")
    def grab(pat):
        m = re.search(pat, txt)
        return float(m.group(1)) if m else None
    return {
        "clb_luts": int(grab(r"\|\s*CLB LUTs\s*\|\s*(\d+)") or 0),
        "clb_regs": int(grab(r"\|\s*CLB Registers\s*\|\s*(\d+)") or 0),
        "clb_tiles": int(grab(r"\|\s*CLB\s*\|\s*(\d+)") or 0),
        "bram_tiles": grab(r"\|\s*Block RAM Tile\s*\|\s*([0-9.]+)") or 0.0,
        "dsp": int(grab(r"\|\s*DSPs\s*\|\s*(\d+)") or 0),
    }


def parse_power(rpt: Path) -> dict:
    txt = rpt.read_text(encoding="utf-8", errors="replace")
    def grab(pat):
        m = re.search(pat, txt)
        return float(m.group(1)) if m else None
    return {
        "total_w": grab(r"\|\s*Total On-Chip Power \(W\)\s*\|\s*([0-9.]+)"),
        "dynamic_w": grab(r"\|\s*Dynamic \(W\)\s*\|\s*([0-9.]+)"),
        "static_w": grab(r"\|\s*Device Static \(W\)\s*\|\s*([0-9.]+)"),
    }


def main() -> None:
    WORK.mkdir(parents=True, exist_ok=True)
    rom_dst = WORK / "rom"
    if rom_dst.exists():
        shutil.rmtree(rom_dst)
    shutil.copytree(REPO / "baselines" / "parallel_zero_pad" / "rom", rom_dst)

    pzp_rtl = REPO / "baselines" / "parallel_zero_pad" / "rtl"
    sources = [
        pzp_rtl / "fact_k520193_alias" / "ntt46_mrec_params_pkg.sv",
        pzp_rtl / "fact_k520193_alias" / "ntt46_mrec_arith_pkg.sv",
        pzp_rtl / "ntt46_mrec_modmul_pipe.sv",
        pzp_rtl / "ntt46_mrec_modmul_j_pipe.sv",
        pzp_rtl / "ntt46_mrec_word_store.sv",
        pzp_rtl / "ntt46_mrec_direct_input_channel_store.sv",
        pzp_rtl / "ntt46_mrec_radix4_slot32_store_sameaddr.sv",
        pzp_rtl / "ntt46_mrec_radix4_twiddle32_rom.sv",
        pzp_rtl / "ntt46_mrec_radix4_transpose_writer32_n1024.sv",
        pzp_rtl / "ntt46_mrec_radix4_bidir_bfly_lane_pipe.sv",
        pzp_rtl / "ntt46_mrec_radix4_bidir_lane32_group.sv",
        pzp_rtl / "ntt46_mrec_radix4_bidir_step32_n1024.sv",
        pzp_rtl / "ntt46_mrec_radix4_bidir_core_n1024.sv",
        pzp_rtl / "ntt46_mrec_spectral_mac32_pipe.sv",
        EXP / "rtl" / "ntt46_zero_pad_p520_n1024_1x32_folded_local_core.sv",
    ]
    slist = WORK / "rtl_sources.txt"
    slist.write_text("\n".join(s.as_posix() for s in sources) + "\n", encoding="ascii")

    tag = "folded_1x32_n1024_zu9eg_v2024_2"
    env = os.environ.copy()
    lic = Path(os.environ.get("XILINXD_LICENSE_FILE", ""))
    if lic.exists() and not env.get("XILINXD_LICENSE_FILE"):
        env["XILINXD_LICENSE_FILE"] = str(lic)
    env["IMPL_TOP"] = "ntt46_zero_pad_p520_n1024_1x32_folded_local_core"
    env["IMPL_TAG"] = tag
    env["IMPL_SOURCE_LIST"] = str(slist)
    env["IMPL_INIT_PERIOD"] = "4.125"
    env["IMPL_GENERICS"] = ""
    env["IMPL_PART"] = "xczu9eg-ffvb1156-2-e"

    log_file = WORK / f"vivado_{tag}.log"
    with log_file.open("w", encoding="utf-8") as lf:
        p = subprocess.run(
            [str(VIVADO_BAT), "-mode", "batch", "-source", str(TCL), "-notrace"],
            cwd=WORK, env=env, stdout=lf, stderr=subprocess.STDOUT, text=True,
        )
    if p.returncode != 0:
        tail = "\n".join(log_file.read_text(errors="replace").splitlines()[-50:])
        raise RuntimeError(f"Vivado failed ({p.returncode}):\n{tail}")

    kv = dict(
        l.split("=", 1)
        for l in (WORK / f"{tag}_summary.txt").read_text(encoding="utf-8").splitlines()
        if "=" in l
    )
    kv["util"] = parse_util(WORK / f"{tag}_util.rpt")
    kv["power"] = parse_power(WORK / f"{tag}_power_vectorless.rpt")
    (EXP / "impl_results_1x32.json").write_text(json.dumps(kv, indent=2), encoding="utf-8")
    print(json.dumps(kv, indent=2))


if __name__ == "__main__":
    main()
