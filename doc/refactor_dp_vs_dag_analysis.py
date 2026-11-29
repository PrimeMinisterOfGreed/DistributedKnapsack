#!/usr/bin/env python3
"""Compare classic knapsackdp with the new DAG on configuration C.

Inputs: doc/data/perf/refactor_dp_vs_dag_c/*.json, produced by
sbatch/refactor_dp_vs_dag_c.sbatch (3 measured repetitions per variant).
Output: doc/data/perf/refactor_dp_vs_dag_c/analysis/summary.md
"""

from __future__ import annotations

import json
import os
from pathlib import Path

import pandas as pd

BASE_DIR = Path(__file__).resolve().parent
DATA_DIR = Path(
    os.environ.get("REFACTOR_DP_VS_DAG_DATA_DIR", BASE_DIR / "data" / "perf" / "refactor_dp_vs_dag_c")
)
OUT_DIR = DATA_DIR / "analysis"

VARIANT_ORDER = [
    "new_dag_levelized",
    "new_dag_path_prefault",
    "new_dag_path_full",
    "new_dag_prefault",
    "new_dag_full",
    "new_dp_prefault",
    "new_dp_full",
    "new_dp_row0",
    "old_dp",
]
PHASE_KEYS = [
    "graph_build",
    "alloc",
    "first_touch",
    "compute",
    "Dag Solve",
    "Dag Path Solve",
    "KnapsackDPDAG::LevelCompute",
    "backtrack",
    "stats",
    "teardown",
]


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
            "time_s": entry.get("time"),
            "num_items": entry.get("num_items"),
            "capacity": entry.get("capacity"),
            "max_weight": entry.get("max_weight"),
            "processors": entry.get("processors"),
            "item_block": entry.get("item_block"),
            "cap_block": entry.get("cap_block"),
            "solution_profit": entry.get("solution_profit"),
            "solution_weight": entry.get("solution_weight"),
        }
        for phase in PHASE_KEYS:
            row[f"phase_{phase}_s"] = phases.get(phase)
        rows.append(row)
    return pd.DataFrame(rows)


def main() -> None:
    OUT_DIR.mkdir(parents=True, exist_ok=True)

    frames = []
    for variant in VARIANT_ORDER:
        frames.append(load_variant(DATA_DIR / f"{variant}.json", variant))
    runs = pd.concat([frame for frame in frames if not frame.empty], ignore_index=True)
    if runs.empty:
        print("No input data")
        return

    summary = (
        runs.groupby("variant")["time_s"]
        .agg(median="median", minimum="min", maximum="max", runs="count")
        .reindex(VARIANT_ORDER)
        .dropna(how="all")
        .reset_index()
    )

    medians = dict(zip(summary["variant"], summary["median"]))

    def ratio(numerator: str, denominator: str) -> float:
        if numerator not in medians or denominator not in medians:
            return float("nan")
        return medians[numerator] / medians[denominator]

    comparisons = []
    for numerator, denominator, label in [
        ("new_dag_path_prefault", "new_dag_levelized", "DAG path / DAG levelized"),
        ("new_dag_path_prefault", "new_dp_prefault", "DAG path prefault / DP prefault"),
        ("new_dag_path_prefault", "new_dp_full", "DAG path prefault / DP full"),
        ("new_dag_path_full", "new_dag_levelized", "DAG path full / DAG levelized"),
        ("new_dag_path_full", "new_dp_full", "DAG path full / DP full"),
        ("new_dag_levelized", "new_dp_prefault", "DAG levelized / DP prefault"),
        ("new_dag_prefault", "new_dp_prefault", "DAG prefault / DP prefault"),
        ("new_dag_full", "new_dp_full", "DAG full / DP full"),
        ("new_dag_prefault", "old_dp", "DAG prefault / old DP"),
    ]:
        value = ratio(numerator, denominator)
        comparisons.append(
            {
                "comparison": label,
                "numerator_s": medians.get(numerator, float("nan")),
                "denominator_s": medians.get(denominator, float("nan")),
                "ratio": value,
                "delta_pct": (value - 1.0) * 100.0,
            }
        )
    comparison_table = pd.DataFrame(comparisons)

    phase_columns = [column for column in runs.columns if column.startswith("phase_") and column.endswith("_s")]
    phase_summary = (
        runs.groupby("variant")[phase_columns]
        .median()
        .reindex(VARIANT_ORDER)
        .dropna(how="all")
        .reset_index()
    )

    correctness = []
    for variant, group in runs.groupby("variant"):
        profits = sorted({int(value) for value in group["solution_profit"].dropna()})
        weights = sorted({int(value) for value in group["solution_weight"].dropna()})
        correctness.append(f"- {variant}: profits={profits}, weights={weights}")

    lines = [
        "# Configuration C: classic DP vs new DAG (p=8, epito01)",
        "",
        "`n=20000, C=20000, maxWeight=100, item_block=200, cap_block=2000`.",
        "Three measured repetitions per variant; ratios < 1 mean the DAG is faster.",
        "",
        "## Wall time (seconds)",
        "",
        frame_to_markdown(summary),
        "",
        "## Paired ratios",
        "",
        "`ratio` < 1 means the DAG is faster; `delta_pct` is the wall-time change of the DAG.",
        "",
        frame_to_markdown(comparison_table),
        "",
        "## Phase medians (seconds)",
        "",
        frame_to_markdown(phase_summary),
        "",
        "## Correctness",
        "",
        *correctness,
        "",
    ]
    (OUT_DIR / "summary.md").write_text("\n".join(lines) + "\n")
    summary.to_csv(OUT_DIR / "times.csv", index=False)
    comparison_table.to_csv(OUT_DIR / "comparisons.csv", index=False)
    phase_summary.to_csv(OUT_DIR / "phases.csv", index=False)
    print((OUT_DIR / "summary.md").read_text())


if __name__ == "__main__":
    main()
