<!-- keywords: dati, tracciamento, analisi, sicurezza, posizione, calendario, crittografia, gdpr, privacy, chi può vedere, passphrase, chiave di recupero, account crittografato -->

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

Con più account, il menu di condivisione deve sapere dove può salvare. Per questo Dayline conserva i nomi dei tuoi account non crittografati, i loro spazi di lavoro e **Predefinito per le nuove attività** in una cartella di questo dispositivo che solo Dayline e le sue estensioni possono leggere. Quando Siri chiede quale casella In arrivo intendi, riceve a sua volta questi nomi. Gli account crittografati non vengono mai nominati in nessuno dei due casi.

Anche un’attività aggiunta con Siri o Comandi Rapidi può restare in attesa in questa cartella. Succede se il suo account non è aperto e Dayline non riesce a confermare in tempo con il server che lo spazio di lavoro esiste ancora. Il titolo dell’attività e l’eventuale data restano lì non crittografati finché l’attività non viene aggiunta all’account o non esci da quell’account.

## Account crittografati

Se il tuo account usa la crittografia end-to-end, Dayline mostra le tue attività solo dopo lo sblocco. Una nuova sessione inizia, per esempio, quando esci da Dayline e lo riapri o quando cambi server. Dayline non salva la tua passphrase né la tua chiave di recupero.

- Dayline riconosce un account crittografato quando accedi. Lo sblocchi su questo dispositivo a ogni nuova sessione con la passphrase o la chiave di recupero dell’app web di OpenTodo.
- Titoli, note e nomi personali vengono crittografati sul dispositivo prima della sincronizzazione.
- I progetti condivisi restano in chiaro. Dayline chiede conferma prima che contenuti personali finiscano in un progetto condiviso e trattiene le modifiche che non può inviare in modo sicuro.
- Dayline non passa il testo delle attività a widget o Spotlight, quindi lì non viene salvato, indicizzato o mostrato in anteprima. Il widget **Oggi** riceve solo il numero delle attività in Oggi dopo che hai sbloccato l’account. Questo numero può restare lì fino alla fine della tua giornata, anche se Dayline è chiuso. Quando salvi da un’altra app, la nuova attività resta crittografata su questo dispositivo finché Dayline non può aggiungerla all’account sbloccato. Uscendo dall’account elimini le attività in attesa. Le notifiche non nominano mai un’attività. Il riconoscimento dell’aggiunta rapida sul server e la ricerca di indirizzi sono disattivati e i promemoria in un luogo non arrivano.
- Dopo lo sblocco dell’account, la ricerca in Dayline trova anche titoli e note crittografati. Allora funzionano anche Siri, Comandi Rapidi, l’Inserimento rapido su Mac e Apple Watch, ma non con tutte le attività. L’orologio non salva le attività che mostra. Ciò che detti, dici a Siri o inserisci in un comando rapido passa dal sistema prima che Dayline possa crittografarlo. Quando condividi, **Copia testo** mette il testo negli appunti senza crittografia. Altre app possono leggerlo lì finché non copi qualcos’altro. Le nuove bozze dell’aggiunta rapida restano solo in memoria e vanno perse al termine della sessione.
- Attivare la crittografia, trasferirvi le attività esistenti e cambiare la passphrase o la chiave di recupero restano nell’app web.

## Limiti degli account crittografati

Questi limiti valgono anche dopo lo sblocco dell’account:

- I widget mostrano solo un numero. Le tue attività non compaiono in Spotlight e i promemoria in un luogo non scattano.
- L’account non compare mai in **Elenchi combinati** e non può essere scelto in **Predefinito per le nuove attività**.
- Se una modifica al progetto condiviso stesso riguarda anche altri progetti, usa l’app web di OpenTodo, per esempio per archiviare un progetto con sottoprogetti attivi. Se sei online, puoi comunque spostare un’attività [direttamente in un altro progetto condiviso](shared-projects.md).
- Per completare o saltare un’[attività ripetuta](repeating-tasks.md) personale con un luogo, usa l’app web di OpenTodo.

## Tieni il testo dell’aggiunta rapida sul dispositivo

Per impostazione predefinita, Dayline riconosce date, priorità e progetti su questo dispositivo. Se hai attivato il riconoscimento sul server, disattiva **Usa il riconoscimento sul server** in **Impostazioni** › **Aggiunta rapida**. Il testo viene allora inviato solo quando salvi l’attività. **Riconosci date, priorità e #progetti** può restare attivo.

## Altri casi in cui viene trasmesso qualcosa

- **Apri in Mappe** passa quel singolo luogo a Mappe.
- **Segnala un problema** apre GitHub nel browser con la versione dell’app, il tipo di dispositivo e la versione del sistema già compilati.
- **Copia diagnostica** copia dettagli tecnici da incollare tu stesso. Non contengono testo delle attività, token né l’indirizzo del server.

I link ad altre app nelle note, nei commenti e nell’origine delle attività si aprono solo se hai consentito l’app. L’elenco **Link ad altre app** in **Impostazioni** › **Privacy** all’inizio è vuoto e si sincronizza con il tuo account. Prima di aprire un link, Dayline mostra l’indirizzo completo e ti chiede conferma. Puoi disattivare questa richiesta per un’app su questo dispositivo. Per ricevere di nuovo la richiesta, attiva **Chiedi prima di aprire su questo dispositivo**. Se rimuovi un’app dall’elenco, i suoi link tornano a essere testo su tutti i tuoi dispositivi.

Trovi lo stesso riepilogo in **Impostazioni** › **Privacy**, con un link all’[informativa sulla privacy](https://dayline-todo.app/privacy). Questo aiuto fa parte dell’app e funziona senza connessione.
