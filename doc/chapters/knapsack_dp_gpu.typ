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

Gli `sbatch` del repository eseguono le misure su una NVIDIA A100-PCIE-40GB, variando la famiglia di pesi ($"maxWeight" in {10, 1000}$), i thread per blocco ($"KP_GPU_THREADS" in {32, 64, 128, 256, 512, 1024}$) e la capacità ($10^5$, $10^6$, $10^7$). Ogni esecuzione registra il wall time `time_s` e l'intervallo `dp_ms`; il campionamento è riassunto in @tab:misure-campionamento. La griglia contiene sempre $ceil((C+1)/t)$ blocchi: variare $t$ cambia la geometria di lancio, non il numero complessivo di celle elaborate. Si considerano multipli di 32 perché i thread vengono schedulati in warp di 32 lane.

`dp_ms` è misurato sull'host dall'inizio del ciclo dei lanci alla sincronizzazione finale: comprende lanci, esecuzione sul device e sincronizzazione, non il solo tempo dei kernel CUDA. Sono esclusi allocazione e `cudaMemset` iniziali, oltre ai successivi trasferimenti, alla ricostruzione della soluzione e alle deallocazioni.

=== Scalabilità

//<Speedup-gpu>



=== Confronto con il solver classico CPU




