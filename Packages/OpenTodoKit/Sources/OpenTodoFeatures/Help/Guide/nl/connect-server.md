<!-- keywords: inloggen, aanmelden, api-token, api token, token, cloudflare, url, adres, account, http, https, servicetoken, uitloggen, oidc, toegangssleutel, passkey, identiteitsprovider, pocketid, keycloak, authentik -->

# Verbind je server

Je hebt twee dingen nodig: het adres waarmee je OpenTodo in een browser opent, en een API-token uit de OpenTodo-webapp.

Gebruik je end-to-end-versleuteling, lees dan [Wat je apparaat verlaat](privacy.md) voordat je inlogt. Gebruik de OpenTodo-webapp om met versleutelde tekst te werken.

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

Daarna laadt Dayline een kopie van je taken op dit apparaat. Herhaal deze stappen op elke iPhone, iPad of Mac. De Apple Watch gebruikt het account van je iPhone.

## Als Cloudflare Access je server beschermt

Dayline merkt de beveiliging op en vraagt hoe je erlangs wilt. **Ga door in browser** opent het inloggen in je browser. Dat werkt met elke inlogmethode van je server, zoals Google, GitHub, toegangssleutels of je eigen identiteitsprovider zoals PocketID, Authentik of Keycloak. **Log in met e-mailcode** opent het inloggen in de app, voor een eenmalige pincode per e-mail. Heb je een servicetoken van de eigenaar van de server, kies dan **Gebruik servicetoken**. Daarna heb je nog steeds je OpenTodo-token nodig.

## Log uit

Kies **Log uit…** onder **Instellingen** › **Account en server**. Je taken blijven op de server en de kopie op dit apparaat wordt verwijderd. Zijn er wijzigingen die nog niet zijn verstuurd, dan waarschuwt Dayline je eerst.

Lukt het inloggen niet? Zie [Los inlogproblemen op](fix-sign-in.md).
