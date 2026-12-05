#!/usr/bin/env python3
"""Compute verified common-endpoint timing, I/O fusion ratios, OLA savings, and same-contract ADP."""
from __future__ import annotations

import json
from pathlib import Path

HERE = Path(__file__).resolve().parent

PPA = {
    ("DIRECT_MAC", 4): {"period_ns": 4.000, "mhz": 250.0, "lut": 721, "ff": 311, "dsp": 0, "bram": 16.0, "p_tot": 0.745, "p_dyn": 0.124, "p_sta": 0.621},
    ("DIRECT_MAC", 8): {"period_ns": 5.500, "mhz": 181.818, "lut": 550, "ff": 183, "dsp": 16, "bram": 16.0, "p_tot": 0.720, "p_dyn": 0.100, "p_sta": 0.621},
    ("COMPACT_ZP", 4): {"period_ns": 5.000, "mhz": 200.0, "lut": 1612, "ff": 345, "dsp": 6, "bram": 9.5, "p_tot": 0.805, "p_dyn": 0.184, "p_sta": 0.621},
    ("COMPACT_ZP", 8): {"period_ns": 5.000, "mhz": 200.0, "lut": 5532, "ff": 982, "dsp": 15, "bram": 18.5, "p_tot": 1.063, "p_dyn": 0.441, "p_sta": 0.623},
    ("PARALLEL_ZP", 4): {"period_ns": 4.750, "mhz": 210.526, "lut": 161375, "ff": 74446, "dsp": 482, "bram": 511.0, "p_tot": 7.069, "p_dyn": 6.408, "p_sta": 0.661},
    ("FACT", 4): {"period_ns": 4.125, "mhz": 242.424, "lut": 90639, "ff": 84809, "dsp": 323, "bram": 277.5, "p_tot": 6.019, "p_dyn": 5.365, "p_sta": 0.653},
    ("FACT", 8): {"period_ns": 5.000, "mhz": 200.0, "lut": 181272, "ff": 169372, "dsp": 491, "bram": 458.5, "p_tot": 8.511, "p_dyn": 7.838, "p_sta": 0.673},
}

full = json.loads((HERE / "full_common_timing_results.json").read_text(encoding="utf-8"))
ola = json.loads((HERE / "ola_two_blocks_results.json").read_text(encoding="utf-8"))


def eql(lut: int, dsp: int, bram: float) -> float:
    return lut + 100.0 * dsp + 300.0 * bram


def find_rec(dut: str, prec: int, cin: int, cout: int = 1, mode: int = 0, start_mode: int = 0) -> dict:
    for r in full:
        if r["dut"] != dut or int(r["prec"]) != prec or int(r["cin"]) != cin or int(r.get("cout", 1)) != cout:
            continue
        if dut == "FACT":
            if int(r["mode"]) != mode or int(r["start_mode"]) != start_mode:
                continue
        return r
    raise KeyError((dut, prec, cin, cout, mode, start_mode))


out = {"c1o1_comparison": [], "cin_sweep": [], "fusion_comparison": {}, "ola_summary": []}

print("=== 1. N=1024, Cin=Cout=1, Nh=511 Unified Common-Endpoint & Same-Contract EqL-Delay ===")
for dut, prec in [("DIRECT_MAC", 4), ("COMPACT_ZP", 4), ("PARALLEL_ZP", 4), ("FACT", 4), ("DIRECT_MAC", 8), ("COMPACT_ZP", 8), ("FACT", 8)]:
    p = PPA[(dut, prec)]
    eq = eql(p["lut"], p["dsp"], p["bram"])
    if dut == "FACT":
        r_imm = find_rec(dut, prec, 1, 1, 0, 0)
        r_set = find_rec(dut, prec, 1, 1, 0, 1)
        cyc_cnt = int(r_imm["reg_core"])
        cyc_wall = int(r_imm["reg_wall"])
        cyc_s2d_imm = int(r_imm["span_axi_to_sticky"])
        cyc_s2d_set = int(r_set["span_axi_to_sticky"])
        cyc_tx_imm = int(r_imm["span_full_tx"])
        cyc_tx_set = int(r_set["span_full_tx"])
        row = {
            "dut": dut, "prec": prec, "period_ns": p["period_ns"], "mhz": p["mhz"],
            "eql": eq, "power_w": p["p_tot"], "power_dyn_w": p["p_dyn"], "power_sta_w": p["p_sta"],
            "counter_cycles": cyc_cnt, "internal_wall_cycles": cyc_wall,
            "start_to_done_imm_cycles": cyc_s2d_imm, "start_to_done_settled_cycles": cyc_s2d_set,
            "full_tx_imm_cycles": cyc_tx_imm, "full_tx_settled_cycles": cyc_tx_set,
            "counter_us": cyc_cnt * p["period_ns"] / 1000.0,
            "internal_wall_us": cyc_wall * p["period_ns"] / 1000.0,
            "start_to_done_imm_us": cyc_s2d_imm * p["period_ns"] / 1000.0,
            "start_to_done_settled_us": cyc_s2d_set * p["period_ns"] / 1000.0,
            "full_tx_imm_us": cyc_tx_imm * p["period_ns"] / 1000.0,
            "adp_s2d_imm_keql_us": (eq / 1000.0) * (cyc_s2d_imm * p["period_ns"] / 1000.0),
            "adp_s2d_settled_keql_us": (eq / 1000.0) * (cyc_s2d_set * p["period_ns"] / 1000.0),
            "adp_full_tx_keql_us": (eq / 1000.0) * (cyc_tx_imm * p["period_ns"] / 1000.0),
        }
    else:
        r = find_rec(dut, prec, 1, 1)
        cyc_cnt = int(r["dut_counter"])
        cyc_s2d = int(r["start_to_done"])
        cyc_tx = int(r["span_full_tx"])
        row = {
            "dut": dut, "prec": prec, "period_ns": p["period_ns"], "mhz": p["mhz"],
            "eql": eq, "power_w": p["p_tot"], "power_dyn_w": p["p_dyn"], "power_sta_w": p["p_sta"],
            "counter_cycles": cyc_cnt,
            "start_to_done_cycles": cyc_s2d,
            "full_tx_cycles": cyc_tx,
            "counter_us": cyc_cnt * p["period_ns"] / 1000.0,
            "start_to_done_us": cyc_s2d * p["period_ns"] / 1000.0,
            "full_tx_us": cyc_tx * p["period_ns"] / 1000.0,
            "adp_s2d_keql_us": (eq / 1000.0) * (cyc_s2d * p["period_ns"] / 1000.0),
            "adp_full_tx_keql_us": (eq / 1000.0) * (cyc_tx * p["period_ns"] / 1000.0),
        }
    out["c1o1_comparison"].append(row)
    print(json.dumps(row))

print("\n=== 2. Cin=4 Fusion vs 4x Separate Invocations (Measured + Hypothetical Single-Sum Return) ===")
for prec in (4, 8):
    r_f = find_rec("FACT", prec, 4, 1, 0, 0)
    sep_runs = [r for r in full if r["dut"] == "FACT" and int(r["prec"]) == prec and int(r["mode"]) == 1]
    assert len(sep_runs) == 4
    sep_core = sum(int(x["reg_core"]) for x in sep_runs)
    sep_wall = sum(int(x["reg_wall"]) for x in sep_runs)
    sep_s2d = sum(int(x["span_axi_to_sticky"]) for x in sep_runs)
    sep_tx_4part = sum(int(x["span_full_tx"]) for x in sep_runs)
    # Continuous back-to-back elapsed span if no inter-task AXI clear/re-cfg overhead vs with measured AXI clear/re-cfg:
    sep_elapsed_4part_with_axi_reinit = int(sep_runs[-1]["out_last"]) - int(sep_runs[0]["in_first"]) + 1
    # Hypothetical on-chip accumulator returning only 1 final 1024-coeff vector instead of 4x1024 readouts (saves 3*1024 = 3072 readout cycles, excluding external accumulator area/cycles):
    sep_tx_hyp_single_out = sep_tx_4part - 3 * 1024

    f_core = int(r_f["reg_core"])
    f_wall = int(r_f["reg_wall"])
    f_s2d = int(r_f["span_axi_to_sticky"])
    f_tx = int(r_f["span_full_tx"])

    fus = {
        "prec": prec,
        "core": {"fused": f_core, "sep4": sep_core, "saving_pct": (1 - f_core / sep_core) * 100},
        "internal_wall": {"fused": f_wall, "sep4": sep_wall, "saving_pct": (1 - f_wall / sep_wall) * 100},
        "axi_start_to_sticky": {"fused": f_s2d, "sep4_sum": sep_s2d, "saving_pct": (1 - f_s2d / sep_s2d) * 100},
        "full_tx_4partials_sum": {"fused": f_tx, "sep4_sum": sep_tx_4part, "saving_pct": (1 - f_tx / sep_tx_4part) * 100},
        "full_tx_4partials_back2back_with_axi_reinit": {"fused": f_tx, "sep4_elapsed": sep_elapsed_4part_with_axi_reinit, "saving_pct": (1 - f_tx / sep_elapsed_4part_with_axi_reinit) * 100},
        "full_tx_hypothetical_single_final_readout": {"fused": f_tx, "sep4_hyp": sep_tx_hyp_single_out, "saving_pct": (1 - f_tx / sep_tx_hyp_single_out) * 100},
    }
    out["fusion_comparison"][f"INT{prec}"] = fus
    print(json.dumps(fus))

print("\n=== 3. Two-Block H-Stationary & Minimal OLA Summary ===")
for item in ola:
    b0 = int(item["block0_cold"]["span_full_tx"])
    b1 = int(item["block1_h_stationary"]["span_full_tx"])
    s = {
        "prec": item["precision"], "cin": item["cin"], "cout": item["cout"],
        "overlap": item["overlap_items"], "concat_len": item["concat_valid_items_per_cout"],
        "checked_coeffs": item["total_checked_items"], "mismatches": item["mismatches"],
        "block0_cold_in_beats": int(item["block0_cold"]["in_beats"]),
        "block1_stationary_in_beats": int(item["block1_h_stationary"]["in_beats"]),
        "block0_cold_full_tx": b0, "block1_stationary_full_tx": b1,
        "steady_state_tx_saving_cycles": b0 - b1,
        "steady_state_tx_saving_pct": (1 - b1 / b0) * 100.0,
    }
    out["ola_summary"].append(s)
    print(json.dumps(s))

(HERE / "verified_derived_metrics.json").write_text(json.dumps(out, indent=2) + "\n", encoding="utf-8")
