<!-- keywords: inloggen, aanmelden, api-token, api token, token, cloudflare, url, adres, account, http, https, servicetoken, uitloggen, oidc, toegangssleutel, passkey, identiteitsprovider, pocketid, keycloak, authentik -->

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

Kies onder **Instellingen** › **Account en server** “Voeg server toe” en log op dezelfde manier in. Wisselen van server geldt voor alle vensters. Wijzigingen die nog niet zijn gesynchroniseerd, blijven bij hun server horen. Ze blijven op dit apparaat totdat Dayline die server synchroniseert, bijvoorbeeld wanneer je die weer selecteert.

Herinneringen op een tijdstip kunnen van al je servers komen, welke er ook is geselecteerd. Staat **Herinneringen** aan en zijn meldingen toegestaan, dan synchroniseert Dayline ook je andere servers wanneer je het opent en wanneer het systeem vernieuwen op de achtergrond toestaat, maar niet voortdurend. Dit geldt alleen voor accounts zonder versleuteling waarbij je nog bent ingelogd. Meer hierover lees je in [Herinneringen krijgen](reminders.md).

Je kunt elke server een eigen naam geven. Deze namen blijven op dit apparaat en veranderen niets op de server.

In “Gecombineerde lijsten” zie je taken van meerdere servers bij elkaar. Open ze via de navigatiekolom, of via “Projecten” als Dayline tabbladen toont. Je hebt minstens twee servers nodig en het geselecteerde account mag geen versleuteling gebruiken. Versleutelde accounts staan er nooit bij. Moet je bij een server opnieuw inloggen, dan blijven de taken ervan verborgen totdat je die server selecteert en weer inlogt.

Kies een lijst zoals “Inbox” of “Binnenkort”, of zoek een taak. “Nieuwe weergave” legt een selectie van werkruimtes vast onder een eigen naam. Zolang die weergave is geselecteerd, omvatten de lijsten en het zoeken alleen die werkruimtes. Weergaven blijven op dit apparaat.

Servers die niet zijn geselecteerd, zijn gemarkeerd als “Lokale kopie” met het tijdstip van hun laatste synchronisatie. “Vernieuw” leest die kopieën opnieuw, maar maakt geen verbinding met de servers. Open je een taak van een andere server, dan gaan alle vensters naar die server, die daarna synchroniseert.

Om een taak toe te voegen, kies je “Nieuwe taak” en daarna een server en werkruimte. Heb je een standaard ingesteld of wordt er maar één werkruimte getoond, dan gaat Snel toevoegen daar meteen open. Ook bij toevoegen op een andere server wisselen alle vensters. Controleer de server en werkruimte bovenaan voordat je typt. Je kunt ze alleen wijzigen zolang Snel toevoegen leeg is.

## Log uit

Om een account te verwijderen, selecteer je de bijbehorende server en laat je wachtende wijzigingen synchroniseren. Kies daarna **Log uit…** onder **Instellingen** › **Account en server**. Alleen dit account en de kopie ervan op dit apparaat worden verwijderd. Je taken blijven op de server en je andere servers blijven verbonden. Zijn er wijzigingen die nog niet zijn verstuurd, dan waarschuwt Dayline je eerst.

Lukt het inloggen niet? Zie [Los inlogproblemen op](fix-sign-in.md).
