#import "functions/preamble.typ": *
#show: style-doc

#align(center)[
  #text(size: 17pt, weight: "bold")[Knapsack parallelo: implementazione, comparazione e analisi]
  #v(0.4em)
  #text(size: 12pt)[Matteo Ielacqua]
  #v(1em)
]

= Sommario
Il documento presenta tre implementazioni parallele dell'algoritmo dello zaino basato su programmazione dinamica (DP). La versione classica parallelizza la riga corrente della tabella. La seconda implementazione rappresenta le dipendenze con un grafo aciclico orientato (DAG) i cui vertici sono tile della tabella, raggruppati in livelli eseguiti in sequenza e parallelizzati al loro interno. L'ultima parte presenta l'implementazione CUDA per GPU NVIDIA.

#include "chapters/knapsack_dp_classic.typ"

#include "chapters/knapsack_dp_dag.typ"

#include "chapters/knapsack_dp_gpu.typ"

#include "chapters/ai.typ"

#bibliography("biblio.bib", style: "ieee", title: [Bibliografia])
