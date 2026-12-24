<!-- keywords: accesso non riuscito, token non valido, accedi di nuovo, scaduto, irraggiungibile, cloudflare blocca, sessione, 401, certificato, non funziona, oidc, passkey, provider di identità, pocketid, passphrase, chiave di recupero, sbloccare, account crittografato -->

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

Se usi più server, un punto arancione sulla foto del tuo account o accanto al nome in cima alla barra laterale può indicare che un altro server richiede un nuovo accesso. Apri lì il menu e scegli il server con l’indicazione **Accedi di nuovo…**. Dayline passa a quel server e ti chiede di accedere.

## Le passkey o il tuo provider non funzionano

Scegli **Continua nel browser**. Funziona con tutti i metodi di accesso del tuo server. Le passkey e Google non funzionano nell’accesso dentro l’app, quindi un provider che accede con le passkey, come PocketID, ha bisogno del browser. Cloudflare potrebbe poi chiederti nel browser di confermare l’accesso.

## La pagina del browser è bloccata

Ricarica la pagina nel browser. Puoi anche annullare e scegliere **Accedi con codice via email**, che resta dentro l’app. Google e le passkey funzionano solo nel browser.

## Cloudflare blocca l’app

Se vedi **Cloudflare sta bloccando l’app**, solo il proprietario del server può risolvere. Serve una regola che lasci passare l’API di OpenTodo.

## Il tuo account usa la crittografia end-to-end

Dopo l’accesso, Dayline chiede la passphrase o la chiave di recupero dell’app web di OpenTodo. La chiede di nuovo a ogni nuova sessione e per sbloccare l’account ha bisogno di una connessione al tuo server. Vedi [Cosa lascia il tuo dispositivo](privacy.md).

Se annulli, le tue attività restano nascoste. Scegli **Sblocca** per riprovare. Se invece esci dall’account, perdi le modifiche non ancora sincronizzate e i progetti presenti solo su questo dispositivo. Dayline non può reimpostare una passphrase dimenticata. Usa la chiave di recupero o l’app web.

Se la crittografia è stata attivata dopo il tuo accesso, o se hai usato l’account con una versione precedente di Dayline, Dayline può chiederti di accedere di nuovo. Scegli **Accedi** nel messaggio. Non uscire prima dall’account, perché le modifiche non ancora sincronizzate e i progetti presenti solo su questo dispositivo andrebbero persi. Non eliminare mai l’app o i suoi dati per superare lo sblocco.

Ancora bloccato? [Ottieni assistenza](get-support.md).
