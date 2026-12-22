<!-- keywords: gegevens, tracking, analyse, beveiliging, locatie, agenda, versleuteling, avg, gdpr, wie kan het zien -->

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

## Versleutelde accounts in versie 1.0

Dayline kan versleutelde tekst niet ontgrendelen. Het toont een plaatsaanduiding voor beveiligde taaktitels, notities, projectnamen, sectienamen en labelnamen. Je kunt nog steeds een vervaldatum wijzigen of een taak voltooien als je daar toestemming voor hebt.

Dayline versleutelt nieuwe tekst niet met de sleutel van je account. Dat geldt ook voor tekst die je offline toevoegt en later synchroniseert. Gebruik de ontgrendelde OpenTodo-webapp voor persoonlijke inhoud, ook voor kopieën en verplaatsingen tussen gedeelde en persoonlijke projecten. Gedeelde projecten gebruiken gewone tekst. Weet je niet zeker of versleuteling aan staat, controleer het dan in de webapp voordat je tekst invoert.

## Versleutelde accounts in versie 1.1

Versie 1.1 is in ontwikkeling en nog niet uitgebracht. Het gedeelte hierboven beschrijft versie 1.0. Wat voor 1.1 gepland is, kan nog veranderen:

- Dayline herkent een versleuteld account wanneer je inlogt. Je ontgrendelt het in elke nieuwe sessie op dit apparaat met de wachtwoordzin of herstelsleutel uit de OpenTodo-webapp.
- Persoonlijke titels, notities en namen worden op het apparaat versleuteld voordat ze synchroniseren.
- Gedeelde projecten blijven gewone tekst. Dayline vraagt het voordat persoonlijke inhoud in een gedeeld project terechtkomt en houdt wijzigingen tegen die het niet veilig kan versturen.
- Widgets, Delen, Spotlight, Siri, Apple Watch en meldingen tonen geen inhoud van een versleuteld account, ook niet als het ontgrendeld is. Herkenning van Snel toevoegen op de server en zoeken naar adressen staan uit.
- Versleuteling inschakelen, bestaande taken overzetten en de wachtwoordzin of herstelsleutel wijzigen blijft in de webapp.

## Houd tekst uit Snel toevoegen op het apparaat

Schakel **Herken datums, prioriteiten en #projecten** uit onder **Instellingen** › **Snel toevoegen**. Je tekst wordt dan pas verstuurd wanneer je de taak bewaart.

## Andere momenten waarop iets wordt doorgegeven

- **Open in Kaarten** geeft die ene locatie aan Apple Kaarten.
- **Meld een probleem** opent GitHub in je browser, met de appversie, het soort apparaat en de systeemversie al ingevuld.
- **Kopieer diagnostiek** kopieert technische gegevens zodat je ze kunt plakken. Ze bevatten geen taaktekst, tokens of serveradres.

Hetzelfde overzicht vind je onder **Instellingen** › **Privacy**, met een link naar het [privacybeleid](https://dayline-todo.app/privacy). Deze help is onderdeel van de app en werkt zonder verbinding.
