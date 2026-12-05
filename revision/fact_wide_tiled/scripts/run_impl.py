#!/usr/bin/env python3
"""Portable Vivado 2024.2 Post-Route OOC Implementation Runner for FACT-NTT Wide-Port Tiled FACT-NTT."""
import argparse, os, shutil, subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PLAN = {
    "p4_n1024":    ("fact_int4_wide_tiled_top", "xczu9eg-ffvb1156-2-e", "",                           "3.850", "4.125", "5.000", "1", "rtl/sources_wide_tiled_int4_n1024.f"),
    "p4_n512":     ("fact_wide_tiled_matrix",           "xczu9eg-ffvb1156-2-e", "PRECISION=4 R=256 LANES=8",  "3.700", "4.000", "5.000", "1", "rtl/sources_wide_tiled_matrix.f"),
    "p4_n256":     ("fact_wide_tiled_matrix",           "xczu9eg-ffvb1156-2-e", "PRECISION=4 R=128 LANES=8",  "3.250", "3.500", "5.000", "1", "rtl/sources_wide_tiled_matrix.f"),
    "p8_n1024":    ("fact_wide_tiled_matrix",           "xczu9eg-ffvb1156-2-e", "PRECISION=8 R=512 LANES=16", "4.700", "5.000", "5.556", "1", "rtl/sources_wide_tiled_matrix.f"),
    "p8_n512":     ("fact_wide_tiled_matrix",           "xczu9eg-ffvb1156-2-e", "PRECISION=8 R=256 LANES=8",  "4.450", "4.750", "5.556", "1", "rtl/sources_wide_tiled_matrix.f"),
    "p8_n256":     ("fact_wide_tiled_matrix",           "xczu9eg-ffvb1156-2-e", "PRECISION=8 R=128 LANES=8",  "4.450", "4.750", "5.556", "1", "rtl/sources_wide_tiled_matrix.f"),
    "v7_p8_n1024": ("fact_wide_tiled_matrix",           "xc7vx690tffg1761-2",   "PRECISION=8 R=512 LANES=16", "7.500", "7.692", "8.333", "1", "rtl/sources_wide_tiled_matrix.f"),
    "v7_p4_n1024": ("fact_int4_wide_tiled_top", "xc7vx690tffg1761-2",   "",                           "6.450", "6.666", "8.000", "1", "rtl/sources_wide_tiled_int4_n1024.f"),
}


def find_vivado() -> str:
    vbin = os.environ.get("VIVADO_BIN", "")
    if vbin:
        for ext in (".bat", ""):
            p = Path(vbin) / f"vivado{ext}"
            if p.exists():
                return str(p)
    found = shutil.which("vivado") or shutil.which("vivado.bat")
    if found:
        return found
    raise FileNotFoundError("Cannot find vivado; set VIVADO_BIN or add Vivado/bin to PATH")


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--builds", nargs="+", default=["p4_n1024"], choices=list(PLAN.keys()))
    ap.add_argument("--work", default=str(ROOT / "work_impl"))
    args = ap.parse_args()

    vivado = find_vivado()
    tcl = ROOT / "scripts/implement_wide_tiled.tcl"
    for tag in args.builds:
        top, part, generics, over_ns, sign_ns, relax_ns, use_opt, rel_src = PLAN[tag]
        wdir = Path(args.work).resolve() / tag
        wdir.mkdir(parents=True, exist_ok=True)
        for d in ("rom", "rom_p520"):
            dst = wdir / d
            if dst.exists():
                shutil.rmtree(dst)
            shutil.copytree(ROOT / d, dst)
        abs_srcs = [(ROOT / l.strip()).resolve().as_posix() for l in (ROOT / rel_src).read_text().splitlines() if l.strip()]
        sfile = wdir / "resolved_sources.txt"
        sfile.write_text("\n".join(abs_srcs) + "\n", encoding="ascii")

        env = os.environ.copy()
        env.update({
            "IMPL_TOP": top, "IMPL_TAG": tag, "IMPL_SOURCE_LIST": str(sfile), "IMPL_PART": part,
            "IMPL_OVER_PERIOD_NS": over_ns, "IMPL_SIGN_PERIOD_NS": sign_ns,
            "IMPL_RELAX_STA_NS": relax_ns, "IMPL_GENERICS": generics, "IMPL_USE_PHYS_OPT": use_opt,
        })
        print(f"[Repro Impl] Running {tag} ({part}, over={over_ns}ns -> sign={sign_ns}ns)...", flush=True)
        subprocess.run([vivado, "-mode", "batch", "-source", str(tcl), "-notrace"], cwd=wdir, env=env, check=True)
        print((wdir / f"{tag}_summary.txt").read_text(), flush=True)


if __name__ == "__main__":
    main()
