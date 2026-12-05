# FACT-NTT Wide-Port Tiled Architecture Reproducibility Package

This directory contains all RTL, ROM tables, SystemVerilog testbenches, and Vivado 2024.2 scripts required to reproduce every functional cycle count (150 continuous + 18 random-backpressure cases + channel-fusion ablations + representative CNN/EEGNet/700-tap/OLA workloads, 0 mismatches) and all 8 post-route FPGA signoff builds (6 XCZU9EG builds + 2 Virtex-7 `xc7vx690t` builds at 150.0 MHz INT4 and 130.0 MHz INT8).

## 1. Functional Golden Verification (XSim, 0 Mismatches)
```bash
python scripts/run_sim.py
```

## 2. Post-Route Physical Implementation (Vivado 2024.2 OOC)
```bash
python scripts/run_impl.py --builds p4_n1024 p4_n512 p4_n256 p8_n1024 p8_n512 p8_n256 v7_p4_n1024 v7_p8_n1024
```
Expected post-route results and DCP SHA-256 hashes are recorded in `results/fact_wide_tiled_master.csv` and `results/fact_supplementary_xsim.json`.
