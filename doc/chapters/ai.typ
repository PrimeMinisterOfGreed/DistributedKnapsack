= Strumenti per lo sviluppo

Nel progetto è stata usata l'AI; mentre può essere un valido aiuto, sopratutto per accelerare i compiti, spesso lo studente ma anche il lavoratore è tentato di eseguire un completo offload cognitivo verso questi strumenti. Al fine di essere trasparente nell'uso, di seguito, verranno esplicitati il processo con cui l'AI è stata usata nel progetto, i modelli coinvolti e gli strumenti utilizzati.

== Modelli

I modelli coinvolti nell'uso sono stati Kimi K3.1 Pro con quantizzazione FP8 e Deepseek V4.1 Flash quantizzato NVFP4.
Kimi K3.1 è stato eseguito su una macchina cloud dotata di 8 Nvidia B300 Blackwell, impostato con una temperatura di 1.0, una topP di 0.2 e il resto dei parametri lasciati di default. Il motore di inferenza usato è VLLM con ricetta apposita senza custom all reduce e con algoritmo di speculazione NGRAM.

Deepseek V4.1 è stato eseguito sul nodo HPC di Argotec, il quale è dotato di 4 Nvidia RTX6000 Blackwell e 500 GB di RAM DDR5; il modello è stato fatto girare con una temperatura di 1.0, un topP di 0.2 con il resto dei parametri lasciati di default. Il motore di inferenza usato è stato prima VLLM poi hyperflare che ha abilitato l'utilizzo di NGRAM grazie all'offload in RAM.

== Processo
Nelle prime fasi del progetto si è dovuto optare per un alternativa alla soluzione classica, gli agenti preposti

== Strumenti




