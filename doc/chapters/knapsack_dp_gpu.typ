#import "../functions/preamble.typ": *

#show: style-algorithm
= DP su GPU

L'implementazione CUDA per GPU NVIDIA dell'algoritmo dello zaino basato su programmazione dinamica riprende la frontiera di esecuzione del capitolo classico: la pseudocodifica è infatti la stessa presentata in @algo-kpdp, cambia sostanzialmente la macchina su cui la frontiera viene eseguita. Invece di un insieme di thread della CPU che collaborano su una riga della DP, ogni cella della riga corrente viene assegnata a un thread del grid CUDA; l'accesso agli elementi $w$ della riga è contiguo, quindi i thread di uno stesso warp effettuano accessi alla memoria globale e la ricorrenza non richiede strutture di supporto aggiuntive.

== Implementazione

Il cuore dell'implementazione è il kernel che calcola una riga della DP, ogni thread calcola esattamente una cella.

#figure(
  caption: "Kernel CUDA per una riga della DP",
  kind: "listing",
  sourcecode[
    ```cpp
    __global__ void knapsack_step_kernel(const int *__restrict__ prev, int *__restrict__ cur, int weight, int value,
                                         int cols)
    {
        const int w = blockIdx.x * blockDim.x + threadIdx.x;
        if (w >= cols)
        {
            return;
        }
        const int exclude = prev[w];
        const int include = (weight <= w) ? prev[w - weight] + value : exclude;
        cur[w] = include > exclude ? include : exclude;
    }
    ```
  ],
)



#figure(
  caption: "Struttura del ciclo DP GPU e del suo intervallo di misura",
  kind: "listing",
  sourcecode[
    ```cpp
    cudaMalloc(&d_dp, tableSize * sizeof(int));
    cudaMemset(d_dp, 0, cols * sizeof(int)); // soltanto la riga iniziale
    cudaDeviceSynchronize();

    auto dpStart = std::chrono::steady_clock::now();
    for (int i = 1; i <= n; ++i) {
        const int *prev = d_dp + (i - 1) * cols;
        int *cur = d_dp + i * cols;
        knapsack_step_kernel<<<blocks, threads>>>(
            prev, cur, weights[i - 1], values[i - 1], cols);
    }
    cudaDeviceSynchronize();
    auto dpEnd = std::chrono::steady_clock::now();
    ```
  ],
)

Il kernel è la traduzione più diretta possibile della frontiera classica e la riga precedente viene letta direttamente dalla memoria globale. Per ogni cella il kernel CUDA legge `prev[w]` e, quando l'oggetto è ammissibile, legge anche `prev[w-weight]` sommandovi il profitto dell'oggetto; infine scrive `cur[w]`. Il confronto fra i due valori e l'eventuale addizione comportano poche operazioni aritmetiche per accesso in memoria. Le misure della campagna non riportano però la banda effettiva o altri contatori specifici dei sottosistemi di memoria, e non consentono quindi di classificare con certezza il kernel come memory bound.

La sincronizzazione è garantita implicitamente dal modello di esecuzione degli stream: i kernel consecutivi lanciati sullo stesso stream vengono eseguiti in ordine, quindi il kernel della riga $i$ vede la riga $i-1$ completa prima di partire. La dimensione del blocco è configurabile mediante la variabile d'ambiente `KP_GPU_THREADS` (default 256) e viene limitata al massimo supportato dal device (`cudaDevAttrMaxThreadsPerBlock`).


== Risultati

=== Esecuzione dell'esperimento

La campagna è stata eseguita su una NVIDIA A100-PCIE-40GB con $n in {50, 500, 5000}$, variando la famiglia di pesi ($"maxWeight" in {10, 1000}$), i thread per blocco (`KP_GPU_THREADS` in {32, 64, 96, 128, 192, 256, 384, 512, 768, 1024}) e la capacità ($10^5$–$10^8$, con coppie $(n, C)$ limitate a una tabella DP di circa 20 GB). In totale sono state eseguite 3780 run (21 ripetizioni per configurazione, seed 42), registrando `time_s`, `dp_ms`, profitto e peso.

=== Scalabilità

#figure(
  image("../images/perf_kpdpgpu_block_speedup.png", width: 100%),
  caption: [Speedup del ciclo DP GPU al variare dei thread per blocco, rispetto al blocco da 32 thread, per $n$, capacità e famiglia di pesi (mediana di 21 repliche).],
) <fig:kpdpgpu-block-speedup>

La @fig:kpdpgpu-block-speedup riporta lo speedup $S(t) = T_"DP"(32) \/ T_"DP"(t)$ calcolato sui tempi `dp_ms` (intervallo host, quindi include lanci e sincronizzazione). Lo speedup cresce con la capacità e con $n$: a $10^5$ è limitato (circa $1.3$ per $"maxWeight"=10$, mentre la curva con $"maxWeight"=1000$ è piatta e in parte rumorosa), a $10^6$ va da $1.3$ a $2.0$, a $10^7$ da $2.1$ a $3.3$, e sulle configurazioni più grandi ($10^8$ per $n=50$, $10^6$ per $n=5000$) raggiunge $3.3$–$3.8$. In tutte le configurazioni la curva satura tra 256 e 512 thread per blocco, oltre i quali non si osservano guadagni. Il blocco da 32 thread è penalizzato perché contiene un solo warp: il numero di blocchi residenti per SM limita l'occupazione, mentre un blocco da 256 thread (8 warp) la satura. A capacità piccole il lavoro per kernel è troppo ridotto perché la geometria di lancio incida in modo significativo.



=== Confronto con il solver classico CPU

#figure(
  table(
    columns: 8,
    [$n$], [$C$], [$"mw"$], [GPU (s)], [CPU 1t (s)], [CPU 32t (s)], [CPU1\/GPU], [CPU32\/GPU],
    [50], [1e6], [10], [0.329], [0.025], [0.006], [0.08], [0.02],
    [50], [1e7], [10], [0.305], [0.262], [0.053], [0.86], [0.17],
    [50], [1e7], [1000], [0.306], [0.258], [0.053], [0.84], [0.17],
    [5000], [1e6], [10], [0.378], [2.410], [0.449], [6.37], [1.19],
  ),
  caption: [Confronto dei wall time tra GPU (block size 256) e solver classico CPU (1 e 32 thread) sulle configurazioni comuni (mw = `maxWeight`). Il rapporto è CPU\/GPU: valori maggiori di 1 indicano che la GPU è più veloce.],
) <tab:gpu-vs-cpu-wall>

#figure(
  image("../images/perf_gpu_wall_vs_cpu32_n5000.png", width: 100%),
  caption: [Wall time assoluto per $n=5000$, $C=10^6$, $"maxWeight"=10$: GPU al variare del block size (mediana e IQR su 21 run) e CPU classic a 32 thread (mediana e IQR).],
) <fig:gpu-wall-vs-cpu32>

La @tab:gpu-vs-cpu-wall confronta i wall time sulle configurazioni per cui esistono misure CPU e GPU. A $n=50$ e $C=10^6$ la GPU è circa $13$ volte più lenta del CPU seriale e $51$ volte più lenta del CPU a 32 thread: il wall GPU è dominato dal costo fisso di inizializzazione del contesto CUDA e di allocazione, circa $0.3$ s. A $C=10^7$ il wall GPU si avvicina a quello seriale ($0.305$ s contro $0.262$ s) e resta circa $5.8$ volte sopra i 32 thread. A $n=5000$ e $C=10^6$ la GPU è invece $6.4$ volte più veloce del seriale e $1.2$ volte più veloce dei 32 thread; la @fig:gpu-wall-vs-cpu32 mostra però che il vantaggio dipende dal block size: con 32 thread per blocco il wall GPU ($0.477$ s) supera quello del CPU a 32 thread ($0.449$ s), mentre da 64 thread in su scende a $0.416$–$0.375$ s. Non ci sono dati CPU per $n=500$, per $C=10^5$, per $C=10^8$ né per $n=5000$ con $"maxWeight"=1000$.
