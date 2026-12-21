<!-- keywords: accesso non riuscito, token non valido, accedi di nuovo, scaduto, irraggiungibile, cloudflare blocca, sessione, 401, certificato, non funziona, oidc, passkey, provider di identità, pocketid -->

# Risolvi i problemi di accesso

La maggior parte dei problemi dipende dall’indirizzo, dal token o da un accesso Cloudflare scaduto. Le tue attività e le modifiche non inviate restano sul dispositivo mentre risolvi.

## Dayline non trova il server

1. Apri lo stesso indirizzo nel browser di questo dispositivo.
2. Se non si carica nemmeno lì, il problema è il server o la tua rete.
3. Controlla l’indirizzo in Dayline. I server pubblici richiedono `https://`.
4. Per un server di casa, collegati alla rete di casa e consenti a Dayline di usare la rete locale nelle impostazioni di sistema.

## Il token non funziona

Copia di nuovo il token, senza spazi prima o dopo. Se Dayline dice **Questo token non può sincronizzare**, creane uno nuovo nell’app web di OpenTodo con *Full access* per tutti gli spazi di lavoro.

## Dayline ti chiede di accedere di nuovo

Con Cloudflare Access, l’accesso termina dopo un tempo stabilito dal proprietario del server. Scegli **Accedi** nel messaggio ed esegui di nuovo l’accesso. Le modifiche fatte nel frattempo vengono inviate subito dopo.

## Le passkey o il tuo provider non funzionano

Scegli **Continua nel browser**. Funziona con tutti i metodi di accesso del tuo server. Le passkey e Google non funzionano nell’accesso dentro l’app, quindi un provider che accede con le passkey, come PocketID, ha bisogno del browser. Cloudflare potrebbe poi chiederti nel browser di confermare l’accesso.

## La pagina del browser è bloccata

Ricarica la pagina nel browser. Puoi anche annullare e scegliere **Accedi con codice via email**, che resta dentro l’app. Google e le passkey funzionano solo nel browser.

## Cloudflare blocca l’app

Se vedi **Cloudflare sta bloccando l’app**, solo il proprietario del server può risolvere. Serve una regola che lasci passare l’API di OpenTodo.

## Il tuo account usa la crittografia end-to-end

La versione 1.0 esegue l’accesso, ma mostra un segnaposto al posto del testo crittografato. Vedi [Cosa lascia il tuo dispositivo](privacy.md).

La versione 1.1 è in sviluppo e non è ancora stata pubblicata. È previsto che, dopo l’accesso, chieda la passphrase o la chiave di recupero dell’app web di OpenTodo. Se annulli, puoi riprovare o uscire. Dayline non può reimpostare una passphrase dimenticata. Usa la chiave di recupero o l’app web.

Se hai usato un account crittografato con una versione precedente, lascia sincronizzare le modifiche in attesa prima di uscire e accedere di nuovo. Non eliminare mai l’app o i suoi dati per superare lo sblocco.

Ancora bloccato? [Ottieni assistenza](get-support.md).
