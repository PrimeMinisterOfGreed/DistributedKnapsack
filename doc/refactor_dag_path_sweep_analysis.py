#!/usr/bin/env python3
"""Thread sweep: DAG per-level vs DAG ready-queue vs classic DP.

Inputs: doc/data/perf/refactor_dag_path_sweep/*.json, produced by
sbatch/refactor_dag_path_sweep.sbatch.
Outputs:
  doc/data/perf/refactor_dag_path_sweep/analysis/summary.md
  doc/data/perf/refactor_dag_path_sweep/analysis/*.csv
  doc/images/refactor_dag_path_sweep_*.png
"""

from __future__ import annotations

import json
import os
from pathlib import Path

import matplotlib

matplotlib.use("Agg")

import matplotlib.pyplot as plt
import numpy as np
import pandas as pd

BASE_DIR = Path(__file__).resolve().parent
DATA_DIR = Path(
    os.environ.get("REFACTOR_DAG_SWEEP_DATA_DIR", BASE_DIR / "data" / "perf" / "refactor_dag_path_sweep")
)
OUT_DIR = DATA_DIR / "analysis"
PLOT_DIR = BASE_DIR / "images"

VARIANTS = ["new_dag_levelized", "new_dag_path_prefault", "new_dp_prefault"]
PHASE_KEYS = ["graph_build", "first_touch", "compute", "Dag Solve", "Dag Path Solve", "backtrack", "stats", "teardown"]

VARIANT_LABELS = {
    "new_dp_prefault": "classic DP",
    "new_dag_levelized": "DAG levelized",
    "new_dag_path_prefault": "DAG scheduled",
}
VARIANT_COLORS = {
    "new_dp_prefault": "#1f77b4",
    "new_dag_levelized": "#ff7f0e",
    "new_dag_path_prefault": "#2ca02c",
}
CONFIG_TITLE = "Configuration C\nn=20000, C=20000, maxWeight=100"

plt.rcParams.update(
    {
        "figure.dpi": 150,
        "font.size": 10,
        "axes.titlesize": 10.5,
        "axes.labelsize": 10,
        "legend.fontsize": 8.5,
        "axes.grid": True,
        "grid.alpha": 0.3,
        "axes.axisbelow": True,
    }
)


def frame_to_markdown(frame: pd.DataFrame, floatfmt: str = ".4f") -> str:
    columns = list(frame.columns)
    lines = [
        "| " + " | ".join(str(column) for column in columns) + " |",
        "|" + "|".join("---" for _ in columns) + "|",
    ]
    integer_columns = {"runs", "num_items", "capacity", "max_weight", "item_block", "cap_block", "processors"}
    for _, row in frame.iterrows():
        cells = []
        for column in columns:
            value = row[column]
            if isinstance(value, float) and pd.isna(value):
                cells.append("")
            elif column in integer_columns:
                cells.append(str(int(value)))
            elif isinstance(value, float):
                cells.append(format(value, floatfmt))
            else:
                cells.append(str(value))
        lines.append("| " + " | ".join(cells) + " |")
    return "\n".join(lines)


def load_variant(path: Path, variant: str) -> pd.DataFrame:
    if not path.exists():
        print(f"WARNING: {path} not found")
        return pd.DataFrame()
    rows = []
    for entry in json.loads(path.read_text()):
        phases = entry.get("phases") or {}
        row = {
            "variant": variant,
            "processors": entry.get("processors"),
            "time_s": entry.get("time"),
            "solution_profit": entry.get("solution_profit"),
            "solution_weight": entry.get("solution_weight"),
        }
        for phase in PHASE_KEYS:
            row[f"phase_{phase}_s"] = phases.get(phase)
        rows.append(row)
    return pd.DataFrame(rows)


def _variant_series(frame: pd.DataFrame, column: str) -> dict[str, pd.Series]:
    """Return one series per variant indexed by processor count."""
    out: dict[str, pd.Series] = {}
    for variant in VARIANTS:
        sub = frame[frame["variant"] == variant]
        if not sub.empty:
            out[variant] = sub.set_index("processors")[column].sort_index()
    return out


def _phase_pivot(phases: pd.DataFrame, column: str) -> pd.DataFrame:
    return phases.pivot_table(index="processors", columns="variant", values=column)


def plot_times(wall: pd.DataFrame, phases: pd.DataFrame) -> None:
    """Wall and compute time versus thread count."""
    fig, axes = plt.subplots(1, 2, figsize=(10, 4.2))
    compute = _phase_pivot(phases, "phase_compute_s")
    for variant in VARIANTS:
        if variant not in wall.columns:
            continue
        axes[0].plot(wall["processors"], wall[variant], "o-", color=VARIANT_COLORS[variant],
                     label=VARIANT_LABELS[variant])
        if variant in compute.columns:
            axes[1].plot(compute.index, compute[variant], "o-", color=VARIANT_COLORS[variant],
                         label=VARIANT_LABELS[variant])
    for ax, title in zip(axes, ("wall time", "compute phase")):
        ax.set_xscale("log", base=2)
        ax.set_xticks([1, 2, 4, 8, 16, 32], ["1", "2", "4", "8", "16", "32"])
        ax.set_xlabel("thread")
        ax.set_ylabel("time [s]")
        ax.set_title(title)
        ax.legend()
    fig.suptitle(f"{CONFIG_TITLE}: classic DP vs DAG levelized vs DAG scheduled", y=1.02)
    fig.tight_layout()
    fig.savefig(PLOT_DIR / "refactor_dag_path_sweep_times.png", bbox_inches="tight")
    plt.close(fig)
    print("saved images/refactor_dag_path_sweep_times.png")


def plot_speedup(wall: pd.DataFrame, phases: pd.DataFrame) -> None:
    """Wall and compute speedup relative to one thread."""
    fig, axes = plt.subplots(1, 2, figsize=(10, 4.2))
    compute = _phase_pivot(phases, "phase_compute_s")
    for variant in VARIANTS:
        if variant not in wall.columns:
            continue
        serial = wall.loc[wall["processors"] == 1, variant].iloc[0]
        axes[0].plot(wall["processors"], serial / wall[variant], "o-", color=VARIANT_COLORS[variant],
                     label=VARIANT_LABELS[variant])
        if variant in compute.columns:
            c_serial = compute.loc[compute.index.min(), variant]
            axes[1].plot(compute.index, c_serial / compute[variant], "o-", color=VARIANT_COLORS[variant],
                         label=VARIANT_LABELS[variant])
    for ax, title in zip(axes, ("wall speedup", "compute speedup")):
        ax.plot([1, 32], [1, 32], "k--", lw=0.8, label="ideal")
        ax.set_xscale("log", base=2)
        ax.set_xticks([1, 2, 4, 8, 16, 32], ["1", "2", "4", "8", "16", "32"])
        ax.set_xlabel("thread")
        ax.set_ylabel("speedup vs 1 thread")
        ax.set_title(title)
        ax.set_ylim(0, 6)
        ax.legend()
    fig.suptitle(f"{CONFIG_TITLE}: speedup of the three execution strategies", y=1.02)
    fig.tight_layout()
    fig.savefig(PLOT_DIR / "refactor_dag_path_sweep_speedup.png", bbox_inches="tight")
    plt.close(fig)
    print("saved images/refactor_dag_path_sweep_speedup.png")


def plot_ratios(wall: pd.DataFrame) -> None:
    """Cross-solver wall-time ratios; below 1 means the numerator is faster."""
    if "new_dag_path_prefault" not in wall.columns or "new_dp_prefault" not in wall.columns:
        return
    t = wall["processors"]
    scheduled = wall["new_dag_path_prefault"]
    levelized = wall["new_dag_levelized"]
    classic = wall["new_dp_prefault"]

    fig, ax = plt.subplots(figsize=(7.2, 4.4))
    ax.plot(t, scheduled / levelized, "o-", color="#2ca02c", label="scheduled / levelized")
    ax.plot(t, scheduled / classic, "D-", color="#1f77b4", label="scheduled / classic")
    ax.plot(t, levelized / classic, "s--", color="#ff7f0e", label="levelized / classic")
    ax.axhline(1.0, color="k", lw=0.8, label="parity")
    ax.set_xscale("log", base=2)
    ax.set_xticks([1, 2, 4, 8, 16, 32], ["1", "2", "4", "8", "16", "32"])
    ax.set_xlabel("thread")
    ax.set_ylabel("wall-time ratio")
    ax.set_title(f"{CONFIG_TITLE}: DAG schedulers versus classic DP")
    ax.legend()
    fig.tight_layout()
    fig.savefig(PLOT_DIR / "refactor_dag_path_sweep_ratios.png", bbox_inches="tight")
    plt.close(fig)
    print("saved images/refactor_dag_path_sweep_ratios.png")


def plot_phases(wall: pd.DataFrame, phases: pd.DataFrame) -> None:
    """Stacked wall-time decomposition at 8, 16 and 32 threads."""
    thread_values = [8, 16, 32]
    phase_specs = [
        ("phase_first_touch_s", "first_touch", "#4c78a8"),
        ("phase_graph_build_s", "graph_build", "#f58518"),
        ("phase_compute_s", "compute", "#54a24b"),
        ("phase_stats_s", "stats", "#b279a2"),
        ("phase_teardown_s", "teardown", "#9d755d"),
    ]
    fig, axes = plt.subplots(1, 3, figsize=(12, 4.2), sharey=True)
    for ax, threads in zip(axes, thread_values):
        labels = []
        bottoms = np.zeros(len(VARIANTS))
        for variant in VARIANTS:
            labels.append(VARIANT_LABELS[variant])
        for column, label, color in phase_specs:
            values = []
            for variant in VARIANTS:
                row = phases[(phases["variant"] == variant) & (phases["processors"] == threads)]
                value = float(row[column].iloc[0]) if not row.empty else 0.0
                values.append(value if np.isfinite(value) else 0.0)
            values = np.array(values)
            ax.bar(range(len(VARIANTS)), values, bottom=bottoms, color=color, label=label)
            bottoms += values

        wall_values = []
        for variant in VARIANTS:
            row = wall[wall["processors"] == threads]
            wall_values.append(float(row[variant].iloc[0]) if variant in wall.columns and not row.empty else 0.0)
        other = np.maximum(np.array(wall_values) - bottoms, 0.0)
        ax.bar(range(len(VARIANTS)), other, bottom=bottoms, color="#cccccc", label="other")
        ax.set_xticks(range(len(VARIANTS)), labels, rotation=15, ha="right")
        ax.set_title(f"{threads} threads")
        ax.set_ylabel("time [s]")
    axes[0].legend(fontsize=7.5, loc="upper right")
    fig.suptitle(f"{CONFIG_TITLE}: wall-time phase breakdown", y=1.02)
    fig.tight_layout()
    fig.savefig(PLOT_DIR / "refactor_dag_path_sweep_phases.png", bbox_inches="tight")
    plt.close(fig)
    print("saved images/refactor_dag_path_sweep_phases.png")


def main() -> None:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    PLOT_DIR.mkdir(parents=True, exist_ok=True)

    frames = [load_variant(DATA_DIR / f"{variant}.json", variant) for variant in VARIANTS]
    runs = pd.concat([frame for frame in frames if not frame.empty], ignore_index=True)
    if runs.empty:
        print("No input data")
        return

    summary = (
        runs.groupby(["variant", "processors"])["time_s"]
        .agg(median="median", minimum="min", maximum="max", runs="count")
        .reset_index()
    )
    summary.to_csv(OUT_DIR / "wall.csv", index=False)

    wall = summary.pivot_table(index="processors", columns="variant", values="median").reset_index()

    for variant in VARIANTS:
        if variant in wall.columns:
            base = wall.loc[wall["processors"] == wall["processors"].min(), variant].iloc[0]
            wall[f"speedup_{variant}"] = base / wall[variant]

    if "new_dag_path_prefault" in wall.columns and "new_dag_levelized" in wall.columns:
        wall["path_over_levelized"] = wall["new_dag_path_prefault"] / wall["new_dag_levelized"]
    if "new_dag_path_prefault" in wall.columns and "new_dp_prefault" in wall.columns:
        wall["path_over_dp"] = wall["new_dag_path_prefault"] / wall["new_dp_prefault"]

    phase_columns = [column for column in runs.columns if column.startswith("phase_") and column.endswith("_s")]
    phases = runs.groupby(["variant", "processors"])[phase_columns].median().reset_index()
    phases.to_csv(OUT_DIR / "phases.csv", index=False)

    plot_times(wall, phases)
    plot_speedup(wall, phases)
    plot_ratios(wall)
    plot_phases(wall, phases)

    correctness = []
    for variant, group in runs.groupby("variant"):
        profits = sorted({int(value) for value in group["solution_profit"].dropna()})
        weights = sorted({int(value) for value in group["solution_weight"].dropna()})
        correctness.append(f"- {variant}: profits={profits}, weights={weights}")

    lines = [
        "# Configuration C thread sweep: per-level vs ready-queue vs classic DP",
        "",
        "`n=20000, C=20000, maxWeight=100, item_block=200, cap_block=2000`,",
        "threads `{1,2,4,8,16,32}`, 3 reps, epito01.",
        "",
        "`new_dag_path_prefault` is the DAG ready-queue scheduler (`--dag-solver scheduled`).",
        "",
        "## Wall time (seconds) and speedup vs p=1",
        "",
        frame_to_markdown(wall),
        "",
        "## Medians / spread per point",
        "",
        frame_to_markdown(summary),
        "",
        "## Phase medians (seconds)",
        "",
        frame_to_markdown(phases),
        "",
        "## Correctness",
        "",
        *correctness,
        "",
    ]
    (OUT_DIR / "summary.md").write_text("\n".join(lines) + "\n")
    print((OUT_DIR / "summary.md").read_text())


if __name__ == "__main__":
    main()
