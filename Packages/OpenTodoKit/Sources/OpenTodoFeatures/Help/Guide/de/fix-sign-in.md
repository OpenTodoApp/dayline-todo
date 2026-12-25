<!-- keywords: anmeldung fehlgeschlagen, login, token ungültig, erneut anmelden, abgelaufen, nicht erreichbar, cloudflare blockiert, sitzung, 401, geht nicht, oidc, passkey, identitätsanbieter, pocketid, passphrase, wiederherstellungsschlüssel, entsperren, verschlüsseltes konto -->

# Probleme bei der Anmeldung lösen

Meist liegt es an der Adresse, am Token oder an einer abgelaufenen Cloudflare-Anmeldung. Deine Aufgaben und nicht gesendeten Änderungen bleiben währenddessen auf dem Gerät.

## Dayline findet den Server nicht

1. Öffne dieselbe Adresse im Browser dieses Geräts.
2. Lädt sie dort auch nicht, liegt es am Server oder an deinem Netzwerk.
3. Prüfe die Adresse in Dayline. Öffentliche Server brauchen `https://`.
4. Bei einem Server zu Hause verbinde dich mit deinem Heimnetz und erlaube Dayline in den Systemeinstellungen den Zugriff auf das lokale Netzwerk.

## Das Token funktioniert nicht

Kopiere das Token noch einmal, ohne Leerzeichen davor oder danach. Sagt Dayline **Dieses Token kann nicht synchronisieren**, erstelle in der OpenTodo-Web-App ein neues mit *vollem Zugriff* für alle Arbeitsbereiche.

## Dayline bittet dich, dich erneut anzumelden

Mit Cloudflare Access endet deine Anmeldung nach einer Zeit, die der Betreiber des Servers festlegt. Wähle in der Meldung **Anmelden** und melde dich neu an. Was du inzwischen geändert hast, wird danach gesendet.

Verwendest du mehrere Server, kann ein orangefarbener Punkt an deinem Kontobild oder am Namen oben in der Seitenleiste bedeuten, dass ein anderer Server eine neue Anmeldung braucht. Öffne dort das Menü und wähle den Server mit dem Hinweis **Erneut anmelden …**. Dayline wechselt dann zu ihm und bittet dich, dich anzumelden.

## Passkeys oder dein eigener Anbieter funktionieren nicht

Wähle **Im Browser fortfahren**. Das klappt mit jeder Anmeldeart deines Servers. Passkeys und Google funktionieren in der Anmeldung in der App nicht, ein Anbieter mit Passkeys wie PocketID braucht also den Browser. Danach fragt Cloudflare dich im Browser vielleicht, ob du die Anmeldung bestätigst.

## Die Seite im Browser hängt

Lade die Seite im Browser neu. Du kannst auch abbrechen und **Mit E-Mail-Code anmelden** wählen, das in der App bleibt. Google und Passkeys funktionieren nur im Browser.

## Cloudflare blockiert die App

Siehst du **Cloudflare blockiert die App**, kann das nur der Betreiber des Servers beheben. Er braucht eine Regel, die Anfragen an die OpenTodo-API durchlässt.

## Dein Konto nutzt Ende-zu-Ende-Verschlüsselung

Nach der Anmeldung fragt Dayline nach der Passphrase oder dem Wiederherstellungsschlüssel aus der OpenTodo-Web-App. In jeder neuen Sitzung fragt es wieder danach. Zum Entsperren braucht es eine Verbindung zu deinem Server. Siehe [Was dein Gerät verlässt](privacy.md).

Brichst du ab, bleiben deine Aufgaben verborgen. Wähle **Entsperren**, um es erneut zu versuchen. Meldest du dich stattdessen ab, gehen noch nicht synchronisierte Änderungen und Projekte, die es nur auf diesem Gerät gibt, verloren. Eine vergessene Passphrase kann Dayline nicht zurücksetzen. Nutze deinen Wiederherstellungsschlüssel oder die Web-App.

Wurde die Verschlüsselung erst nach deiner Anmeldung eingeschaltet oder hast du das Konto mit einer früheren Version von Dayline genutzt, bittet dich Dayline eventuell, dich erneut anzumelden. Wähle in der Meldung **Anmelden**. Melde dich vorher nicht ab, sonst gehen noch nicht synchronisierte Änderungen und Projekte, die es nur auf diesem Gerät gibt, verloren. Lösche nie die App oder ihre Daten, um am Entsperren vorbeizukommen.

Klappt es immer noch nicht? [Hol dir Hilfe](get-support.md).
