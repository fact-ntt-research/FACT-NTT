#!/usr/bin/env python3
"""E1a Frozen FACT Channel Scaling (1/2/4/8/16 + asymmetric) & 700-tap Long Filter Runner."""

from __future__ import annotations

import json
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

VIVADO_BIN = _find_vivado_bin()
REPO_ROOT = Path(__file__).resolve().parents[2]
EXP_DIR = Path(__file__).resolve().parent
WORK_DIR = EXP_DIR / "work_fact"
TB_FILE = EXP_DIR / "tb_e1a_fact_scaling.sv"

PERIOD_NS = {4: 4.125, 8: 5.000}


def get_fact_sources(repo_root: Path) -> list[Path]:
    p520 = [
        "p520_ntt46_mrec_params_pkg.sv",
        "p520_ntt46_mrec_arith_pkg.sv",
        "p520_ntt46_fact_forward_pair_to_product16_stream_bram_r512.sv",
        "p520_ntt46_fact_forward_pair_to_product32_stream_r512.sv",
        "p520_ntt46_fact_forward_pair_to_product64_stream_bram_r512.sv",
        "p520_ntt46_fact_forward64_to_product32_stream_r512.sv",
        "p520_ntt46_fact_lean_ip_int4_axi_lite_core.sv",
        "p520_ntt46_fact_lean_ip_int4_local_core.sv",
        "p520_ntt46_fact_lean_res_bank.sv",
        "p520_ntt46_fact_pair_inverse_terminal_shared_r512.sv",
        "p520_ntt46_fact_runtime_shared_pair_product16_streamed_bram_r512.sv",
        "p520_ntt46_fact_terminal_crt_recombine32_r512.sv",
        "p520_ntt46_fact_top_prod_load16.sv",
        "p520_ntt46_mrec_modmul_j_pipe.sv",
        "p520_ntt46_mrec_modmul_pipe.sv",
        "p520_ntt46_mrec_modmul_tight_pipe.sv",
        "p520_ntt46_zest_batch64_store_r512.sv",
        "p520_ntt46_zest_radix24_bidir_bfly_lane_pipe.sv",
        "p520_ntt46_zest_radix24_bidir_bfly_lane_unified_pipe.sv",
        "p520_ntt46_zest_radix24_lane16_group.sv",
        "p520_ntt46_zest_radix24_lane16_group_unified_probe.sv",
        "p520_ntt46_zest_radix24_step16.sv",
        "p520_ntt46_zest_radix24_twiddle16_rom.sv",
        "p520_ntt46_zest_slot16_store_sameaddr.sv",
    ]
    p254 = [
        "ntt46_mrec_params_pkg.sv",
        "ntt46_mrec_arith_pkg.sv",
        "ntt46_mrec_modmul_pipe.sv",
        "ntt46_mrec_modmul_tight_pipe.sv",
        "ntt46_mrec_modmul_j_pipe.sv",
        "ntt46_zest_batch64_store_r512.sv",
        "ntt46_zest_radix24_twiddle16_rom.sv",
        "ntt46_zest_radix24_bidir_bfly_lane_pipe.sv",
        "ntt46_zest_radix24_lane16_group.sv",
        "ntt46_zest_radix24_bidir_bfly_lane_unified_pipe.sv",
        "ntt46_zest_radix24_lane16_group_unified_probe.sv",
        "ntt46_zest_radix24_step16.sv",
        "ntt46_zest_slot16_store_sameaddr.sv",
        "ntt46_fact_terminal_crt_recombine32_r512.sv",
        "ntt46_fact_pair_inverse_terminal_shared_r512.sv",
        "ntt46_fact_forward_pair_to_product16_stream_bram_r512.sv",
        "ntt46_fact_forward64_to_product32_stream_r512.sv",
        "ntt46_fact_forward_pair_to_product32_stream_r512.sv",
        "ntt46_fact_forward_pair_to_product64_stream_bram_r512.sv",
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


def run_cmd(cmd: str, cwd: Path, log_file: Path) -> None:
    with log_file.open("w", encoding="utf-8") as lf:
        proc = subprocess.run(cmd, cwd=cwd, stdout=lf, stderr=subprocess.STDOUT, text=True, shell=True)
    if proc.returncode != 0:
        tail = "\n".join(log_file.read_text(errors="replace").splitlines()[-40:])
        raise RuntimeError(f"Command failed ({proc.returncode}): {cmd}\n{tail}")


def parse_kv_line(text: str, prefix: str) -> dict[str, int]:
    for line in text.splitlines():
        if line.startswith(prefix):
            out = {}
            for m in re.finditer(r"([a-zA-Z0-9_]+)=(-?\d+)", line):
                out[m.group(1)] = int(m.group(2))
            return out
    raise RuntimeError(f"Prefix {prefix} not found in log")


def main() -> None:
    WORK_DIR.mkdir(parents=True, exist_ok=True)
    setup_fact_roms(REPO_ROOT, WORK_DIR)

    # Compile once using -f filelist to avoid Windows cmd.exe length limit
    srcs = get_fact_sources(REPO_ROOT) + [TB_FILE]
    flist = WORK_DIR / "files.f"
    flist.write_text("\n".join(str(s).replace("\\", "/") for s in srcs) + "\n", encoding="utf-8")
    xvlog_cmd = f'"{VIVADO_BIN / "xvlog.bat"}" -sv -f "{flist}"'
    print("[E1a] Running xvlog...")
    run_cmd(xvlog_cmd, WORK_DIR, WORK_DIR / "xvlog.log")

    configs = [
        (4, 1, 1), (4, 2, 2), (4, 4, 4), (4, 8, 8), (4, 16, 16),
        (4, 16, 1), (4, 1, 16), (4, 8, 16),
        (8, 1, 1), (8, 2, 2), (8, 4, 4), (8, 8, 8), (8, 16, 16),
        (8, 16, 1), (8, 1, 16), (8, 8, 16),
    ]

    scaling_results = []
    for prec, cin, cout in configs:
        tag = f"p{prec}_c{cin}_o{cout}"
        snap = f"sim_{tag}"
        print(f"[E1a] Running {tag}...")
        xelab_cmd = (
            f'"{VIVADO_BIN / "xelab.bat"}" -timescale 1ns/1ps tb_e1a_fact_scaling '
            f'-generic_top "DUT_PRECISION={prec}" '
            f'-generic_top "DUT_CIN={cin}" '
            f'-generic_top "DUT_COUT={cout}" '
            f'-generic_top "DUT_NH=511" '
            f'-generic_top "DUT_TASK_MODE=0" '
            f'-s {snap}'
        )
        run_cmd(xelab_cmd, WORK_DIR, WORK_DIR / f"xelab_{tag}.log")
        xsim_log = WORK_DIR / f"xsim_{tag}.log"
        xsim_cmd = f'"{VIVADO_BIN / "xsim.bat"}" {snap} -R'
        run_cmd(xsim_cmd, WORK_DIR, xsim_log)

        row = parse_kv_line(xsim_log.read_text(encoding="utf-8", errors="replace"), "E1A_SCALING_RESULT")
        assert row["mismatches"] == 0, f"Mismatch in {tag}: {row}"
        t_ns = PERIOD_NS[prec]
        row["tag"] = tag
        row["period_ns"] = t_ns
        row["fmax_mhz"] = round(1000.0 / t_ns, 3)
        row["is_native"] = (cin <= 4 and cout <= 4)
        row["sum_start_to_done_us"] = round(row["sum_start_to_done"] * t_ns / 1000.0, 3)
        row["sum_tile_full_tx_us"] = round(row["sum_tile_full_tx"] * t_ns / 1000.0, 3)
        row["task_span_us"] = round(row["task_span_cycles"] * t_ns / 1000.0, 3)
        # Effective linear-conv MAC count: Cin * Cout * R * Nh = Cin * Cout * 512 * 511
        macs = cin * cout * 512 * 511
        out_samples = cout * 1024
        row["equiv_macs"] = macs
        row["out_samples"] = out_samples
        row["gmacs_s_start_to_done"] = round(macs / (row["sum_start_to_done"] * t_ns), 3)
        row["gmacs_s_task_span"] = round(macs / (row["task_span_cycles"] * t_ns), 3)
        row["msamples_s_start_to_done"] = round(out_samples / (row["sum_start_to_done"] * t_ns / 1000.0), 3)
        row["msamples_s_task_span"] = round(out_samples / (row["task_span_cycles"] * t_ns / 1000.0), 3)
        row["log_file"] = str(xsim_log)
        scaling_results.append(row)
        print(f"  PASS {tag}: tiles={row['tiles']} s2d={row['sum_start_to_done']} span={row['task_span_cycles']} host_adds={row['host_add_ops']} checked={row['checked']}")

    # Run 700-tap partitioned long filter (INT4)
    print("[E1a] Running 700-tap partitioned long filter (INT4)...")
    snap_lf = "sim_longfilter_700"
    xelab_lf = (
        f'"{VIVADO_BIN / "xelab.bat"}" -timescale 1ns/1ps tb_e1a_fact_scaling '
        f'-generic_top "DUT_PRECISION=4" '
        f'-generic_top "DUT_CIN=1" '
        f'-generic_top "DUT_COUT=1" '
        f'-generic_top "DUT_NH=511" '
        f'-generic_top "DUT_TASK_MODE=1" '
        f'-s {snap_lf}'
    )
    run_cmd(xelab_lf, WORK_DIR, WORK_DIR / "xelab_longfilter_700.log")
    xsim_lf_log = WORK_DIR / "xsim_longfilter_700.log"
    run_cmd(f'"{VIVADO_BIN / "xsim.bat"}" {snap_lf} -R', WORK_DIR, xsim_lf_log)
    lf_row = parse_kv_line(xsim_lf_log.read_text(encoding="utf-8", errors="replace"), "E1A_LONGFILTER_RESULT")
    assert lf_row["mismatches"] == 0, f"Longfilter mismatch: {lf_row}"
    lf_row["period_ns"] = 4.125
    lf_row["sum_s2d_us"] = round(lf_row["sum_s2d"] * 4.125 / 1000.0, 3)
    lf_row["task_span_us"] = round(lf_row["task_span"] * 4.125 / 1000.0, 3)
    lf_row["log_file"] = str(xsim_lf_log)
    print(f"  PASS 700-tap: sum_s2d={lf_row['sum_s2d']} task_span={lf_row['task_span']} host_shift_adds={lf_row['host_shift_adds']} checked={lf_row['checked']}")

    out_json = EXP_DIR / "e1a_results.json"
    out_json.write_text(json.dumps({"scaling": scaling_results, "long_filter_700": lf_row}, indent=2), encoding="utf-8")
    print(f"[E1a] ALL PASS! Saved {out_json}")


if __name__ == "__main__":
    main()
