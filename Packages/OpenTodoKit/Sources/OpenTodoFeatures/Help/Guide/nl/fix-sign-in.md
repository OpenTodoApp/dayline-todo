<!-- keywords: inloggen mislukt, ongeldig token, opnieuw inloggen, verlopen, niet bereikbaar, cloudflare blokkeert, sessie, 401, certificaat, werkt niet, oidc, toegangssleutel, passkey, identiteitsprovider, pocketid -->

# Los inlogproblemen op

De meeste problemen komen door het adres, het token of een verlopen Cloudflare-login. Je taken en niet-verstuurde wijzigingen blijven op het apparaat terwijl je ze oplost.

## Dayline vindt de server niet

1. Open hetzelfde adres in de browser van dit apparaat.
2. Laadt het daar ook niet, dan ligt het probleem bij de server of je netwerk.
3. Controleer het adres in Dayline. Openbare servers hebben `https://` nodig.
4. Maak voor een server thuis verbinding met je thuisnetwerk en sta Dayline in de systeeminstellingen toe het lokale netwerk te gebruiken.

## Het token werkt niet

Kopieer het token opnieuw, zonder spaties ervoor of erna. Zegt Dayline **Dit token kan niet synchroniseren**, maak dan in de OpenTodo-webapp een nieuw token aan met *Full access* voor alle werkruimten.

## Dayline vraagt je opnieuw in te loggen

Met Cloudflare Access verloopt je login na een tijd die de eigenaar van de server instelt. Kies **Log in** in het bericht en log nog een keer in. Wijzigingen die je in de tussentijd hebt gemaakt, worden daarna verstuurd.

## Toegangssleutels of je eigen provider werken niet

Kies **Ga door in browser**. Dat werkt met elke inlogmethode van je server. Toegangssleutels en Google werken niet bij het inloggen in de app, dus een provider die met toegangssleutels inlogt, zoals PocketID, heeft de browser nodig. Cloudflare kan je daarna in de browser vragen het inloggen te bevestigen.

## De browserpagina blijft hangen

Laad de pagina opnieuw in de browser. Je kunt ook annuleren en **Log in met e-mailcode** kiezen, dat in de app blijft. Google en toegangssleutels werken alleen in de browser.

## Cloudflare blokkeert de app

Zie je **Cloudflare blokkeert de app**, dan kan alleen de eigenaar van de server het oplossen. Die heeft een regel nodig die de OpenTodo-API doorlaat.

## Je account gebruikt end-to-end-versleuteling

Versie 1.0 logt in, maar toont een plaatsaanduiding voor versleutelde tekst. Zie [Wat je apparaat verlaat](privacy.md).

Versie 1.1 is in ontwikkeling en nog niet uitgebracht. Het plan is dat deze na het inloggen vraagt om de wachtwoordzin of herstelsleutel uit de OpenTodo-webapp. Als je annuleert, kun je het opnieuw proberen of uitloggen. Dayline kan een vergeten wachtwoordzin niet herstellen. Gebruik je herstelsleutel of de webapp.

Heb je een versleuteld account met een eerdere versie gebruikt, laat wachtende wijzigingen dan eerst synchroniseren voordat je uitlogt en opnieuw inlogt. Verwijder nooit de app of de gegevens ervan om het ontgrendelen over te slaan.

Kom je er nog steeds niet uit? [Vraag om hulp](get-support.md).
