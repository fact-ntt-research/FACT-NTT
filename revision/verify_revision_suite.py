#!/usr/bin/env python3
"""Offline integrity & paper-alignment check for the minor-revision hardware suite."""
from __future__ import annotations
import csv, json, re
from pathlib import Path

REV = Path(__file__).resolve().parent
ROOT = REV.parent

def require(cond: bool, msg: str) -> None:
    if not cond:
        raise AssertionError(msg)

def main() -> None:
    # 1. Ensure zero machine-specific paths/hostnames or dev codename filenames exist in revision/
    bad_hits = []
    for p in ROOT.rglob("*"):
        if not p.is_file() or p == Path(__file__).resolve() or "build" in p.parts or ".git" in p.parts or "work_sim" in p.parts:
            continue
        if p.suffix.lower() in {".py", ".sv", ".svh", ".f", ".tcl", ".md", ".csv", ".json", ".ps1", ".rpt", ".txt", ".xdc"}:
            txt = p.read_text(encoding="utf-8", errors="ignore")
            if re.search(r"[A-Za-z]:\\Users\\|\bbuild_local_user\b|[A-Za-z]:\\VIVADO|fact_vivado_work", txt, re.I):
                bad_hits.append(str(p.relative_to(ROOT)))
    require(not bad_hits, f"Found machine-specific path/hostname in: {bad_hits}")

    bad_names = [
        p.relative_to(REV).as_posix()
        for p in REV.rglob("*")
        if "work_sim" not in p.parts and re.search(r"opt_max|e3_serial|(?:^|[_/])(?:e2b|e2a|e3)(?:[_/.]|$)", p.relative_to(REV).as_posix(), re.I)
    ]
    require(not bad_names, f"Found unsanitized revision paths: {bad_names}")

    # 2. Check 200-row Wide-Port Tiled master CSV (6 XCZU9EG + 2 Virtex-7 builds x 25 combos = 200 rows, 0 mismatches)
    rows_200 = list(csv.DictReader((REV / "fact_wide_tiled/results/fact_wide_tiled_master.csv").open(encoding="utf-8-sig")))
    require(len(rows_200) == 200, f"Expected 200 rows, got {len(rows_200)}")
    require(all(r["mismatches"] == "0" and r["route_errors"] == "0" for r in rows_200), "Non-zero mismatch or route error")

    p4_1x1 = [r for r in rows_200 if r["build_id"] == "FACT_WIDE_INT4_N1024" and r["cin"] == "1" and r["cout"] == "1"][0]
    require(p4_1x1["full_tx_cyc"] == "359" and p4_1x1["lut"] == "98771" and p4_1x1["wns_ns"] == "0.314", "FACT INT4 1x1 mismatch")
    p8_16x16 = [r for r in rows_200 if r["build_id"] == "FACT_WIDE_INT8_N1024" and r["cin"] == "16" and r["cout"] == "16"][0]
    require(p8_16x16["full_tx_cyc"] == "60354" and p8_16x16["lut"] == "228797" and p8_16x16["wns_ns"] == "0.182", "FACT INT8 16x16 mismatch")

    v7_4 = [r for r in rows_200 if r["build_id"] == "FACT_WIDE_V7_INT4_N1024" and r["cin"] == "1" and r["cout"] == "1"][0]
    require(v7_4["signed_period_ns"] == "6.666" and v7_4["lut"] == "108233" and v7_4["wns_ns"] == "0.034", "V7 INT4 150 MHz mismatch")
    v7_8 = [r for r in rows_200 if r["build_id"] == "FACT_WIDE_V7_INT8_N1024" and r["cin"] == "1" and r["cout"] == "1"][0]
    require(v7_8["signed_period_ns"] == "7.692" and v7_8["lut"] == "228447" and v7_8["wns_ns"] == "0.172", "V7 INT8 130 MHz mismatch")

    # 3. Check 18-case random backpressure CSV & supplementary XSim verification suite
    bp_rows = list(csv.DictReader((REV / "fact_wide_tiled/results/fact_wide_tiled_18bp_sim.csv").open(encoding="utf-8-sig")))
    require(len(bp_rows) == 18 and all(r["mismatches"] == "0" for r in bp_rows), "Backpressure CSV mismatch")

    supp = json.loads((REV / "fact_wide_tiled/results/fact_supplementary_xsim.json").read_text(encoding="utf-8"))
    require(len(supp["fusion_ablation"]) == 10 and all(r["mismatches"] == 0 for r in supp["fusion_ablation"]), "Fusion ablation XSim mismatch")
    require(len(supp["workloads"]) == 3 and all(r["mismatches"] == 0 for r in supp["workloads"]), "Workloads XSim mismatch")
    require(len(supp["partitioned_700"]) == 2 and all(r["mismatches"] == 0 for r in supp["partitioned_700"]), "700-tap XSim mismatch")
    require(len(supp["wide_ola_3blk"]) == 6 and all(r["mismatches"] == 0 for r in supp["wide_ola_3blk"]), "Wide OLA XSim mismatch")

    # 4. Check RTL-activity SAIF power reports (INT4 & INT8)
    saif_1x1 = (REV / "fact_wide_tiled/reports/rtl_saif/fact_int4_1x1_rtl_saif_power.rpt").read_text(encoding="utf-8")
    saif_16x16 = (REV / "fact_wide_tiled/reports/rtl_saif/fact_int4_16x16_rtl_saif_power.rpt").read_text(encoding="utf-8")
    require("5.366" in saif_1x1 and "5.412" in saif_16x16, "INT4 RTL SAIF power mismatch")
    saif8_1x1 = (REV / "fact_wide_tiled/reports/rtl_saif/fact_int8_1x1_rtl_saif_power.rpt").read_text(encoding="utf-8")
    saif8_16x16 = (REV / "fact_wide_tiled/reports/rtl_saif/fact_int8_16x16_rtl_saif_power.rpt").read_text(encoding="utf-8")
    require("10.029" in saif8_1x1 and "10.248" in saif8_16x16, "INT8 RTL SAIF power mismatch")

    # 5. Check Folded L=16 & L=32, non-OOC 82-pin serial, & Virtex-7 relaxed STA reports
    f16_util = (REV / "folded_1x16/reports/folded_1x16_zu9eg/folded_1x16_n1024_zu9eg_v2024_2_util.rpt").read_text(encoding="utf-8")
    require("52304" in f16_util, "Folded 1x16 LUT mismatch")
    f32_util = (REV / "folded_1x32/reports/folded_1x32_zu9eg/folded_1x32_n1024_zu9eg_v2024_2_util.rpt").read_text(encoding="utf-8")
    require("107390" in f32_util, "Folded 1x32 LUT mismatch")
    f32_sim = json.loads((REV / "folded_1x32/sim_results_1x32.json").read_text(encoding="utf-8"))
    require(len(f32_sim) == 9 and f32_sim[0]["start_to_done"] == "495" and f32_sim[0]["span_full_tx"] == "2549", "Folded 1x32 sim mismatch")

    oms_impl = json.loads((REV / "fact_serial_82pin/impl_results_fact_serial_82pin.json").read_text(encoding="utf-8"))
    require(oms_impl["util"]["clb_luts"] == 99516 and oms_impl["util"]["bonded_iob"] == 82 and oms_impl["summary"]["wns_ns"] == "0.275", "82-pin serial impl mismatch")
    oms_sim = json.loads((REV / "fact_serial_82pin/sim_results_fact_serial_82pin.json").read_text(encoding="utf-8"))
    require(oms_sim["status"] == "PASS" and len(oms_sim["cases"]) == 5 and all(c["mismatches"] == 0 for c in oms_sim["cases"]), "82-pin serial sim mismatch")

    require((REV / "fact_wide_tiled/reports/v7_p4_n1024/v7_p4_n1024_sta_relaxed.rpt").is_file(), "Missing V7 INT4 relaxed STA rpt")
    require((REV / "fact_wide_tiled/reports/v7_p8_n1024/v7_p8_n1024_sta_relaxed.rpt").is_file(), "Missing V7 INT8 relaxed STA rpt")

    print(json.dumps({
        "status": "PASS",
        "wide_tiled_master_rows": len(rows_200),
        "backpressure_rows": len(bp_rows),
        "supplementary_xsim_suites": "5/5 PASS (0 mismatches)",
        "machine_path_leaks": 0,
        "rtl_saif_int4_w": ["5.366", "5.412"],
        "rtl_saif_int8_w": ["10.029", "10.248"],
        "virtex7_int4_150mhz_wns": v7_4["wns_ns"],
        "virtex7_int8_130mhz_wns": v7_8["wns_ns"],
        "serial_82pin_non_ooc": {"lut": 99516, "iob": 82, "wns_ns": 0.275, "sim_cases": 5},
    }, indent=2))

if __name__ == "__main__":
    main()
