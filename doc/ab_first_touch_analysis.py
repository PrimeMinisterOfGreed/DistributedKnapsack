#!/usr/bin/env python3
"""A/B analysis of the knapsackdp DP-table initialization (plan P0.3).

Inputs (read-only, historical data is never modified):
  doc/data/perf/ab_first_touch.json        new campaign (sbatch/ab_first_touch.sbatch)
  doc/data/perf/phases_kpdp_compute.csv    historical campaign (mode=full only)

The new JSON is the raw results file produced by kpbench; copy it after the
campaign with:
    cp ab_first_touch_out/results.json doc/data/perf/ab_first_touch.json

Outputs (new files only):
  doc/data/perf/ab_first_touch_analysis/new_modes.csv
  doc/data/perf/ab_first_touch_analysis/old_vs_new_full.csv
  doc/data/perf/ab_first_touch_analysis/dag_control.csv
  doc/data/perf/ab_first_touch_analysis/summary.md

What it reports:
  * old full vs new full  -> reproducibility of the historical baseline;
  * new full / prefault / row0 -> wall, first_touch, compute,
    first_touch + compute, median and IQR, and the speedup vs full;
  * solution_profit / solution_weight must be identical across modes (and
    across repetitions) for the same instance/thread configuration;
  * the DAG control runs are summarized without a first_touch_mode, because
    the DAG ignores the flag (it must stay unchanged).

The historical phase CSV does not record max_weight: the script assumes the
value used by the campaign (OLD_MAX_WEIGHT = 10) and marks it in the tables.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path

import pandas as pd

BASE_DIR = Path(__file__).resolve().parent
PERF_DIR = BASE_DIR / "data" / "perf"
NEW_JSON = PERF_DIR / "ab_first_touch.json"
OLD_PHASES = PERF_DIR / "phases_kpdp_compute.csv"
OUT_DIR = PERF_DIR / "ab_first_touch_analysis"

# The old phases CSV has no max_weight column. The historical campaign for
# n=5000 used maxWeight=10 (see the report); the comparison is therefore only
# exact for those points, and the assumption is made explicit in the output.
OLD_MAX_WEIGHT = 10

TIME_COLS = ["time", "first_touch_s", "compute_s", "first_touch_compute_s"]
DP_KEYS = ["num_items", "capacity", "max_weight", "processors", "first_touch_mode"]
CONFIG_KEYS = ["num_items", "capacity", "max_weight", "processors"]


def load_new(path: Path) -> pd.DataFrame:
    """Normalizes the kpbench JSON entries into one row per run."""
    if not path.exists():
        print(f"WARNING: {path} not found; new-campaign tables will be empty")
        return pd.DataFrame()

    entries = json.loads(path.read_text())
    rows = []
    for e in entries:
        phases = e.get("phases") or {}
        rows.append(
            {
                "source": "new",
                "testname": e.get("testname"),
                "num_items": e.get("num_items"),
                "capacity": e.get("capacity"),
                "max_weight": e.get("max_weight"),
                "processors": e.get("processors"),
                "time": e.get("time"),
                "first_touch_mode": e.get("first_touch_mode", "n/a"),
                "solution_profit": e.get("solution_profit"),
                "solution_weight": e.get("solution_weight"),
                "first_touch_s": phases.get("first_touch"),
                "compute_s": phases.get("compute"),
                "graph_build_s": phases.get("graph_build"),
                "teardown_s": phases.get("teardown"),
                "item_block": e.get("item_block"),
                "cap_block": e.get("cap_block"),
            }
        )

    df = pd.DataFrame(rows)
    if df.empty:
        return df

    df["first_touch_compute_s"] = df["first_touch_s"] + df["compute_s"]
    df["repeat"] = (
        df.groupby(
            [
                "source",
                "testname",
                "num_items",
                "capacity",
                "max_weight",
                "processors",
                "first_touch_mode",
                "item_block",
                "cap_block",
            ],
            dropna=False,
        ).cumcount()
        + 1
    )
    return df


def load_old(path: Path) -> pd.DataFrame:
    """Normalizes the historical phases CSV (mode was always `full`)."""
    if not path.exists():
        print(f"WARNING: {path} not found; old-vs-new comparison will be empty")
        return pd.DataFrame()

    raw = pd.read_csv(path)
    df = pd.DataFrame(
        {
            "source": "old",
            "testname": raw["test"],
            "num_items": raw["n"],
            "capacity": raw["capacity"],
            "max_weight": OLD_MAX_WEIGHT,  # not recorded in the old CSV
            "processors": raw["threads"],
            "time": raw["wall_s"],
            "first_touch_mode": "full",
            "solution_profit": pd.NA,
            "solution_weight": pd.NA,
            "first_touch_s": raw["first_touch_s"],
            "compute_s": raw["compute_s"],
            "repeat": raw["repeat"],
        }
    )
    df["first_touch_compute_s"] = df["first_touch_s"] + df["compute_s"]
    df["max_weight_recorded"] = False
    return df


def summarize(df: pd.DataFrame, keys: list[str], value_cols: list[str] = TIME_COLS) -> pd.DataFrame:
    """Median, IQR and run count per configuration."""
    if df.empty:
        return pd.DataFrame(columns=keys + value_cols)

    grouped = df.groupby(keys, dropna=False)
    out = grouped[value_cols].median()
    out.columns = [f"{c}_median" for c in out.columns]
    q1 = grouped[value_cols].quantile(0.25)
    q3 = grouped[value_cols].quantile(0.75)
    for c in value_cols:
        out[f"{c}_q1"] = q1[c]
        out[f"{c}_q3"] = q3[c]
        out[f"{c}_iqr"] = q3[c] - q1[c]
    out["runs"] = grouped.size()
    return out.reset_index()


def df_to_markdown(df: pd.DataFrame, max_rows: int = 80) -> str:
    """Small dependency-free Markdown table (no `tabulate` requirement)."""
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


def mode_consistency(df: pd.DataFrame) -> pd.DataFrame:
    """One row per instance/thread configuration: are profit and weight unique
    across the three modes and the repetitions?"""
    if df.empty:
        return pd.DataFrame()

    grouped = df.groupby(CONFIG_KEYS, dropna=False)
    out = grouped.agg(
        modes=("first_touch_mode", lambda s: ",".join(sorted(set(s)))),
        runs=("first_touch_mode", "size"),
        distinct_profit=("solution_profit", lambda s: s.nunique(dropna=True)),
        distinct_weight=("solution_weight", lambda s: s.nunique(dropna=True)),
    ).reset_index()
    out["profit_weight_consistent"] = (out["distinct_profit"] <= 1) & (out["distinct_weight"] <= 1)
    return out


def add_speedup_vs_full(modes: pd.DataFrame, new_dp: pd.DataFrame) -> pd.DataFrame:
    """Attaches the wall-time speedup of each mode against `full`."""
    if modes.empty:
        return modes
    full = (
        new_dp[new_dp["first_touch_mode"] == "full"]
        .groupby(CONFIG_KEYS, as_index=False)["time"]
        .median()
        .rename(columns={"time": "full_wall_median"})
    )
    out = modes.merge(full, on=CONFIG_KEYS, how="left")
    out["wall_speedup_vs_full"] = out["full_wall_median"] / out["time_median"]
    return out


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--json", type=Path, default=NEW_JSON, help="new campaign JSON")
    parser.add_argument("--old", type=Path, default=OLD_PHASES, help="historical phases CSV")
    parser.add_argument("--out-dir", type=Path, default=OUT_DIR, help="output directory")
    args = parser.parse_args()

    new = load_new(args.json)
    old = load_old(args.old)

    new_dp = new[new["testname"] == "knapsackdp"] if not new.empty else pd.DataFrame()
    new_dag = new[new["testname"] == "knapsackdpdag"] if not new.empty else pd.DataFrame()

    # 1. New modes: median/IQR of wall, first_touch, compute, first_touch+compute.
    new_modes = summarize(new_dp, DP_KEYS)
    new_modes = add_speedup_vs_full(new_modes, new_dp)

    # 2. Reproducibility: historical full vs new full.
    old_full = old[old["testname"] == "knapsackdp"] if not old.empty else pd.DataFrame()
    old_sum = summarize(old_full, CONFIG_KEYS)
    new_full = new_dp[new_dp["first_touch_mode"] == "full"] if not new_dp.empty else pd.DataFrame()
    new_full_sum = summarize(new_full, CONFIG_KEYS)
    old_vs_new = old_sum.merge(new_full_sum, on=CONFIG_KEYS, how="inner", suffixes=("_old", "_new"))
    if not old_vs_new.empty:
        old_vs_new["wall_ratio_new_over_old"] = old_vs_new["time_median_new"] / old_vs_new["time_median_old"]
        old_vs_new["first_touch_ratio_new_over_old"] = (
            old_vs_new["first_touch_s_median_new"] / old_vs_new["first_touch_s_median_old"]
        )
        old_vs_new["compute_ratio_new_over_old"] = (
            old_vs_new["compute_s_median_new"] / old_vs_new["compute_s_median_old"]
        )

    # 3. Cross-mode consistency of the solution.
    consistency = mode_consistency(new_dp)

    # 4. DAG control (no first_touch_mode: the flag is ignored by the DAG).
    dag_sum = summarize(
        new_dag,
        ["num_items", "capacity", "max_weight", "processors", "item_block", "cap_block"],
    )

    # Outputs.
    args.out_dir.mkdir(parents=True, exist_ok=True)
    new_modes.to_csv(args.out_dir / "new_modes.csv", index=False)
    old_vs_new.to_csv(args.out_dir / "old_vs_new_full.csv", index=False)
    consistency.to_csv(args.out_dir / "mode_consistency.csv", index=False)
    dag_sum.to_csv(args.out_dir / "dag_control.csv", index=False)

    inconsistent = consistency[~consistency["profit_weight_consistent"]] if not consistency.empty else consistency
    dag_inconsistent = pd.DataFrame()
    if not new_dag.empty:
        dag_consistency = new_dag.groupby(
            ["num_items", "capacity", "max_weight", "processors"], dropna=False
        ).agg(
            runs=("solution_profit", "size"),
            distinct_profit=("solution_profit", lambda s: s.nunique(dropna=True)),
            distinct_weight=("solution_weight", lambda s: s.nunique(dropna=True)),
        ).reset_index()
        dag_consistency["profit_weight_consistent"] = (
            (dag_consistency["distinct_profit"] <= 1) & (dag_consistency["distinct_weight"] <= 1)
        )
        dag_inconsistent = dag_consistency[~dag_consistency["profit_weight_consistent"]]
        dag_consistency.to_csv(args.out_dir / "dag_consistency.csv", index=False)

    lines = ["# A/B first-touch analysis", ""]
    lines.append(f"- new campaign: `{args.json}` ({len(new)} runs)")
    lines.append(f"- historical phase CSV: `{args.old}` ({len(old)} runs)")
    lines.append(f"- old max_weight is not recorded; assumed {OLD_MAX_WEIGHT}")
    lines.append("")
    lines.append("## 1. Old full vs new full (reproducibility)")
    lines.append("")
    lines.append(df_to_markdown(old_vs_new))
    lines.append("")
    lines.append("## 2. New full / prefault / row0 (medians, IQR in the CSV)")
    lines.append("")
    lines.append(df_to_markdown(new_modes))
    lines.append("")
    lines.append("## 3. Solution consistency (profit/weight identical across modes)")
    lines.append("")
    lines.append(
        f"Configurations checked: {len(consistency)}; inconsistent: {len(inconsistent)}"
    )
    if not inconsistent.empty:
        lines.append("")
        lines.append(df_to_markdown(inconsistent))
    lines.append("")
    lines.append("## 4. DAG control (unchanged; --first-touch is not passed)")
    lines.append("")
    lines.append(df_to_markdown(dag_sum))
    if not dag_inconsistent.empty:
        lines.append("")
        lines.append("Inconsistent DAG configurations:")
        lines.append("")
        lines.append(df_to_markdown(dag_inconsistent))
    lines.append("")

    summary = "\n".join(lines)
    (args.out_dir / "summary.md").write_text(summary)

    print(summary)
    print(f"\nCSV/Markdown written to {args.out_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
