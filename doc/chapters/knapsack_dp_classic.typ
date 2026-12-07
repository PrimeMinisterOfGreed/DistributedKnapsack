#import "../functions/preamble.typ": *
#import "kp_dp_algo.typ": *

#show: style-algorithm
= DP classico: parallelizzazione per riga

La soluzione classica dello zaino mediante programmazione dinamica applica il seguente algoritmo:

#KpDp <algo-kpdp>

L'algoritmo ha complessità $O(n C)$, dove $n$ è il numero di oggetti e $C$ la capacità dello zaino; la frontiera di esecuzione è la riga corrente della tabella. Le celle della riga $i$ dipendono solo dalla riga $i-1$: ogni esecutore scrive celle diverse, mentre $"DP"[i-1][x]$ può essere letta sia per $w=x$ sia per $w=x+w_i$, in genere da esecutori diversi. Il modello di riferimento è quindi Concurrent Read, Exclusive Write (CREW PRAM).


== Implementazione

L'implementazione della soluzione classica passa per una struttura dati basata su una matrice allocata in row-major order; ereditata dalla libreria Eigen3.

#figure(
  caption: "Implementazione DP table",
  kind: "listing",
  supplement: [Listato],
  sourcecode[
    ```cpp
    using table = Eigen::Matrix<int, Eigen::Dynamic, Eigen::Dynamic, Eigen::RowMajor>;

    struct DpTable : table
    {
        std::pair<std::int64_t, std::int64_t> capacity_slice(std::int64_t cols, int tid, int nt) const;
        std::vector<int> reconstruct_items(std::span<const int> weights, std::span<const int> values, int capacity) const;
        void initialize(FirstTouchMode mode);

      private:
        static std::int64_t page_size();

        inline void initialize_full(int n, std::int64_t cols);
        inline void initialize_prefault(int n, std::int64_t cols);
        inline void initialize_row0(std::int64_t cols);
    };
    ```
  ],
)

La parte interessante di questa struttura riguarda più che altro i metodi di inizializzazione: la full initialization azzera tutte le celle della memoria; la row0 azzera solo la prima riga, operazione minima necessaria ad eseguire l'algoritmo. La prefault invece azzera la prima riga parallelamente e successivamente , dopo aver calcolato la dimensione totale del buffer della tabella eigen e aver chiesto con sysconf la dimensione delle pagine esegue parallelamente la scrittura di un solo byte per pagina, questo forza il kernel ad allocare fisicamente la pagina in memoria.

#figure(
  caption: "Implementazione Knapsack DP classico",
  kind: "listing",
  supplement: [Listato],
  sourcecode[
    ```cpp
    const std::int64_t cols = static_cast<std::int64_t>(capacity) + 1;

    DpTable dp{};
    dp.resize(n + 1, cols);
    dp.initialize(first_touch);

    #pragma omp parallel
    {
        const int tid = omp_get_thread_num();
        const int nt = omp_get_num_threads();
        const auto [begin, end] = dp.capacity_slice(cols, tid, nt);

        for (int i = 1; i <= n; ++i)
        {
            const int wi = weights[i - 1];
            const int vi = values[i - 1];
            const int *prev = dp.row(i - 1).data();
            int *cur = dp.row(i).data();

            for (std::int64_t w = begin; w < end; ++w)
            {
                if (wi <= w)
                    cur[w] = std::max(prev[w], prev[w - wi] + vi);
                else
                    cur[w] = prev[w];
            }

            #pragma omp barrier
        }
    }
    ```
  ],
)


L'algoritmo inizializza la tabella con la configurazione di first touch passata per parametro, e calcola la ricorrenza lungo tutta la tabella dividendo equamente tra i thread la riga corrente usando la funzione capacity_slice, ad ogni iterazione i thread si sincronizzano sulla barriera e aspettano che gli altri abbiano finito; i thread vengono aperti senza "\#pragma parallel for" perchè; se si aprissero nel for più interno potrebbero essere creati e distrutti ad ogni iterazione sugli oggetti, con conseguente costo aggiuntivo, questo è un dettaglio implementativo dello standard OpenMP e per questa ragione il comportamento potrebbe non essere costante tra le versioni.

== Risultati

Il confronto fra le implementazioni dipende da tre parametri: la capacità $C$, che determina la lunghezza della riga; la famiglia e il seed di generazione dei pesi, che influenzano gli accessi alla riga precedente; il numero di oggetti $n$, che determina il numero di righe.



=== Esecuzione dell'esperimento
Il solver è stato eseguito su una CPU Neoverse-N1, basata su architettura ARM, con 80 core in un unico socket: ciascun core ha 64 KB di cache di primo livello dati ($approx 5$ MB aggregati) e 1 MB di cache di secondo livello privata ($approx 80$ MB sommati fra 80 core). Il programma è stato compilato con GCC 14.2.0 e il preset Release di CMake, che usa i flag di ottimizzazione predefiniti (-O3).


=== Speedup

// REMOVE

#figure(
  table(
    columns: 4,
    [Solver, campione], [Gruppi di analisi], [Ripetizioni per gruppo], [Esecuzioni totali],
    [GPU], [36 configurazioni, 1 seed], [21], [756],
    [DP classico], [12 configurazioni, 1 seed], [21], [252],
    [DAG], [12 geometrie, 1 seed], [21], [252],
    [GPU], [324 gruppi configurazione–seed, 9 seed], [5 per seed], [1620],
    [DAG], [108 gruppi geometria–thread–seed, 9 seed], [5 per seed], [540],
  ),
  caption: [Riepilogo del campionamento usato per valutare ripetibilità e sensibilità all'istanza],
) <tab:misure-campionamento>

//END

Per questo esperimento il solver è stato eseguito con 12 geometrie diverse (oggetti x capacità) e lo stesso seed 42. I dati sono stati raccolti come mediana dell'esecuzione su 3 ripetizioni



#figure(
  image("../images/kpdp_wall_speedup_vs_processors.png", width: 100%),
  caption: [Wall speedup e tempi di esecuzione dell'implementazione classica per numero di oggetti e capacità (modalità `prefault`, tempi mediani)],
) <fig:kpdp-wall-speedup>

Lo speedup sul wall time dell'algoritmo cresce, in generale, fino a 16 threads per poi appiattirsi; questo fenomeno è certamente atteso sulle configurazioni con capacità più piccole, dove il parallelismo limitato sulla linea non permette un esecuzione ottimale da parte dei threads, i quali resteranno in attesa del completamento della riga da parte di tutto il gruppo, creando quindi un pesante overhead dovuto alla sincronizzazione. Come si può vedere la linea gialla infatti la configurazione con capacità più alta tende ad appiattirsi meno raggiunti i 32 threads. I tempi di esecuzione crescono linearmente con l'aumento della dimensione della geometria. Le modalità di inizializzazione della tabella verranno discusse nei capitoli successivi.

=== Breve analisi sul comportamento della memoria

Per analizzare meglio il comportamento dell'algoritmo, si scompone la sua esecuzione in fasi diverse da cui si raccolgono i vari tempi.

- *allocazione e first touch* (`first_touch`): primo accesso alle pagine della tabella DP; nella modalità `full` include anche l'azzeramento di tutte le righe, mentre `prefault` azzera solo la riga 0 e popola le pagine.
- *calcolo DP* (`compute`): tempo della fase di calcolo (applicazione della ricorrenza).


#figure(
  table(
    columns: 8,
    [$n$], [$C$], [thread], [wall time (ms)], [`first_touch` (ms)], [% wall time], [`compute` (ms)], [% wall time],
    [50], [$10^6$], [1], [29.0], [13.1], [45%], [15.0], [52%],
    [50], [$10^6$], [32], [32.7], [29.4], [90%], [2.4], [7%],
    [50], [$10^7$], [32], [82.1], [53.6], [65%], [22.2], [27%],
    [5000], [$10^6$], [32], [3003], [2785], [93%], [162], [5%],
  ),
  caption: [Fasi del solver classico su 4 configurazioni nella modalità `full`.],
) <tab:kpdp-phases>

La modalità full comporta l'azzeramento totale della tabella subito dopo la sua allocazione; al crescere delle dimensioni della tabella si può osservare che il tempo dovuto alla gestione della struttura diventa dominante su tutto il wall time. L'azzeramento di tutta la tabella è assolutamente non necessario per questo algoritmo, infatti si può procedere con l'azzeramento della sola riga 0 e procedere al calcolo sostituendo direttamente le celle in memoria.


#figure(
  table(
    columns: 8,
    [$n$], [$C$], [thread], [wall time (ms)], [`first_touch` (ms)], [% wall time], [`compute` (ms)], [% wall time],
    [50], [$10^6$], [1], [22.2], [0.7], [3%], [20.8], [94%],
    [50], [$10^6$], [32], [25.8], [1.6], [6%], [23.2], [90%],
    [50], [$10^7$], [32], [68.6], [2.0], [3%], [60.4], [88%],
    [5000], [$10^6$], [32], [2422], [1.5], [0.1%], [2363], [98%],
  ),
  caption: [Fasi del solver classico sulle stesse 4 configurazioni di @tab:kpdp-phases nella modalità `row0` (mediana delle ripetizioni, `maxWeight=10`).],
) <tab:kpdp-phases-row0>

Nella modalità row0 tutto il tempo che prima era impiegato dal first touch si è spostato alla fase di compute. Ciò ha una causa ben precisa, il sistema operativo durante la fase di allocazione non materializza subito esplicitamente le pagine che conterranno l'area dati richiesta, ma riserva solo lo spazio in memoria, la materializzazione avviene solo se un processore scrive all'interno dell'indirizzo di memoria della pagina assegnata alla struttura dati e questa operazione richiede del tempo; che viene irrimediabilmente spostato durante la fase di compute. Se un processore sta eseguendo la ricorrenza e la pagina non esiste in memoria allora avverrà uno stall, con conseguente drastica diminuzione delle prestazioni. Per mitigare questo problema si introduce una terza modalità, chiamata di prefault, che una volta azzerata la riga 0 scrive parallelamente in tutto lo spazio di indirizzi destinati alla tabella con un offset uguale alla dimensione delle pagine del sistema operativo.

#figure(
  table(
    columns: 8,
    [$n$], [$C$], [thread], [wall time (ms)], [`first_touch` (ms)], [% wall time], [`compute` (ms)], [% wall time],
    [50], [$10^6$], [1], [25.8], [9.8], [38%], [15.2], [59%],
    [50], [$10^6$], [32], [6.8], [4.4], [65%], [1.5], [22%],
    [50], [$10^7$], [32], [52.6], [25.5], [48%], [21.2], [40%],
    [5000], [$10^6$], [32], [449], [237], [53%], [155], [34%],
  ),
  caption: [Fasi del solver classico sulle stesse 4 configurazioni di @tab:kpdp-phases nella modalità `prefault`.],
) <tab:kpdp-phases-prefault>

Questo ha 2 effetti: il primo è che gestisce equamente e in modo parallelo i fault, ogni processore infatti durante questa prima fase allocherà fisicamente le pagine in memoria; il secondo è che eviteranno gli stalli nella fase successiva di calcolo. Come si può vedere dalla @tab:kpdp-phases-prefault l'uso di questo metodo abbassa notevolmente il wall time totale quando si usano più threads.

#figure(
  image("../images/kpdp_first_touch_ab.png", width: 100%),
  caption: [Speedup del wall time in funzione dei thread per le modalità `full`, `prefault` e `row0`.],
) <fig:kpdp-first-touch-ab>

Differenza che si può vedere meglio con i grafici in @fig:kpdp-first-touch-ab, con prefault lo speedup aumenta di molto, proprio grazie alla mancanza degli stalli dovuti all'allocazione delle pagine. Tuttavia questo comportamento si inverte nel seriale, dove invece row0 è la modalità migliore, questo perchè il costo extra di prefault non viene ripagato, come nel caso parallelo, dal mancato stallo del processore nella fase di compute.

=== Analisi della fase compute

La fase compute è la fase effettiva di calcolo della ricorrenza e merita quindi un'ispezione più profonda.

#figure(
  image("../images/kpdp_speedup_vs_processors.png", width: 100%),
  caption: [Speedup della fase `compute` dell'implementazione classica per numero di oggetti e capacità (modalità `prefault`).],
) <fig:kpdp-speedup>


La @fig:kpdp-speedup mostra lo speedup di `compute` con la modalità `prefault`, mentre i tempi di campagna e i contatori seguenti coprono l'intero solver, incluso `first_touch`. La fase di calcolo scala in modo regolare all'aumentare della taglia, pur restando lontana dallo speedup ideale al crescere dei thread. Come evidenzia già il grafico tutte le geometrie prese in esame scalano più o meno allo stesso modo con l'aggiunta dei threads, per evidenziare dove le prestazioni vengono perse si è ricorso a delle campagne con l'utilizzo dello strumento `perf`
#figure(
  table(
    columns: 8,
    [$n$], [$C$], [thread], [cicli ($10^9$)], [istruzioni ($10^9$)], [IPC], [LLC MPKI], [cicli/cella],
    [50], [$10^6$], [1], [0.11], [0.18], [1.60], [16.9], [2.2],
    [50], [$10^6$], [32], [2.98], [0.75], [0.25], [9.6], [58.4],
    [50], [$10^7$], [32], [7.17], [2.49], [0.35], [13.6], [14.1],
    [5000], [$10^6$], [32], [282.0], [74.5], [0.26], [4.9], [56.4],
  ),
  caption: [Contatori `perf` delle run @tab:kpdp-phases-prefault],
) <tab:kpdp-perf-counters>

A $n=50$ e $C=10^6$, il passaggio da 1 a 32 thread aumenta i cicli di circa 27 volte, contro un incremento delle istruzioni di circa 4,2 volte; l'IPC scende da 1,60 a 0,25 e i cicli/cella aumentano di circa 26,5 volte. A parità di thread e capacità, passando da $n=50$ a $n=5000$, le istruzioni aumentano invece di circa 99 volte, mentre i cicli/cella restano quasi invariati, 58,4 contro 56,4. Le LLC MPKI diminuiscono sia fra esecuzione seriale e parallela sia al crescere di $n$ nelle configurazioni riportate, quindi non si osserva un aumento delle miss per istruzione che possa spiegare da solo l'andamento. Essendo contatori aggregati sull'intero processo, questi risultati non identificano il contributo delle singole fasi o dei meccanismi di sincronizzazione. Tuttavia osservando i cicli/cella si può osservare come, per la geometria con capacità più alta, i cicli/cella tendano a ridursi anche in parallelo, questo fenomeno si può imputare allo spinning dei thread per sincronizzarsi durante le barriere, che sono più frequenti quando la geometria del problema è più profonda che larga.




