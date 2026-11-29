#!/usr/bin/env python3
"""DAG arena figures.

Inputs (read-only):
  doc/data/perf/ab_dag_arena_new.json
  doc/data/perf/ab_first_touch_analysis/new_modes.csv   (classic prefault)

Outputs:
  doc/images/kpdpdag_arena_ab.png
      current arena vs classic: wall speedup and phase breakdown at 32 threads
  doc/images/perf_kpdpdag_speedup_vs_n.png
      compute and wall speedup at n=1000/5000, geometry (25,10^4)
  doc/images/perf_kpdpdag_block_grid.png
      arena phase grid at n=5000, 32 threads, four geometries
  doc/images/perf_big_crossover.png
      compute ratio classic/DAG at n=1000/5000, threads 1/8/32
  doc/images/perf_big_crossover_wall.png
      wall ratio classic/DAG at n=1000/5000, threads 1/8/32
"""

from __future__ import annotations

import json
from pathlib import Path

import matplotlib

matplotlib.use("Agg")

import matplotlib.pyplot as plt
import pandas as pd

BASE = Path(__file__).resolve().parent
PERF = BASE / "data" / "perf"
OUT = BASE / "images"
NEW_JSON = PERF / "ab_dag_arena_new.json"
CLASSIC_CSV = PERF / "ab_first_touch_analysis" / "new_modes.csv"

N_VALUES = [1000, 5000]
CAP = 1_000_000
MW = 10
IB = 25
CB = 10_000
THREADS = [1, 8, 32]
PHASES = ["graph_build", "first_touch", "compute", "teardown"]
GEOMETRIES = [(10, 1000), (10, 10000), (25, 1000), (25, 10000)]

plt.rcParams.update(
    {
        "figure.dpi": 150,
        "font.size": 11,
        "axes.titlesize": 11.5,
        "axes.labelsize": 11,
        "legend.fontsize": 8.5,
        "axes.grid": True,
        "grid.alpha": 0.3,
        "axes.axisbelow": True,
    }
)


def load_dag(path: Path, build: str) -> pd.DataFrame:
    entries = json.loads(path.read_text())
    rows = []
    for e in entries:
        if e.get("testname") != "knapsackdpdag":
            continue
        phases = e.get("phases") or {}
        rows.append(
            {
                "build": build,
                "mode": e.get("first_touch_mode", "legacy") if build == "new" else "legacy",
                "num_items": e.get("num_items"),
                "capacity": e.get("capacity"),
                "max_weight": e.get("max_weight"),
                "processors": e.get("processors"),
                "item_block": e.get("item_block"),
                "cap_block": e.get("cap_block"),
                "wall": e.get("time"),
                **{phase: phases.get(phase, 0.0) for phase in PHASES},
            }
        )
    return pd.DataFrame(rows)


def load_classic() -> pd.DataFrame:
    df = pd.read_csv(CLASSIC_CSV)
    return df[
        (df["capacity"] == CAP)
        & (df["max_weight"] == MW)
        & (df["first_touch_mode"] == "prefault")
        & (df["num_items"].isin(N_VALUES))
    ]


def dag_median(
    df: pd.DataFrame,
    n: int,
    processors: int,
    column: str,
    item_block: int = IB,
    cap_block: int = CB,
    mode: str = "prefault",
    build: str = "new",
) -> float:
    sub = df[
        (df["build"] == build)
        & (df["mode"] == mode)
        & (df["num_items"] == n)
        & (df["capacity"] == CAP)
        & (df["max_weight"] == MW)
        & (df["processors"] == processors)
        & (df["item_block"] == item_block)
        & (df["cap_block"] == cap_block)
    ]
    return float(sub[column].median())


def classic_median(df: pd.DataFrame, n: int, processors: int, column: str) -> float:
    sub = df[(df["num_items"] == n) & (df["processors"] == processors)]
    return float(sub[column].median())


def plot_ab(dag_new: pd.DataFrame, classic: pd.DataFrame) -> None:
    fig, axes = plt.subplots(1, 2, figsize=(8.8, 4.3))

    ax = axes[0]
    series = [
        ("full", "DAG arena, full", "tab:orange", ":", "^"),
        ("prefault", "DAG arena, prefault", "tab:green", "-", "o"),
    ]
    for mode, label, color, linestyle, marker in series:
        values = [dag_median(dag_new, 5000, p, "wall", mode=mode) for p in THREADS]
        speedup = [values[0] / value for value in values]
        ax.plot(THREADS, speedup, marker=marker, linestyle=linestyle, color=color, label=label)
        value = speedup[THREADS.index(32)]
        offset = (0, -14) if mode == "prefault" else (0, 8)
        ax.annotate(
            f"{value:.2f}",
            (32, value),
            textcoords="offset points",
            xytext=offset,
            ha="center",
            fontsize=7,
        )

    classic_values = [classic_median(classic, 5000, p, "time_median") for p in THREADS]
    classic_speedup = [classic_values[0] / value for value in classic_values]
    ax.plot(
        THREADS,
        classic_speedup,
        marker="D",
        linestyle="-",
        color="tab:blue",
        label="classic, prefault",
    )
    ax.annotate(
        f"{classic_speedup[-1]:.2f}",
        (32, classic_speedup[-1]),
        textcoords="offset points",
        xytext=(0, 8),
        ha="center",
        fontsize=7,
    )

    ax.axhline(1.0, color="black", ls="--", lw=0.8, label="1×")
    ax.set_xscale("log", base=2)
    ax.set_ylim(0, 6.2)
    ax.set_xticks(THREADS)
    ax.set_xticklabels(THREADS)
    ax.set_xlabel("thread")
    ax.set_ylabel("speedup wall $S_w(p) = T(1)/T(p)$")
    ax.set_title("n=5000, ib=25, cb=10000")
    ax.legend()

    # Right: current arena vs current classic, phase breakdown at 32 threads.
    ax = axes[1]
    colors = {
        "graph_build": "tab:purple",
        "first_touch": "tab:blue",
        "compute": "tab:orange",
        "teardown": "tab:red",
        "other": "tab:gray",
    }

    arena_values = {
        phase: dag_median(dag_new, 5000, 32, phase, mode="prefault")
        for phase in PHASES
    }
    arena_wall = dag_median(dag_new, 5000, 32, "wall", mode="prefault")
    arena_values["other"] = max(0.0, arena_wall - sum(arena_values.values()))

    classic_ft = classic_median(classic, 5000, 32, "first_touch_s_median")
    classic_compute = classic_median(classic, 5000, 32, "compute_s_median")
    classic_wall = classic_median(classic, 5000, 32, "time_median")
    classic_values = {
        "graph_build": 0.0,
        "first_touch": classic_ft,
        "compute": classic_compute,
        "teardown": 0.0,
        "other": max(0.0, classic_wall - classic_ft - classic_compute),
    }

    bars = [
        ("DAG arena\nprefault", arena_values, arena_wall),
        ("classic\nprefault", classic_values, classic_wall),
    ]
    categories = PHASES + ["other"]
    for i, (label, values, wall) in enumerate(bars):
        bottom = 0.0
        for category in categories:
            value = values.get(category, 0.0)
            ax.bar(i, value, bottom=bottom, color=colors[category], width=0.55)
            if value > 0.08:
                ax.text(
                    i,
                    bottom + value / 2,
                    f"{value:.2f}",
                    ha="center",
                    va="center",
                    fontsize=7,
                    color="white" if category != "other" else "black",
                )
            bottom += value
        ax.text(i, wall * 1.02, f"{wall:.2f}s", ha="center", va="bottom", fontsize=9)

    handles = [plt.Rectangle((0, 0), 1, 1, color=colors[p]) for p in categories]
    ax.legend(handles, categories, ncol=2, loc="upper right")
    ax.set_xticks([0, 1])
    ax.set_xticklabels([b[0] for b in bars])
    ax.set_ylabel("time at 32 thread (s)")
    ax.set_title("n=5000, ib=25, cb=10000, 32 thread")
    ax.set_ylim(0, 0.7)

    fig.suptitle("KnapsackDPDAG arena vs classic (C=1e6, maxWeight=10)", fontsize=11)
    fig.tight_layout(rect=(0, 0, 1, 0.95))
    fig.savefig(OUT / "kpdpdag_arena_ab.png")
    plt.close(fig)
    print("saved images/kpdpdag_arena_ab.png")


def plot_speedup(dag_new: pd.DataFrame) -> None:
    colors = {1000: "tab:blue", 5000: "tab:red"}
    fig, axes = plt.subplots(1, 2, figsize=(8.8, 4.2))

    for ax, metric, title in (
        (axes[0], "compute", "compute speedup"),
        (axes[1], "wall", "wall speedup"),
    ):
        for n in N_VALUES:
            values = [dag_median(dag_new, n, p, metric) for p in THREADS]
            speedup = [values[0] / value for value in values]
            ax.plot(THREADS, speedup, "o-", color=colors[n], label=f"n={n}")
            offset = (0, 7) if n == 5000 else (0, -13)
            ax.annotate(
                f"{speedup[-1]:.2f}",
                (32, speedup[-1]),
                textcoords="offset points",
                xytext=offset,
                ha="center",
                fontsize=8,
            )
        ax.plot([1, 32], [1, 32], "k--", lw=0.8, label="ideale")
        ax.set_xscale("log", base=2)
        ax.set_xticks(THREADS)
        ax.set_xticklabels(THREADS)
        ax.set_xlabel("thread")
        ax.set_ylabel("speedup")
        ax.set_title(title)
        ax.set_ylim(0, 8)
        ax.legend()

    fig.suptitle("KnapsackDPDAG arena, prefault (n=1000/5000, ib=25, cb=10000)", fontsize=11)
    fig.tight_layout(rect=(0, 0, 1, 0.94))
    fig.savefig(OUT / "perf_kpdpdag_speedup_vs_n.png")
    plt.close(fig)
    print("saved images/perf_kpdpdag_speedup_vs_n.png")


def plot_block_grid(dag_new: pd.DataFrame) -> None:
    labels = [
        f"({ib},10³)" if cb == 1000 else f"({ib},10⁴)"
        for ib, cb in GEOMETRIES
    ]

    fig, axes = plt.subplots(2, 3, figsize=(9.5, 5.4))
    panels = [
        ("wall", "wall time (s)"),
        ("graph_build", "graph_build (s)"),
        ("first_touch", "first_touch (s)"),
        ("compute", "compute (s)"),
        ("teardown", "teardown (s)"),
        ("other", "other (s)"),
    ]

    for ax, (metric, ylabel) in zip(axes.ravel(), panels):
        values = []
        for ib, cb in GEOMETRIES:
            if metric == "other":
                parts = [
                    dag_median(dag_new, 5000, 32, phase, item_block=ib, cap_block=cb)
                    for phase in PHASES
                ]
                wall = dag_median(dag_new, 5000, 32, "wall", item_block=ib, cap_block=cb)
                values.append(max(0.0, wall - sum(parts)))
            else:
                values.append(dag_median(dag_new, 5000, 32, metric, item_block=ib, cap_block=cb))

        positions = list(range(len(GEOMETRIES)))
        ax.bar(positions, values, color="tab:blue", width=0.65)
        for x, value in zip(positions, values):
            ax.text(x, value * 1.03, f"{value:.3f}", ha="center", va="bottom", fontsize=7)
        ax.set_xticks(positions)
        ax.set_xticklabels(labels, rotation=20, ha="right")
        ax.set_ylabel(ylabel)
        ax.set_title(ylabel.replace(" (s)", ""))
        ax.set_ylim(0, max(values) * 1.22)

    fig.suptitle("KnapsackDPDAG arena, n=5000, 32 thread, prefault", fontsize=11)
    fig.tight_layout(rect=(0, 0, 1, 0.95))
    fig.savefig(OUT / "perf_kpdpdag_block_grid.png")
    plt.close(fig)
    print("saved images/perf_kpdpdag_block_grid.png")


def plot_crossover(dag_new: pd.DataFrame, classic: pd.DataFrame) -> None:
    colors = {1000: "tab:blue", 5000: "tab:red"}
    for metric, classic_col, filename, ylabel in (
        ("compute", "compute_s_median", "perf_big_crossover.png", "compute ratio classic/DAG"),
        ("wall", "time_median", "perf_big_crossover_wall.png", "wall ratio classic/DAG"),
    ):
        fig, ax = plt.subplots(figsize=(6.5, 4.2))
        for n in N_VALUES:
            ratio = []
            for p in THREADS:
                classic_value = classic_median(classic, n, p, classic_col)
                dag_value = dag_median(dag_new, n, p, metric)
                ratio.append(classic_value / dag_value)
            ax.plot(THREADS, ratio, "o-", color=colors[n], label=f"n={n}")
            offset = (0, 7) if n == 5000 else (0, -13)
            for x, value in zip(THREADS, ratio):
                ax.annotate(
                    f"{value:.2f}",
                    (x, value),
                    textcoords="offset points",
                    xytext=offset,
                    ha="center",
                    fontsize=7,
                )
        ax.axhline(1.0, color="black", ls="--", lw=0.8)
        ax.set_xscale("log", base=2)
        ax.set_xticks(THREADS)
        ax.set_xticklabels(THREADS)
        ax.set_xlabel("thread")
        ax.set_ylabel(ylabel)
        ax.set_ylim(0.75, 1.35)
        ax.legend()
        fig.tight_layout()
        fig.savefig(OUT / filename)
        plt.close(fig)
        print(f"saved images/{filename}")


def main() -> None:
    dag_new = load_dag(NEW_JSON, "new")
    classic = load_classic()

    plot_ab(dag_new, classic)
    plot_speedup(dag_new)
    plot_block_grid(dag_new)
    plot_crossover(dag_new, classic)


if __name__ == "__main__":
    main()
