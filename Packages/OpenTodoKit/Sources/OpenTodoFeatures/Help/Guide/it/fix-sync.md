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

## Un’attività manca su un dispositivo

- Sincronizza entrambi i dispositivi, prima quello su cui hai fatto la modifica.
- Controlla che entrambi usino lo stesso account e lo stesso **Spazio di lavoro**.
- Guarda in **Completate** e nel **Cestino**.

## Le modifiche arrivano in ritardo

**Aggiornamenti in tempo reale** dovrebbe indicare **Connesso** mentre Dayline è aperto. In caso contrario, Dayline controlla ogni 30 secondi. Alcuni proxy davanti a un server impediscono gli aggiornamenti in tempo reale.

> [!IMPORTANT]
> Non eliminare l’app e non uscire dall’account per risolvere un problema di sincronizzazione mentre ci sono modifiche in attesa. Le perderesti.
