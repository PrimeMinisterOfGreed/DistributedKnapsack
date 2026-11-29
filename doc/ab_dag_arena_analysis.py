#!/usr/bin/env python3
"""A/B analysis of the KnapsackDPDAG shared DP arena.

Inputs (read-only):
  doc/data/perf/ab_dag_arena_new.json
      current working tree: DAG backed by one (n+1)x(C+1) row-major table;
      first_touch_mode is full / prefault / row0.
  doc/data/perf/ab_dag_arena_old.json
      HEAD baseline: one BlockMatrix per tile (full zeroing); no
      first_touch_mode field, reported here as `legacy`.

Outputs (new files only):
  doc/data/perf/ab_dag_arena_analysis/new_modes.csv
  doc/data/perf/ab_dag_arena_analysis/old_vs_new.csv
  doc/data/perf/ab_dag_arena_analysis/mode_consistency.csv
  doc/data/perf/ab_dag_arena_analysis/dag_consistency.csv
  doc/data/perf/ab_dag_arena_analysis/summary.md

The comparison is paired by configuration and repetition order in the
campaign: old and new binaries run on the same node, in the same allocation.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path

import pandas as pd

BASE_DIR = Path(__file__).resolve().parent
PERF_DIR = BASE_DIR / "data" / "perf"
NEW_JSON = PERF_DIR / "ab_dag_arena_new.json"
OLD_JSON = PERF_DIR / "ab_dag_arena_old.json"
OUT_DIR = PERF_DIR / "ab_dag_arena_analysis"

CONFIG_KEYS = ["num_items", "capacity", "max_weight", "processors", "item_block", "cap_block"]
GROUP_KEYS = CONFIG_KEYS + ["build", "mode"]
PHASE_COLS = [
    "graph_build_s",
    "first_touch_s",
    "compute_s",
    "stats_s",
    "backtrack_s",
    "teardown_s",
    "first_touch_compute_s",
]
TIME_COLS = ["time_s"] + PHASE_COLS


def load_campaign(path: Path, build: str) -> pd.DataFrame:
    """Normalizes one kpbench JSON array into one row per run."""
    if not path.exists():
        print(f"WARNING: {path} not found; its tables will be empty")
        return pd.DataFrame()

    entries = json.loads(path.read_text())
    rows = []
    for e in entries:
        phases = e.get("phases") or {}
        dag = e.get("dag") or {}
        frontier = e.get("frontier_distribution") or {}
        mode = e.get("first_touch_mode", "legacy") if build == "new" else "legacy"
        rows.append(
            {
                "build": build,
                "mode": mode,
                "num_items": e.get("num_items"),
                "capacity": e.get("capacity"),
                "max_weight": e.get("max_weight"),
                "processors": e.get("processors"),
                "item_block": e.get("item_block"),
                "cap_block": e.get("cap_block"),
                "time_s": e.get("time"),
                "graph_build_s": phases.get("graph_build"),
                "first_touch_s": phases.get("first_touch"),
                "compute_s": phases.get("compute"),
                "stats_s": phases.get("stats"),
                "backtrack_s": phases.get("backtrack"),
                "teardown_s": phases.get("teardown"),
                "solution_profit": e.get("solution_profit"),
                "solution_weight": e.get("solution_weight"),
                "tiles": dag.get("tiles"),
                "edges": dag.get("edges"),
                "levels": dag.get("levels"),
                "frontier_median": frontier.get("median"),
                "frontier_mean": frontier.get("mean"),
                "frontier_max": frontier.get("max"),
            }
        )

    df = pd.DataFrame(rows)
    if df.empty:
        return df

    df["first_touch_compute_s"] = df["first_touch_s"] + df["compute_s"]
    df["repeat"] = (
        df.groupby(GROUP_KEYS, dropna=False).cumcount() + 1
    )
    return df


def summarize(df: pd.DataFrame, keys: list[str]) -> pd.DataFrame:
    """Median, IQR and run count per configuration."""
    if df.empty:
        return pd.DataFrame(columns=keys + TIME_COLS)

    grouped = df.groupby(keys, dropna=False)
    out = grouped[TIME_COLS].median()
    out.columns = [f"{c}_median" for c in out.columns]
    q1 = grouped[TIME_COLS].quantile(0.25)
    q3 = grouped[TIME_COLS].quantile(0.75)
    for c in TIME_COLS:
        out[f"{c}_q1"] = q1[c]
        out[f"{c}_q3"] = q3[c]
        out[f"{c}_iqr"] = q3[c] - q1[c]
    out["runs"] = grouped.size()
    return out.reset_index()


def add_wall_speedup_vs_1t(df: pd.DataFrame) -> pd.DataFrame:
    """Wall speedup at p threads relative to the same build/mode at 1 thread."""
    if df.empty:
        return df
    base_keys = ["num_items", "capacity", "max_weight", "item_block", "cap_block", "build", "mode"]
    base = (
        df[df["processors"] == 1]
        .groupby(base_keys, as_index=False)["time_s_median"]
        .median()
        .rename(columns={"time_s_median": "wall_1t_s"})
    )
    out = df.merge(base, on=base_keys, how="left")
    out["wall_speedup_vs_1t"] = out["wall_1t_s"] / out["time_s_median"]
    return out


def config_pivot(summary: pd.DataFrame, build: str, mode: str, prefix: str) -> pd.DataFrame:
    sub = summary[(summary["build"] == build) & (summary["mode"] == mode)]
    if sub.empty:
        return pd.DataFrame()
    cols = ["time_s_median", "first_touch_s_median", "compute_s_median", "teardown_s_median"]
    return sub.set_index(CONFIG_KEYS)[cols].add_prefix(prefix)


def build_comparison(summary: pd.DataFrame) -> pd.DataFrame:
    old = config_pivot(summary, "old", "legacy", "old_")
    full = config_pivot(summary, "new", "full", "full_")
    prefault = config_pivot(summary, "new", "prefault", "prefault_")
    row0 = config_pivot(summary, "new", "row0", "row0_")
    parts = [x for x in (old, full, prefault, row0) if not x.empty]
    if not parts:
        return pd.DataFrame()
    out = pd.concat(parts, axis=1).reset_index()

    for name in ("full", "prefault"):
        if f"{name}_time_s_median" in out.columns and "old_time_s_median" in out.columns:
            out[f"wall_ratio_{name}_over_old"] = (
                out[f"{name}_time_s_median"] / out["old_time_s_median"]
            )
            out[f"first_touch_ratio_{name}_over_old"] = (
                out[f"{name}_first_touch_s_median"] / out["old_first_touch_s_median"]
            )
            out[f"compute_ratio_{name}_over_old"] = (
                out[f"{name}_compute_s_median"] / out["old_compute_s_median"]
            )
    if {"prefault_time_s_median", "full_time_s_median"}.issubset(out.columns):
        out["wall_ratio_prefault_over_full"] = (
            out["prefault_time_s_median"] / out["full_time_s_median"]
        )
    return out


def consistency(df: pd.DataFrame, value_cols: list[str], keys: list[str]) -> pd.DataFrame:
    if df.empty:
        return pd.DataFrame()
    grouped = df.groupby(keys, dropna=False)
    out = grouped.agg(
        runs=("build", "size"),
        profit=("solution_profit", "nunique"),
        weight=("solution_weight", "nunique"),
    ).reset_index()
    out["profit_weight_consistent"] = (out["profit"] <= 1) & (out["weight"] <= 1)
    return out


def dag_consistency(df: pd.DataFrame) -> pd.DataFrame:
    if df.empty:
        return pd.DataFrame()
    grouped = df.groupby(CONFIG_KEYS, dropna=False)
    out = grouped.agg(
        runs=("build", "size"),
        tiles=("tiles", "nunique"),
        edges=("edges", "nunique"),
        levels=("levels", "nunique"),
        frontier_medians=("frontier_median", "nunique"),
    ).reset_index()
    out["dag_stats_consistent"] = (
        (out["tiles"] <= 1)
        & (out["edges"] <= 1)
        & (out["levels"] <= 1)
        & (out["frontier_medians"] <= 1)
    )
    return out


def df_to_markdown(df: pd.DataFrame, max_rows: int = 80) -> str:
    if df.empty:
        return "_empty_"
    shown = df.head(max_rows)

    def fmt(value: object) -> str:
        if pd.isna(value):
            return ""
        if isinstance(value, float):
            return f"{value:.4f}"
        return str(value)

    cols = list(shown.columns)
    lines = ["| " + " | ".join(cols) + " |", "|" + "|".join("---" for _ in cols) + "|"]
    for _, row in shown.iterrows():
        lines.append("| " + " | ".join(fmt(row[c]) for c in cols) + " |")
    if len(df) > max_rows:
        lines.append(f"\n_{len(df) - max_rows} more rows in the CSV output._")
    return "\n".join(lines)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--new", type=Path, default=NEW_JSON)
    parser.add_argument("--old", type=Path, default=OLD_JSON)
    parser.add_argument("--out-dir", type=Path, default=OUT_DIR)
    args = parser.parse_args()

    new = load_campaign(args.new, "new")
    old = load_campaign(args.old, "old")
    data = pd.concat([old, new], ignore_index=True) if not (old.empty and new.empty) else pd.DataFrame()

    # 1. New modes: median/IQR of wall, first_touch, compute, teardown.
    new_summary = summarize(new, GROUP_KEYS)
    new_summary = add_wall_speedup_vs_1t(new_summary)

    # 2. Old legacy vs new full/prefault/row0, paired by configuration.
    all_summary = summarize(data, GROUP_KEYS)
    comparison = build_comparison(all_summary)

    # 3. Solution and DAG statistics must not depend on build/mode.
    solution_check = consistency(data, ["solution_profit", "solution_weight"], CONFIG_KEYS)
    dag_check = dag_consistency(data)

    args.out_dir.mkdir(parents=True, exist_ok=True)
    new_summary.to_csv(args.out_dir / "new_modes.csv", index=False)
    comparison.to_csv(args.out_dir / "old_vs_new.csv", index=False)
    solution_check.to_csv(args.out_dir / "mode_consistency.csv", index=False)
    dag_check.to_csv(args.out_dir / "dag_consistency.csv", index=False)

    inconsistent = solution_check[~solution_check["profit_weight_consistent"]] if not solution_check.empty else solution_check
    dag_inconsistent = dag_check[~dag_check["dag_stats_consistent"]] if not dag_check.empty else dag_check

    # Key tables for the report: n=5000 at 32 threads and the 21-rep points.
    key_cols = [
        "num_items",
        "processors",
        "item_block",
        "cap_block",
        "build",
        "mode",
        "time_s_median",
        "first_touch_s_median",
        "compute_s_median",
        "teardown_s_median",
        "wall_speedup_vs_1t",
        "runs",
    ]
    key_new = new_summary[
        (new_summary["num_items"] == 5000)
        & (new_summary["processors"] == 32)
    ][key_cols].sort_values(["item_block", "cap_block", "mode"])

    key_compare_cols = [
        "num_items",
        "processors",
        "item_block",
        "cap_block",
        "old_time_s_median",
        "full_time_s_median",
        "prefault_time_s_median",
        "old_first_touch_s_median",
        "full_first_touch_s_median",
        "prefault_first_touch_s_median",
        "old_compute_s_median",
        "full_compute_s_median",
        "prefault_compute_s_median",
        "wall_ratio_full_over_old",
        "wall_ratio_prefault_over_old",
        "first_touch_ratio_prefault_over_old",
        "compute_ratio_prefault_over_old",
        "wall_ratio_prefault_over_full",
    ]
    key_compare = comparison[
        (comparison["num_items"] == 5000)
        & (comparison["processors"] == 32)
    ][key_compare_cols].sort_values(["item_block", "cap_block"])

    key_21 = new_summary[
        (new_summary["num_items"] == 5000)
        & (new_summary["item_block"] == 25)
        & (new_summary["cap_block"] == 10000)
    ][key_cols].sort_values(["processors", "mode"])

    lines = ["# DAG arena A/B analysis", ""]
    lines.append(f"- new campaign: `{args.new}` ({len(new)} runs)")
    lines.append(f"- HEAD baseline: `{args.old}` ({len(old)} runs)")
    lines.append("- `legacy` = HEAD per-tile BlockMatrix, full zeroing (no `--first-touch`).")
    lines.append("")
    lines.append("## 1. Solution and DAG statistics")
    lines.append("")
    lines.append(f"- configurations: {len(solution_check)}")
    lines.append(f"- inconsistent profit/weight: {len(inconsistent)}")
    lines.append(f"- inconsistent tiles/edges/levels/frontier: {len(dag_inconsistent)}")
    if not inconsistent.empty:
        lines.append("")
        lines.append(df_to_markdown(inconsistent))
    if not dag_inconsistent.empty:
        lines.append("")
        lines.append(df_to_markdown(dag_inconsistent))
    lines.append("")
    lines.append("## 2. n=5000, 32 threads: old vs new")
    lines.append("")
    lines.append(df_to_markdown(key_compare))
    lines.append("")
    lines.append("## 3. n=5000, 32 threads: new modes")
    lines.append("")
    lines.append(df_to_markdown(key_new))
    lines.append("")
    lines.append("## 4. 21-rep key points: n=5000, ib=25, cb=10000")
    lines.append("")
    lines.append(df_to_markdown(key_21))
    lines.append("")
    lines.append("Full medians/IQR: `new_modes.csv`; paired ratios: `old_vs_new.csv`.")
    lines.append("")

    summary = "\n".join(lines)
    (args.out_dir / "summary.md").write_text(summary)
    print(summary)
    print(f"\nCSV/Markdown written to {args.out_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
