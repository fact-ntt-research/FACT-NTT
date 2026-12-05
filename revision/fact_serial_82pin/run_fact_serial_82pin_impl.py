#!/usr/bin/env python3
"""Run Vivado 2024.2 non-OOC post-route signoff for fact_serial_82pin (82-pin wrapper)."""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
from pathlib import Path


def _find_tool(name: str) -> str:
    vbin = os.environ.get("VIVADO_BIN", "")
    exts = (".bat", ".exe", "") if os.name == "nt" else ("",)
    if vbin:
        for e in exts:
            cand = Path(vbin) / (name + e)
            if cand.exists():
                return str(cand)
    for e in exts:
        w = shutil.which(name + e)
        if w:
            return w
    raise FileNotFoundError(f"Cannot find {name}; set VIVADO_BIN or add Vivado/bin to PATH")


EXP = Path(__file__).resolve().parent
WIDE_TILED = (
    EXP.parent / "fact_wide_tiled"
    if (EXP.parent / "fact_wide_tiled" / "rtl").exists()
    else EXP.parent / "fact_wide_tiled"
)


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
        "bonded_iob": int(grab(r"\|\s*Bonded IOB\s*\|\s*(\d+)") or 0),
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
    ap = argparse.ArgumentParser()
    ap.add_argument("--work", type=Path, default=EXP / "work_impl")
    ap.add_argument("--over-period", default="3.850")
    ap.add_argument("--period", default="4.125")
    args = ap.parse_args()

    work = args.work.resolve()
    work.mkdir(parents=True, exist_ok=True)
    for d in ("rom", "rom_p520"):
        src_d = WIDE_TILED / d
        if src_d.exists():
            dst_d = work / d
            if dst_d.exists():
                shutil.rmtree(dst_d)
            shutil.copytree(src_d, dst_d)

    srcs = [
        (WIDE_TILED / ln.strip()).resolve().as_posix()
        for ln in (WIDE_TILED / "rtl" / "sources_wide_tiled_int4_n1024.f").read_text(encoding="utf-8").splitlines()
        if ln.strip() and not ln.strip().startswith("#")
    ]
    srcs += [
        (EXP / "rtl" / "pack16.sv").resolve().as_posix(),
        (EXP / "rtl" / "unpack32.sv").resolve().as_posix(),
        (EXP / "rtl" / "fact_serial_82pin.sv").resolve().as_posix(),
    ]
    src_list = work / "rtl_sources.txt"
    src_list.write_text("\n".join(srcs) + "\n", encoding="utf-8")

    tag = "fact_serial_82pin_4p125"
    env = os.environ.copy()
    env["IMPL_TOP"] = "fact_serial_82pin"
    env["IMPL_TAG"] = tag
    env["IMPL_SOURCE_LIST"] = src_list.as_posix()
    env["IMPL_OVER_PERIOD_NS"] = args.over_period
    env["IMPL_PERIOD_NS"] = args.period

    tcl = (EXP / "implement_fact_serial_82pin_non_ooc.tcl").resolve()
    log_p = work / f"vivado_{tag}.log"
    with log_p.open("w", encoding="utf-8") as lf:
        p = subprocess.run(
            [_find_tool("vivado"), "-mode", "batch", "-source", str(tcl), "-notrace"],
            cwd=work,
            env=env,
            stdout=lf,
            stderr=subprocess.STDOUT,
            text=True,
        )
    if p.returncode != 0:
        tail = "\n".join(log_p.read_text(errors="replace").splitlines()[-50:])
        raise RuntimeError(f"Vivado failed ({p.returncode}):\n{tail}")

    summary = {}
    for ln in (work / f"{tag}_summary.txt").read_text(encoding="utf-8").splitlines():
        if "=" in ln:
            k, v = ln.split("=", 1)
            summary[k.strip()] = v.strip()

    res = {
        "summary": summary,
        "util": parse_util(work / f"{tag}_util.rpt"),
        "power": parse_power(work / f"{tag}_power_vectorless.rpt"),
    }
    (EXP / "impl_results_fact_serial_82pin.json").write_text(json.dumps(res, indent=2), encoding="utf-8")
    print(json.dumps(res, indent=2))


if __name__ == "__main__":
    main()
