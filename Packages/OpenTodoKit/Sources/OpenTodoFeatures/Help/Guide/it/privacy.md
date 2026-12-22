<!-- keywords: dati, tracciamento, analisi, sicurezza, posizione, calendario, crittografia, gdpr, privacy, chi può vedere -->

# Cosa lascia il tuo dispositivo

Dayline comunica con il server che colleghi e con nessun servizio proprio. Non esistono un account Dayline, pubblicità o statistiche di utilizzo.

## Dove sono i tuoi dati

| Dati | Dove vanno |
| --- | --- |
| Attività, progetti e commenti | Il tuo server e questo dispositivo |
| Cosa cerchi | Resta su questo dispositivo |
| Il testo dell’aggiunta rapida mentre scrivi | Di default su questo dispositivo. Sul tuo server solo se attivi il riconoscimento sul server. |
| La ricerca degli indirizzi | Il tuo server e il suo fornitore di mappe |
| La tua posizione | Resta su questo dispositivo |
| Gli eventi del calendario | Restano su questo dispositivo |
| I dati di accesso | Il portachiavi di questo dispositivo e il tuo server |

Se il tuo server è dietro Cloudflare, la connessione passa per Cloudflare. Chi gestisce il tuo server può avere accesso a ciò che vi è salvato.

## Account crittografati nella versione 1.0

Dayline non può sbloccare il testo crittografato. Mostra un segnaposto al posto di titoli delle attività, note, nomi di progetti, nomi di sezioni e nomi di etichette protetti. Puoi comunque cambiare una data di scadenza o completare un’attività, se hai il permesso.

Dayline non crittografa il nuovo testo con la chiave del tuo account. Questo vale anche per il testo che aggiungi offline e sincronizzi più tardi. Usa l’app web di OpenTodo sbloccata per i contenuti personali, comprese copie e spostamenti tra progetti condivisi e personali. I progetti condivisi usano testo in chiaro. Se non sai se la crittografia è attiva, controlla nell’app web prima di inserire del testo.

## Account crittografati nella versione 1.1

La versione 1.1 è in sviluppo e non è ancora stata pubblicata. La sezione precedente descrive la versione 1.0. Quanto previsto per la 1.1 può ancora cambiare:

- Dayline riconosce un account crittografato quando accedi. Lo sblocchi su questo dispositivo a ogni nuova sessione con la passphrase o la chiave di recupero dell’app web di OpenTodo.
- Titoli, note e nomi personali vengono crittografati sul dispositivo prima della sincronizzazione.
- I progetti condivisi restano in chiaro. Dayline chiede conferma prima che contenuti personali finiscano in un progetto condiviso e trattiene le modifiche che non può inviare in modo sicuro.
- Widget, condivisione, Spotlight, Siri, Apple Watch e notifiche non mostrano contenuti di un account crittografato, nemmeno dopo lo sblocco. Il riconoscimento dell’aggiunta rapida sul server e la ricerca di indirizzi sono disattivati.
- Attivare la crittografia, trasferirvi le attività esistenti e cambiare la passphrase o la chiave di recupero restano nell’app web.

## Tieni il testo dell’aggiunta rapida sul dispositivo

Disattiva **Riconosci date, priorità e #progetti** in **Impostazioni** › **Aggiunta rapida**. Il testo viene allora inviato solo quando salvi l’attività.

## Altri casi in cui viene trasmesso qualcosa

- **Apri in Mappe** passa quel singolo luogo a Mappe.
- **Segnala un problema** apre GitHub nel browser con la versione dell’app, il tipo di dispositivo e la versione del sistema già compilati.
- **Copia diagnostica** copia dettagli tecnici da incollare tu stesso. Non contengono testo delle attività, token né l’indirizzo del server.

Trovi lo stesso riepilogo in **Impostazioni** › **Privacy**, con un link all’[informativa sulla privacy](https://dayline-todo.app/privacy). Questo aiuto fa parte dell’app e funziona senza connessione.
