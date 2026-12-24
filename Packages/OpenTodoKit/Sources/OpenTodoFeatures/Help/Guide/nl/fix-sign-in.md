<!-- keywords: inloggen mislukt, ongeldig token, opnieuw inloggen, verlopen, niet bereikbaar, cloudflare blokkeert, sessie, 401, certificaat, werkt niet, oidc, toegangssleutel, passkey, identiteitsprovider, pocketid, wachtwoordzin, herstelsleutel, ontgrendelen, versleuteld account -->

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

Gebruik je meerdere servers, dan kan een oranje stip op je accountafbeelding of naast de naam boven in de navigatiekolom betekenen dat je bij een andere server opnieuw moet inloggen. Open daar het menu en kies de server met de vermelding **Log opnieuw in…**. Dayline wisselt dan naar die server en vraagt je in te loggen.

## Toegangssleutels of je eigen provider werken niet

Kies **Ga door in browser**. Dat werkt met elke inlogmethode van je server. Toegangssleutels en Google werken niet bij het inloggen in de app, dus een provider die met toegangssleutels inlogt, zoals PocketID, heeft de browser nodig. Cloudflare kan je daarna in de browser vragen het inloggen te bevestigen.

## De browserpagina blijft hangen

Laad de pagina opnieuw in de browser. Je kunt ook annuleren en **Log in met e-mailcode** kiezen, dat in de app blijft. Google en toegangssleutels werken alleen in de browser.

## Cloudflare blokkeert de app

Zie je **Cloudflare blokkeert de app**, dan kan alleen de eigenaar van de server het oplossen. Die heeft een regel nodig die de OpenTodo-API doorlaat.

## Je account gebruikt end-to-end-versleuteling

Na het inloggen vraagt Dayline om de wachtwoordzin of herstelsleutel uit de OpenTodo-webapp. In elke nieuwe sessie vraagt het er opnieuw om. Voor het ontgrendelen is een verbinding met je server nodig. Zie [Wat je apparaat verlaat](privacy.md).

Als je annuleert, blijven je taken verborgen. Kies **Ontgrendel** om het opnieuw te proberen. Log je in plaats daarvan uit, dan raak je wijzigingen kwijt die nog niet zijn gesynchroniseerd en projecten die alleen op dit apparaat staan. Dayline kan een vergeten wachtwoordzin niet herstellen. Gebruik je herstelsleutel of de webapp.

Is de versleuteling ingeschakeld nadat je was ingelogd, of heb je het account met een eerdere versie van Dayline gebruikt, dan kan Dayline je vragen opnieuw in te loggen. Kies **Log in** in het bericht. Log niet eerst uit, want dan verlies je wijzigingen die nog niet zijn gesynchroniseerd en projecten die alleen op dit apparaat staan. Verwijder nooit de app of de gegevens ervan om het ontgrendelen over te slaan.

Kom je er nog steeds niet uit? [Vraag om hulp](get-support.md).
