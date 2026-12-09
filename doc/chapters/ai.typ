= Strumenti per lo sviluppo

Nel progetto è stata usata l'AI; mentre può essere un valido aiuto, sopratutto per accelerare i compiti, spesso lo studente ma anche il lavoratore è tentato di eseguire un completo offload cognitivo verso questi strumenti. Al fine di essere trasparente nell'uso, di seguito, verranno esplicitati il processo con cui l'AI è stata usata nel progetto, i modelli coinvolti e gli strumenti utilizzati.

== Modelli

Deepseek V4.1 è stato eseguito sul nodo HPC di Argotec, il quale è dotato di 4 Nvidia RTX6000 Blackwell e 500 GB di RAM DDR5; il modello è stato fatto girare con una temperatura di 1.0, un topP di 0.2 con il resto dei parametri lasciati di default. Il motore di inferenza usato è stato prima VLLM poi hyperflare che ha abilitato l'utilizzo di NGRAM grazie all'offload in RAM.

== Processo

=== formulazione del modello
Nelle prime fasi del progetto si è dovuto optare per un alternativa alla soluzione classica, gli agenti preposti hanno svolto una ricerca sulla base della domanda: "quali modi esistono per sfruttare il parallelismo sulla tabella con una frontiera diversa dalla riga". La ricerca ha prodotto diversi risultati tra cui @dpx10; dopo aver analizzato il paper si è chiesto all'agente di formulare un modello formale per le dipendenze che esprimesse le dipendenze tra celle nel grafo. Dopo diverse iterazioni si è passati da un modello formale che esprimesse le dipendenze a livello di cella, ad uno che le esprimesse a livello di insieme di blocchi sulla riga; fino ad uno che esprimesse le dipendenze a blocchi di tile, tutti sono stati provati sperimentalmente attraverso degli script generati dall'agente durante le fasi della formulazione.

=== Implementazione

La prima fase di implementazione è stata una traduzione diretta del modello in un implementazione funzionante. Quest'operazione tipicamente un insieme di agenti con un buon design di piano e implementazione possono tranquillamente svolgerla da soli; il problema è che il risultato è illeggibile per un essere umano e risulta quindi molto difficile da ottimizzare o perlomeno a definire un processo per poterlo fare. Per cui si è proceduto a una prima campagna sperimentale sull'implementazione proposta dagli agenti, al fine di avere una baseline da cui partire, procedendo poi a diversi cicli di rifattorizzazione, che potessero produrre codice leggibile e estendibile, misurando il miglioramento o il peggioramento della soluzione in termini di efficienza; la maggior parte di questo processo ha richiesto molte modifiche manuali e puntuali. Gli agenti sopratutto in questi punti tendono a produrre molte operazioni inutili o inefficienti, come copie non necessarie o strutture allocate male, che vanno identificate e corrette manualmente. Quest'ultimo step ha portato il codice ad agire il 53% più velocemente della prima implementazione completamente agentica , comprensibile a un essere umano e formulabile in pseudocodice come soluzione generale, anzichè specifica al problema.

=== Scrittura del documento

Il documento è stato integralmente scritto a mano, mentre la formulazione delle tabelle e dei grafici è stata accelerata con l'agente che ha prodotto gli script necessari a visualizzare i plot estraendo i dati dagli esperimenti; anche questo passo, per quanto banale, richiede un attenta valutazione in quanto il risultato in quanto i grafici non sempre sono appropriati rispetto a quanto si sta cercando di visualizzare.

== Strumenti

Come framework ci si è appoggiati a OpenCode; tool open source che permette la scrittura di agenti, skills, plugins e mcps.

=== Agenti

Principalmente, si sono usati 2 agenti oltre a quelli standard per l'implementazione: tester e hpc-launcher Il tester si è occupato di scrivere e manutenere la suite di unit test; l'agente lavora in uno stato di contesto separato, non ha quindi accesso al contesto dell'agente che implementa il codice ed è quindi forzato a scrivere i test sulla base dei contratti richiesti che possono essere file di intestazione o requisiti. L'hpc-launcher invece si occupa della fase di sperimentazione, prepara gli script sbatch e dopo opportuna revisione si collega al cluster mercurio, accoda il job e attende che finisca per poi scaricare i dati prodotti. Il workflow per accedere al cluster HPC è descritto da una skill, che chiede all'agente di controllare che non ci siano altri job allocati dall'utente e poi di trasferire i dati raccolti al sistema dell'utente mediante rsync.






