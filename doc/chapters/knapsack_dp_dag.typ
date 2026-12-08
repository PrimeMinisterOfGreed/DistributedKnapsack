#import "../functions/preamble.typ": *
#import "kp_dp_algo.typ": *

#show: style-algorithm
= DP basata su DAG

Un modello alternativo rappresenta la DP con un DAG. Dalla ricorrenza $"Dp"_i(w)=max("Dp"_(i-1)(w), "Dp"_(i-1)(w-w_i)+v_i)$, lo stato $(i,w)$ dipende da $(i-1,w)$ e, quando ammissibile, da $(i-1,w-w_i)$. A granularità di cella, dato l'insieme $C$ dei nodi completati, $"Ready"(C)={v in.not C : "Pred"(v) subset.eq C}$ contiene i nodi i cui predecessori sono già stati calcolati; questa frontiera dinamica riproduce le righe della soluzione classica.

Per aumentare la granularità si raggruppano righe e capacità in tile. Dati due tile distinti $A$ e $B$, si aggiunge $A arrow B$ se $"Pred"(B) inter A eq.not emptyset$, con $"Pred"(B)=union_(x in B) "Pred"(x)$. Il livello è una proprietà statica del vertice: $L(v)=0$ se non ha predecessori e $L(v)=1+max_(p in "Pred"(v))L(p)$ altrimenti. Nell'implementazione, i tile dello stesso livello formano una frontiera di esecuzione e possono essere calcolati in parallelo.

La rappresentazione delle dipendenze dello 0/1 Knapsack mediante DAG è discussa anche nel framework DPX10, che opera a granularità di cella schedulando dinamicamente le celle durante l'esecuzione; l'implementazione qui presentata adotta invece tile bidimensionali @dpx10.

=== Generazione del grafo

La generazione del grafo comporta sostanzialmente la formalizzazione del modello precedente:

#GenerateDAG

Questa procedura divide la tabella in $n_b dot n_q$ blocchi diversi (dato da item_block e cap_block), ognuno con indice riga *b* e indice colonna *q*. Per ogni $b,q$ si procede a creare una struttura $"GraphTile"$ allocata sul grafo in posizione $(b,q)$. Successivamente `AddOverlappingBlocks` calcola a ritroso gli intervalli di destinazione delle dipendenze, che sarà un blocco a sinistra nella DP se $b>0$ oppure un blocco della riga precedente a meno di non essere il blocco radice: cioè quello in alto a sinistra della tabella.
Ogni blocco avrà tante dipendenze quanti sono gli item raggruppati in essi, per cui è possibile che si generino delle dipendenze duplicate, per questo motivo per ogni blocco i predecessori vengono ordinati e prese solo le istanze uniche; quest' ultimo passaggio non è strettamente necessario, ma consigliato, perchè a seconda dell'implementazione del grafo potrebbero essere possibili archi duplicati e non sono necessari in questa procedura. Aspetto importante di questa procedura è che la costruzione avviene in ordine topologico, per cui vengono inseriti prima i nodi sorgenti e poi i relativi successori, condizione che verrà usata nelle sezioni successive che impongono un certo ordine a questi tile.

#AddOverlappingBlocks

A questo punto ogni tile è stato inserito nel suo vertice corrispondente, per calcolare singolarmente un tile si può usare questa procedura

#ComputeTile

Che semplicemente applica la ricorrenza sulla tabella usando le informazioni dentro alla struttura dati tile, che sarà una GraphTile. Ora si sono definiti: come costruire i vertici del grafo; come costruire le dipendenze e quindi i vertici e come calcolare per ogni tile la ricorrenza. Il pezzo che manca è l'ordine di esecuzione ed è il cuore sperimentale delle prossime due sezioni.
=== Level View DAG

Questo metodo ordina i tile del grafo in livelli, ogni livello è una frontiera di esecuzione parallelizzabile del grafo e come nel caso classico i livelli vengono iterati da thread paralleli che si fermano fino a che tutti non hanno completato il calcolo sul livello.

#KpDpDag<algo:DPDAG>

L'algoritmo presentato usa le procedure precedenti per costruire il grafo e assegnare i livelli ad ogni tile. La procedura `InitializeArena` è la stessa del caso DP e prende con se tutti gli aspetti, incluso il metodo `first_touch` discusso nella sezione sulla memoria.


Per assegnare i livelli si può procedere come segue
#AssignLevels

Si itera su ogni vertice e gli si assegna il livello prendendo il massimo tra il livello corrente del vertice e quello di tutti i predecessori + 1. Qui entra in gioco la proprietà di ordinamento garantita dal grafo: grazie al fatto che i vertici sono in ordine topologico la visita per vertice avverrà senz'altro in quell'ordine e quindi l'assegnamento dei livelli avverrà dai sorgenti ai successori. A questo punto si potrà procedere al calcolo parallelo come indicato nella riga 9 di @algo:DPDAG

=== Scheduled Path DAG
Invece di una vista statica come nel caso a livelli si può adottare un modello a scheduling dinamico.
#KpDpScheduledDag
Per ogni vertice si tiene un contatore con i predecessori completati `indeg[v]`, se questo contatore è 0 allora il vertice non ha predecessori ed è una sorgente e viene messo immediatamente nella coda di ready, per questo algoritmo ci si aspetta che solo il tile in alto a sinistra sia una sorgente mentre tutti gli altri sono successori di qualche vertice. Successivamente, in parallelo, ogni worker estrae un nodo dalla coda di ready, lo processa e aggiunge tutti i suoi successori alla coda di ready e così via finchè i vertici nel grafo non sono stati tutti processati.
== Implementazione

La struttura della tabella è la medesima del capitolo classico, per cui non verrà ridiscussa. Meritano  invece attenzione l'implementazione del grafo, della visione per livelli e dello scheduler.

=== Il Grafo
Il grafo è un wrapper di una adjacency-list bidirezionale di boost, algoritmicamente sarebbe sufficiente avere una sola direzione; tuttavia usare una lista bidirezionale accelera un pò il computo perchè si possono osservare direttamente gli archi entranti in un certo vertice, cosa che verrà comoda durante la discussione dell'implementazione dello scheduler.

#figure(
  caption: "Implementazione DAG: dichiarazione della classe `DAG`",
  kind: "listing",
  supplement: [Listato],
  sourcecode[
    ```cpp
    using Graph = boost::adjacency_list<
        boost::vecS, boost::vecS, boost::bidirectionalS,
        boost::property<boost::vertex_index_t, int, GraphTile>>;

    struct DAG
    {
      private:
        int item_block = 0, cap_block = 0, capacity = 0, n = 0, nb = 0, nq = 0;
        std::span<const int> weights;
        std::span<const int> values;
        DpTable &dp;
        Graph g;

        void add_overlapping_blocks(const GraphTile &tile, std::size_t item,
                                    std::vector<int> &preds) const;

      public:
        DAG(std::span<const int> weights, std::span<const int> values, DpTable &dp,
            int capacity, int item_block, int cap_block);

        DAG &generate_vertexes();
        DAG &find_dependencies();

        GraphTile &get_tile(int b, int q);
        const GraphTile &get_tile(int b, int q) const;

        DpTable &dp_table() const;
        int capacity_value() const;
        std::span<const int> weights_view() const;
        std::span<const int> values_view() const;

        Graph &graph();
        const Graph &graph() const;

        DAGLevelView as_levels();
        Graph release_graph();
    };
    ```
  ],
)

Dentro al grafo, un tile è descritto come

#figure(
  caption: "Implementazione DAG: dichiarazione della classe `GraphTile`",
  kind: "listing",
  supplement: [Listato],
  sourcecode[
    ```cpp
    struct GraphTile
    {
      private:
        bool _claimed{false};

      public:
        int b = 0;
        int q = 0;
        int row_begin = 0;
        int col_begin = 0;
        int stride = 0;
        int rows = 0;
        int width = 0;
        int id = -1;

        GraphTile() = default;
        GraphTile(int b, int q, int row_begin, int col_begin, int stride,
                  int rows_local, int width, int id);

        int col_start() const;
        int col_end() const;

        bool compute(const DAG &dag);
    };
    ```
  ],
)

Ogni tile è quindi un descrittore dell'operazione di calcolo, il campo `_claimed` è usato come guardia di idempotenza e fa si che, se compute viene chiamato due volte, la seconda volta ritornerà `false` perchè il calcolo è già stato effettuato. Compute implementa la solita ricorrenza già descritta nel capitolo classico.

#figure(
  caption: "Implementazione DAG: `GraphTile::compute`",
  kind: "listing",
  supplement: [Listato],
  sourcecode[
    ```cpp
    bool GraphTile::compute(const DAG &dag)
    {
        bool claimed = false;
        if (!std::atomic_ref<bool>(_claimed).compare_exchange_strong(
                claimed, true, std::memory_order_acq_rel))
            return false;

        DpTable &dp = dag.dp_table();
        const auto weights = dag.weights_view();
        const auto values = dag.values_view();

        // p/q sono già spostati sulla prima colonna del tile: indicizzarli
        // con l'offset locale c consente a -O3 di vettorizzare entrambi i loop.
        for (int a = 0; a < rows; ++a)
        {
            const int i = row_begin + a; // riga DP scritta; item i - 1
            const int wi = weights[i - 1];
            const int pi = values[i - 1];
            const int *p = dp.row(i - 1).data() + col_begin;
            int *q = dp.row(i).data() + col_begin;
            const int c_fit = std::clamp(wi - col_begin, 0, width);

            for (int c = 0; c < c_fit; ++c)
                q[c] = p[c];

            const int n_take = width - c_fit;
            for (int k = 0; k < n_take; ++k)
            {
                const int c = c_fit + k;
                q[c] = std::max(p[c], p[c - wi] + pi);
            }
        }

        return true;
    }
    ```
  ],
)

=== Level View

La level view è una struttura dati che ordina i vertici in frontiere eseguibili parallelamente dette livelli.

#figure(
  caption: "Implementazione DAG: dichiarazione di `DAGLevelView`",
  kind: "listing",
  supplement: [Listato],
  sourcecode[
    ```cpp
    struct DAGLevelView
    {
        DAG &dag;
        std::vector<std::vector<std::reference_wrapper<GraphTile>>> levels;
        DAGLevelViewStats stats;

        explicit DAGLevelView(DAG &dag) : dag(dag) {}

        const DAGLevelViewStats &get_dag_stats() const;
        KnapsackSolution compute() const;
    };
    ```
  ],
)

Questa struttura viene costruita dal DAG stesso tramite il metodo as_levels

#figure(
  caption: "Implementazione DAG: `DAG::as_levels`",
  kind: "listing",
  supplement: [Listato],
  sourcecode[
    ```cpp
    DAGLevelView DAG::as_levels()
    {
        DAGLevelView view(*this);

        const std::size_t V = boost::num_vertices(g);
        if (V == 0)
            return view;

        std::vector<int> level(V, 0);
        int max_level = 0;
        for (std::size_t v = 0; v < V; ++v)
        {
            for (auto e : boost::make_iterator_range(boost::in_edges(v, g)))
            {
                const auto u = boost::source(e, g);
                level[v] = std::max(level[v], level[u] + 1);
            }
            max_level = std::max(max_level, level[v]);
        }

        view.levels.resize(static_cast<std::size_t>(max_level) + 1);
        for (std::size_t v = 0; v < V; ++v)
            view.levels[static_cast<std::size_t>(level[v])].push_back(std::ref(g[v]));

        view.stats.tiles = static_cast<int>(V);
        view.stats.edges = static_cast<int>(boost::num_edges(g));
        view.stats.levels = static_cast<int>(view.levels.size());
        for (const auto &level_tiles : view.levels)
            view.stats.frontier(level_tiles.size());

        return view;
    }
    ```
  ],
)

In cui si applica la funzione `AssignLevels` vista nello pseudocodice, il metodo compute lancia semplicemente in parallelo i worker che eseguiranno livello per livello il metodo `compute` dei `GraphTile`.

=== Scheduler
Come accennato nello pseudocodice lo scheduler si compone di una coda di ready, in cui vengono messi i vertici pronti alla computazione.

#figure(
  caption: "Implementazione DAG: scheduler",
  kind: "listing",
  supplement: [Listato],
  sourcecode[
    ```cpp
    struct PathScheduler
    {
        DAG &dag;
        Graph &g;
        std::vector<std::atomic<int>> indeg;
        boost::lockfree::queue<int> ready;
        std::atomic<int> remaining;

        explicit PathScheduler(DAG &dag)
            : dag(dag), g(dag.graph()), indeg(boost::num_vertices(g)),
              ready(static_cast<std::size_t>(boost::num_vertices(g))),
              remaining(static_cast<int>(boost::num_vertices(g)))
        {
            for (std::size_t v = 0; v < indeg.size(); ++v)
                indeg[v].store(static_cast<int>(boost::in_degree(v, g)),
                               std::memory_order_relaxed);
        }

        void push(int v)
        {
            ready.push(v);
        }

        int pop()
        {
            int v = -1;
            if (!ready.pop(v))
                return -1;
            return v;
        }
    };
    ```
  ],
)

Lo scheduler, quando viene instanziato, memorizza in un vettore di `atomic` il numero di archi entranti in ogni vertice; questo vettore serve per sapere quanti predecessori rimangono da calcolare per ciascun vertice e verrà usato da tutti i worker.

#figure(
  caption: "Implementazione DAG: `worker`",
  kind: "listing",
  supplement: [Listato],
  sourcecode[
    ```cpp
    void worker(PathScheduler &scheduler)
    {
        DAG &dag = scheduler.dag;
        Graph &g = scheduler.g;

        while (true)
        {
            if (scheduler.remaining.load(std::memory_order_acquire) == 0)
                break; // ogni tile è stato calcolato

            const int v = scheduler.pop();
            if (v < 0)
            {
                std::this_thread::yield(); // coda temporaneamente vuota
                continue;
            }

            g[static_cast<std::size_t>(v)].compute(dag);

            for (auto e : boost::make_iterator_range(
                     boost::out_edges(static_cast<Graph::vertex_descriptor>(v), g)))
            {
                const int u = static_cast<int>(boost::target(e, g));
                // il worker che porta il contatore a zero accoda il tile
                if (scheduler.indeg[u].fetch_sub(1, std::memory_order_acq_rel) == 1)
                    scheduler.push(u);
            }

            scheduler.remaining.fetch_sub(1, std::memory_order_acq_rel);
        }
    }
    ```
  ],
)

Inizialmente nella coda di ready dello scheduler sarà memorizzato solo il `GraphTile` in alto a sinistra della tabella, i worker scoderanno tutti i vertici ready del grafo e una volta computati ne aggiungeranno i successori, così via fino a che non ci saranno più vertici su cui eseguire il calcolo.


== Risultati

=== Esecuzione dell'esperimento

Le misure condividono l'ambiente del capitolo precedente: nodo ARM Neoverse-N1 del cluster mercurio e `kpbench` compilato con GCC 14.2.0 in preset Release.La campagna è stata effettuata con 21 configurazioni(geometrie) diverse, con 3 ripetizioni per configurazione, prendendo la mediana del risultato.

=== Scalabilità

Prima di osservare lo speedup, si può procedere a una valutazione preliminare del parallelismo ottenibile sfruttando opportunamente la vista a livelli.

#figure(
  table(
    columns: 8,
    [$n$], [$"item"_b$], [$"cap"_b$], [tile], [livelli], [$"min"$], [$"mediana"$], [$"media"\/"max"$],
    [50], [2], [$10^3$], [25025], [1025], [1], [25.0], [24.4 \/ 25],
    [50], [5], [$10^3$], [10010], [1010], [1], [10.0], [9.9 \/ 10],
    [50], [10], [$10^3$], [5005], [1005], [1], [5.0], [5.0 \/ 5],
    [50], [25], [$10^3$], [2002], [1002], [1], [2.0], [2.0 \/ 2],
    [1000], [10], [$10^4$], [10100], [200], [1], [48.9], [50.5 \/ 100],
    [1000], [25], [$10^4$], [4040], [140], [1], [34.7], [28.9 \/ 40],
    [5000], [10], [$10^3$], [500500], [1500], [1], [368.4], [333.7 \/ 500],
    [5000], [10], [$10^4$], [50500], [600], [1], [97.9], [84.2 \/ 101],
    [5000], [25], [$10^3$], [200200], [1200], [1], [193.9], [166.8 \/ 200],
    [5000], [25], [$10^4$], [20200], [300], [1], [74.6], [67.3 \/ 101],
  ),
  caption: [Statistiche dei livelli per le geometrie delle campagne arena e locali (larghezza = tile per livello).],
) <tab:dag-frontiers>

In @tab:dag-frontiers si può osservare la distribuzione della popolazione dei vari livelli al variare di alcune geometrie, le colonne: min, mediana e media/max si riferiscono al numero di elementi nei livelli. Nelle geometrie più piccole, dove la popolazione è limitata lo è per conseguenza anche il parallelismo, mentre nelle geometrie più grandi dove la popolazione è più ricca lo sarà per conseguenza anche il parallelismo. Questa conseguenza è più formalmente modellabile se si applica il modello work-span; sia $G=(V,E)$ il DAG e $c(v)$ il costo del tile $v$: il work è il costo complessivo, mentre lo span è il costo del cammino critico:

$ W = sum_(v in V) c(v), quad S = max_(P "cammino in" G) sum_(v in P) c(v). $

Ipotizzando che tutti i tile abbiano lo stesso costo, allora $W/S_"levels" = abs(V)/L$, dove $L$ è il numero di livelli: il parallelismo medio coinciderebbe quindi con la larghezza media riportata in tabella. Per esempio, a $n=5000$, con `item_block=25` e `cap_block=10^4`, si ottiene $20200/300 approx 67.3$. Tuttavia questa è un approssimazione, un modello più preciso richiederebbe una stima più accurata del costo di ogni span.

=== Speedup: Level View

#figure(
  image("../images/perf_kpdpdag_wall_speedup_levelview.png", width: 100%),
  caption: [Speedup wall del DAG level view per $n=1000$ e $n=5000$, capacità $10^6$, geometria $(25,10^4)$, modalità `prefault`.],
) <fig:dag-wall-speedup-levelview>

In @fig:dag-wall-speedup-levelview è mostrato lo speedup del wall time al variare dei thread per l'algoritmo DAG in versione `LevelView`. La geometria scelta con blocchi di elementi da 25 e blocchi di capacità di $10^4$ si è rivelata quella con il parallelismo più alto ed è quindi stata presa come riferimento. Dal grafico emerge subito che il limite di speedup è più o meno simile a quello della versione classica dell'algoritmo con tempi di esecuzione molto simili.

=== Speedup: Scheduler

#figure(
  image("../images/perf_kpdpdag_wall_speedup_scheduler.png", width: 100%),
  caption: [Speedup wall del DAG scheduler per $n=1000$ e $n=5000$, capacità $10^6$, geometria $(25,10^4)$, modalità `prefault`.],
) <fig:dag-wall-speedup-scheduler>

In @fig:dag-wall-speedup-scheduler è riportato lo speedup del wall time al variare dei thread per la versione `scheduled`, con la stessa geometria di riferimento della vista a livelli. Il grafico mostra che anche lo scheduler raggiunge un limite di speedup confrontabile con quello della vista a livelli: i valori a 32 thread sono leggermente superiori (circa $4.4$ per $n=1000$ e $4.5$ per $n=5000$), mentre i wall time assoluti restano praticamente identici.

=== Fasi del wall time

I grafici in @fig:dag-wall-speedup-levelview e @fig:dag-wall-speedup-scheduler mostrano lo speedup complessivo; per capire da dove viene il limite conviene scomporre il wall time nelle fasi misurate. Le tabelle seguenti riportano la composizione per le stesse configurazioni dei due grafici ($n=1000$ e $n=5000$, geometria $(25,10^4)$, 1, 8 e 32 thread).

#figure(
  table(
    columns: 6,
    [$n$], [thread], [wall (s)], [`graph_build` (s)], [`first_touch` (s)], [`compute` (s)],
    [1000], [1], [0.434], [0.005], [0.174], [0.243],
    [1000], [8], [0.120], [0.005], [0.052], [0.051],
    [1000], [32], [0.103], [0.005], [0.049], [0.037],
    [5000], [1], [2.182], [0.024], [0.866], [1.233],
    [5000], [8], [0.593], [0.023], [0.259], [0.252],
    [5000], [32], [0.498], [0.024], [0.238], [0.176],
  ),
  caption: [Composizione del wall time per la versione `LevelView` a $n=1000$ e $n=5000$, capacità $10^6$, geometria $(25,10^4)$.],
) <tab:dag-phases-levelized>

Questa prima scomposizione mostra due cose: l'impatto della costruzione del grafo non aumenta vertiginosamente all'aumentare della dimensione del problema; si può quindi affermare che il collo di bottiglia non è questa fase. La seconda è che invece, `first_touch` quindi l'allocazione della tabella e compute quindi l'applicazione della ricorrenza si riducono molto a 8 thread ma smettono di migliorare subito dopo.

#figure(
  table(
    columns: 6,
    [$n$], [thread], [wall (s)], [`graph_build` (s)], [`first_touch` (s)], [`compute` (s)],
    [1000], [1], [0.436], [0.005], [0.174], [0.245],
    [1000], [8], [0.118], [0.005], [0.052], [0.049],
    [1000], [32], [0.099], [0.005], [0.049], [0.033],
    [5000], [1], [2.191], [0.023], [0.866], [1.243],
    [5000], [8], [0.584], [0.023], [0.257], [0.245],
    [5000], [32], [0.490], [0.023], [0.238], [0.168],
  ),
  caption: [Composizione del wall time per la versione `Scheduler` a $n=1000$ e $n=5000$, capacità $10^6$, geometria $(25,10^4)$.],
) <tab:dag-phases-scheduled>

Guardando anche @tab:dag-phases-scheduled si può evincere che anche cambiando l'ordine di esecuzione il risultato rimane il medesimo, per trarre delle conclusioni su questo comportamento è necessario confrontare tra loro le soluzioni.

=== Confronto tra DAG e classico

#figure(
  image("../images/perf_three_way_wall_speedup.png", width: 100%),
  caption: [Speedup del wall time (asse sinistro) e tempi assoluti (asse destro, scala logaritmica) di classic, DAG `levelized` e DAG `scheduled` sulle configurazioni comuni ($n=1000$ e $n=5000$, capacità $10^6$, geometria $(25,10^4)$, modalità `prefault`).],
) <fig:three-way-wall-speedup>

I grafici in @fig:three-way-wall-speedup mostrano i wall speedup e i wall time di tutti e 3 gli algoritmi. La versione classica dell'algoritmo si dimostra scalare meglio e essere più rapida, sull'asse dei tempi si può vedere che siamo sotto al secondo in tutti i casi anche per configurazioni enormi; nella configurazione scelta in figura infatti la tabella da sola occupa più di 20GB.

#figure(
  image("../images/perf_three_way_compute_speedup.png", width: 100%),
  caption: [Speedup del `compute` (asse sinistro) e tempi assoluti (asse destro, scala logaritmica) di classic, DAG `levelized` e DAG `scheduled` sulle configurazioni comuni ($n=1000$ e $n=5000$, capacità $10^6$, geometria $(25,10^4)$, modalità `prefault`).],
) <fig:three-way-compute-speedup>

Anche se si comparano i soli tempi di applicazione della ricorrenza, la differenza rimane ed è anzi più netta ancora, i tempi di esecuzione diventano da subito talmente piccoli che parallelizzare ancora non porta nessun beneficio. Questo è un indizio che la dimensione del problema è sicuramente grande ma non comporta abbastanza operazioni a livello di calcolo da beneficiare dall'uso di più di 8 threads in parallelo; in effetti la ricorrenza richiede tipicamente due somme e una comparazione prima di effettuare un altra load e un'altra store, rendendo l'algoritmo di fatto piuttosto memory bound.

#figure(
  image("../images/perf_classic_dag_ipc_mpki.png", width: 100%),
  caption: [IPC e LLC MPKI di classic e DAG `levelized` a $n=1000$ e $n=5000$, capacità $10^6$, geometria $(25,10^4)$, modalità `prefault` (mediana delle ripetizioni).],
) <fig:perf-ipc-mpki>

Osservando i contatori `perf` riportati in @fig:perf-ipc-mpki si vede però che, la versione DAG anche se è più lenta genera meno miss e in configurazioni più grandi tiene l'IPC più alto rispetto alla versione classica, per cui in contesti in cui la RAM è più lenta della DDR4 montata sul nodo epito si potrebbero osservare dei comportamenti diversi sulle prestazioni.

=== Conclusioni

In generale comunque, si è visto sperimentalmente che le 3 soluzioni non hanno performance nettamente diverse, almeno sulla macchina su cui sono state testate. La dimensione del problema è un aspetto importante che cambia molto le prestazioni, ma a meno di tabelle con capacità che hanno ordini di grandezza superiori a quella usata; che difficilmente avrebbero senso, non si riesce a beneficiare oltre un certo limite dalla presenza di molti threads. Sono invece importanti tutte le ottimizzazioni applicabili alla memoria, che cambiano severamente la velocità di esecuzione dell'algoritmo.
