<!-- keywords: accesso, accedere, login, token api, cloudflare, url, indirizzo, account, http, https, token di servizio, esci, oidc, passkey, provider di identità, pocketid, keycloak, authentik, cambiare server, aggiungere server, elenchi combinati -->

# Collega il tuo server

Ti servono due cose: l’indirizzo con cui apri OpenTodo nel browser e un token API dall’app web di OpenTodo.

Se usi la crittografia end-to-end, tieni a portata di mano la passphrase o la chiave di recupero dell’app web di OpenTodo. Dayline la chiede dopo l’accesso e a ogni nuova sessione. [Cosa lascia il tuo dispositivo](privacy.md) spiega cosa viene crittografato e cosa non è disponibile per gli account crittografati.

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

Su iPhone e iPad, apri **Impostazioni** › **Account e server** e scegli **Aggiungi server…**. Su Mac, scegli *File* › **Aggiungi server…**. Poi accedi allo stesso modo. Dayline apre subito il nuovo server.

Per cambiare server, usa il menu con i tuoi server. Per sapere dove si trova, consulta [Orientati in Dayline](find-your-way.md). Il cambio di server vale per tutte le finestre. Le modifiche non sincronizzate continuano ad appartenere al loro server. Restano su questo dispositivo finché Dayline non sincronizza quel server, per esempio quando lo selezioni di nuovo.

I promemoria a un orario possono arrivare da tutti i tuoi server, qualunque sia quello selezionato. Se **Promemoria** è attivo e le notifiche sono consentite, Dayline sincronizza anche gli altri server quando lo apri e quando il sistema gli permette di aggiornarsi in background, ma non di continuo. Vale solo per gli account senza crittografia con l’accesso ancora attivo. Per saperne di più, consulta [Ricevi promemoria](reminders.md).

Nel menu con i tuoi server, **Gestisci server…** apre **Impostazioni** › **Account e server**, dove li trovi tutti. Lì puoi accedere di nuovo o dare a un server un nome a tua scelta. Questi nomi restano su questo dispositivo e non cambiano nulla sul server.

In **Elenchi combinati** vedi insieme le attività di più server. Su iPhone e iPad si apre dallo stesso menu, su Mac sotto **Preferiti** nella barra laterale o dal menu *Vista*. Servono almeno due server e l’account selezionato non deve usare la crittografia. Gli account crittografati non compaiono mai. Se un server richiede un nuovo accesso, le sue attività restano nascoste finché non lo selezioni e accedi di nuovo.

Scegli un elenco, come “In arrivo” o “In programma”, oppure cerca un’attività. “Nuova vista” salva una selezione di spazi di lavoro con un nome a tua scelta. Finché quella vista è selezionata, gli elenchi e la ricerca comprendono solo quegli spazi di lavoro. Le viste restano su questo dispositivo.

I server non selezionati sono indicati come “Copia locale” con l’ora dell’ultima sincronizzazione. “Aggiorna” rilegge queste copie, ma non contatta i server. Se apri un’attività di un altro server, tutte le finestre passano a quel server, che a quel punto si sincronizza.

Per aggiungere un’attività, scegli “Nuova attività” e poi un server e uno spazio di lavoro. Se hai impostato **Predefinito per le nuove attività** in **Impostazioni** › **Aggiunta rapida** o è visibile un solo spazio di lavoro, l’aggiunta rapida si apre direttamente lì. Anche l’aggiunta su un altro server cambia tutte le finestre. Prima di scrivere, controlla il server e lo spazio di lavoro in alto. Puoi cambiarli solo finché l’aggiunta rapida è vuota.

## Esci

Per rimuovere un account, passa al suo server e lascia sincronizzare le modifiche in attesa. Poi scegli **Esci…** in **Impostazioni** › **Account e server**. Con più server, seleziona prima nell’elenco quello aperto. Vengono rimossi solo questo account e la sua copia su questo dispositivo. Ciò che è già sul server resta lì e gli altri server restano collegati. Se alcune modifiche non sono ancora state inviate, Dayline ti avvisa prima.

> [!IMPORTANT]
> Uscendo dall’account vengono eliminati anche i progetti presenti solo su questo dispositivo. Dopo il ripristino del server, Dayline potrebbe non riuscire a confermare che un progetto che era tuo e che hai condiviso sia ancora tuo. In questo caso lo conserva su questo dispositivo senza inviarne né eliminarne nulla, anche dopo che hai ignorato il messaggio. Questa copia può essere l’unica, anche se non ci sono modifiche in attesa. Consulta [Risolvi i problemi di sincronizzazione](fix-sync.md).

Quando passi da un server collegato a un altro, ogni copia resta su questo dispositivo. Se invece accedi di nuovo con un token di un altro account e confermi il cambio, quell’account sostituisce quello attuale. Dayline elimina allora la copia dell’account sostituito, come quando esci.

L’accesso non riesce? Consulta [Risolvi i problemi di accesso](fix-sign-in.md).
