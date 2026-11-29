#!/usr/bin/env python3
"""Exploratory comparison of the refactored DAG against the HEAD baseline.

Inputs (read-only), produced by sbatch/refactor_smoke_c.sbatch:
  doc/data/perf/refactor_smoke_c/new.json
  doc/data/perf/refactor_smoke_c/old_levelized.json
  doc/data/perf/refactor_smoke_c/old_topo.json

Outputs (new files):
  doc/data/perf/refactor_smoke_c/analysis/summary.md
  doc/data/perf/refactor_smoke_c/analysis/times.csv
  doc/data/perf/refactor_smoke_c/analysis/phases.csv
  doc/data/perf/refactor_smoke_c/analysis/correctness.md

The reference numbers are the p=8 values published in
doc/benchmark_tiled_dp_dag.md (different machine, reported only for context).
"""

from __future__ import annotations

import json
import os
from pathlib import Path

import pandas as pd

BASE_DIR = Path(__file__).resolve().parent
DATA_DIR = Path(os.environ.get("REFACTOR_SMOKE_DATA_DIR", BASE_DIR / "data" / "perf" / "refactor_smoke_c"))
OUT_DIR = DATA_DIR / "analysis"

CONFIG_KEYS = ["num_items", "capacity", "max_weight", "item_block", "cap_block", "processors"]
PHASE_KEYS = ["graph_build", "first_touch", "compute", "backtrack", "stats", "teardown"]

DOC_REFERENCE = {
    (20000, 20000, 100, 200, 2000): {"classic": 2.56, "levelized": 10.3, "topo": 6.63},
}

DOC_NOTES = {
    (20000, 20000, 100, 200, 2000): (
        "doc §4.3 reports Profit 78381. That value is reproduced exactly by the "
        "Python driver's `random.seed(42)` instance with the default maxValue=50; "
        "kpbench uses std::mt19937 and produces Profit 81390. On both instances "
        "the classic DP and the new DAG return the same value, weight and item "
        "list, so the published profit difference is an instance-generator "
        "difference, not a solver difference. The doc edges=4168 are likewise "
        "tied to the Python instance (kpbench: 3079)."
    ),
}


def load_runs(path: Path, kind: str) -> pd.DataFrame:
    if not path.exists():
        print(f"WARNING: {path} not found")
        return pd.DataFrame()

    rows = []
    for entry in json.loads(path.read_text()):
        mode = entry.get("first_touch_mode")
        variant = f"new_{mode}" if kind == "new" else kind
        phases = entry.get("phases") or {}
        dag = entry.get("dag") or {}
        row = {
            "variant": variant,
            "time_s": entry.get("time"),
            "solution_profit": entry.get("solution_profit"),
            "solution_weight": entry.get("solution_weight"),
            "tiles": dag.get("tiles"),
            "edges": dag.get("edges"),
            "levels": dag.get("levels"),
        }
        for key in CONFIG_KEYS:
            row[key] = entry.get(key)
        for phase in PHASE_KEYS:
            row[f"phase_{phase}_s"] = phases.get(phase)
        row["phase_compute_plus_backtrack_s"] = (phases.get("compute") or 0.0) + (phases.get("backtrack") or 0.0)
        rows.append(row)
    return pd.DataFrame(rows)


def frame_to_markdown(frame: pd.DataFrame, floatfmt: str = ".4f") -> str:
    """Minimal markdown table writer (avoids the optional tabulate dependency)."""
    columns = list(frame.columns)
    lines = [
        "| " + " | ".join(str(column) for column in columns) + " |",
        "|" + "|".join("---" for _ in columns) + "|",
    ]
    integer_columns = {"num_items", "capacity", "max_weight", "item_block", "cap_block", "processors", "runs"}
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


def summarize(frame: pd.DataFrame) -> pd.DataFrame:
    if frame.empty:
        return frame
    grouped = (
        frame.groupby(CONFIG_KEYS + ["variant"], dropna=False)["time_s"]
        .agg(median="median", minimum="min", maximum="max", runs="count")
        .reset_index()
    )
    return grouped


def main() -> None:
    OUT_DIR.mkdir(parents=True, exist_ok=True)

    new = load_runs(DATA_DIR / "new.json", "new")
    old_levelized = load_runs(DATA_DIR / "old_levelized.json", "old_levelized")
    old_topo = load_runs(DATA_DIR / "old_topo.json", "old_topo")
    runs = pd.concat([new, old_levelized, old_topo], ignore_index=True)

    if runs.empty:
        print("No input data found")
        return

    # The campaign runs one discarded warm-up per (config, variant) before the
    # measured repetitions, so the first entry of every group with more than
    # three runs is dropped here.
    group_keys = CONFIG_KEYS + ["variant"]
    group_sizes = runs.groupby(group_keys, dropna=False)["time_s"].transform("size")
    first_in_group = runs.groupby(group_keys, dropna=False).cumcount() == 0
    runs = runs[~(first_in_group & (group_sizes > 3))].reset_index(drop=True)

    summary = summarize(runs)
    summary.to_csv(OUT_DIR / "times.csv", index=False)

    pivot = summary.pivot_table(
        index=CONFIG_KEYS,
        columns="variant",
        values="median",
        aggfunc="first",
    ).reset_index()

    def ratio(numerator: str, denominator: str) -> pd.Series:
        if numerator not in pivot.columns or denominator not in pivot.columns:
            return pd.Series([float("nan")] * len(pivot))
        return pivot[numerator] / pivot[denominator]

    pivot["pref_over_old_levelized"] = ratio("new_prefault", "old_levelized")
    pivot["full_over_old_levelized"] = ratio("new_full", "old_levelized")
    pivot["pref_over_old_topo"] = ratio("new_prefault", "old_topo")

    doc_levelized = []
    doc_topo = []
    for _, row in pivot.iterrows():
        key = (
            int(row["num_items"]),
            int(row["capacity"]),
            int(row["max_weight"]),
            int(row["item_block"]),
            int(row["cap_block"]),
        )
        reference = DOC_REFERENCE.get(key, {})
        doc_levelized.append(reference.get("levelized"))
        doc_topo.append(reference.get("topo"))
    pivot["doc_levelized_s"] = doc_levelized
    pivot["doc_topo_s"] = doc_topo

    phase_columns = [column for column in runs.columns if column.startswith("phase_") and column.endswith("_s")]
    phases = (
        runs.groupby(CONFIG_KEYS + ["variant"], dropna=False)[phase_columns]
        .median()
        .reset_index()
    )
    phases.to_csv(OUT_DIR / "phases.csv", index=False)

    correctness_lines = ["# Correctness", ""]
    for keys, group in runs.groupby(CONFIG_KEYS, dropna=False):
        profits = sorted({int(value) for value in group["solution_profit"].dropna()})
        weights = sorted({int(value) for value in group["solution_weight"].dropna()})
        dag_shapes = sorted(
            {
                (
                    int(row.tiles) if pd.notna(row.tiles) else None,
                    int(row.edges) if pd.notna(row.edges) else None,
                    int(row.levels) if pd.notna(row.levels) else None,
                )
                for row in group.itertuples()
            }
        )
        correctness_lines.append(
            f"- config {keys}: profits={profits}, weights={weights}, DAG(tiles,edges,levels)={dag_shapes}"
        )
    (OUT_DIR / "correctness.md").write_text("\n".join(correctness_lines) + "\n")

    display_columns = [
        "num_items",
        "capacity",
        "max_weight",
        "item_block",
        "cap_block",
        "processors",
        "new_prefault",
        "new_full",
        "old_levelized",
        "old_topo",
        "pref_over_old_levelized",
        "full_over_old_levelized",
        "pref_over_old_topo",
        "doc_levelized_s",
        "doc_topo_s",
    ]
    display_columns = [column for column in display_columns if column in pivot.columns]

    lines = [
        "# Refactor smoke check — configuration C",
        "",
        "Reference: `doc/benchmark_tiled_dp_dag.md` §4.3 (p=8, different machine).",
        "",
        "Ratios < 1 mean the new implementation is faster than the baseline.",
        "",
        frame_to_markdown(pivot[display_columns]),
        "",
        "## Phase medians (seconds)",
        "",
        frame_to_markdown(phases),
        "",
        "## Spread (median / min / max / runs)",
        "",
        frame_to_markdown(summary),
        "",
    ]

    notes = []
    for keys in pivot[CONFIG_KEYS].itertuples(index=False, name=None):
        key = tuple(int(value) for value in keys[:5])
        if key in DOC_NOTES:
            notes.append(f"- config {key}: {DOC_NOTES[key]}")
    if notes:
        lines.extend(["## Notes", "", *notes, ""])
    (OUT_DIR / "summary.md").write_text("\n".join(lines) + "\n")
    print((OUT_DIR / "summary.md").read_text())


if __name__ == "__main__":
    main()
