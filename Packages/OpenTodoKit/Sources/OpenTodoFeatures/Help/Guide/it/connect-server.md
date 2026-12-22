<!-- keywords: accesso, accedere, login, token api, cloudflare, url, indirizzo, account, http, https, token di servizio, esci, oidc, passkey, provider di identità, pocketid, keycloak, authentik -->

# Collega il tuo server

Ti servono due cose: l’indirizzo con cui apri OpenTodo nel browser e un token API dall’app web di OpenTodo.

Se usi la crittografia end-to-end, leggi [Cosa lascia il tuo dispositivo](privacy.md) prima di accedere. Usa l’app web di OpenTodo per lavorare con testo crittografato.

## Crea un token

1. Apri OpenTodo nel browser.
2. Vai in *Settings › Integrations › API tokens*.
3. Crea un token con *Full access* e copialo. Un token di sola lettura non può salvare le tue modifiche.

## Accedi

1. In Dayline, scegli **Connetti un server**.
2. Inserisci l’**Indirizzo del server**, per esempio `opentodo.example.com`, e scegli **Continua**.
3. Incolla il token in **Token API** e scegli **Accedi**.

> [!IMPORTANT]
> Dayline supporta `http://` solo sulle reti locali. HTTP invia il tuo token e le tue attività senza crittografia. Usa HTTPS ogni volta che puoi. Con HTTP, controlla l’indirizzo nella schermata del token e consenti la connessione solo su una rete affidabile. Se torni alla schermata dell’indirizzo, Dayline lo chiede di nuovo.

Dayline carica poi una copia delle tue attività su questo dispositivo. Ripeti questi passaggi su ogni iPhone, iPad o Mac. Apple Watch usa l’account selezionato sul tuo iPhone.

## Se Cloudflare Access protegge il tuo server

Dayline rileva la protezione e ti chiede come superarla. **Continua nel browser** apre l’accesso nel browser. Funziona con tutti i metodi di accesso del tuo server, come Google, GitHub, le passkey o il tuo provider di identità, ad esempio PocketID, Authentik o Keycloak. **Accedi con codice via email** apre l’accesso dentro l’app, con un PIN monouso via email. Con un token di servizio fornito dal proprietario del server, scegli **Usa token di servizio**. Dopo ti servirà comunque il tuo token di OpenTodo.

## Usa più server

In **Impostazioni** › **Account e server**, scegli “Aggiungi server” e accedi allo stesso modo. Il cambio di server vale per tutte le finestre. Si sincronizza solo il server selezionato. Le attività non ancora sincronizzate restano con il loro server e vengono inviate quando lo selezioni di nuovo.

Solo il server selezionato può inviarti notifiche. I promemoria degli altri server vengono sospesi. Quando selezioni di nuovo un server, riprendono i suoi promemoria non ancora scaduti, anche quelli posticipati. Quelli scaduti restano silenziosi.

Puoi dare a ogni server un nome a tua scelta. Questi nomi restano su questo dispositivo e non cambiano nulla sul server.

## Esci

Per rimuovere un account, seleziona il suo server e lascia sincronizzare le modifiche in attesa. Poi scegli **Esci…** in **Impostazioni** › **Account e server**. Vengono rimossi solo questo account e la sua copia su questo dispositivo. Le tue attività restano sul server e gli altri server restano collegati. Se alcune modifiche non sono ancora state inviate, Dayline ti avvisa prima.

L’accesso non riesce? Consulta [Risolvi i problemi di accesso](fix-sign-in.md).
