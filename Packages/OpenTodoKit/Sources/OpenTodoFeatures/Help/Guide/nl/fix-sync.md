<!-- keywords: synchroniseert niet, synchronisatieprobleem, vastgelopen, ontbrekende taken, geweigerde wijziging, fout, opnieuw proberen, oude gegevens, mislukt -->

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

## Een taak ontbreekt op één apparaat

- Synchroniseer beide apparaten, eerst het apparaat waarop je de wijziging hebt gemaakt.
- Controleer of beide hetzelfde account en dezelfde **Werkruimte** gebruiken.
- Kijk in **Voltooid** en in de **Prullenmand**.

## Wijzigingen komen laat binnen

**Live-updates** hoort **Verbonden** te tonen terwijl Dayline open is. Is dat niet zo, dan controleert Dayline in plaats daarvan elke 30 seconden. Sommige proxy's voor een server verhinderen live-updates.

> [!IMPORTANT]
> Verwijder de app niet en log niet uit om een synchronisatieprobleem op te lossen terwijl er wijzigingen wachten. Je zou ze kwijtraken.
