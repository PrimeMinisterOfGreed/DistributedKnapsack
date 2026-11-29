#import "../functions/preamble.typ": *
#import "kp_dp_algo.typ": *

#show: style-algorithm
= DP basata su DAG

Un modello alternativo rappresenta la DP con un DAG. Dalla ricorrenza $"Dp"_i(w)=max("Dp"_(i-1)(w), "Dp"_(i-1)(w-w_i)+v_i)$, lo stato $(i,w)$ dipende da $(i-1,w)$ e, quando ammissibile, da $(i-1,w-w_i)$. A granularità di cella, dato l'insieme $C$ dei nodi completati, $"Ready"(C)={v in.not C : "Pred"(v) subset.eq C}$ contiene i nodi i cui predecessori sono già stati calcolati; questa frontiera dinamica riproduce le righe della soluzione classica.

Per aumentare la granularità si raggruppano righe e capacità in tile. Dati due tile distinti $A$ e $B$, si aggiunge $A arrow B$ se $"Pred"(B) inter A eq.not emptyset$, con $"Pred"(B)=union_(x in B) "Pred"(x)$. Il livello è una proprietà statica del vertice: $L(v)=0$ se non ha predecessori e $L(v)=1+max_(p in "Pred"(v))L(p)$ altrimenti. Nell'implementazione, i tile dello stesso livello formano una frontiera di esecuzione e possono essere calcolati in parallelo.

La rappresentazione delle dipendenze dello 0/1 Knapsack mediante DAG è discussa anche nel framework DPX10, che opera a granularità di cella schedulando dinamicamente le celle durante l'esecuzione; l'implementazione qui presentata adotta invece tile bidimensionali e una schedulazione OpenMP basata su livelli statici @dpx10.


#KpDpDag

L'algoritmo costruisce il grafo, assegna i livelli ed esegue in sequenza le frontiere corrispondenti. I vertici si suppongono in ordine topologico; nella costruzione seguente questa proprietà discende dall'inserimento row-major.


#GenerateDAG

Per il caso skip si legge $"DP"[i-1][w]$; il caso take legge $"DP"[i-1][w-w_i]$ quando l'indice è valido. Per un tile sull'intervallo $[c,c+g)$, le capacità lette dal caso take sono quindi $[c-w_i,c+g-w_i)$, troncate a $[0,C]$; gli intervalli vuoti non generano archi. `AddEdgesFromDependencyRanges` collega ogni tile predecessore che interseca questi intervalli, oltre al tile superiore del caso skip. Poiché i predecessori si trovano sopra oppure a sinistra, hanno descrittore row-major inferiore: non serve un ordinamento topologico esplicito.

#AssignLevels

L'assegnamento dei livelli applica la ricorrenza definita sopra, sfruttando il fatto che ogni predecessore è già stato visitato.

#ComputeTile

#ComputeTileSubroutines

I tile $(b,q)$ e le capacità $w=0 dots C$ usano indici da zero, gli oggetti $i=1 dots n$ da uno. `compute_tile` non materializza un blocco per tile: `TileRef` indica la prima riga e colonna globali, lo stride e le dimensioni del tile. Per ogni oggetto locale, la riga precedente è già completa nell'arena; la routine copia il prefisso in cui l'oggetto non entra e applica il caso take leggendo la stessa riga globale. La riga letta è unica e le tile a sinistra hanno già scritto le colonne necessarie grazie agli archi same-row.

== Implementazione

I tile sono vertici di un `boost::adjacency_list` bidirezionale. `NodeData` descrive il tile tramite un `TileRef` verso l'arena DP. I parametri `item_block` e `cap_block` definiscono una griglia di $n_b = ceil(n\/"item"_b)$ per $n_q = ceil((C+1)\/"cap"_b)$ tile, con descrittore row-major $b dot n_q + q$. L'arena è una matrice Eigen row-major `(n+1) x (C+1)`; `dep_ranges` memorizza gli intervalli usati per costruire gli archi.

#figure(
  caption: "Implementazione DAG: strutture dati del grafo",
  kind: "listing",
  sourcecode[
    ```cpp
    using DpTable = Eigen::Matrix<int, Eigen::Dynamic, Eigen::Dynamic, Eigen::RowMajor>;

    struct TileRef
    {
        int row_begin; // prima riga DP scritta dal tile
        int col_begin; // prima colonna di capacità del tile
        int stride;    // capacità + 1
        int rows;      // item locali
        int width;     // colonne di capacità
    };

    struct NodeData
    {
        int b, q;          // coordinate del tile nella griglia
        int level;         // livello usato per formare la frontiera di esecuzione
        int lo, hi;        // intervallo di capacità posseduto
        TileRef tile;      // riferimento all'arena DP
        std::vector<std::pair<int, int>> dep_ranges; // dipendenza per item locale
    };

    using Graph = boost::adjacency_list<boost::vecS, boost::vecS, boost::bidirectionalS,
        boost::property<boost::vertex_index_t, int, NodeData>>;
    ```
  ],
)



Nell'implementazione, `compute_levels` esegue un solo passaggio sui vertici e `solve_dag` raggruppa i tile per livello, eseguendo i livelli in sequenza e parallelizzando ciascuna frontiera.

#figure(
  caption: "Implementazione DAG: esecuzione per livelli",
  kind: "listing",
  sourcecode[
    ```cpp
    compute_levels(g); 
    int max_level = 0;
    for (int b = 0; b < nb; ++b)
        for (int q = 0; q < nq; ++q)
            max_level = std::max(max_level, g[b * nq + q].level);

    std::vector<std::vector<int>> by_level(max_level + 1);
    for (int b = 0; b < nb; ++b)
        for (int q = 0; q < nq; ++q)
            by_level[g[b * nq + q].level].push_back(b * nq + q);

    for (int L = 0; L <= max_level; ++L)
    {
        const std::vector<int> &tiles = by_level[L];
        // il calcolo sul livello successivo deve avvenire solo quando concluso quello corrente
        #pragma omp parallel for
        for (std::size_t t = 0; t < tiles.size(); ++t)
            compute_tile(g, tiles[t], weights, values, item_block, cap_block);
    }
    ```
  ],
)

La barriera implicita a fine `parallel for` completa il livello $L$ prima dell'avvio del livello $L+1$: ogni tile trova quindi completati tutti i predecessori appartenenti ai livelli precedenti. Il valore ottimo si legge infine in `dp(n, capacity)`.

Il calcolo di un singolo tile (`compute_tile`) applica la ricorrenza classica alla porzione di riga del tile. Per ogni item locale, `r = tile.row_begin + a` è la riga globale scritta e `r - 1` quella letta; le colonne sono `tile.col_begin + c`. Il prefisso in cui l'item non entra copia la riga precedente; nel resto della larghezza il caso take legge `dp(r - 1, w - w_i)` direttamente dalla riga globale. Non esiste un ramo separato per la sorgente in un tile a sinistra: la riga precedente è unica e completa, mentre gli archi same-row garantiscono che le tile a sinistra abbiano già scritto le colonne necessarie. L'estremo `c_fit` separa i due intervalli e si calcola una volta per riga.

La funzione di alto livello `knapsackdpdag` incolla le fasi: costruzione del grafo, inizializzazione dell'arena (`first_touch`), risoluzione, ricostruzione della soluzione e al termine registra in `DAGStats` il numero di tile ($n_b dot n_q$), di archi e di livelli, insieme alla larghezza dei livelli (tile per livello, riassunta con media, mediana, minimo e massimo): sono le statistiche riportate in @tab:dag-frontiers nella sezione dei risultati.

== Risultati

=== Esecuzione dell'esperimento

Le misure condividono l'ambiente del capitolo precedente: nodo ARM Neoverse-N1 del cluster mercurio e `kpbench` compilato con GCC 14.2.0 in preset Release. La campagna arena ha eseguito 3 ripetizioni per configurazione e 21 sui punti chiave; il confronto con il classic usa la campagna first-touch corrente. Il confronto del solo calcolo usa `compute`, mentre il wall time include anche la costruzione del grafo e la gestione dell'arena. Poiché le dipendenze derivano dai pesi, un'estensione potrebbe riutilizzare il grafo al variare dei soli profitti; questa possibilità non è stata misurata.

=== Scalabilità



#figure(
  image("../images/perf_kpdpdag_speedup_vs_n.png", width: 100%),
  caption: [Speedup di `compute` (a sinistra) e del wall time (a destra) del solver DAG arena al variare dei thread per $n=1000$ e $n=5000$ (capacità $10^6$, geometria $(25,10^4)$, modalità `prefault`, mediana di 3 ripetizioni).],
) <fig:dag-speedup>

La @tab:dag-campaigns riassume la configurazione della campagna di @fig:dag-speedup.

#figure(
  table(
    columns: 5,
    [$n$], [$C$], [$W_"max"$], [$"item"_b$ × $"cap"_b$], [thread (ripetizioni)],
    [1000], [$10^6$], [10], [(25, 10⁴)], [1, 8, 32 (3); 32 (21)],
    [5000], [$10^6$], [10], [(25, 10⁴)], [1, 8, 32 (3); 1, 32 (21)],
  ),
  caption: [Configurazioni della campagna arena di @fig:dag-speedup; geometria fissata e modalità `prefault`, mediana di 3 ripetizioni.],
) <tab:dag-campaigns>

La campagna riassunta in @tab:dag-campaigns copre $n=1000$ e $n=5000$ con geometria fissata. Lo speedup di `compute` a 32 thread è circa $6.6$ a $n=1000$ e $7.0$ a $n=5000$; quello del wall time è circa $4.1$ e $4.2$. Il wall time resta limitato da `graph_build`, `first_touch` e `teardown`; la @fig:dag-arena-ab e la @tab:dag-arena-vs-classic mostrano il confronto con il classic, mentre la @fig:dag-block-grid dettaglia le fasi per geometria.

#figure(
  table(
    columns: 8,
    [$n$], [$"item"_b$], [$"cap"_b$], [tile], [livelli], [$"min"$], [$"mediana"$], [$"media"\/"max"$],
    [1000], [10], [$10^4$], [10100], [200], [1], [48.9], [50.5 \/ 100],
    [1000], [25], [$10^4$], [4040], [140], [1], [34.7], [28.9 \/ 40],
    [5000], [10], [$10^3$], [500500], [1500], [1], [368.4], [333.7 \/ 500],
    [5000], [10], [$10^4$], [50500], [600], [1], [97.9], [84.2 \/ 101],
    [5000], [25], [$10^3$], [200200], [1200], [1], [193.9], [166.8 \/ 200],
    [5000], [25], [$10^4$], [20200], [300], [1], [74.6], [67.3 \/ 101],
  ),
  caption: [Statistiche dei livelli per le geometrie della campagna arena (larghezza = tile per livello).],
) <tab:dag-frontiers>

Le statistiche di @tab:dag-frontiers mostrano che la geometria dei tile modifica la larghezza dei livelli e quindi il parallelismo disponibile. L'inserimento row-major garantisce l'ordine topologico; nelle configurazioni analizzate, le frontiere sono disposte lungo anti-diagonali. I valori riportati sono quelli misurati per ciascuna configurazione.

Per interpretare il parallelismo disponibile si possono definire work e span. Sia $G=(V,E)$ il DAG e $c(v)$ il costo del tile $v$: il work è il costo complessivo, mentre lo span è il costo del cammino critico:

$ W = sum_(v in V) c(v), quad S = max_(P "cammino in" G) sum_(v in P) c(v). $

Ipotizzando che tutti i tile abbiano lo stesso costo, allora $W/S_"levels" = abs(V)/L$, dove $L$ è il numero di livelli: il parallelismo medio coinciderebbe quindi con la larghezza media riportata in tabella. Per esempio, a $n=5000$, con `item_block=25` e `cap_block=10^4`, si ottiene $20200/300 approx 67.3$. Tuttavia questa è un approssimazione, un modello più preciso richiederebbe una stima più accurata del costo di ogni span.



#figure(
  table(
    columns: 6,
    [thread], [wall time (ms)], [`graph_build` (ms)], [`first_touch` (ms)], [`compute` (ms)], [`teardown` (ms)],
    [1], [2182], [40], [848], [1232], [60],
    [8], [605], [40], [253], [249], [60],
    [32], [516], [39], [238], [176], [61],
  ),
  caption: [Fasi del solver DAG arena a $n=5000$, capacità $10^6$, geometria $(25,10^4)$, modalità `prefault` (mediana delle ripetizioni).],
) <tab:dag-phases>


Il solver registra separatamente la costruzione del DAG nella fase `graph_build`, i cui tempi nella configurazione analizzata sono riportati in @tab:dag-phases. Tali misure non sono sufficienti a ricavare una legge di crescita del costo rispetto al solo numero di tile. Poiché grafo e dipendenze sono costruiti a partire dai pesi degli oggetti, una possibile estensione futura è il riutilizzo del grafo quando vengono modificati soltanto i profitti, lasciando invariati i pesi: questa eventualità riguarda una diversa gestione del solver e non è stata misurata nella campagna presentata.

@tab:dag-phases mostra che a 32 thread `first_touch` (0.24 s), `compute` (0.18 s) e `teardown` (0.06 s) sono confrontabili, mentre `graph_build` resta circa 0.04 s. A 8 thread il wall scende a 0.60 s e a 1 thread a 2.18 s; in seriale `compute` (1.23 s) e `first_touch` (0.85 s) dominano il wall. La fase `first_touch` resta quindi una componente rilevante anche con l'arena; il suo costo non include l'azzeramento dell'intera tabella.

=== Arena DP condivisa

L'implementazione corrente usa un'unica tabella DP `(n+1) x (C+1)` row-major, dello stesso tipo del solver classico. Ogni vertice del grafo contiene soltanto un `TileRef` con offset di riga e colonna, stride, numero di righe e larghezza del tile; `compute_tile` scrive direttamente nelle righe globali e legge la riga precedente completa. Non ci sono blocchi di memoria per-tile né copie della riga di confine.

Gli archi, i `dep_ranges`, `compute_levels` e il ciclo per livelli restano quelli descritti nella sezione precedente: l'arena cambia solo la memoria su cui lavorano i tile. La prima inizializzazione usa la stessa funzione del solver classico: il default è `prefault`, che azzera la riga 0 e tocca una pagina per volta; `full` e `row0` restano disponibili per il confronto tra modalità di inizializzazione.

#figure(
  image("../images/kpdpdag_arena_ab.png", width: 100%),
  caption: [Confronto fra DAG arena e classic corrente a $n=5000$, capacità $10^6$, $W_"max"=10$, geometria $(25,10^4)$. A sinistra: speedup del wall time rispetto a 1 thread; a destra: ripartizione delle fasi a 32 thread (per il classic `graph_build` e `teardown` non si applicano e il residuo è in `other`). Per l'arena la modalità `full` è inclusa solo come confronto tra modalità di inizializzazione; il default è `prefault`.],
) <fig:dag-arena-ab>

#figure(
  table(
    columns: 8,
    [thread], [wall arena (s)], [wall classic (s)], [classic/arena], [`first_touch` arena (s)], [`first_touch` classic (s)], [`compute` arena (s)], [`compute` classic (s)],
    [1], [2.18], [2.43], [1.11], [0.85], [0.85], [1.23], [1.53],
    [8], [0.60], [0.56], [0.93], [0.25], [0.26], [0.25], [0.25],
    [32], [0.52], [0.46], [0.89], [0.24], [0.24], [0.18], [0.16],
  ),
  caption: [Confronto corrente fra DAG arena e classic a $n=5000$, capacità $10^6$, geometria $(25,10^4)$, modalità `prefault` (mediana delle ripetizioni). Il rapporto è wall classic / wall arena.],
) <tab:dag-arena-vs-classic>

A 32 thread il wall time dell'arena è 0.52 s contro 0.46 s del classic; `first_touch` è circa 0.24 s in entrambi e `compute` 0.18 s contro 0.16 s. A 1 thread l'arena è più veloce (2.18 s contro 2.43 s) e il `compute` scende a 1.23 s contro 1.53 s; a 8 thread i due solver sono sostanzialmente equivalenti sul wall (0.60 s contro 0.56 s). L'arena è quindi più efficiente in seriale e leggermente più lenta a 32 thread, dove `graph_build` e `teardown` aggiungono circa 0.10 s.

La modalità `full` dell'arena zeroizza l'intera tabella con la partizione del solver classico e, a 32 thread, richiede 3.07 s; è inclusa solo come confronto tra modalità di inizializzazione, mentre `prefault` è il default. La modalità `row0` sposta i page fault in `compute` (0.73 s a 32 thread) e non migliora il wall rispetto a `prefault` (0.83 s contro 0.52 s). Sulle quattro geometrie il wall dell'arena varia fra 0.52 e 1.46 s; `first_touch` resta fra 0.24 e 0.30 s, `compute` fra 0.18 e 0.29 s e `teardown` fra 0.06 e 0.13 s. A `cap_block` piccolo ($10^3$) il maggior numero di tile rende `graph_build` e `compute` più costosi.






=== La granularità dei tile

#figure(
  image("../images/perf_kpdpdag_block_grid.png", width: 100%),
  caption: [Effetto di `item_block` e `cap_block` sull'arena a $n=5000$, capacità $10^6$, 32 thread, modalità `prefault`. Pannelli: wall time, `graph_build`, `first_touch`, `compute`, `teardown` e altro (mediana di 3 ripetizioni).],
) <fig:dag-block-grid>

La @fig:dag-block-grid mostra l'effetto della geometria dei tile sull'arena a $n=5000$ e 32 thread. Con `cap_block=10^3` il maggior numero di tile rende `graph_build` ($0.38$–$0.67$ s) e `compute` ($0.27$–$0.29$ s) più costosi; con `cap_block=10^4` `graph_build` scende a $0.04$–$0.07$ s e il wall a $0.52$–$0.56$ s. `first_touch` resta fra $0.24$ e $0.30$ s e `teardown` fra $0.06$ e $0.13$ s. Il wall minimo si ottiene a $(25,10^4)$ con 0.516 s, dove anche `compute` è minimo (0.176 s). Non sono stati raccolti contatori hardware per l'arena; la figura riporta solo tempi.

== Confronto fra le implementazioni classica e DAG

#figure(
  image("../images/perf_big_crossover.png", width: 100%),
  caption: [Tempi di `compute` $T_"plain"\/T_"dag"$ a capacità $10^6$ per il DAG arena ($>1$: DAG più veloce).],
) <fig:kpdp-perf-crossover>

#figure(
  image("../images/perf_big_crossover_wall.png", width: 100%),
  caption: [Wall time $T_"plain"\/T_"dag"$ a capacità $10^6$ per il DAG arena ($>1$: DAG più veloce).],
) <fig:dag-crossover-wall>

In @fig:kpdp-perf-crossover, a $n=1000$ e $n=5000$ il rapporto classic/DAG è $1.26$\/$1.24$ a 1 thread, $1.00$ a 8 thread e $0.90$\/$0.92$ a 32 thread: il DAG arena è più veloce in seriale, mentre il classic recupera in parallelo. Sul wall time, @fig:dag-crossover-wall mostra $1.13$\/$1.11$ a 1 thread, $0.92$\/$0.93$ a 8 thread e $0.88$\/$0.89$ a 32 thread. I dati sono quelli della campagna arena corrente.
