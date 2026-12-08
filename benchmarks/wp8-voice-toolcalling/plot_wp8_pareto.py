"""Re-plot WP8 Pareto Frontier cleanly from saved live RTX-5090 results (zero model re-run)."""
import json
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

ROOT = Path(__file__).resolve().parent
s = json.loads((ROOT / "wp8-pareto-results.json").read_text(encoding="utf-8"))

plt.rcParams.update({"font.family": "Segoe UI", "axes.edgecolor": "#D6E0E9", "axes.linewidth": 1.2})
fig, (ax1, ax2) = plt.subplots(1, 2, figsize=(12.8, 5.0), dpi=220)
fig.patch.set_facecolor("#FFFFFF")

pts = [
    ("edge_deterministic", "Tier 1: Edge Parser\n(iPhone Offline)", "#7E93A6", "o", (16, 12)),
    ("local_moe_35b_a3b", "Tier 2: Qwen3.6 35B-A3B\n(Local MoE Fog)", "#1D63DC", "s", (-150, -56)),
    ("local_vlm_27b", "Tier 3: Qwen3.8 27B\n(Local VLM Fog)", "#C85A17", "^", (18, -32)),
    ("hybrid_cascade", "Tier 4: Hybrid Cascade\n(Edge → MoE → VLM)", "#007A73", "D", (-178, 18)),
]
for k, lbl, c, mk, off in pts:
    st = s["pareto_tiers"][k]
    p50 = st["latency_p50_ms"]
    x = max(0.5, p50)
    y = st["exact_tool_accuracy_pct"]
    ax1.scatter([x], [y], s=230 if k == "hybrid_cascade" else 140, color=c, marker=mk, zorder=5, edgecolors="#FFFFFF", linewidths=1.6)
    p50_txt = "< 1 ms" if p50 < 1.0 else f"P50 {p50:.0f} ms"
    ax1.annotate(
        f"{lbl}\n({y:.1f}%, {p50_txt})",
        (x, y),
        xytext=off,
        textcoords="offset points",
        fontsize=9.0,
        fontweight="bold",
        color=c,
        arrowprops=dict(arrowstyle="->", color=c, lw=1.3, alpha=0.75),
    )

ax1.plot([0.5, 394.4], [37.5, 95.8], color="#007A73", ls="--", lw=1.8, alpha=0.55, label="Pareto Frontier")
ax1.set_xscale("log")
ax1.set_xlim(0.3, 6000)
ax1.set_ylim(25, 114)
ax1.set_title("Accuracy vs. Median Latency Pareto (24 EN+ZH Cases)", fontsize=12, fontweight="bold", color="#0F1D2B")
ax1.set_xlabel("Median Planning Latency P50 (ms, log scale)", fontsize=10.5, fontweight="bold", color="#0F1D2B")
ax1.set_ylabel("Exact Schema + Tool Accuracy (%)", fontsize=10.5, fontweight="bold", color="#0F1D2B")
ax1.legend(loc="lower right", frameon=True, facecolor="#FFFFFF", edgecolor="#D6E0E9", fontsize=9.2)

cats = ["Fixed 800 ms\nHang-Time", "Fixed 600 ms\nHang-Time", "Adaptive VAD\n(180 ms Hang)"]
vals = [800.0, 600.0, 180.0]
bars = ax2.bar(cats, vals, color=["#7E93A6", "#1D63DC", "#007A73"], width=0.50)
for b, v in zip(bars, vals):
    ax2.text(b.get_x() + b.get_width() / 2, v + 22, f"{v:.0f} ms", ha="center", va="bottom", fontsize=11, fontweight="bold", color="#0F1D2B")
ax2.set_ylim(0, 960)
ax2.set_title("Speech Endpoint Hang-Time (12 Real Voice WAVs)", fontsize=12, fontweight="bold", color="#0F1D2B")
ax2.set_ylabel("End-of-Speech Detection Latency (ms)", fontsize=10.5, fontweight="bold", color="#0F1D2B")

for ax in (ax1, ax2):
    ax.set_facecolor("#F8FAFC")
    ax.grid(True, color="#E2EAF0", linewidth=0.9)
    ax.spines["top"].set_visible(False)
    ax.spines["right"].set_visible(False)

fig.suptitle(
    "WP8: Hybrid Edge/Fog Voice Assistant 2.0 — Live RTX-5090 Pareto Frontier & Real-Audio VAD (0 Cloud Bytes)",
    fontsize=12.8, fontweight="bold", color="#0F1D2B", y=0.98,
)
plt.tight_layout(rect=[0, 0, 1, 0.93])
fig.savefig(ROOT / "wp8-pareto-frontier.png", dpi=220)
plt.close(fig)
print("Saved clean WP8 Pareto figure.")
