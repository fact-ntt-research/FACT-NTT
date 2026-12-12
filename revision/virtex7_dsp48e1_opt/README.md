# Isolated Virtex-7 (XC7VX690T-2) DSP48E1-Adapted Build

This directory archives the isolated 28-nm Virtex-7 (`xc7vx690tffg1761-2`) `DSP48E1`-adapted pipelined RTL, Vivado 2024.2 implementation scripts, XSim regression logs, and post-route signoff reports cited in our IEEE TCAS-II Response Letter (`R2.2` and `AE.3`).

The primary 16-nm Zynq UltraScale+ (`XCZU9EG`) RTL in `revision/fact_wide_tiled/` remains completely untouched; this directory keeps the 28-nm `DSP48E1` pipeline adaptation (`AREG/BREG+PREG` single-DSP modular multipliers, balanced reduction, and 3-stage registered readout) strictly isolated.

## Verified Post-Route Results (`XC7VX690T-2`, N = 1024, Out-of-Context IP Mode)

| Build | Routed Clock | WNS / WHS | Route Errors | LUTs | FFs | DSP48E1 | BRAM36 | Power (W) | 1x1 Total / Compute | 16x16 Throughput | Total ADP (kEqL*us) |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| **FACT INT4** | **180.0 MHz** | `+0.070 / +0.053 ns` | `0` | `115,116` | `101,376` | **224** | `292.0` | `6.012` | `2.19 / 1.84 us` | `182.3 GMAC/s` | `492.8` |
| **FACT INT8** | **160.0 MHz** | `+0.155 / +0.053 ns` | `0` | `242,532` | `207,461` | **480** | `473.0` | `10.444` | `2.52 / 2.08 us` | `161.7 GMAC/s` | `1,089.2` |

## Functional Verification (XSim)
- `reports/sim_verify/xsim_int4_28cases_pass.log`: 25 continuous + 3 backpressure workloads (`1x1` through `16x16`), `total_mismatches=0`.
- `reports/sim_verify/xsim_int8_28cases_pass.log`: 25 continuous + 3 backpressure workloads (`1x1` through `16x16`), `total_mismatches=0`.
- `reports/sim_verify/xsim_int4_v2_match_pass.log`: exact `impl_int4_v2` RTL check (`sum_wall=331`, `mismatches=0`).

*(ROM `.mem` files are shared with `revision/fact_wide_tiled/` and `rom/`.)*
