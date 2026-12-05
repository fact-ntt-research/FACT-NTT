#!/usr/bin/env python3
"""Portable XSim Golden Verification for FACT-NTT Wide-Port Tiled FACT-NTT (150 continuous + 18 backpressure cases)."""
import argparse, os, re, shutil, subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILDS = {
    "p4_n1024": (4, 512, 16),
    "p4_n512":  (4, 256, 8),
    "p4_n256":  (4, 128, 8),
    "p8_n1024": (8, 512, 16),
    "p8_n512":  (8, 256, 8),
    "p8_n256":  (8, 128, 8),
}


def find_tool(name: str) -> str:
    vbin = os.environ.get("VIVADO_BIN", "")
    if vbin:
        for ext in (".bat", ""):
            p = Path(vbin) / f"{name}{ext}"
            if p.exists():
                return str(p)
    found = shutil.which(name) or shutil.which(f"{name}.bat")
    if found:
        return found
    raise FileNotFoundError(f"Cannot find {name}; set VIVADO_BIN or add Vivado/bin to PATH")


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--builds", nargs="+", default=list(BUILDS.keys()), choices=list(BUILDS.keys()))
    ap.add_argument("--work", default=str(ROOT / "work_sim"))
    ap.add_argument("--no-bp", action="store_true")
    args = ap.parse_args()

    work = Path(args.work).resolve()
    work.mkdir(parents=True, exist_ok=True)
    for d in ("rom", "rom_p520"):
        dst = work / d
        if dst.exists():
            shutil.rmtree(dst)
        shutil.copytree(ROOT / d, dst)

    srcs = [(ROOT / l.strip()).resolve().as_posix() for l in (ROOT / "rtl/sources_wide_tiled_matrix.f").read_text().splitlines() if l.strip()]
    srcs.append((ROOT / "tb/tb_wide_tiled_matrix.sv").resolve().as_posix())
    fl = work / "sim_files.f"
    fl.write_text("\n".join(f'"{s}"' for s in srcs) + "\n", encoding="ascii")

    xvlog, xelab, xsim = find_tool("xvlog"), find_tool("xelab"), find_tool("xsim")
    print("[Repro Sim] Compiling unified RTL + TB...", flush=True)
    subprocess.run([xvlog, "-sv", "-f", str(fl)], cwd=work, check=True)

    pat = re.compile(r"MATRIX_CASE prec=(\d+) N=(\d+) cin=(\d+) cout=(\d+) bp=(\d+) full_tx=(\d+) .* slots=(\d+) mismatches=(\d+)")
    for tag in args.builds:
        prec, r_val, lanes = BUILDS[tag]
        snap = f"sim_{tag}"
        bp_flag = 0 if args.no_bp else 1
        cmd = (
            f'"{xelab}" -timescale 1ns/1ps tb_wide_tiled_matrix '
            f'-generic_top "DUT_PREC={prec}" -generic_top "DUT_R={r_val}" -generic_top "DUT_LANES={lanes}" '
            f'-generic_top "RUN_CONT_25=1" -generic_top "RUN_BP_3={bp_flag}" -s {snap}'
        )
        subprocess.run(cmd, cwd=work, check=True, shell=True, stdout=subprocess.DEVNULL)
        p = subprocess.run([xsim, snap, "-R"], cwd=work, check=True, capture_output=True, text=True)
        (work / f"xsim_{tag}.log").write_text(p.stdout, encoding="utf-8")
        cnt, mm, c1, c16 = 0, 0, None, None
        for m in pat.finditer(p.stdout):
            _, _, ci, co, bp, ftx, _, m_i = map(int, m.groups())
            cnt += 1; mm += m_i
            if bp == 0 and ci == 1 and co == 1: c1 = ftx
            if bp == 0 and ci == 16 and co == 16: c16 = ftx
        assert mm == 0 and cnt >= 25, f"Failed on {tag}: cnt={cnt}, mm={mm}"
        print(f"[Repro Sim] PASS {tag}: {cnt} cases, 0 mismatches | 1x1={c1} | 16x16={c16}", flush=True)
    print("[Repro Sim] ALL SELECTED BUILDS PASSED WITH 0 MISMATCHES!", flush=True)


if __name__ == "__main__":
    main()
