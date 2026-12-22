<!-- keywords: daten, tracking, analyse, sicherheit, standort, kalender, verschlüsselung, dsgvo, datenschutz, wer sieht, passphrase, wiederherstellungsschlüssel, verschlüsseltes konto -->

# Was dein Gerät verlässt

Dayline spricht mit dem Server, den du verbindest, und mit keinem eigenen Dienst. Es gibt kein Dayline-Konto, keine Werbung und keine Analyse.

## Wo deine Daten sind

| Daten | Wohin sie gehen |
| --- | --- |
| Aufgaben, Projekte und Kommentare | Dein Server und dieses Gerät |
| Wonach du suchst | Bleibt auf diesem Gerät |
| Text in der Schnelleingabe, während du schreibst | Standardmäßig auf diesem Gerät. Nur bei aktivierter Servererkennung auch auf deinem Server. |
| Adresssuche | Dein Server und sein Kartendienst |
| Dein Standort | Bleibt auf diesem Gerät |
| Kalendertermine | Bleiben auf diesem Gerät |
| Anmeldedaten | Schlüsselbund dieses Geräts und dein Server |

Steht dein Server hinter Cloudflare, läuft die Verbindung über Cloudflare. Wer deinen Server betreibt, kann Zugriff auf das haben, was dort gespeichert ist.

## Verschlüsselte Konten in Version 1.0

Dayline kann verschlüsselte Texte nicht entsperren. Für geschützte Aufgabentitel, Notizen und Namen von Projekten, Abschnitten und Labels siehst du einen Platzhalter. Mit den passenden Rechten kannst du weiterhin ein Fälligkeitsdatum ändern oder eine Aufgabe erledigen.

Dayline verschlüsselt neue Texte nicht mit deinem Kontoschlüssel. Das gilt auch für Texte, die du offline erfasst und später synchronisierst. Nutze für persönliche Inhalte die entsperrte OpenTodo-Web-App, auch zum Kopieren und Verschieben zwischen geteilten und persönlichen Projekten. Geteilte Projekte verwenden Klartext. Wenn du unsicher bist, prüfe vor der Eingabe in der Web-App, ob die Verschlüsselung aktiv ist.

## Verschlüsselte Konten in Version 1.1

Version 1.1 ist in Entwicklung und noch nicht erschienen. Der Abschnitt oben beschreibt Version 1.0. Was für 1.1 geplant ist, kann sich noch ändern:

- Dayline erkennt beim Anmelden ein verschlüsseltes Konto. Du entsperrst es in jeder neuen Sitzung auf diesem Gerät mit der Passphrase oder dem Wiederherstellungsschlüssel aus der OpenTodo-Web-App.
- Persönliche Titel, Notizen und Namen werden auf dem Gerät verschlüsselt, bevor sie synchronisiert werden.
- Geteilte Projekte bleiben im Klartext. Dayline fragt nach, bevor persönliche Inhalte in ein geteiltes Projekt gelangen, und hält Änderungen zurück, die es nicht sicher senden kann.
- Widgets, Teilen, Spotlight, Siri, Apple Watch und Mitteilungen zeigen keine Inhalte aus einem verschlüsselten Konto, auch nicht nach dem Entsperren. Die Erkennung der Schnelleingabe auf dem Server und die Adresssuche sind aus.
- Verschlüsselung einschalten, bestehende Aufgaben umstellen und Passphrase oder Wiederherstellungsschlüssel ändern bleibt in der Web-App.

## Text der Schnelleingabe auf dem Gerät behalten

Schalte **Daten, Prioritäten und #Projekte erkennen** unter **Einstellungen** › **Schnelleingabe** aus. Dein Text wird dann erst gesendet, wenn du die Aufgabe sicherst.

## Wann sonst etwas weitergegeben wird

- **In Karten öffnen** gibt diesen einen Ort an Apple Karten.
- **Problem melden** öffnet GitHub in deinem Browser. App-Version, Art des Geräts und Systemversion sind schon eingetragen.
- **Diagnosedaten kopieren** kopiert technische Angaben, die du selbst einfügst. Sie enthalten keinen Aufgabentext, keine Tokens und keine Serveradresse.

Dieselbe Übersicht findest du unter **Einstellungen** › **Datenschutz**, mit einem Link zur [Datenschutzerklärung](https://dayline-todo.app/privacy). Diese Hilfe ist Teil der App und funktioniert ohne Verbindung.
