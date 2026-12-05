# FACT-NTT Minor-Revision Hardware & Reproducibility Suite

This `revision/` directory contains all new RTL modules, ROM tables, SystemVerilog testbenches, Vivado 2024.2 implementation scripts, post-route `.rpt` summaries, and plotting code added for the *IEEE TCAS-II* revision (`TCAS-II-28808-2026`). All original frozen repository files at the root remain byte-for-byte unchanged so `scripts/check_paper_alignment.py` and `scripts/verify_archived_outputs.py` continue to pass alongside this suite.

## 1. Offline Verification (No Vivado Required)
Verify repository integrity, zero hardcoded machine paths, and exact alignment between retained `.rpt`/`.csv`/`.json` records and the revised paper:
```bash
python revision/verify_revision_suite.py
```

## 2. Paper-to-Script Reproducibility Map

| Paper Table / Figure / Claim | Exact Reproducer Command (Vivado 2024.2) | Retained Reports / Data |
|---|---|---|
| **Table I (Panel A)**: Common scalar `Start` & `Full` latency (`FACT`, `Parallel 2x32`, `Compact`, `Direct MAC`) | `python revision/common_timing/run_common_timing.py --stage full` | `revision/common_timing/full_common_timing_results.json` |
| **Table I (Panel A) & Fig. 3(c)**: `1x16 Folded zero-pad` RTL simulation & XCZU9EG post-route (`52,304` LUT, `242.4 MHz`, `2.843 W`) | `python revision/folded_1x16/run_folded_1x16_sim.py --stage gate2`<br>`python revision/folded_1x16/run_vivado_2023_2_pair.py --part xczu9eg-ffvb1156-2-e --target both` | `revision/folded_1x16/reports/folded_1x16_zu9eg/` |
| **Table I (Panel A) & Fig. 3(c)**: Lane-matched `1x32 Folded zero-pad` RTL simulation (9/9 PASS) & XCZU9EG post-route (`107,390` LUT, `205.1 MHz`, `4.501 W`) | `python revision/folded_1x32/run_folded_1x32_sim.py`<br>`python revision/folded_1x32/run_folded_1x32_impl.py` | `revision/folded_1x32/reports/folded_1x32_zu9eg/`<br>`revision/folded_1x32/sim_results_1x32.json` |
| **Table I (Panel A)**: Same-frequency physical optimization (`+0.316 ns` INT4, `+0.315 ns` INT8) & `200 MHz` STA (`+0.921 ns`) | `python revision/timing_opt_and_virtex7/run_timing_opt.py` | `revision/timing_opt_and_virtex7/reports/`<br>`revision/folded_1x16/reports/fact_int4_n1024_zu9eg/` |
| **Table I (Panel B) & Fig. 3(a)**: Wide-port tiled wide-port tiled FACT-NTT across 6 `(Precision, N)` builds x (25 continuous + 3 backpressure) = 168 XSim cases | `python revision/fact_wide_tiled/scripts/run_sim.py` | `revision/fact_wide_tiled/results/fact_wide_tiled_master.csv`<br>`revision/fact_wide_tiled/results/fact_wide_tiled_18bp_sim.csv` |
| **Table I (Panel B) & Table II**: Post-route Vivado 2024.2 OOC signoff for all 6 XCZU9EG wide-port tiled FACT-NTT builds + Virtex-7 `XC7VX690T-2` wide-port tiled FACT-NTT | `python revision/fact_wide_tiled/scripts/run_impl.py --builds p4_n1024 p4_n512 p4_n256 p8_n1024 p8_n512 p8_n256 v7_p4_n1024` | `revision/fact_wide_tiled/reports/` |
| **Table I (`5.366 / 5.412 W` & `10.029 / 10.248 W` footnote)**: Post-route RTL-activity SAIF power on wide-port tiled FACT-NTT INT4 & INT8 `N=1024` | `python revision/fact_wide_tiled/scripts/run_deep_saif.py --prec 4 --dcp <p4_routed.dcp>`<br>`python revision/fact_wide_tiled/scripts/run_deep_saif.py --prec 8 --dcp <p8_routed.dcp>` | `revision/fact_wide_tiled/reports/rtl_saif/` |
| **Response R1.4 (Non-OOC 82-pin wide-port signoff)**: `fact_serial_82pin` (`99,516` LUT, `82` IOB, `242.4 MHz`, `+0.275 ns` WNS) & `fact_serial_base` (`95,039` LUT, `+0.242 ns` WNS) | `python revision/fact_serial_82pin/run_fact_serial_82pin_sim.py`<br>`python revision/fact_serial_82pin/run_fact_serial_82pin_impl.py` | `revision/fact_serial_82pin/reports/fact_serial_82pin_zu9eg/`<br>`revision/fact_serial_baseline/reports/fact_serial_base_4p125_opt/` |
| **Table II**: Virtex-7 (`XC7VX690T-2`) scalar `FACT INT4` (`142.9 MHz`, `93,776` LUT) & `1x16 Folded` (`133.3 MHz`, `53,477` LUT) | `python revision/timing_opt_and_virtex7/run_virtex7_scalar.py` | `revision/timing_opt_and_virtex7/reports/v7_fact_int4_n1024/`<br>`revision/timing_opt_and_virtex7/reports/v7_folded_1x16/` |
| **Section IV & Fig. 3(b)**: On-chip scalar tiling (`9,452` vs `6,036` fused cycles, `36.1%` saving), `700`-tap partitioned filter, & 2/3-block weight-stationary OLA | `python revision/scaling_and_tiling/run_tiling_sim.py`<br>`python revision/scaling_and_tiling/run_e1a_fact_scaling.py`<br>`python revision/common_timing/run_common_timing.py --stage ola` | `revision/scaling_and_tiling/tiling_sim_results.json`<br>`revision/scaling_and_tiling/e1a_results.json`<br>`revision/common_timing/ola_three_blocks_results.json` |
| **Section II & III**: Depth-8 hierarchical BRAM/DSP breakdown & prime dynamic-range audit | `python revision/ledgers/run_e0_primes.py` | `revision/folded_1x16/reports/fact_int4_n1024_zu9eg/fact_int4_n1024_zu9eg_v2024_2_util_hier_d8.rpt`<br>`revision/ledgers/E0_primes_verified.json` |
| **Figure 3 (`figure3.pdf`)**: Regenerate revised 3-panel Figure 3 from verified CSVs | `python revision/figures/generate_fig3_v4.py` | `revision/figures/figure3.pdf` |

## 3. Known Interface Notes for the Frozen Scalar IP
To preserve byte-for-byte parity with the frozen baseline RTL at the repository root (`scripts/check_paper_alignment.py`), the following two out-of-contract AXI-Lite corner behaviors are documented without altering the frozen scalar RTL (neither occurs in any valid run or reported benchmark):
1. Changing `cfg_cout` *after* a task completes and before reading out results can leave a subsequent read request unacknowledged.
2. Issuing an invalid-configuration start leaves prior-task output RAM contents readable if software ignores `cfg_error`.
