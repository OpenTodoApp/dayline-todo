<!-- keywords: gegevens, tracking, analyse, beveiliging, locatie, agenda, versleuteling, avg, gdpr, wie kan het zien, wachtwoordzin, herstelsleutel, versleuteld account -->

# Wat je apparaat verlaat

Dayline praat met de server die je verbindt, en met geen eigen dienst. Er is geen Dayline-account, geen reclame en geen analyse.

## Waar je gegevens zijn

| Gegevens | Waar ze naartoe gaan |
| --- | --- |
| Taken, projecten en opmerkingen | Je server en dit apparaat |
| Waar je naar zoekt | Blijft op dit apparaat |
| Tekst in Snel toevoegen tijdens het typen | Standaard op dit apparaat. Alleen op je server als je serverherkenning inschakelt. |
| Zoeken naar een adres | Je server en zijn kaartaanbieder |
| Je positie | Blijft op dit apparaat |
| Agenda-activiteiten | Blijven op dit apparaat |
| Inloggegevens | De sleutelhanger van dit apparaat en je server |

Staat je server achter Cloudflare, dan loopt de verbinding via Cloudflare. Wie je server beheert, kan toegang hebben tot wat erop is opgeslagen.

Bij meerdere accounts moet het deelmenu weten waar het kan bewaren. Daarvoor bewaart Dayline de namen van je onversleutelde accounts, hun werkruimtes en de **Standaard voor nieuwe taken** in een map op dit apparaat die alleen Dayline en zijn extensies kunnen lezen. Als Siri vraagt welke Inbox je bedoelt, krijgt Siri deze namen ook. Versleutelde accounts worden in geen van beide gevallen bij naam genoemd.

Ook een taak die je met Siri of Opdrachten toevoegt, kan in deze map wachten. Dat gebeurt als het bijbehorende account niet open is en Dayline niet op tijd bij de server kan nagaan of de werkruimte nog bestaat. De titel van de taak en een eventuele vervaldatum blijven daar dan onversleuteld staan totdat de taak aan het account is toegevoegd of je uitlogt bij dat account.

## Versleutelde accounts

Gebruikt je account end-to-end-versleuteling, dan toont Dayline je taken pas nadat je het hebt ontgrendeld. Een nieuwe sessie begint bijvoorbeeld wanneer je Dayline stopt en weer opent of van server wisselt. Dayline bewaart je wachtwoordzin en herstelsleutel niet.

- Dayline herkent een versleuteld account wanneer je inlogt. Je ontgrendelt het in elke nieuwe sessie op dit apparaat met de wachtwoordzin of herstelsleutel uit de OpenTodo-webapp.
- Persoonlijke titels, notities en namen worden op het apparaat versleuteld voordat ze synchroniseren.
- Gedeelde projecten blijven gewone tekst. Dayline vraagt het voordat persoonlijke inhoud in een gedeeld project terechtkomt en houdt wijzigingen tegen die het niet veilig kan versturen.
- Dayline geeft geen taaktekst door aan widgets of Spotlight, dus daar wordt er niets van bewaard, geïndexeerd of als voorvertoning getoond. De widget **Vandaag** krijgt alleen het aantal taken in Vandaag nadat je het account hebt ontgrendeld. Dat aantal kan daar blijven staan tot je dag voorbij is, ook als Dayline is gestopt. Als je een taak vanuit een andere app bewaart, blijft die versleuteld op dit apparaat staan totdat Dayline hem aan het ontgrendelde account kan toevoegen. Als je uitlogt, worden wachtende taken verwijderd. Meldingen noemen nooit een taak. Herkenning van Snel toevoegen op de server en zoeken naar adressen staan uit, en herinneringen op een locatie komen niet binnen.
- Als het account ontgrendeld is, vindt zoeken in Dayline ook versleutelde titels en notities. Siri, Opdrachten, Snelle invoer op de Mac en de Apple Watch werken dan ook, maar niet met elke taak. De Watch bewaart de getoonde taken niet. Wat je dicteert, tegen Siri zegt of in een opdracht zet, gaat via het systeem voordat Dayline het kan versleutelen. Bij het delen zet **Kopieer tekst** de tekst onversleuteld op het klembord. Andere apps kunnen de tekst daar lezen tot je iets anders kopieert. Nieuwe concepten van Snel toevoegen blijven alleen in het geheugen en gaan verloren wanneer de sessie eindigt.
- Versleuteling inschakelen, bestaande taken overzetten en de wachtwoordzin of herstelsleutel wijzigen blijft in de webapp.

## Beperkingen van versleutelde accounts

Deze beperkingen gelden ook nadat je het account hebt ontgrendeld:

- Widgets tonen alleen een aantal. Je taken verschijnen niet in Spotlight en herinneringen op een locatie gaan niet af.
- Het account staat nooit in **Gecombineerde lijsten** en kan niet de **Standaard voor nieuwe taken** zijn.
- Raakt een wijziging van een gedeeld project zelf ook andere projecten, gebruik dan de OpenTodo-webapp, bijvoorbeeld om een project met actieve subprojecten te archiveren. Een taak kun je nog steeds [rechtstreeks naar een ander gedeeld project](shared-projects.md) verplaatsen als je online bent.
- Gebruik de OpenTodo-webapp om een persoonlijke [herhalende taak](repeating-tasks.md) met een plaats te voltooien of over te slaan.

## Houd tekst uit Snel toevoegen op het apparaat

Standaard herkent Dayline datums, prioriteiten en projecten op dit apparaat. Heb je serverherkenning ingeschakeld, schakel dan **Serverherkenning gebruiken** uit onder **Instellingen** › **Snel toevoegen**. Je tekst wordt dan pas verstuurd wanneer je de taak bewaart. **Herken datums, prioriteiten en #projecten** kan aan blijven.

## Andere momenten waarop iets wordt doorgegeven

- **Open in Kaarten** geeft die ene locatie aan Apple Kaarten.
- **Meld een probleem** opent GitHub in je browser, met de appversie, het soort apparaat en de systeemversie al ingevuld.
- **Kopieer diagnostiek** kopieert technische gegevens zodat je ze kunt plakken. Ze bevatten geen taaktekst, tokens of serveradres.

Links naar andere apps in notities, reacties en de herkomst van taken worden alleen geopend als je de app hebt toegestaan. De lijst **Links naar andere apps** onder **Instellingen** › **Privacy** is in het begin leeg en wordt gesynchroniseerd met je account. Voordat een link wordt geopend, toont Dayline het volledige adres en vraagt het je om bevestiging. Je kunt die vraag voor een app op dit apparaat uitschakelen. Wil je dat Dayline het weer vraagt, schakel dan **Vraag eerst voordat links op dit apparaat worden geopend** in. Verwijder je een app uit de lijst, dan worden de links ervan weer tekst op al je apparaten.

Hetzelfde overzicht vind je onder **Instellingen** › **Privacy**, met een link naar het [privacybeleid](https://dayline-todo.app/privacy). Deze help is onderdeel van de app en werkt zonder verbinding.
