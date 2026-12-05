#!/usr/bin/env python3
"""B2: Virtex-7 (xc7vx690tffg1761-2, matching KHNTT & RAEPM VC709) full non-OOC implementation
for frozen FACT INT4 N=1024 and 1x16 Folded INT4 N=1024."""

from __future__ import annotations

import hashlib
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
FOLDED_DIR = Path(__file__).resolve().parent.parent / 'folded_1x16'
EXP_DIR = Path(__file__).resolve().parent
TCL = EXP_DIR / "implement_virtex7.tcl"
V7_PART = "xc7vx690tffg1761-2"


def get_fact_sources() -> list[Path]:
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
    files = [REPO_ROOT / "rtl" / "p520" / x for x in p520]
    files += [REPO_ROOT / "rtl" / "p254" / x for x in p254]
    files.append(REPO_ROOT / "rtl" / "common" / "ntt46_fact_ip_v1_crt2_reconstruct.sv")
    files += [REPO_ROOT / "rtl" / "unified" / x for x in unified]
    return files


def get_folded_sources() -> list[Path]:
    pzp_rtl = REPO_ROOT / "baselines" / "parallel_zero_pad" / "rtl"
    return [
        pzp_rtl / "fact_k520193_alias" / "ntt46_mrec_params_pkg.sv",
        pzp_rtl / "fact_k520193_alias" / "ntt46_mrec_arith_pkg.sv",
        pzp_rtl / "ntt46_mrec_modmul_pipe.sv",
        pzp_rtl / "ntt46_mrec_modmul_j_pipe.sv",
        pzp_rtl / "ntt46_mrec_radix4_bidir_bfly_lane_pipe.sv",
        pzp_rtl / "ntt46_mrec_spectral_mac32_pipe.sv",
        FOLDED_DIR / "rtl" / "ntt46_mrec_1x16_stores_and_rom.sv",
        FOLDED_DIR / "rtl" / "ntt46_mrec_radix4_bidir_core16_n1024.sv",
        FOLDED_DIR / "rtl" / "ntt46_zero_pad_p520_n1024_1x16_folded_local_core.sv",
    ]


def hash_files(files: list[Path]) -> str:
    h = hashlib.sha256()
    for p in files:
        h.update(p.name.encode("utf-8"))
        h.update(p.read_bytes())
    return h.hexdigest()


def parse_v7_util(util_rpt: Path) -> dict[str, float | int]:
    txt = util_rpt.read_text(errors="replace")
    def grab(pattern: str) -> float:
        m = re.search(pattern, txt)
        return float(m.group(1)) if m else -1.0
    return {
        "slice_luts": int(grab(r"\|\s*Slice LUTs\*?\s*\|\s*([0-9]+)")),
        "lut_as_logic": int(grab(r"\|\s*LUT as Logic\s*\|\s*([0-9]+)")),
        "lut_as_mem": int(grab(r"\|\s*LUT as Memory\s*\|\s*([0-9]+)")),
        "slice_regs": int(grab(r"\|\s*Slice Registers\s*\|\s*([0-9]+)")),
        "slices": int(grab(r"\|\s*Slice\s*\|\s*([0-9]+)")),
        "bram_tiles": grab(r"\|\s*Block RAM Tile\s*\|\s*([0-9.]+)"),
        "dsp48e1": int(grab(r"\|\s*DSPs\s*\|\s*([0-9]+)")),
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


def run_build(name: str, top: str, sources: list[Path], generics: str, init_p: str, is_folded: bool, use_d_work: bool = False) -> dict:
    wdir = (Path(r"<vivado_work>") / name) if use_d_work else (EXP_DIR / name)
    wdir.mkdir(parents=True, exist_ok=True)
    tmp_dir = Path(r"<vivado_work>")
    tmp_dir.mkdir(parents=True, exist_ok=True)
    if is_folded:
        if (wdir / "rom").exists():
            shutil.rmtree(wdir / "rom")
        shutil.copytree(FOLDED_DIR / "rom", wdir / "rom")
    else:
        for src_rel, dst_rel in [
            ("rom/p254/zest_schedule", "rom/zest_schedule"),
            ("rom/p254/fact", "rom/fact"),
            ("rom/p520/zest_schedule", "rom_p520/zest_schedule"),
            ("rom/p520/fact", "rom_p520/fact"),
        ]:
            dst = wdir / dst_rel
            dst.mkdir(parents=True, exist_ok=True)
            for mem in (REPO_ROOT / src_rel).glob("*.mem"):
                shutil.copy2(mem, dst / mem.name)

    slist = wdir / "rtl_sources.txt"
    slist.write_text("\n".join(p.as_posix() for p in sources) + "\n", encoding="ascii")

    env = os.environ.copy()
    env["XILINXD_LICENSE_FILE"] = os.environ.get("XILINXD_LICENSE_FILE", "")
    env["TEMP"] = str(tmp_dir)
    env["TMP"] = str(tmp_dir)
    env["IMPL_TOP"] = top
    env["IMPL_TAG"] = name
    env["IMPL_SOURCE_LIST"] = str(slist)
    env["IMPL_INIT_PERIOD"] = init_p
    env["IMPL_PART"] = V7_PART
    env["IMPL_GENERICS"] = generics

    log_file = wdir / f"vivado_{name}.log"
    print(f"[B2 Virtex-7] Launching {name} on {V7_PART} (init={init_p}ns)...", flush=True)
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
    kv["src_sha256"] = hash_files(sources)
    kv["util"] = parse_v7_util(wdir / f"{name}_util.rpt")
    kv["power"] = parse_power(wdir / f"{name}_power_vectorless.rpt")
    kv["dcp"] = str(wdir / f"{name}_routed.dcp")
    print(f"[B2 Virtex-7] DONE {name}: period={kv['signed_period_ns']}ns wns={kv['wns_ns']} whs={kv['whs_ns']} util={kv['util']}", flush=True)
    return kv


def main() -> None:
    res_path = EXP_DIR / "b2_virtex7_results.json"
    results = json.loads(res_path.read_text(encoding="utf-8")) if res_path.exists() else {}
    if "V7_FACT_INT4_N1024" not in results:
        results["V7_FACT_INT4_N1024"] = run_build(
            "v7_fact_int4_n1024",
            "ntt46_fact_lean_ip_unified_axi_lite_core",
            get_fact_sources(),
            "PRECISION=4 R=512 LANES=16 CIN_MAX=4 COUT_MAX=4",
            "5.000",
            is_folded=False,
        )
        res_path.write_text(json.dumps(results, indent=2), encoding="utf-8")

    # Short subdir name to stay well below Windows MAX_PATH for .Xil/realtime/*.tcl
    xil_dir = EXP_DIR / "v7_f16" / ".Xil"
    if xil_dir.exists():
        shutil.rmtree(xil_dir, ignore_errors=True)

    results["V7_FOLDED_1X16_INT4_N1024"] = run_build(
        "v7_f16",
        "ntt46_zero_pad_p520_n1024_1x16_folded_local_core",
        get_folded_sources(),
        "",
        "5.000",
        is_folded=True,
        use_d_work=True,
    )
    res_path.write_text(json.dumps(results, indent=2), encoding="utf-8")
    print("[B2 Virtex-7] ALL DONE!", flush=True)


if __name__ == "__main__":
    main()
