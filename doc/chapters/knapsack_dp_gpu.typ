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

La campagna è stata eseguita su una NVIDIA A100-PCIE-40GB con $n in {50, 500, 5000}$, variando la famiglia di pesi ($"maxWeight" in {10, 1000}$), i thread per blocco (`KP_GPU_THREADS` in {32, 64, 96, 128, 192, 256, 384, 512, 768, 1024}) e la capacità ($10^5$–$10^8$, con coppie $(n, C)$ limitate a una tabella DP di circa 20 GB). In totale sono state eseguite 3780 run (21 ripetizioni per configurazione, seed 42).

=== Scalabilità

#figure(
  image("../images/perf_kpdpgpu_block_speedup.png", width: 100%),
  caption: [Speedup del wall time GPU al variare dei thread per blocco, rispetto al blocco da 32 thread, per $n$, capacità e famiglia di pesi (mediana di 21 repliche).],
) <fig:kpdpgpu-block-speedup>

La @fig:kpdpgpu-block-speedup riporta lo speedup $S(t) = T_"wall"(32) \/ T_"wall"(t)$ calcolato sui wall time `time_s` dell'intero solver (setup CUDA, allocazioni, trasferimenti, ciclo DP e backtrack; mediana di 21 repliche). Lo speedup ottenuto sul wall time è risibile e non giustifica l'utilizzo della GPU in nessuna delle configurazione coinvolte; la tabella alloca 20 GB di VRAM e consumando uno spazio così considerevole rende difficile pensare di ingrandire il problema per verificare se si può ottenere una prestazione migliore.

#figure(
  image("../images/perf_kpdpgpu_block_dp_speedup.png", width: 100%),
  caption: [Speedup dell'intervallo DP (`dp_ms`) al variare dei thread per blocco, rispetto al blocco da 32 thread, per $n$, capacità e famiglia di pesi (mediana di 21 repliche).],
) <fig:kpdpgpu-block-dp-speedup>

Isolando l'intervallo di tempo al solo ciclo di applicazione della ricorrenza, prendendo il tempo subito prima del lancio del kernel e fermandolo dopo la `cudaDeviceSynchronize`, il quando cambia leggermente. In questo modo si stanno togliendo il setup del contesto CUDA, le allocazioni, i trasferimenti e il backtrack per ricostruire gli elementi, per cui è un pò artificioso; tuttavia restano gli overhead dovuti ai lanci, l'esecuzione sul device e la sincronizzazione. Dai grafici si osserva che, nella configurazione a capacità più alta, quindi con la riga più grande, si arriva a scalare fino al raggiungimento di 128 threads; questo rimane vero, anzi aumenta fino a 256 threads, anche con configurazioni più profonde e righe meno larghe che corrispondono a geometrie del problema più realistiche rispetto a quelle con righe molto grandi.



=== Confronto con il solver classico CPU

#figure(
  table(
    columns: 7,
    [$n$], [$C$], [GPU (s)], [CPU 1t (s)], [CPU 32t (s)], [CPU1\/GPU], [CPU32\/GPU],
    [50], [1e6], [0.329], [0.025], [0.006], [0.08], [0.02],
    [50], [1e7], [0.305], [0.262], [0.053], [0.86], [0.17],
    [50], [1e7], [0.306], [0.258], [0.053], [0.84], [0.17],
    [5000], [1e6], [0.378], [2.410], [0.449], [6.37], [1.19],
  ),
  caption: [Confronto dei wall time tra GPU (block size 256) e solver classico CPU (1 e 32 thread) sulle configurazioni comuni. Il rapporto è CPU\/GPU: valori maggiori di 1 indicano che la GPU è più veloce.],
) <tab:gpu-vs-cpu-wall>

In @tab:gpu-vs-cpu-wall si mostra una breve comparazione tra i wall time della CPU con 1 e 32 threads e della GPU con una block size di 256 threads. La GPU è molto più veloce della CPU in seriale, ma porta vantaggi invece molto più contenuti facendo salire la CPU a 32 threads nelle configurazioni con più elementi e risultando invece molto più lenta della CPU con delle configurazioni un pò più piccole.

#figure(
  image("../images/perf_gpu_wall_vs_cpu32_n5000.png", width: 100%),
  caption: [Wall time assoluto per $n=5000$, $C=10^6$, $"maxWeight"=10$: GPU al variare del block size (mediana su 21 run) e CPU classic a 32 thread (mediana).],
) <fig:gpu-wall-vs-cpu32>

in @fig:gpu-wall-vs-cpu32 si può vedere che, nella configurazione più vantaggiosa per la GPU, con 5000 elementi e capacità $10^6$ la GPU abbassa il tempo di esecuzione fino a circa 192 threads per block per poi appiattirsi sempre di più verso un guadagno nullo. A dimostrazione che il guadagno si ottiene con pochi threads vista la dimensione limitata del problema che si può contenere in RAM con queste configurazioni. Utilizzando strategie di compressione opportune, potrebbe essere possibile allocare dimensioni maggiori e quindi considerare molti più elementi nel computo che farebbe manifestare guadagni sicuramente maggiori.
