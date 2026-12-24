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

Bei mehreren Konten muss das Teilen-Menü wissen, wohin es sichern kann. Dafür legt Dayline die Namen deiner unverschlüsselten Konten, ihre Arbeitsbereiche und den **Standard für neue Aufgaben** in einem Ordner auf diesem Gerät ab, den nur Dayline und seine Erweiterungen lesen können. Wenn Siri fragt, welchen Eingang du meinst, bekommt auch Siri diese Namen. Verschlüsselte Konten werden in beiden Fällen nie mit Namen genannt.

Auch eine Aufgabe, die du mit Siri oder Kurzbefehlen hinzufügst, kann in diesem Ordner warten. Das passiert, wenn ihr Konto nicht geöffnet ist und Dayline beim Server nicht rechtzeitig klären kann, ob es den Arbeitsbereich noch gibt. Der Titel und ein eventuelles Fälligkeitsdatum liegen dann unverschlüsselt dort, bis die Aufgabe in das Konto übernommen ist oder du dich von diesem Konto abmeldest.

## Verschlüsselte Konten

Nutzt dein Konto Ende-zu-Ende-Verschlüsselung, zeigt Dayline deine Aufgaben erst nach dem Entsperren. Eine neue Sitzung beginnt zum Beispiel, wenn du Dayline beendest und wieder öffnest oder den Server wechselst. Dayline speichert weder deine Passphrase noch deinen Wiederherstellungsschlüssel.

- Dayline erkennt beim Anmelden ein verschlüsseltes Konto. Du entsperrst es in jeder neuen Sitzung auf diesem Gerät mit der Passphrase oder dem Wiederherstellungsschlüssel aus der OpenTodo-Web-App.
- Persönliche Titel, Notizen und Namen werden auf dem Gerät verschlüsselt, bevor sie synchronisiert werden.
- Geteilte Projekte bleiben im Klartext. Dayline fragt nach, bevor persönliche Inhalte in ein geteiltes Projekt gelangen, und hält Änderungen zurück, die es nicht sicher senden kann.
- Widgets und Spotlight bekommen von Dayline keinen Aufgabentext. Dort wird also nichts davon gespeichert, indexiert oder als Vorschau gezeigt. Das Widget **Heute** bekommt nach dem Entsperren nur die Zahl der Aufgaben in Heute. Sie kann dort bis zum Ende deines Tages bleiben, auch wenn Dayline beendet ist. Beim Sichern aus einer anderen App bleibt die neue Aufgabe verschlüsselt auf diesem Gerät, bis Dayline sie im entsperrten Konto ablegen kann. Beim Abmelden werden wartende Aufgaben gelöscht. Mitteilungen nennen nie eine Aufgabe. Die Erkennung der Schnelleingabe auf dem Server und die Adresssuche sind aus, und Ortserinnerungen kommen nicht an.
- Nach dem Entsperren findet die Suche in Dayline auch verschlüsselte Titel und Notizen. Auch Siri, Kurzbefehle, die Schnelleingabe über anderen Mac-Apps und die Apple Watch funktionieren dann, aber nicht mit jeder Aufgabe. Die Watch speichert die angezeigten Aufgaben nicht. Was du diktierst, Siri sagst oder in einen Kurzbefehl schreibst, geht durch das System, bevor Dayline es verschlüsseln kann. **Text kopieren** beim Teilen legt den Text unverschlüsselt in die Zwischenablage. Andere Apps können ihn dort lesen, bis du etwas anderes kopierst. Neue Entwürfe der Schnelleingabe bleiben nur im Arbeitsspeicher und gehen am Ende der Sitzung verloren.
- Verschlüsselung einschalten, bestehende Aufgaben umstellen und Passphrase oder Wiederherstellungsschlüssel ändern bleibt in der Web-App.

## Einschränkungen bei verschlüsselten Konten

Diese Einschränkungen gelten auch nach dem Entsperren:

- Widgets zeigen nur eine Zahl. Deine Aufgaben erscheinen nicht in Spotlight, und Ortserinnerungen kommen nicht.
- Das Konto erscheint nie unter **Kombinierte Listen** und kann nicht der **Standard für neue Aufgaben** sein.
- Betrifft eine Änderung an einem geteilten Projekt selbst auch andere Projekte, brauchst du die OpenTodo-Web-App, zum Beispiel um ein Projekt mit aktiven Unterprojekten zu archivieren. Eine Aufgabe kannst du weiterhin [direkt in ein anderes geteiltes Projekt](shared-projects.md) verschieben, wenn du online bist.
- Zum Erledigen oder Überspringen einer persönlichen [wiederkehrenden Aufgabe](repeating-tasks.md) mit Ort brauchst du die OpenTodo-Web-App.

## Text der Schnelleingabe auf dem Gerät behalten

Dayline erkennt Daten, Prioritäten und Projekte standardmäßig auf diesem Gerät. Hast du die Servererkennung eingeschaltet, schalte **Servererkennung verwenden** unter **Einstellungen** › **Schnelleingabe** aus. Dein Text wird dann erst gesendet, wenn du die Aufgabe sicherst. **Daten, Prioritäten und #Projekte erkennen** kann eingeschaltet bleiben.

## Wann sonst etwas weitergegeben wird

- **In Karten öffnen** gibt diesen einen Ort an Apple Karten.
- **Problem melden** öffnet GitHub in deinem Browser. App-Version, Art des Geräts und Systemversion sind schon eingetragen.
- **Diagnosedaten kopieren** kopiert technische Angaben, die du selbst einfügst. Sie enthalten keinen Aufgabentext, keine Tokens und keine Serveradresse.

Links zu anderen Apps in Notizen, Kommentaren und der Herkunft einer Aufgabe öffnen sich nur, wenn du die App erlaubt hast. Die Liste **Links zu anderen Apps** unter **Einstellungen** › **Datenschutz** ist anfangs leer und wird mit deinem Konto synchronisiert. Bevor sich ein Link öffnet, zeigt Dayline die vollständige Adresse und fragt nach. Diese Nachfrage kannst du für eine App auf diesem Gerät ausschalten. Soll Dayline wieder fragen, schalte **Auf diesem Gerät vor dem Öffnen fragen** ein. Entfernst du eine App aus der Liste, werden ihre Links auf allen deinen Geräten wieder zu Text.

Dieselbe Übersicht findest du unter **Einstellungen** › **Datenschutz**, mit einem Link zur [Datenschutzerklärung](https://dayline-todo.app/privacy). Diese Hilfe ist Teil der App und funktioniert ohne Verbindung.
