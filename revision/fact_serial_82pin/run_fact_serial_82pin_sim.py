#!/usr/bin/env python3
"""Compile and run golden XSim verification for fact_serial_82pin (82-pin non-OOC wrapper)."""
from __future__ import annotations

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


def run_cmd(cmd: list[str], cwd: Path, log_file: Path) -> str:
    with log_file.open("w", encoding="utf-8") as lf:
        p = subprocess.run(cmd, cwd=cwd, stdout=lf, stderr=subprocess.STDOUT, text=True)
    out = log_file.read_text(encoding="utf-8", errors="replace")
    if p.returncode != 0:
        raise RuntimeError(f"Command failed ({p.returncode}): {' '.join(cmd)}\n" + "\n".join(out.splitlines()[-40:]))
    return out


def main() -> None:
    work = EXP / "work_sim"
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
        (EXP / "tb_fact_serial_82pin.sv").resolve().as_posix(),
    ]
    flist = work / "files_serial.f"
    flist.write_text("\n".join(srcs) + "\n", encoding="utf-8")

    run_cmd([_find_tool("xvlog"), "-sv", "-f", flist.name], work, work / "xvlog.log")
    run_cmd([_find_tool("xelab"), "tb_fact_serial_82pin", "-timescale", "1ns/1ps", "-s", "sim_fact_serial_82pin"], work, work / "xelab.log")
    sim_out = run_cmd([_find_tool("xsim"), "sim_fact_serial_82pin", "-runall"], work, work / "xsim.log")

    if "ALL_WIDE_TILED_SERIAL_TESTS_PASS" not in sim_out or "WIDE_TILED_SERIAL_FAIL" in sim_out or "MISMATCH" in sim_out:
        raise RuntimeError("Simulation failed:\n" + sim_out[-1500:])

    seen = set()
    cases = []
    for m in re.finditer(r"WIDE_TILED_SERIAL_PASS cin=(\d+) cout=(\d+) rx=(\d+) mismatches=(\d+) cyc=(\d+)", sim_out):
        key = (int(m.group(1)), int(m.group(2)))
        if key in seen:
            continue
        seen.add(key)
        cases.append({
            "cin": key[0],
            "cout": key[1],
            "rx": int(m.group(3)),
            "mismatches": int(m.group(4)),
            "cycles": int(m.group(5)),
        })
    if len(cases) != 3 or any(c["mismatches"] != 0 for c in cases):
        raise RuntimeError(f"Expected 3 zero-mismatch cases, got {cases}")
    res = {"status": "PASS", "cases": cases}
    (EXP / "sim_results_fact_serial_82pin.json").write_text(json.dumps(res, indent=2), encoding="utf-8")
    print(json.dumps(res, indent=2))


if __name__ == "__main__":
    main()
