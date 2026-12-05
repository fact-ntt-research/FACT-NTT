#!/usr/bin/env python3
"""Generate deep recursive SAIF in XSim and run post-route SAIF power in Vivado 2024.2 (INT4 or INT8)."""
from __future__ import annotations
import argparse, os, re, shutil, subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

def find_tool(name: str) -> str:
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

def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--prec", type=int, choices=(4, 8), default=4, help="Precision: 4 (INT4) or 8 (INT8)")
    ap.add_argument("--dcp", required=True, help="Path to routed Wide-Tiled N=1024 .dcp")
    ap.add_argument("--work", default=None)
    args = ap.parse_args()

    work = Path(args.work).resolve() if args.work else (ROOT / f"work_saif_int{args.prec}")
    work.mkdir(parents=True, exist_ok=True)
    for d in ("rom", "rom_p520"):
        dst = work / d
        if dst.exists():
            shutil.rmtree(dst)
        shutil.copytree(ROOT / d, dst)

    if args.prec == 4:
        fl_src = ROOT / "rtl/sources_wide_tiled_int4_n1024.f"
        tb_mod = "tb_wide_tiled_saif"
        prefix = "wide_tiled"
    else:
        fl_src = ROOT / "rtl/sources_wide_tiled_matrix.f"
        tb_mod = "tb_wide_tiled_int8_saif"
        prefix = "wide_tiled_int8"

    srcs = [(ROOT / l.strip()).resolve().as_posix() for l in fl_src.read_text(encoding="utf-8").splitlines() if l.strip() and not l.strip().startswith("#")]
    srcs.append((ROOT / "tb" / f"{tb_mod}.sv").resolve().as_posix())
    flist = work / "files_saif.f"
    flist.write_text("\n".join(srcs) + "\n", encoding="utf-8")

    subprocess.run([find_tool("xvlog"), "-sv", "-f", str(flist)], cwd=work, check=True)
    saif_files = {}
    for cin, cout, tag in ((1, 1, "1x1"), (16, 16, "16x16")):
        snap = f"sim_saif_p{args.prec}_{tag}"
        subprocess.run([find_tool("xelab"), "-debug", "typical", tb_mod,
                        "-generic_top", f"CFG_CIN={cin}", "-generic_top", f"CFG_COUT={cout}",
                        "-timescale", "1ns/1ps", "-s", snap], cwd=work, check=True)
        raw_saif = work / f"{prefix}_{tag}_raw.saif"
        clean_saif = work / f"{prefix}_{tag}_clean.saif"
        tcl_sim = work / f"dump_{tag}.tcl"
        tcl_sim.write_text(
            f"open_saif {raw_saif.name}\nlog_saif [get_objects -r /*/dut/*]\nrun all\nclose_saif\nquit\n",
            encoding="utf-8",
        )
        subprocess.run([find_tool("xsim"), snap, "-tclbatch", tcl_sim.name], cwd=work, stdin=subprocess.DEVNULL, check=True)
        # Normalize parameterized top header emitted by XSim (preserving leading spaces)
        with raw_saif.open("r", encoding="utf-8", errors="replace") as fin, clean_saif.open("w", encoding="utf-8") as fout:
            for i, ln in enumerate(fin):
                if i < 20 and re.match(rf"^\s*\(INSTANCE\s+{tb_mod}", ln):
                    fout.write(f"   (INSTANCE  {tb_mod}\n")
                else:
                    fout.write(ln)
        saif_files[tag] = clean_saif.as_posix()

    pwr_tcl = work / "run_saif_power.tcl"
    dcp_posix = Path(args.dcp).resolve().as_posix()
    pwr_tcl.write_text(
        f'open_checkpoint "{dcp_posix}"\n'
        + "\n".join(
            f'reset_switching_activity -all\nread_saif -strip_path {tb_mod}/dut "{saif_files[t]}"\nreport_power -file "{prefix}_{t}_deep_saif_power.rpt"'
            for t in ("1x1", "16x16")
        )
        + "\nexit\n",
        encoding="utf-8",
    )
    subprocess.run([find_tool("vivado"), "-mode", "batch", "-source", pwr_tcl.name, "-notrace"], cwd=work, check=True)
    print("Deep SAIF power reports written to", work)

if __name__ == "__main__":
    main()
