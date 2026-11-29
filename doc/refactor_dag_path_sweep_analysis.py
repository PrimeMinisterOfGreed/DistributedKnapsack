#!/usr/bin/env python3
"""Thread sweep: DAG per-level vs DAG ready-queue vs classic DP.

Inputs: doc/data/perf/refactor_dag_path_sweep/*.json, produced by
sbatch/refactor_dag_path_sweep.sbatch.
Output: doc/data/perf/refactor_dag_path_sweep/analysis/summary.md
"""

from __future__ import annotations

import json
import os
from pathlib import Path

import pandas as pd

BASE_DIR = Path(__file__).resolve().parent
DATA_DIR = Path(
    os.environ.get("REFACTOR_DAG_SWEEP_DATA_DIR", BASE_DIR / "data" / "perf" / "refactor_dag_path_sweep")
)
OUT_DIR = DATA_DIR / "analysis"

VARIANTS = ["new_dag_levelized", "new_dag_path_prefault", "new_dp_prefault"]
PHASE_KEYS = ["graph_build", "first_touch", "compute", "Dag Solve", "Dag Path Solve", "backtrack", "stats", "teardown"]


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


def main() -> None:
    OUT_DIR.mkdir(parents=True, exist_ok=True)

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
