<!-- keywords: inloggen, aanmelden, api-token, api token, token, cloudflare, url, adres, account, http, https, servicetoken, uitloggen, oidc, toegangssleutel, passkey, identiteitsprovider, pocketid, keycloak, authentik, server wisselen, server toevoegen, gecombineerde lijsten -->

# Verbind je server

Je hebt twee dingen nodig: het adres waarmee je OpenTodo in een browser opent, en een API-token uit de OpenTodo-webapp.

Gebruik je end-to-end-versleuteling, houd dan de wachtwoordzin of herstelsleutel uit de OpenTodo-webapp bij de hand. Dayline vraagt erom nadat je hebt ingelogd en in elke nieuwe sessie. In [Wat je apparaat verlaat](privacy.md) lees je wat er wordt versleuteld en wat niet beschikbaar is voor versleutelde accounts.

## Maak een token aan

1. Open OpenTodo in je browser.
2. Ga naar *Settings › Integrations › API tokens*.
3. Maak een token aan met *Full access* en kopieer het. Een token met alleen leesrechten kan je wijzigingen niet bewaren.

## Log in

1. Kies in Dayline **Maak verbinding met server**.
2. Voer het **Serveradres** in, bijvoorbeeld `opentodo.example.com`, en kies **Ga door**.
3. Plak je token onder **API-token** en kies **Log in**.

> [!IMPORTANT]
> Dayline ondersteunt `http://` alleen op lokale netwerken. HTTP verstuurt je token en taken zonder versleuteling. Gebruik waar mogelijk HTTPS. Controleer bij HTTP het adres op het tokenscherm en sta de verbinding alleen toe op een vertrouwd netwerk. Ga je terug naar het adresscherm, dan vraagt Dayline het opnieuw.

Daarna laadt Dayline een kopie van je taken op dit apparaat. Herhaal deze stappen op elke iPhone, iPad of Mac. De Apple Watch gebruikt het account dat op je iPhone is geselecteerd.

## Als Cloudflare Access je server beschermt

Dayline merkt de beveiliging op en vraagt hoe je erlangs wilt. **Ga door in browser** opent het inloggen in je browser. Dat werkt met elke inlogmethode van je server, zoals Google, GitHub, toegangssleutels of je eigen identiteitsprovider zoals PocketID, Authentik of Keycloak. **Log in met e-mailcode** opent het inloggen in de app, voor een eenmalige pincode per e-mail. Heb je een servicetoken van de eigenaar van de server, kies dan **Gebruik servicetoken**. Daarna heb je nog steeds je OpenTodo-token nodig.

## Gebruik meerdere servers

Open op de iPhone en iPad **Instellingen** › **Account en server** en kies **Voeg server toe…**. Kies op de Mac *Archief* › **Voeg server toe…**. Log daarna op dezelfde manier in. Dayline opent de nieuwe server meteen.

Om te wisselen gebruik je het menu met je servers. Waar je dat vindt, lees je in [Je weg vinden](find-your-way.md). Wisselen van server geldt voor alle vensters. Wijzigingen die nog niet zijn gesynchroniseerd, blijven bij hun server horen. Ze blijven op dit apparaat totdat Dayline die server synchroniseert, bijvoorbeeld wanneer je die weer selecteert.

Herinneringen op een tijdstip kunnen van al je servers komen, welke er ook is geselecteerd. Staat **Herinneringen** aan en zijn meldingen toegestaan, dan synchroniseert Dayline ook je andere servers wanneer je het opent en wanneer het systeem vernieuwen op de achtergrond toestaat, maar niet voortdurend. Dit geldt alleen voor accounts zonder versleuteling waarbij je nog bent ingelogd. Meer hierover lees je in [Herinneringen krijgen](reminders.md).

**Beheer servers…** in het menu met je servers opent **Instellingen** › **Account en server**, waar ze allemaal staan. Daar kun je opnieuw inloggen of een server een eigen naam geven. Deze namen blijven op dit apparaat en veranderen niets op de server.

In **Gecombineerde lijsten** zie je taken van meerdere servers bij elkaar. Op de iPhone en iPad open je ze via hetzelfde menu, op de Mac onder **Favorieten** in de navigatiekolom of via het menu *Weergave*. Je hebt minstens twee servers nodig en het geselecteerde account mag geen versleuteling gebruiken. Versleutelde accounts staan er nooit bij. Moet je bij een server opnieuw inloggen, dan blijven de taken ervan verborgen totdat je die server selecteert en weer inlogt.

Kies een lijst zoals “Inbox” of “Binnenkort”, of zoek een taak. “Nieuwe weergave” legt een selectie van werkruimtes vast onder een eigen naam. Zolang die weergave is geselecteerd, omvatten de lijsten en het zoeken alleen die werkruimtes. Weergaven blijven op dit apparaat.

Servers die niet zijn geselecteerd, zijn gemarkeerd als “Lokale kopie” met het tijdstip van hun laatste synchronisatie. “Vernieuw” leest die kopieën opnieuw, maar maakt geen verbinding met de servers. Open je een taak van een andere server, dan gaan alle vensters naar die server, die daarna synchroniseert.

Om een taak toe te voegen, kies je “Nieuwe taak” en daarna een server en werkruimte. Heb je onder **Instellingen** › **Snel toevoegen** een **Standaard voor nieuwe taken** ingesteld of wordt er maar één werkruimte getoond, dan gaat Snel toevoegen daar meteen open. Ook bij toevoegen op een andere server wisselen alle vensters. Controleer de server en werkruimte bovenaan voordat je typt. Je kunt ze alleen wijzigen zolang Snel toevoegen leeg is.

## Log uit

Om een account te verwijderen, wissel je naar de bijbehorende server en laat je wachtende wijzigingen synchroniseren. Kies daarna **Log uit…** onder **Instellingen** › **Account en server**. Heb je meerdere servers, selecteer daar dan eerst de geopende server in de lijst. Alleen dit account en de kopie ervan op dit apparaat worden verwijderd. Wat al op de server staat, blijft daar en je andere servers blijven verbonden. Zijn er wijzigingen die nog niet zijn verstuurd, dan waarschuwt Dayline je eerst.

> [!IMPORTANT]
> Als je uitlogt, worden ook projecten verwijderd die alleen op dit apparaat staan. Nadat de server is hersteld, kan Dayline mogelijk niet bevestigen dat een project dat van jou was en dat je hebt gedeeld, nog van jou is. Dayline bewaart het dan op dit apparaat zonder er iets van te versturen of te verwijderen, ook nadat je het bericht hebt gesloten. Deze kopie kan de enige zijn, ook als er geen wijzigingen wachten. Zie [Los synchronisatieproblemen op](fix-sync.md).

Als je tussen verbonden servers wisselt, blijft elke kopie op dit apparaat. Maar als je opnieuw inlogt met een token van een ander account en de wissel bevestigt, vervangt dat account het huidige. Dayline verwijdert dan de kopie van het vervangen account, net als wanneer je uitlogt.

Lukt het inloggen niet? Zie [Los inlogproblemen op](fix-sign-in.md).
