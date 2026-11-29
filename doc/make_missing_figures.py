#!/usr/bin/env python3
"""Rigenera le figure speedup del report, dai CSV/JSON delle campagne.

  images/kpdp_speedup_vs_processors.png  classica: speedup della fase compute
                                         (prefault dalla campagna first-touch;
                                         fallback storico full da
                                         phases_kpdp_compute.csv)
  images/kpdp_first_touch_ab.png         classica: speedup wall vs thread e
                                         speedup wall/compute a 32 thread
  images/kpdpdag_arena_ab.png            DAG arena vs classic: speedup wall e
                                         decomposizione delle fasi a 32 thread
                                         (ab_dag_arena_new.json + classic prefault)
  images/perf_kpdpdag_speedup_vs_n.png   DAG arena: speedup compute e wall per
                                         n=1000/5000 (fallback storico da
                                         phases_kpdpdag_compute.csv)
  images/perf_kpdpdag_block_grid.png     DAG arena: fasi per geometria a
                                         n=5000, 32 thread
  images/perf_big_crossover.png          DAG arena vs classic: rapporto compute
  images/perf_big_crossover_wall.png     DAG arena vs classic: rapporto wall
"""
from pathlib import Path

import matplotlib.pyplot as plt
import pandas as pd

BASE = Path(__file__).resolve().parent
DATA = BASE / "data" / "perf"
OUT = BASE / "images"
OUT.mkdir(exist_ok=True)
plt.rcParams.update({"figure.dpi": 150, "axes.grid": True, "grid.alpha": 0.3,
                     "axes.axisbelow": True})


def med_times(path: Path) -> pd.DataFrame:
    df = pd.read_csv(path)
    df["time_s"] = pd.to_numeric(df["time_s"], errors="coerce")
    return df[df.time_s.notna()]


# --- classica: speedup della fase compute -----------------------------------
# La campagna first-touch ha cambiato il default a `prefault`; il generatore
# canonico e' doc/classic_first_touch_plots.py. Se i nuovi dati esistono, usa
# quello (genera anche speedup wall e decomposizione delle fasi); altrimenti
# mantiene il fallback storico `full` da phases_kpdp_compute.csv.
NEW_MODES = DATA / "ab_first_touch_analysis" / "new_modes.csv"
if NEW_MODES.exists():
    import classic_first_touch_plots as cft

    cft.main()
else:
    phases = pd.read_csv(DATA / "phases_kpdp_compute.csv")
    phases = phases[phases.test == "knapsackdp"]
    fig, ax = plt.subplots(figsize=(7, 4.5))
    for (n, cap), g in phases.groupby(["n", "capacity"]):
        s = g.groupby("threads").compute_s.median()
        speedup = s[1] / s
        ax.plot(speedup.index, speedup.values, "o-",
                label=f"n={n}, C={cap:.0e}")
    ax.plot([1, 32], [1, 32], "k--", lw=0.8, label="ideale")
    ax.set(xscale="log", xticks=[1, 8, 32], xticklabels=[1, 8, 32],
           xlabel="thread", ylabel="speedup compute $S_c(p) = C(1)/C(p)$")
    ax.legend(fontsize=8)
    fig.tight_layout()
    fig.savefig(OUT / "kpdp_speedup_vs_processors.png")
    plt.close(fig)
    print("saved kpdp_speedup_vs_processors.png (historical full fallback)")

# --- DAG arena A/B: old vs new ----------------------------------------------
# Il generatore canonico della nuova figura è doc/dag_arena_plots.py; viene
# richiamato solo se la campagna arena è presente, così il fallback storico
# resta utilizzabile.
DAG_ARENA = DATA / "ab_dag_arena_new.json"
if DAG_ARENA.exists():
    import dag_arena_plots as dap

    dap.main()
else:
    # --- DAG speedup vs n: fase compute (fallback storico) -------------------
    # Lo speedup di wall della campagna (perf_kpdpdag.csv + perf_kpdpbig.csv)
    # è dominato da first touch e teardown; lo speedup del kernel si legge
    # sulla fase compute (phases_kpdpdag_compute.csv).
    ph = pd.read_csv(DATA / "phases_kpdpdag_compute.csv")

    fig, ax = plt.subplots(figsize=(7, 4.5))
    for n, g in ph.groupby("n"):
        per_t = g.groupby("threads").compute_s.median()
        ax.plot(per_t.index, per_t[1] / per_t, "o-", label=f"n = {n}")
    ax.plot([1, 32], [1, 32], "k--", lw=0.8, label="ideale")
    ax.set(xscale="log", xticks=[1, 2, 4, 8, 16, 32], xticklabels=[1, 2, 4, 8, 16, 32],
           xlabel="thread", ylabel="speedup compute $S_c(p) = C(1)/C(p)$")
    ax.legend(fontsize=8)
    fig.tight_layout()
    fig.savefig(OUT / "perf_kpdpdag_speedup_vs_n.png")
    plt.close(fig)
    print("saved perf_kpdpdag_speedup_vs_n.png (historical fallback)")
