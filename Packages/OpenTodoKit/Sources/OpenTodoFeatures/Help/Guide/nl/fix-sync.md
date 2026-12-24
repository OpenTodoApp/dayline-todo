<!-- keywords: synchroniseert niet, synchronisatieprobleem, vastgelopen, ontbrekende taken, geweigerde wijziging, fout, opnieuw proberen, oude gegevens, mislukt, niet-gesynchroniseerde wijzigingen, wijzigingen weggooien, server hersteld, back-up, gedeeld project weg, beschermd project -->

# Los synchronisatieproblemen op

Als iets niet is gesynchroniseerd, toont Dayline een bericht boven je lijst. Begin met de status in de instellingen.

## Controleer de status

1. Open **Instellingen** › **Synchronisatie**.
2. Kijk naar **Status** en **Laatste probleem**.
3. Kies **Synchroniseer nu**.

| Status | Wat je doet |
| --- | --- |
| **Offline** | Maak verbinding met internet. Je wijzigingen blijven bewaard. |
| **Server niet bereikbaar** | Controleer of OpenTodo in je browser opent. Dayline blijft het proberen. |
| **Wachten op inloggen** | [Log opnieuw in](fix-sign-in.md). |
| **Niet gesynchroniseerd** | Kies **Probeer mislukte wijzigingen opnieuw**. |

## De serverversie is te oud

Dayline controleert de OpenTodo-versie opnieuw wanneer je opnieuw verbinding maakt. Meldt de server een versie ouder dan 1.6.0, dan blijven je wachtende wijzigingen op dit apparaat. Vraag de eigenaar van de server OpenTodo bij te werken en kies daarna **Probeer opnieuw** in het bericht of **Synchroniseer nu** in Instellingen.

## Naamswijziging niet gesynchroniseerd

Heeft een project, sectie of label nu een versleutelde naam, dan houdt Dayline de naam van de server. Kies **Toon…** en daarna **Kopieer naam**. Je kunt je wijziging plakken in de ontgrendelde OpenTodo-webapp.

## De server heeft een wijziging geweigerd

Dat kan gebeuren wanneer je rol in een gedeeld project is gewijzigd. Open het bericht om je wijziging te vergelijken met de versie van de server. Kopieer wat je nodig hebt en kies daarna **Behoud versie van server…**.

## Versleutelde synchronisatie is gepauzeerd

Dit geldt voor accounts met end-to-end-versleuteling. Kan Dayline een wijziging niet versturen, dan verstuurt de app voor het hele account geen wijzigingen meer en verschijnt onderaan **Versleutelde synchronisatie gepauzeerd**. Je wijzigingen blijven op dit apparaat. Ligt het aan een oudere wijziging die versleutelde synchronisatie niet ondersteunt, dan kan Dayline nog wel wijzigingen van de server ontvangen. Bij andere oorzaken kan dat niet altijd.

1. Lees de reden in het bericht. Gaat het om toegang tot het project, controleer dan je rol in de OpenTodo-webapp. Is een wijziging te groot, kort dan de titel of de notities van de taak in.
2. Kies **Probeer opnieuw**.
3. Kies **Niet-gesynchroniseerde wijziging bekijken** als die optie nog beschikbaar is. Met **Toon volledige tekst** lees je de rest van een lange tekst. Met **Kopieer tekst** kopieer je de hele tekst alleen op dit apparaat.
4. Kies daar **Annuleer** om de wijziging te houden, of **Wijziging weggooien** om de laatst gesynchroniseerde waarde te herstellen. Weggooien kan niet ongedaan worden gemaakt en trekt een al gedeelde versie niet in.

Biedt het bericht in plaats daarvan **Niet-gesynchroniseerde wijzigingen bekijken** aan, volg dan de stappen in het volgende gedeelte. Niet elke wijziging kan worden bekeken. Blijft de synchronisatie gepauzeerd, [vraag dan om hulp](get-support.md) voordat je uitlogt of de app verwijdert.

In deze accounts synchroniseren ook opmerkingen, herhalingen en herinneringen. Dat geldt ook voor **Toon taken die aan anderen zijn toegewezen**, **Voltooi subtaken met hoofdtaak** en de eigen volgorde van **Vandaag** en **Binnenkort**. Sommige wijzigingen worden nog niet ondersteund, vooral in gedeelde projecten. Dayline bewaart ze niet. Gebruik daarvoor de OpenTodo-webapp. Zie [Werken in gedeelde projecten](shared-projects.md) en [Een taak herhalen](repeating-tasks.md).

## Niet-gesynchroniseerde wijzigingen die bij elkaar horen

Sommige wijzigingen kun je alleen samen weggooien, bijvoorbeeld een taak die je offline hebt aangemaakt en de subtaken ervan. Dan biedt het bericht **Niet-gesynchroniseerde wijzigingen bekijken** aan.

1. Kies **Niet-gesynchroniseerde wijzigingen bekijken**. Het overzicht toont elke wijziging volledig en de waarde die elk veld terugkrijgt. **Toon volledige tekst** opent een lange tekst.
2. Kies **Kopieer alle wijzigingen** en plak de tekst op een veilige plek. De kopie blijft op dit apparaat en gaat niet naar je andere apparaten. Als het overzicht sluit wanneer je van app wisselt, open je het opnieuw. Er gaat niets verloren.
3. Kies **Alle wijzigingen weggooien** en bevestig. Wil je de wijzigingen houden, kies dan **Annuleer**.

Dayline gooit al deze wijzigingen weg of geen enkele. Is er iets aan veranderd sinds je het overzicht hebt geopend, dan wordt er niets weggegooid. Een taak in het overzicht die alleen op dit apparaat staat, wordt verwijderd. Weggooien kan niet ongedaan worden gemaakt en verandert alleen dit apparaat. Wat al gedeeld is, wordt niet verwijderd. Daarna synchroniseert Dayline opnieuw en biedt het mogelijk nog meer wijzigingen aan om te bekijken.

In het overzicht kun je niets versturen of goedkeuren, en Dayline keurt nooit namens jou een wijziging goed. Is een wijziging in een gedeeld project niet meer goedgekeurd, kopieer die dan, gooi die weg en voer die opnieuw in. Dayline vraagt het je voordat het de wijziging deelt.

## Gedeelde projecten nadat de server is hersteld

Wanneer een server vanaf een back-up wordt hersteld, kan je account de toegang verliezen tot projecten die anderen met je hebben gedeeld. Dayline verwijdert die projecten dan van dit apparaat. Boven je lijsten staat het bericht: **Gedeelde projecten zijn van dit apparaat verwijderd.**

Het bericht noemt de projecten niet. Heb je ze nog nodig, vraag dan de eigenaar van het project of van je server om toegang. **Sluit** verbergt alleen het bericht en brengt de projecten niet terug. Zodra je weer toegang hebt, verschijnen ze na de volgende synchronisatie. Verlies je de toegang om een andere reden, dan verdwijnen de projecten zonder dit bericht.

Voor projecten die van jou waren en die je hebt gedeeld, is het anders. Kan Dayline na het herstel niet bevestigen dat een project nog van jou is, dan staat er: **Gedeelde projecten blijven beschermd op dit apparaat.** Dayline bewaart het project op dit apparaat zonder er iets van te versturen of te verwijderen, ook nadat je **Sluit** hebt gekozen. Je kunt het niet zelf opnieuw naar de server sturen. Bevestigt de server dat het project van jou is, dan verschijnt er geen bericht.

Als beide het geval zijn, staat er: **Sommige gedeelde projecten blijven beschermd op dit apparaat, andere zijn verwijderd.** Log niet uit en verwijder de app niet zolang een project beschermd is. Je zou de kopie op dit apparaat kwijtraken.

## Een taak ontbreekt op één apparaat

- Synchroniseer beide apparaten, eerst het apparaat waarop je de wijziging hebt gemaakt.
- Controleer of beide hetzelfde account gebruiken en dezelfde werkruimte open hebben.
- Kijk in **Voltooid** en in de **Prullenmand**.

## Wijzigingen komen laat binnen

**Live-updates** hoort **Verbonden** te tonen terwijl Dayline open is. Is dat niet zo, dan controleert Dayline in plaats daarvan elke 30 seconden. Sommige proxy's voor een server verhinderen live-updates.

> [!IMPORTANT]
> Verwijder de app niet en log niet uit om een synchronisatieprobleem op te lossen terwijl er wijzigingen wachten. Je zou ze kwijtraken.
