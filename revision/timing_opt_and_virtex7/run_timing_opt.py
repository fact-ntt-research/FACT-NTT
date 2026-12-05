#!/usr/bin/env python3
"""Run Track T (T1: INT4 4.125ns, T2: INT8 5.000ns) same-frequency timing margin optimization on frozen FACT RTL."""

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
TCL = EXP_DIR / "implement_timing_opt.tcl"


def get_fact_sources(repo_root: Path) -> list[Path]:
    p520 = [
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
        "p520_ntt46_fact_lean_ip_int4_axi_lite_core.sv",
    ]
    p254 = [
        "ntt46_mrec_params_pkg.sv",
        "ntt46_mrec_arith_pkg.sv",
        "ntt46_mrec_modmul_pipe.sv",
        "ntt46_mrec_modmul_tight_pipe.sv",
        "ntt46_mrec_modmul_j_pipe.sv",
        "ntt46_zest_radix24_twiddle16_rom.sv",
        "ntt46_zest_slot16_store_sameaddr.sv",
        "ntt46_zest_batch64_store_r512.sv",
        "ntt46_zest_radix24_bidir_bfly_lane_pipe.sv",
        "ntt46_zest_radix24_bidir_bfly_lane_unified_pipe.sv",
        "ntt46_zest_radix24_lane16_group.sv",
        "ntt46_zest_radix24_lane16_group_unified_probe.sv",
        "ntt46_zest_radix24_step16.sv",
        "ntt46_fact_forward_pair_to_product16_stream_bram_r512.sv",
        "ntt46_fact_forward64_to_product32_stream_r512.sv",
        "ntt46_fact_forward_pair_to_product32_stream_r512.sv",
        "ntt46_fact_forward_pair_to_product64_stream_bram_r512.sv",
        "ntt46_fact_terminal_crt_recombine32_r512.sv",
        "ntt46_fact_pair_inverse_terminal_shared_r512.sv",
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


def setup_roms(repo_root: Path, work_dir: Path) -> None:
    for src_rel, dst_rel in [
        ("rom/p254/zest_schedule", "rom/zest_schedule"),
        ("rom/p254/fact", "rom/fact"),
        ("rom/p520/zest_schedule", "rom_p520/zest_schedule"),
        ("rom/p520/fact", "rom_p520/fact"),
    ]:
        dst = work_dir / dst_rel
        dst.mkdir(parents=True, exist_ok=True)
        for mem in (repo_root / src_rel).glob("*.mem"):
            shutil.copy2(mem, dst / mem.name)


def parse_util(util_rpt: Path) -> dict[str, float | int]:
    txt = util_rpt.read_text(errors="replace")
    def grab(pattern: str) -> float:
        m = re.search(pattern, txt)
        return float(m.group(1)) if m else -1.0
    return {
        "clb_luts": int(grab(r"\|\s*CLB LUTs\*?\s*\|\s*([0-9]+)")),
        "clb_regs": int(grab(r"\|\s*CLB Registers\s*\|\s*([0-9]+)")),
        "clb_tiles": int(grab(r"\|\s*CLB\s*\|\s*([0-9]+)")),
        "bram_tiles": grab(r"\|\s*Block RAM Tile\s*\|\s*([0-9.]+)"),
        "dsp": int(grab(r"\|\s*DSPs\s*\|\s*([0-9]+)")),
    }


def parse_sta(rpt: Path) -> dict[str, float | int]:
    txt = rpt.read_text(errors="replace")
    m = re.search(r"clk\s+([0-9.\-]+)\s+([0-9.\-]+)\s+(\d+)\s+(\d+)\s+([0-9.\-]+)\s+([0-9.\-]+)\s+(\d+)", txt)
    if not m:
        return {}
    return {
        "wns_ns": float(m.group(1)),
        "tns_ns": float(m.group(2)),
        "tns_failing": int(m.group(3)),
        "endpoints": int(m.group(4)),
        "whs_ns": float(m.group(5)),
        "ths_ns": float(m.group(6)),
        "ths_failing": int(m.group(7)),
    }


def run_one(name: str, prec: int, over_p: str, sign_p: str, route_dir: str, extra_p: list[str]) -> dict:
    wdir = EXP_DIR / name
    wdir.mkdir(parents=True, exist_ok=True)
    setup_roms(REPO_ROOT, wdir)
    slist = wdir / "rtl_sources.txt"
    slist.write_text("\n".join(p.as_posix() for p in get_fact_sources(REPO_ROOT)) + "\n", encoding="ascii")

    env = os.environ.copy()
    env["XILINXD_LICENSE_FILE"] = os.environ.get("XILINXD_LICENSE_FILE", "")
    env["IMPL_TOP"] = "ntt46_fact_lean_ip_unified_axi_lite_core"
    env["IMPL_TAG"] = name
    env["IMPL_SOURCE_LIST"] = str(slist)
    env["IMPL_OVER_PERIOD"] = over_p
    env["IMPL_SIGN_PERIOD"] = sign_p
    env["IMPL_ROUTE_DIR"] = route_dir
    env["IMPL_GENERICS"] = f"PRECISION={prec} R=512 LANES=16 CIN_MAX=4 COUT_MAX=4"
    env["IMPL_EXTRA_PERIODS"] = " ".join(extra_p)

    log_file = wdir / f"vivado_{name}.log"
    print(f"[Track T] Launching {name} (over={over_p}ns -> sign={sign_p}ns, route={route_dir})...", flush=True)
    with log_file.open("w", encoding="utf-8") as lf:
        proc = subprocess.run(
            [str(VIVADO_BAT), "-mode", "batch", "-source", str(TCL), "-notrace"],
            cwd=wdir, env=env, stdout=lf, stderr=subprocess.STDOUT, text=True
        )
    if proc.returncode != 0:
        tail = "\n".join(log_file.read_text(errors="replace").splitlines()[-40:])
        raise RuntimeError(f"{name} failed ({proc.returncode}):\n{tail}")

    kv = dict(
        line.split("=", 1)
        for line in (wdir / f"{name}_summary.txt").read_text(encoding="utf-8").splitlines()
        if "=" in line
    )
    kv["util"] = parse_util(wdir / f"{name}_util.rpt")
    kv["signed_sta"] = parse_sta(wdir / f"{name}_timing_signed.rpt")
    kv["extra_sta"] = {}
    for ep in extra_p:
        matches = sorted(wdir.glob(f"{name}_timing_at_*ns.rpt"))
        for mp in matches:
            kv["extra_sta"][mp.stem.split("_timing_at_")[-1]] = parse_sta(mp)
        break
    print(f"[Track T] DONE {name}: wns={kv['wns_ns']} whs={kv['whs_ns']} route_errors={kv['route_errors']}", flush=True)
    return kv


def load_existing(name: str) -> dict:
    wdir = EXP_DIR / name
    kv = dict(
        line.split("=", 1)
        for line in (wdir / f"{name}_summary.txt").read_text(encoding="utf-8").splitlines()
        if "=" in line
    )
    kv["util"] = parse_util(wdir / f"{name}_util.rpt")
    kv["signed_sta"] = parse_sta(wdir / f"{name}_timing_signed.rpt")
    kv["extra_sta"] = {}
    for mp in sorted(wdir.glob(f"{name}_timing_at_*ns.rpt")):
        kv["extra_sta"][mp.stem.split("_timing_at_")[-1]] = parse_sta(mp)
    return kv


def main() -> None:
    results = {}
    t1_sum = EXP_DIR / "t1_fact_int4_n1024_opt" / "t1_fact_int4_n1024_opt_summary.txt"
    if t1_sum.exists():
        print("[Track T] Reusing completed T1_INT4...", flush=True)
        results["T1_INT4"] = load_existing("t1_fact_int4_n1024_opt")
    else:
        results["T1_INT4"] = run_one(
            "t1_fact_int4_n1024_opt", prec=4, over_p="3.850", sign_p="4.125",
            route_dir="NoTimingRelaxation", extra_p=["5.000"]
        )
    (EXP_DIR / "timing_opt_results.json").write_text(json.dumps(results, indent=2), encoding="utf-8")

    results["T2_INT8"] = run_one(
        "t2_fact_int8_n1024_opt", prec=8, over_p="4.700", sign_p="5.000",
        route_dir="AggressiveExplore", extra_p=["5.556", "6.250"]
    )
    (EXP_DIR / "timing_opt_results.json").write_text(json.dumps(results, indent=2), encoding="utf-8")
    print("[Track T] ALL DONE!", flush=True)


if __name__ == "__main__":
    main()
