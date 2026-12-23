<!-- keywords: non sincronizza, problema di sincronizzazione, bloccato, attività mancanti, modifica rifiutata, errore, riprova, dati vecchi, non riuscito -->

# Risolvi i problemi di sincronizzazione

Quando qualcosa non è sincronizzato, Dayline mostra un messaggio sopra l’elenco. Inizia dallo stato nelle impostazioni.

## Controlla lo stato

1. Apri **Impostazioni** › **Sincronizzazione**.
2. Guarda **Stato** e **Ultimo problema**.
3. Scegli **Sincronizza ora**.

| Stato | Cosa fare |
| --- | --- |
| **Offline** | Collegati a internet. Le tue modifiche vengono conservate. |
| **Server non raggiungibile** | Controlla se OpenTodo si apre nel browser. Dayline continua a riprovare. |
| **In attesa dell’accesso** | [Accedi di nuovo](fix-sign-in.md). |
| **Non sincronizzato** | Scegli **Riprova modifiche non riuscite**. |

## La versione del server è troppo vecchia

Dayline ricontrolla la versione di OpenTodo quando ti ricolleghi. Se il server indica una versione precedente alla 1.6.0, le modifiche in sospeso restano su questo dispositivo. Chiedi al proprietario del server di aggiornare OpenTodo, poi scegli **Riprova** nel messaggio o **Sincronizza ora** nelle impostazioni.

## Cambio di nome non sincronizzato

Se un progetto, una sezione o un’etichetta ora ha un nome crittografato, Dayline mantiene il nome del server. Scegli **Mostra…**, poi **Copia nome**. Puoi incollare la tua modifica nell’app web di OpenTodo sbloccata.

## Il server ha rifiutato una modifica

Può succedere quando è cambiato il tuo ruolo in un progetto condiviso. Apri il messaggio per confrontare la tua modifica con la versione del server. Copia ciò che ti serve, poi scegli **Mantieni la versione del server…**.

## La sincronizzazione crittografata è in pausa

Riguarda gli account con crittografia end-to-end. Se Dayline non può inviare una modifica, smette di inviare le modifiche di tutto l’account e in basso compare **Sincronizzazione crittografata in pausa**. Le tue modifiche restano su questo dispositivo. Se la causa è una vecchia modifica che la sincronizzazione crittografata non supporta, Dayline può ancora ricevere modifiche dal server. Con altre cause, non è sempre possibile.

1. Leggi il motivo nel messaggio. Se riguarda l’accesso al progetto, controlla il tuo ruolo nell’app web di OpenTodo. Se una modifica è troppo grande, abbrevia il titolo o le note dell’attività.
2. Scegli **Riprova**.
3. Se viene ancora proposto **Rivedi modifica non sincronizzata**, copia prima il testo completo dall’attività. La revisione potrebbe mostrarne solo l’inizio.
4. Nella revisione, scegli **Annulla** per conservare la modifica o **Scarta modifica** per ripristinare l’ultimo valore sincronizzato. Una modifica scartata non si può recuperare, e una versione già condivisa resta condivisa.

Non tutte le modifiche si possono rivedere. Se la sincronizzazione resta in pausa, [ottieni assistenza](get-support.md) prima di uscire dall’account o eliminare l’app.

In questi account alcuni controlli mancano o sono disattivati perché la sincronizzazione crittografata non li supporta ancora. Usa l’app web di OpenTodo per scrivere commenti, cambiare promemoria, impostare ripetizioni e completare o saltare attività ripetute. In Dayline non puoi cambiare nemmeno **Mostra attività assegnate ad altri**, **Completa le sottoattività con l’attività principale** e l’ordine manuale di **Oggi** e **In programma**.

## Un’attività manca su un dispositivo

- Sincronizza entrambi i dispositivi, prima quello su cui hai fatto la modifica.
- Controlla che entrambi usino lo stesso account e lo stesso **Spazio di lavoro**.
- Guarda in **Completate** e nel **Cestino**.

## Le modifiche arrivano in ritardo

**Aggiornamenti in tempo reale** dovrebbe indicare **Connesso** mentre Dayline è aperto. In caso contrario, Dayline controlla ogni 30 secondi. Alcuni proxy davanti a un server impediscono gli aggiornamenti in tempo reale.

> [!IMPORTANT]
> Non eliminare l’app e non uscire dall’account per risolvere un problema di sincronizzazione mentre ci sono modifiche in attesa. Le perderesti.
