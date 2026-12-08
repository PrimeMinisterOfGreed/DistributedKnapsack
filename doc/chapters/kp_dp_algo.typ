
#import "@preview/algorithmic:1.0.7"
#import algorithmic: Line, algorithm-figure, iflike, style-algorithm
#import "@preview/codelst:2.0.2": sourcecode



#let ParallelFor = iflike.with(kw1: "parallel for", kw2: "do", kw3: "end")

#let dp_algo_dag_sequential = algorithm-figure.with(supplement: "Algoritmo")(
  "Tiled Knapsack DP",
  inset: 0.42em,
  {
    import algorithmic: *
    let AddVertex = Call.with("AddVertex")
    Procedure(
      "Costruzione DAG",
      ($n$, $C$, $w$, $v$, $"item_block"$, $"cap_block"$),
      {
        Comment[Inizializzazione]
        Assign[$"nb"$][$floor((n+"item_block"- 1)/ "item_block")$]
        Assign[$"nq"$][$floor((C+ "cap_block")/"cap_block")$]

        Comment[Costruzione del DAG, $"vertex"(b, q) = b dot "nq" + q$]
        For($b <- 1 space "to" space "nb"$, {
          For($q <- 0 space "to" space "nq" - 1$, {
            AddVertex[$(b - 1, q) -> (b, q)$]
            For($"item" space i space in space "blocco b"$, {
              Assign[$"lo"$][$min(q dot "cap_block" - w_i, 0)$]
              Assign[$"hi"$][$max((q + 1) dot "cap_block" - 1 - w_i, C)$]
              For($"column qp" in ("lo", "hi")$, {
                If(
                  $"qp" < "q"$,
                  {
                    AddVertex[$(b, "qp") -> (b, q)$]
                    AddVertex[$(b - 1, "qp") -> (b, q)$]
                  },
                )
              })
            })
          })
        })

        Procedure(
          "Risoluzione DAG",
          ($G$, $C$),
          {
            For($"tile" (b, q) space "in ordine row-major"$, {
              Assign[$"block"$][matrice della tile con $"rows" = "item_block" + 1$]
              If(
                $"b" == 0$,
                {
                  Assign[$"block"(0, c)$][0]
                },
                {
                  For($"ogni colonna" c$, {
                    Assign[$"wp"$][$q dot "cap_block" + c$]
                    Assign[$"block"(0, c)$][$"tile"(b - 1, "wp"/"cap_block")."block"("rows_local", "wp" mod "cap_block")$]
                  })
                },
              )
              For($"item" space a space "dove" space i = b dot "item_block" + a$, {
                For($"ogni colonna" c$, {
                  Assign[$"wp"$][$q dot "cap_block" + c$]
                  Assign[$"v"$][$"block"(a, c)$]
                  If(
                    $"w"_i <= "wp"$,
                    {
                      Assign[$"src"$][$"wp" - "w"_i$]
                      IfElseChain(
                        $"src" >= "lo"$,
                        {
                          Assign[$"candidate"$][$"block"(a, "src" - "lo") + v_i$]
                        },
                        {
                          Assign[$"candidate"$][$"tile"(b, "src"/"cap_block")."block"(a, "src" mod "cap_block") + v_i$]
                        },
                      )
                      Assign[$"v"$][$"max"("v", "candidate")$]
                    },
                  )
                  Assign[$"block"(a + 1, c)$][$v$]
                })
              })
            })
            Assign[$"opt"$][$"tile"("nb" - 1, "nq" - 1)."block"("rows" - 1, "C" - ("nq" - 1) dot "cap_block")$]
          },
        )
        Procedure("Backtrack items", ($"dp"$, $C$), {
          Comment[Ricostruzione degli item]
          Assign[$"items"$][$emptyset$]
          Assign[$"wp"$][$C$]
          For($"i" <- n space "downto" space 1$, {
            If(
              $"dp"(i, "wp") != "dp"(i - 1, "wp")$,
              {
                Assign[$"items"$][$"items" union {i - 1}$]
                Assign[$"wp"$][$"wp" - w[i - 1]$]
              },
            )
          })
          Return[$"items , opt"$]
        })
      },
    )
  },
);

#let KpDp = algorithm-figure.with(supplement: "Algoritmo")("Knapsack DP: parallelizzazione per riga", {
  import algorithmic: *
  Procedure("Knapsack DP", ("weights:[]", "values:[]", "C: int"), {
    Assign[$n$][$"len(weights)"$]
    Assign[$"dp"$][$"array"(n+1, C+1) "con tutte le celle azzerate"$]
    For($i in "(1..n)"$, {
      ParallelFor($w in "(0..C)"$, {
        IfElseChain(
          $"weights"[i-1] <= w$,
          {
            Assign[$"dp[i][w]"$][$"max(dp[i-1][w],dp[i-1][w-weights[i-1]] + values[i-1])"$]
          },
          {
            Assign[$"dp[i][w]"$][$"dp[i-1][w]"$]
          },
        )
      })
    })
  })
})

#let KpDpDag = algorithm-figure.with(supplement: "Algoritmo")(
  "KnapsackDPDAG",
  {
    import algorithmic: *
    let ww = "weights"
    let vv = "values"
    let cc = "capacity"
    let ib = "item_block"
    let cb = "cap_block"
    Procedure("KnapsackDPDAG", ("weights:[]", "values:[]", "capacity", "item_block", "cap_block", "first_touch"), {
      Assign[$n$][#CallInline[$"len"$][$ww$]]
      Assign[$"dp"$][$"DpTable"((n+1) times (cc+1))$]
      Assign[$g$][#CallInline("GenerateDAG", [$ww,cc,ib,cb$])]
      Call[InitializeArena][$"dp", "first_touch"$]
      Comment[I vertici del DAG sono in ordine topologico]
      Assign[$"levels"$][#CallInline("AssignLevels", [$g$])]
      For($l in "(0..len(levels)-1)"$, {
        ParallelFor($v in "levels[l]"$, {
          Call[ComputeTile][$"dp", v, ww, vv$]
        })
      })
      Assign[$"opt"$][$"dp"(n, cc)$]
      Assign[$"items"$][#CallInline("ReconstructItems", [$"dp", ww, vv, cc$])]
      Return[$"items, opt"$]
    })
  },
)

#let KpDpScheduledDag = algorithm-figure.with(supplement: "Algoritmo")(
  "KnapsackDPScheduledDAG",
  {
    import algorithmic: *
    let ww = "weights"
    let vv = "values"
    let cc = "capacity"
    let ib = "item_block"
    let cb = "cap_block"
    Procedure(
      "KnapsackDPScheduledDAG",
      ("weights:[]", "values:[]", "capacity", "item_block", "cap_block", "first_touch"),
      {
        Assign[$n$][#CallInline[$"len"$][$ww$]]
        Assign[$"dp"$][$"DpTable"((n+1) times (cc+1))$]
        Assign[$g$][#CallInline("GenerateDAG", [$ww,cc,ib,cb$])]
        Call[InitializeArena][$"dp", "first_touch"$]

        Comment[Ogni vertice conosce il numero di predecessori non ancora completati]
        For($v in g$, {
          Assign[$"indeg"[v]$][$"in_degree"(v)$]
        })
        Assign[$"remaining"$][$abs(V(g))$]
        Assign[$"ready"$][$"empty queue"$]

        Comment[Accoda in ordine row-major]
        For($v in g$, {
          If($"indeg"[v] = 0$, {
            Call[Push][$"ready", v$]
          })
        })

        Comment[Ogni worker estrae un tile pronto, lo calcola e rilascia i successori]
        ParallelFor($"worker" in "(1..num_threads)"$, {
          While($"remaining" > 0$, {
            Assign[$v$][#CallInline("Pop", [$"ready"$])]
            If($v = "none"$, {
              Call[Yield][]
            })
            If($v != "none"$, {
              Call[ComputeTile][$"dp", v, ww, vv$]
              For($u in "successors"(v)$, {
                Assign[$"indeg"[u]$][$"indeg"[u] - 1$]
                If($"indeg"[u] = 0$, {
                  Call[Push][$"ready", u$]
                })
              })
              Assign[$"remaining"$][$"remaining" - 1$]
            })
          })
        })

        Assign[$"opt"$][$"dp"(n, cc)$]
        Assign[$"items"$][#CallInline("ReconstructItems", [$"dp", ww, vv, cc$])]
        Return[$"items, opt"$]
      },
    )
  },
)

#let AddOverlappingBlocks = algorithm-figure.with(supplement: "Algoritmo")(
  "KnapsackDPDAG.AddOverlappingBlocks",
  inset: (x: 0.2em, y: 0.42em),
  {
    import algorithmic: *
    Procedure("AddOverlappingBlocks", ("tile", "item", "weights:[]", "capacity", "item_block", "cap_block", "preds"), {
      Assign[$"i"$][$"tile.b" dot "item_block" + "item"$]
      Assign[$w_i$][$"weights"[i]$]
      Assign[$"col_start"$][$"tile.col_begin"$]
      Assign[$"col_end"$][$"tile.col_begin" + "tile.width" - 1$]
      Comment[Il primo item locale legge anche lo skip dal blocco superiore]
      IfElseChain(
        $"item" = 0$,
        {
          If($"tile.b" > 0$, {
            Call[AddDependencyRange][$"tile.b" - 1, "col_start", "col_end", "capacity", "cap_block", "preds"$]
            Call[AddDependencyRange][$"tile.b" - 1, "col_start" - w_i, "col_end" - w_i, "capacity", "cap_block", "preds"$]
          })
        },
        {
          Call[AddDependencyRange][$"tile.b", "col_start" - w_i, "col_start" - 1, "capacity", "cap_block", "preds"$]
        },
      )
    })

    Procedure("AddDependencyRange", ("block", "lo", "hi", "capacity", "cap_block", "preds"), {
      Assign[$"lo"$][$max("lo", 0)$]
      Assign[$"hi"$][$min("hi", "capacity")$]
      If($"lo" <= "hi"$, {
        For($"qp" in ("lo" div "cap_block" .. "hi" div "cap_block")$, {
          Call[Append][$"preds", "tile"("block", "qp")."id"$]
        })
      })
    })
  },
)

#let GenerateDAG = algorithm-figure.with(supplement: "Algoritmo")(
  "KnapsackDPDAG.GenerateDAG",
  inset: (x: 0.2em, y: 0.42em),
  {
    import algorithmic: *
    let AddEdge = Call.with("AddEdge")
    let ww = "weights"
    let cc = "capacity"
    let ib = "item_block"
    let cb = "cap_block"
    Line[#strong[struct] GraphTile = (b: indice blocco item, q: indice blocco capacità, row_begin, col_begin, stride, rows, width, id)]
    Procedure("GenerateDAG", ("weights:[]", "capacity", "item_block", "cap_block"), {
      Assign[$n$][$"len(weights)"$]
      Assign[$"nb"$][$ceil(n/"item_block")$]
      Assign[$"nq"$][$ceil(("capacity"+1)/"cap_block")$]
      Assign[$g$][$"Graph"("nb" dot "nq")$]

      Comment[Fase 1: vertici e geometria dei tile in ordine row-major]
      For($b in "(0..nb-1)"$, {
        Assign[$"i_start"$][$b dot "item_block"$]
        Assign[$"rows"$][$min((b+1) dot "item_block", n) - "i_start"$]
        For($q in "(0..nq-1)"$, {
          Assign[$"lo"$][$q dot "cap_block"$]
          Assign[$"width"$][$min("cap_block", "capacity" + 1 - "lo")$]
          Assign[$v$][$b dot "nq" + q$]
          Assign[$g[v]$][$"GraphTile"(b, q, "i_start" + 1, "lo", "capacity" + 1, "rows", "width", v)$]
        })
      })

      Comment[Fase 2: archi in ordine row-major]
      For($b in "(0..nb-1)"$, {
        For($q in "(0..nq-1)"$, {
          Assign[$"tile"$][$g[b dot "nq" + q]$]
          Assign[$"preds"$][$emptyset$]
          For($a in "(0..tile.rows-1)"$, {
            Call[AddOverlappingBlocks][$"tile", a, ww, cc, ib, cb, "preds"$]
          })
          Call[Sort][$"preds"$]
          Call[Unique][$"preds"$]
          For($"src" in "preds"$, {
            AddEdge[$"src" arrow "tile.id"$]
          })
        })
      })
      Return[$g$]
    })
  },
)

#let AssignLevels = algorithm-figure.with(supplement: "Algoritmo")(
  "KnapsackDPDAG.AssignLevels",
  inset: (x: 0.2em, y: 0.42em),
  {
    import algorithmic: *
    Procedure("KnapsackDPDAG.AssignLevels", "g", {
      Assign[$V$][$abs(V(g))$]
      Assign[$"level"$][$"array"(V, 0)$]
      Assign[$L_"max"$][0]
      Comment[Row-major: quando si visita v, i predecessori hanno già un livello]
      For($v in "(0..V-1)"$, {
        For($u in "Pred"(v)$, {
          Assign[$"level"[v]$][$max("level"[v], "level"[u] + 1)$]
        })
        Assign[$L_"max"$][$max(L_"max", "level"[v])$]
      })
      Assign[$"levels"$][$"array"(L_"max" + 1, emptyset)$]
      For($v in "(0..V-1)"$, {
        Call[Append][$"levels"["level"[v]], v$]
      })
      Return[$"levels"$]
    })
  },
)

#let ComputeTile = algorithm-figure.with(supplement: "Algoritmo")(
  "KnapsackDPDAG.ComputeTile",
  inset: (x: 0.2em, y: 0.42em),
  {
    import algorithmic: *
    Procedure("KnapsackDPDAG.ComputeTile", ("dp", "tile", "weights:[]", "values:[]"), {
      Comment[La dp passata per parametro è un riferimento all'area di memoria che la contiene]
      For($a in "(0..tile.rows-1)"$, {
        Assign[$r$][$"tile.row_begin" + a$]
        Assign[$w_i$][$"weights"[r-1]$]
        Assign[$v_i$][$"values"[r-1]$]
        Assign[$"c_fit"$][$max(min(w_i - "tile.col_begin", "tile.width"), 0)$]

        Comment[Copia la riga precedente dove l'item non entra nella capacità]
        For($c in "(0..c_fit-1)"$, {
          Assign[$w$][$"tile.col_begin" + c$]
          Assign[$"dp"(r,w)$][$"dp"(r-1,w)$]
        })

        Assign[$"n_take"$][$"tile.width" - "c_fit"$]
        Comment[Applica il caso take leggendo la riga precedente globale dell'arena]
        For($k in "(0..n_take-1)"$, {
          Assign[$c$][$"c_fit" + k$]
          Assign[$w$][$"tile.col_begin" + c$]
          Assign[$"take"$][$"dp"(r-1, w - w_i) + v_i$]
          Assign[$"dp"(r,w)$][$max("dp"(r-1,w), "take")$]
        })
      })
    })
  },
)


