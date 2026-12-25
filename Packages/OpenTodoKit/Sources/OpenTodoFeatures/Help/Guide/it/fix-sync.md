<!-- keywords: non sincronizza, problema di sincronizzazione, bloccato, attività mancanti, modifica rifiutata, errore, riprova, dati vecchi, non riuscito, modifiche non sincronizzate, scartare modifiche, server ripristinato, backup, progetto condiviso scomparso, progetto protetto -->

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
3. Se vedi ancora **Rivedi modifica non sincronizzata**, selezionalo. Per leggere il resto di un testo lungo, scegli **Mostra testo completo**. Con **Copia testo** copi tutto il testo solo su questo dispositivo.
4. Nella revisione, scegli **Annulla** per conservare la modifica o **Scarta modifica** per ripristinare l’ultimo valore sincronizzato. Una modifica scartata non si può recuperare, e una versione già condivisa resta condivisa.

Se invece il messaggio propone **Rivedi modifiche non sincronizzate**, segui i passaggi della sezione successiva. Non tutte le modifiche si possono rivedere. Se la sincronizzazione resta in pausa, [ottieni assistenza](get-support.md) prima di uscire dall’account o eliminare l’app.

In questi account si sincronizzano anche i commenti, le ripetizioni e i promemoria. Lo stesso vale per **Mostra attività assegnate ad altri**, **Completa le sottoattività con l’attività principale** e l’ordine manuale di **Oggi** e **In programma**. Alcune modifiche non sono ancora supportate, soprattutto nei progetti condivisi. Dayline non le salva. Falle nell’app web di OpenTodo. Consulta [Lavora nei progetti condivisi](shared-projects.md) e [Ripeti un’attività](repeating-tasks.md).

## Modifiche non sincronizzate collegate tra loro

Alcune modifiche si possono scartare solo insieme, per esempio un’attività creata offline e le sue sottoattività. In questo caso il messaggio propone **Rivedi modifiche non sincronizzate**.

1. Scegli **Rivedi modifiche non sincronizzate**. La revisione mostra ogni modifica per intero e il valore che ogni campo riavrà. **Mostra testo completo** apre un testo lungo.
2. Scegli **Copia tutte le modifiche** e incolla il testo in un posto sicuro. La copia resta su questo dispositivo e non passa agli altri tuoi dispositivi. Se la revisione si chiude quando cambi app, riaprila. Non si perde nulla.
3. Scegli **Scarta tutte le modifiche** e conferma. Per conservare le modifiche, scegli **Annulla**.

Dayline scarta tutte queste modifiche o nessuna. Se qualcosa è cambiato da quando hai aperto la revisione, non viene scartato nulla. Un’attività della revisione che esiste solo su questo dispositivo viene rimossa. Le modifiche scartate non si possono recuperare, e cambia solo questo dispositivo. Ciò che è già condiviso non viene rimosso. Poi Dayline sincronizza di nuovo e può proporre altre modifiche da rivedere.

Dalla revisione non puoi inviare né approvare nulla, e Dayline non approva mai una modifica al posto tuo. Se una modifica in un progetto condiviso non è più approvata, copiala, scartala e inseriscila di nuovo. Dayline ti chiede conferma prima di condividerla.

## Progetti condivisi dopo il ripristino del server

Quando un server viene ripristinato da un backup, il tuo account può perdere l’accesso a progetti che altri hanno condiviso con te. In questo caso Dayline rimuove quei progetti da questo dispositivo. Sopra i tuoi elenchi compare il messaggio: **Alcuni progetti condivisi sono stati rimossi da questo dispositivo.**

Il messaggio non indica quali progetti sono. Se ti servono ancora, chiedi l’accesso al proprietario del progetto o a quello del tuo server. **Ignora** nasconde solo il messaggio e non ripristina i progetti. Quando avrai di nuovo accesso, compariranno dopo la sincronizzazione successiva. Se perdi l’accesso per un altro motivo, i progetti scompaiono senza questo messaggio.

Per i progetti che erano tuoi e che hai condiviso è diverso. Se dopo il ripristino Dayline non può confermare che un progetto sia ancora tuo, il messaggio dice: **Alcuni progetti condivisi restano protetti su questo dispositivo.** Dayline conserva il progetto su questo dispositivo senza inviarne né eliminarne nulla, anche dopo aver scelto **Ignora**. Non puoi inviarlo di nuovo al server da solo. Se il server conferma che il progetto è tuo, non compare alcun messaggio.

Se si verificano entrambi i casi, il messaggio dice: **Alcuni progetti condivisi restano protetti su questo dispositivo, altri sono stati rimossi.** Non uscire dall’account e non eliminare l’app finché un progetto è protetto. Perderesti la copia su questo dispositivo.

## Un’attività manca su un dispositivo

- Sincronizza entrambi i dispositivi, prima quello su cui hai fatto la modifica.
- Controlla che entrambi usino lo stesso account e abbiano aperto lo stesso spazio di lavoro.
- Guarda in **Completate** e nel **Cestino**.

## Le modifiche arrivano in ritardo

**Aggiornamenti in tempo reale** dovrebbe indicare **Connesso** mentre Dayline è aperto. In caso contrario, Dayline controlla ogni 30 secondi. Alcuni proxy davanti a un server impediscono gli aggiornamenti in tempo reale.

> [!IMPORTANT]
> Non eliminare l’app e non uscire dall’account per risolvere un problema di sincronizzazione mentre ci sono modifiche in attesa. Le perderesti.
