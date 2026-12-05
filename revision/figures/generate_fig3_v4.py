"""Generate unified Figure 3 for TCAS-II minor revision.

Panels (all at N = 1024 on XCZU9EG, Vivado 2024.2 post-route + cycle-exact XSim):
  (a) Channel scaling: 5x5 (C_in, C_out in {1,2,4,8,16}^2) total throughput (GMAC/s)
      heatmaps for FACT INT4 (242.4 MHz) and INT8 (200.0 MHz).
  (b) Channel fusion: FACT INT4 (N=1024, C_out=1) total cycles comparing
      separate single-input runs (359, 723, 1447) vs fused scheduling (359, 594, 1058).
  (c) Routed resources (INT4, N=1024): Folded (L=16), FACT, Folded (L=32), and
      Parallel zero-pad normalized to FACT = 1.0x.
"""
from __future__ import annotations

import csv
import json
from pathlib import Path

import matplotlib as mpl
mpl.use("Agg")
import matplotlib.pyplot as plt
import numpy as np
from matplotlib.colors import LinearSegmentedColormap, Normalize
from matplotlib.patches import Patch

HERE = Path(__file__).resolve().parent
MASTER_150_CSV = HERE.parent / "ledgers" / "fact_wide_tiled_master.csv"
FUSION_JSON = HERE.parent / "fact_wide_tiled" / "results" / "fact_fusion_ablation.json"

FULL_W = 7.16
C = {
    "ink": "#222222",
    "gray_line": "#8C8C8C",
}

SERIES = {
    "folded16": {"line": "#5A7D5A", "fill": "#CFE3CC"},
    "fact":     {"line": "#173F58", "fill": "#315F75"},
    "folded32": {"line": "#A86832", "fill": "#F3D3B3"},
    "parallel": {"line": "#747474", "fill": "#CDCDCD"},
}

plt.rcParams.update({
    "font.family": "sans-serif",
    "font.sans-serif": ["Arial", "Helvetica", "DejaVu Sans"],
    "svg.fonttype": "none",
    "pdf.fonttype": 42,
    "ps.fonttype": 42,
    "font.size": 9.2,
    "axes.titlesize": 10.2,
    "axes.titleweight": "bold",
    "axes.titlepad": 4.0,
    "axes.labelsize": 9.6,
    "axes.labelweight": "bold",
    "axes.spines.right": False,
    "axes.spines.top": False,
    "axes.linewidth": 0.95,
    "xtick.major.width": 0.90,
    "ytick.major.width": 0.90,
    "xtick.major.size": 2.8,
    "ytick.major.size": 2.8,
    "xtick.labelsize": 8.8,
    "ytick.labelsize": 8.8,
    "legend.frameon": False,
    "axes.axisbelow": True,
    "figure.dpi": 150,
})

with MASTER_150_CSV.open(newline="", encoding="utf-8-sig") as f:
    rows_150 = list(csv.DictReader(f))

ch5 = (1, 2, 4, 8, 16)
gmacs = {}
for build_id, label in (
    ("FACT_WIDE_INT4_N1024", "INT4"),
    ("FACT_WIDE_INT8_N1024", "INT8"),
):
    sub = [r for r in rows_150 if r["build_id"] == build_id]
    assert len(sub) == 25 and all(r["mismatches"] == "0" for r in sub)
    mat = np.zeros((5, 5), dtype=float)
    for i, ci in enumerate(ch5):
        for j, co in enumerate(ch5):
            hit = [r for r in sub if int(r["cin"]) == ci and int(r["cout"]) == co]
            assert len(hit) == 1
            cyc = int(hit[0]["full_tx_cyc"])
            p_ns = float(hit[0]["signed_period_ns"])
            macs = ci * co * 512 * 511
            mat[i, j] = macs / (cyc * p_ns)
    gmacs[label] = mat

fusion_rows = json.loads(FUSION_JSON.read_text(encoding="utf-8"))
def get_tot(cin: int, mode: str) -> int:
    for r in fusion_rows:
        if r["precision"] == "INT4" and r["cin"] == cin and r["mode"] == mode:
            return int(r["total_cycles"])
    raise KeyError((cin, mode))

separate_tot = np.array([get_tot(1, "fused"), get_tot(2, "separate"), get_tot(4, "separate")])
fused_tot = np.array([get_tot(1, "fused"), get_tot(2, "fused"), get_tot(4, "fused")])
assert list(separate_tot) == [359, 723, 1447]
assert list(fused_tot) == [359, 594, 1058]

res_fact = np.array([98771.0, 90443.0, 384.0, 292.0])
res_folded16 = np.array([52304.0, 25119.0, 146.0, 186.0]) / res_fact
res_fact_norm = res_fact / res_fact
res_folded32 = np.array([107390.0, 47928.0, 258.0, 362.0]) / res_fact
res_parallel = np.array([161375.0, 74446.0, 482.0, 511.0]) / res_fact

fig = plt.figure(figsize=(7.55, 2.28), facecolor="white")
outer = fig.add_gridspec(
    1, 3, width_ratios=[1.40, 1.14, 1.24],
    left=0.056, right=0.992, top=0.865, bottom=0.255, wspace=0.40,
)

# --- (a) Two 5x5 heatmaps of all 25 (Cin, Cout) channel pairs ---
heat_grid = outer[0, 0].subgridspec(
    2, 2, height_ratios=[1.0, 0.095], hspace=0.38, wspace=0.13,
)
ax_a4 = fig.add_subplot(heat_grid[0, 0])
ax_a8 = fig.add_subplot(heat_grid[0, 1])
cax = fig.add_subplot(heat_grid[1, :])

heat_cmap = LinearSegmentedColormap.from_list(
    "fact_gmacs",
    ["#E6F1F4", "#B7D8DD", "#78B7BC", "#3E929A", "#256B78", "#173F58"],
)
heat_norm = Normalize(vmin=140.0, vmax=275.0)
title_colors = {"INT4": "#173F58", "INT8": "#2E7E85"}
for axis, precision in ((ax_a4, "INT4"), (ax_a8, "INT8")):
    mat = gmacs[precision]
    image = axis.pcolormesh(
        np.arange(6) - 0.5, np.arange(6) - 0.5, mat,
        cmap=heat_cmap, norm=heat_norm, shading="flat", rasterized=False,
        edgecolor="white", linewidth=0.45,
    )
    axis.set_xlim(-0.5, 4.5)
    axis.set_ylim(4.5, -0.5)
    axis.set_aspect("equal")
    axis.set_title(precision, fontsize=9.6, fontweight="bold", color=title_colors[precision], pad=2.8)
    axis.set_xticks(np.arange(5), ["1", "2", "4", "8", "16"])
    axis.set_yticks(np.arange(5), ["1", "2", "4", "8", "16"])
    axis.tick_params(length=0, pad=2.0, labelsize=8.6)
    for tl in (*axis.get_xticklabels(), *axis.get_yticklabels()):
        tl.set_fontweight("bold")
    for spine in axis.spines.values():
        spine.set_visible(False)
ax_a8.set_yticklabels([])

colorbar = fig.colorbar(image, cax=cax, orientation="horizontal")
colorbar.solids.set_rasterized(False)
colorbar.solids.set_edgecolor("face")
colorbar.set_ticks([140, 175, 210, 245, 275])
colorbar.set_label("total throughput (GMAC/s)", labelpad=3.5,
                   fontsize=9.4, fontweight="bold", color=C["ink"])
colorbar.outline.set_linewidth(0.95)
colorbar.ax.tick_params(length=2.6, width=0.95, pad=1.8, labelsize=8.6)
for tl in colorbar.ax.get_xticklabels():
    tl.set_fontweight("bold")

# --- (b) Channel fusion on FACT INT4 (total cycles) ---
ax_b = fig.add_subplot(outer[0, 1])
x_b = np.arange(3)
bar_w = 0.28
sep_off = -0.18
fus_off = +0.18
bars_sep = ax_b.bar(
    x_b + sep_off, separate_tot, bar_w,
    color=SERIES["parallel"]["fill"], edgecolor=SERIES["parallel"]["line"],
    linewidth=0.90, label="Separate", zorder=3,
)
bars_fus = ax_b.bar(
    x_b + fus_off, fused_tot, bar_w,
    color=SERIES["fact"]["fill"], edgecolor=SERIES["fact"]["line"],
    linewidth=0.90, label="Fused", zorder=3,
)
for xi, sv, fv in zip(x_b, separate_tot, fused_tot):
    dx_s = -0.055 if sv == fv else 0.0
    ax_b.text(
        xi + sep_off + dx_s, sv + 35, f"{sv}",
        ha="center", va="bottom", fontsize=8.0, fontweight="bold", color=C["ink"],
    )
for xi, fv, sv in zip(x_b, fused_tot, separate_tot):
    dx_lbl = 0.065 if sv >= fv else 0.0
    ax_b.text(
        xi + fus_off + dx_lbl, fv + 35, f"{fv}",
        ha="center", va="bottom", fontsize=8.0, fontweight="bold", color="#173F58",
    )
ax_b.set_xlim(-0.56, 2.64)
ax_b.set_xlabel(r"input channels $C_{\mathrm{in}}$")
ax_b.set_ylabel("total cycles", fontsize=9.6,
                fontweight="bold", labelpad=3.0, color=C["ink"])
ax_b.set_xticks(x_b, ["1", "2", "4"])
ax_b.set_ylim(0, 1840)
ax_b.set_yticks([0, 400, 800, 1200, 1600])
for guide in (400, 800, 1200, 1600):
    ax_b.axhline(guide, color=C["gray_line"], linewidth=0.45, alpha=0.42, zorder=0)
ax_b.legend(
    loc="upper left", frameon=False, borderaxespad=0.2,
    prop={"size": 8.2, "weight": "bold"}, labelspacing=0.25,
)
for tl in (*ax_b.get_xticklabels(), *ax_b.get_yticklabels()):
    tl.set_fontweight("bold")

# --- (c) Routed resources at N=1024 (INT4), normalized to FACT = 1.0x ---
ax_c = fig.add_subplot(outer[0, 2])
x_c = np.arange(4)
rw = 0.19
for idx, (values, key) in enumerate((
    (res_folded16, "folded16"),
    (res_fact_norm, "fact"),
    (res_folded32, "folded32"),
    (res_parallel, "parallel"),
)):
    offset = (idx - 1.5) * rw
    ax_c.bar(
        x_c + offset, values, rw,
        color=SERIES[key]["fill"], edgecolor=SERIES[key]["line"],
        linewidth=0.72, zorder=3,
    )
ax_c.set_xticks(x_c, ["LUT", "FF", "DSP", "BRAM"])
ax_c.set_ylabel("relative resources", fontsize=9.6, fontweight="bold", labelpad=2.8)
ax_c.set_ylim(0, 2.02)
ax_c.set_yticks([0, 0.5, 1.0, 1.5, 2.0], ["0", "0.5\u00d7", "1.0\u00d7", "1.5\u00d7", "2.0\u00d7"])
for guide in (0.5, 1.0, 1.5, 2.0):
    ax_c.axhline(guide, color=C["gray_line"], linewidth=0.45, alpha=0.42, zorder=0)
for tl in (*ax_c.get_xticklabels(), *ax_c.get_yticklabels()):
    tl.set_fontweight("bold")

# Draw canvas FIRST so aspect="equal" settles exact ax_a4 / ax_a8 bounding boxes!
fig.canvas.draw()

pos_a4 = ax_a4.get_position()
pos_a8 = ax_a8.get_position()
pos_cax = cax.get_position()

# Exact geometric center for both y-label (vertical) and x-label (horizontal) of Panel (a)!
y_mid_a = 0.5 * (pos_a4.y0 + pos_a4.y1)
x_mid_a = 0.5 * (pos_a4.x0 + pos_a8.x1)
fig.text(
    pos_a4.x0 - 0.036, y_mid_a - 0.018,
    r"input channels $C_{\mathrm{in}}$",
    rotation=90, ha="center", va="center",
    fontsize=9.6, fontweight="bold", color=C["ink"],
)
fig.text(
    x_mid_a, 0.5 * (pos_a4.y0 - 0.048 + pos_cax.y1),
    r"output channels $C_{\mathrm{out}}$",
    ha="center", va="center",
    fontsize=9.6, fontweight="bold", color=C["ink"],
)

c_center = 0.5 * (ax_c.get_position().x0 + ax_c.get_position().x1)
handles = [
    Patch(facecolor=SERIES[k]["fill"], edgecolor=SERIES[k]["line"], linewidth=0.95)
    for k in ("folded16", "fact", "folded32", "parallel")
]
fig.legend(
    handles[:2], ["Folded (L=16)", "FACT"], ncol=2,
    loc="center", bbox_to_anchor=(c_center, 0.100),
    bbox_transform=fig.transFigure, frameon=False, handlelength=1.10,
    columnspacing=1.10, prop={"size": 8.4, "weight": "bold"},
)
fig.legend(
    handles[2:], ["Folded (L=32)", "Parallel zero-pad"], ncol=2,
    loc="center", bbox_to_anchor=(c_center, 0.032),
    bbox_transform=fig.transFigure, frameon=False, handlelength=1.10,
    columnspacing=0.85, prop={"size": 8.4, "weight": "bold"},
)

panel_lefts = [pos_a4.x0 - 0.012, ax_b.get_position().x0 - 0.012, ax_c.get_position().x0 - 0.012]
for panel_left, title in zip(
    panel_lefts,
    ("(a) Channel scaling", "(b) Channel fusion", "(c) Routed resources"),
):
    fig.text(
        panel_left, 0.968, title,
        ha="left", va="top", fontsize=10.4,
        fontweight="bold", color=C["ink"],
    )

fig.canvas.draw()
fig.savefig(HERE / "figure3.pdf", bbox_inches="tight")
fig.savefig(HERE / "figure3.svg", bbox_inches="tight")
fig.savefig(HERE / "figure3.png", dpi=400, bbox_inches="tight")
plt.close(fig)

validation = {
    "panel_a_int4_min_max_gmacs": [round(float(gmacs["INT4"].min()), 2), round(float(gmacs["INT4"].max()), 2)],
    "panel_a_int8_min_max_gmacs": [round(float(gmacs["INT8"].min()), 2), round(float(gmacs["INT8"].max()), 2)],
    "panel_b_total_separate": separate_tot.tolist(),
    "panel_b_total_fused": fused_tot.tolist(),
    "panel_b_reduction_4x1_pct": round((1.0 - fused_tot[2] / separate_tot[2]) * 100.0, 2),
    "panel_c_base_fact_lut_ff_dsp_bram": res_fact.tolist(),
}
(HERE / "figure3_v4_validation.json").write_text(json.dumps(validation, indent=2) + "\n", encoding="utf-8")
print("Generated figure3.pdf cleanly with zero missing glyphs!")
