#!/usr/bin/env python3
"""Classic KnapsackDP plots for the first-touch A/B campaign.

Input (read-only):
  doc/data/perf/ab_first_touch_analysis/new_modes.csv
      medians produced by doc/ab_first_touch_analysis.py from the new
      ab_first_touch.json campaign (full / prefault / row0).

Outputs:
  doc/images/kpdp_speedup_vs_processors.png
      compute speedup with the new default (prefault); replaces the old
      plot generated from the historical full-mode phase CSV.
  doc/images/kpdp_first_touch_ab.png
      2 x 3 panel: wall speedup vs threads for full/prefault/row0, and
      wall vs compute speedup at 32 threads.

The historical full-mode data is not modified.
"""

from pathlib import Path

import matplotlib

matplotlib.use("Agg")

import matplotlib.pyplot as plt
import pandas as pd

BASE = Path(__file__).resolve().parent
DATA = BASE / "data" / "perf" / "ab_first_touch_analysis" / "new_modes.csv"
OUT = BASE / "images"

CAP = 1_000_000
MAX_WEIGHT = 10
N_VALUES = [50, 1000, 5000]
MODES = ["full", "prefault", "row0"]

plt.rcParams.update(
    {
        "figure.dpi": 150,
        "axes.grid": True,
        "grid.alpha": 0.3,
        "axes.axisbelow": True,
    }
)


def load() -> pd.DataFrame:
    if not DATA.exists():
        raise SystemExit(
            f"missing {DATA}; run doc/ab_first_touch_analysis.py first"
        )
    df = pd.read_csv(DATA)
    needed = {
        "num_items",
        "capacity",
        "max_weight",
        "processors",
        "first_touch_mode",
        "time_median",
        "first_touch_s_median",
        "compute_s_median",
    }
    missing = needed - set(df.columns)
    if missing:
        raise SystemExit(f"{DATA} is missing columns: {sorted(missing)}")
    df = df[df["max_weight"] == MAX_WEIGHT].copy()
    return df


def median_value(
    df: pd.DataFrame,
    n: int,
    threads: int,
    mode: str,
    column: str,
    capacity: int = CAP,
) -> float:
    sub = df[
        (df["num_items"] == n)
        & (df["capacity"] == capacity)
        & (df["processors"] == threads)
        & (df["first_touch_mode"] == mode)
    ]
    if sub.empty:
        return float("nan")
    return float(sub[column].median())


def threads_for(df: pd.DataFrame, n: int, mode: str, capacity: int = CAP) -> list[int]:
    sub = df[
        (df["num_items"] == n)
        & (df["capacity"] == capacity)
        & (df["first_touch_mode"] == mode)
    ]
    return sorted(int(p) for p in sub["processors"].unique())


def plot_compute_speedup(df: pd.DataFrame) -> None:
    series = [
        (50, 1_000_000, "n=50, C=1e+06", "tab:blue"),
        (50, 10_000_000, "n=50, C=1e+07", "tab:orange"),
        (1000, 1_000_000, "n=1000, C=1e+06", "tab:green"),
        (5000, 1_000_000, "n=5000, C=1e+06", "tab:red"),
    ]
    fig, ax = plt.subplots(figsize=(7, 4.5))
    for n, capacity, label, color in series:
        threads = threads_for(df, n, "prefault", capacity)
        compute = [
            median_value(df, n, p, "prefault", "compute_s_median", capacity)
            for p in threads
        ]
        if not threads or 1 not in threads:
            continue
        base = compute[threads.index(1)]
        speedup = [base / value for value in compute]
        ax.plot(threads, speedup, "o-", color=color, label=label)

    ax.plot([1, 32], [1, 32], "k--", lw=0.8, label="ideale")
    ax.set_xscale("log", base=2)
    ax.set_xticks([1, 2, 4, 8, 16, 32])
    ax.set_xticklabels([1, 2, 4, 8, 16, 32])
    ax.set_xlabel("thread")
    ax.set_ylabel("speedup compute $S_c(p) = C(1)/C(p)$")
    ax.legend(fontsize=8)
    fig.tight_layout()
    fig.savefig(OUT / "kpdp_speedup_vs_processors.png")
    plt.close(fig)
    print("saved images/kpdp_speedup_vs_processors.png (prefault)")


def _plot_first_touch_ab_impl(df: pd.DataFrame) -> None:
    mode_colors = {
        "full": "tab:red",
        "prefault": "tab:green",
        "row0": "tab:blue",
    }
    fig, axes = plt.subplots(2, 3, figsize=(10.5, 6.2))

    # Top row: wall speedup S_w(p) = T_wall(1) / T_wall(p), one line per mode.
    for ax, n in zip(axes[0], N_VALUES):
        for mode in MODES:
            threads = threads_for(df, n, mode)
            wall = [
                median_value(df, n, p, mode, "time_median") for p in threads
            ]
            if not threads or 1 not in threads:
                continue
            base = wall[threads.index(1)]
            speedup = [base / value for value in wall]
            ax.plot(
                threads,
                speedup,
                "o-",
                color=mode_colors[mode],
                label=mode,
            )
        ax.axhline(1.0, color="black", ls="--", lw=0.8, label="1x")
        ax.set_xscale("log", base=2)
        ax.set_xticks([1, 2, 4, 8, 16, 32])
        ax.set_xticklabels([1, 2, 4, 8, 16, 32])
        ax.set_xlabel("thread")
        ax.set_ylabel("speedup wall $S_w(p)$")
        ax.set_title(f"n={n}")
        ax.set_ylim(0, 6.5)
        ax.grid(True, which="both", alpha=0.3)
        if n == N_VALUES[0]:
            ax.legend(fontsize=9, title="wall speedup")

    # Bottom row: speedup at 32 threads, wall vs compute, grouped bars.
    for ax, n in zip(axes[1], N_VALUES):
        wall_1 = [
            median_value(df, n, 1, mode, "time_median") for mode in MODES
        ]
        wall_32 = [
            median_value(df, n, 32, mode, "time_median") for mode in MODES
        ]
        compute_1 = [
            median_value(df, n, 1, mode, "compute_s_median")
            for mode in MODES
        ]
        compute_32 = [
            median_value(df, n, 32, mode, "compute_s_median")
            for mode in MODES
        ]
        speedup_wall = [a / b for a, b in zip(wall_1, wall_32)]
        speedup_compute = [a / b for a, b in zip(compute_1, compute_32)]

        positions = list(range(len(MODES)))
        width = 0.36
        wall_positions = [p - width / 2 for p in positions]
        compute_positions = [p + width / 2 for p in positions]
        ax.bar(
            wall_positions,
            speedup_wall,
            width,
            label="wall",
            color="tab:blue",
        )
        ax.bar(
            compute_positions,
            speedup_compute,
            width,
            label="compute",
            color="tab:orange",
        )
        ax.axhline(1.0, color="black", ls="--", lw=0.8)
        for x, value in zip(wall_positions, speedup_wall):
            ax.text(
                x,
                value * 1.02,
                f"{value:.2f}x",
                ha="center",
                va="bottom",
                fontsize=8,
            )
        for x, value in zip(compute_positions, speedup_compute):
            ax.text(
                x,
                value * 1.02,
                f"{value:.2f}x",
                ha="center",
                va="bottom",
                fontsize=8,
            )
        ax.set_xticks(positions)
        ax.set_xticklabels(MODES)
        ax.set_ylabel("speedup at 32 thread")
        ax.set_title(f"n={n}, 32 thread")
        max_speedup = max(max(speedup_wall), max(speedup_compute), 1.0)
        ax.set_ylim(0, max_speedup * 1.25)
        ax.grid(axis="y", alpha=0.3)
        if n == N_VALUES[0]:
            ax.legend(fontsize=9)

    fig.suptitle(
        "KnapsackDP classic — speedup (C=1e6, maxWeight=10)",
        fontsize=12,
    )
    fig.tight_layout(rect=(0, 0, 1, 0.96))
    fig.savefig(OUT / "kpdp_first_touch_ab.png")
    plt.close(fig)
    print("saved images/kpdp_first_touch_ab.png")


def plot_first_touch_ab(df: pd.DataFrame) -> None:
    # The figure is printed at ~16 cm wide; a 10 in source keeps labels legible.
    with plt.rc_context(
        {"font.size": 12, "axes.titlesize": 13, "axes.labelsize": 12}
    ):
        _plot_first_touch_ab_impl(df)


def main() -> None:
    OUT.mkdir(exist_ok=True)
    df = load()
    plot_compute_speedup(df)
    plot_first_touch_ab(df)


if __name__ == "__main__":
    main()
