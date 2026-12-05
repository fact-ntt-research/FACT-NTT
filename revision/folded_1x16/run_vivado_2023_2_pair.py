#!/usr/bin/env python3
"""Run matched Vivado 2023.2 non-OOC post-route implementation for 1x16 Folded and frozen FACT INT4."""
from __future__ import annotations

import argparse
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


def setup_fact_roms(repo_root: Path, work_dir: Path) -> None:
    pairs = [
        ("rom/p254/zest_schedule", "rom/zest_schedule"),
        ("rom/p254/fact", "rom/fact"),
        ("rom/p520/zest_schedule", "rom_p520/zest_schedule"),
        ("rom/p520/fact", "rom_p520/fact"),
    ]
    for src_rel, dst_rel in pairs:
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


def run_one_impl(vivado_bat: Path, tcl_script: Path, work_dir: Path, tag: str, top: str, sources: list[Path], generics: str, init_period: str, part: str) -> dict:
    work_dir.mkdir(parents=True, exist_ok=True)
    slist = work_dir / "rtl_sources.txt"
    slist.write_text("\n".join(p.as_posix() for p in sources) + "\n", encoding="ascii")

    env = os.environ.copy()
    # Respect user environment XILINXD_LICENSE_FILE if set
    env["IMPL_TOP"] = top
    env["IMPL_TAG"] = tag
    env["IMPL_SOURCE_LIST"] = str(slist)
    env["IMPL_INIT_PERIOD"] = init_period
    env["IMPL_GENERICS"] = generics
    env["IMPL_PART"] = part

    log_file = work_dir / f"vivado_{tag}.log"
    with log_file.open("w", encoding="utf-8") as lf:
        proc = subprocess.run(
            [str(vivado_bat), "-mode", "batch", "-source", str(tcl_script), "-notrace"],
            cwd=work_dir,
            env=env,
            stdout=lf,
            stderr=subprocess.STDOUT,
            text=True,
        )
    if proc.returncode != 0:
        tail = "\n".join(log_file.read_text(errors="replace").splitlines()[-50:])
        raise RuntimeError(f"Vivado failed for {tag} ({proc.returncode}):\n{tail}")

    kv = dict(
        line.split("=", 1)
        for line in (work_dir / f"{tag}_summary.txt").read_text(encoding="utf-8").splitlines()
        if "=" in line
    )
    kv["util"] = parse_util(work_dir / f"{tag}_util.rpt")
    kv["power"] = parse_power(work_dir / f"{tag}_power_vectorless.rpt")
    return kv


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--repo-root", type=Path, default=Path(__file__).resolve().parents[2])
    parser.add_argument("--vivado-bin", type=Path, default=_find_vivado_bin())
    parser.add_argument("--target", choices=["both", "all3", "folded16", "fact_int4", "parallel_zp"], default="both")
    parser.add_argument("--part", type=str, default="xcvu35p-fsvh2892-2-e")
    parser.add_argument("--out-subdir", type=str, default="impl_2023_2")
    parser.add_argument("--tag-suffix", type=str, default="v2023_2")
    args = parser.parse_args()

    here = Path(__file__).resolve().parent
    repo = args.repo_root.resolve()
    vivado_bat = args.vivado_bin.resolve() / "vivado.bat"
    tcl = here / "implement_common_2023_2.tcl"
    impl_root = here / args.out_subdir

    results = {}

    if args.target in ("both", "all3", "folded16"):
        w_f16 = impl_root / "folded_1x16"
        if (w_f16 / "rom").exists():
            shutil.rmtree(w_f16 / "rom")
        w_f16.mkdir(parents=True, exist_ok=True)
        shutil.copytree(here / "rom", w_f16 / "rom")
        pzp_rtl = repo / "baselines" / "parallel_zero_pad" / "rtl"
        f16_srcs = [
            pzp_rtl / "fact_k520193_alias" / "ntt46_mrec_params_pkg.sv",
            pzp_rtl / "fact_k520193_alias" / "ntt46_mrec_arith_pkg.sv",
            pzp_rtl / "ntt46_mrec_modmul_pipe.sv",
            pzp_rtl / "ntt46_mrec_modmul_j_pipe.sv",
            pzp_rtl / "ntt46_mrec_radix4_bidir_bfly_lane_pipe.sv",
            pzp_rtl / "ntt46_mrec_spectral_mac32_pipe.sv",
            here / "rtl" / "ntt46_mrec_1x16_stores_and_rom.sv",
            here / "rtl" / "ntt46_mrec_radix4_bidir_core16_n1024.sv",
            here / "rtl" / "ntt46_zero_pad_p520_n1024_1x16_folded_local_core.sv",
        ]
        results["folded_1x16"] = run_one_impl(
            vivado_bat, tcl, w_f16, f"folded_1x16_n1024_{args.tag_suffix}",
            "ntt46_zero_pad_p520_n1024_1x16_folded_local_core",
            f16_srcs, "", "4.125", args.part,
        )
        print("FINISHED_FOLDED_1X16", json.dumps(results["folded_1x16"]))

    if args.target in ("both", "all3", "fact_int4"):
        w_fact = impl_root / "fact_int4_n1024"
        setup_fact_roms(repo, w_fact)
        results["fact_int4_n1024"] = run_one_impl(
            vivado_bat, tcl, w_fact, f"fact_int4_n1024_{args.tag_suffix}",
            "ntt46_fact_lean_ip_unified_axi_lite_core",
            get_fact_sources(repo), "PRECISION=4 R=512 LANES=16 CIN_MAX=4 COUT_MAX=4", "4.125", args.part,
        )
        print("FINISHED_FACT_INT4", json.dumps(results["fact_int4_n1024"]))

    if args.target in ("all3", "parallel_zp"):
        w_pzp = impl_root / "parallel_zp_2x32"
        pzp_root = repo / "baselines" / "parallel_zero_pad"
        if (w_pzp / "rom").exists():
            shutil.rmtree(w_pzp / "rom")
        w_pzp.mkdir(parents=True, exist_ok=True)
        shutil.copytree(pzp_root / "rom", w_pzp / "rom")
        pzp_srcs = [
            pzp_root / line.strip()
            for line in (pzp_root / "sources.f").read_text().splitlines()
            if line.strip() and line.strip().startswith("rtl/")
        ]
        results["parallel_zp_2x32"] = run_one_impl(
            vivado_bat, tcl, w_pzp, f"parallel_zp_2x32_n1024_{args.tag_suffix}",
            "ntt46_zero_pad_p520_n1024_local_core",
            pzp_srcs, "", "4.250", args.part,
        )
        print("FINISHED_PARALLEL_ZP", json.dumps(results["parallel_zp_2x32"]))

    out_json = impl_root / f"pair_results_{args.tag_suffix}.json"
    out_json.write_text(json.dumps(results, indent=2) + "\n", encoding="utf-8")
    print(f"PAIR_ALL_PASS_{args.tag_suffix}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
