<!-- keywords: synchronisiert nicht, hängt, aufgabe fehlt, abgelehnte änderung, fehler, erneut versuchen, veraltet, alte daten, nicht synchronisierte änderungen, änderungen verwerfen, server wiederhergestellt, backup, geteiltes projekt weg, geschütztes projekt -->

# Probleme beim Synchronisieren lösen

Wird etwas nicht synchronisiert, zeigt Dayline über deiner Liste eine Meldung. Beginne mit dem Status in den Einstellungen.

## Den Status prüfen

1. Öffne **Einstellungen** › **Synchronisierung**.
2. Sieh dir **Status** und **Letztes Problem** an.
3. Wähle **Jetzt synchronisieren**.

| Status | Was du tun kannst |
| --- | --- |
| **Offline** | Verbinde dich mit dem Internet. Deine Änderungen bleiben erhalten. |
| **Server nicht erreichbar** | Prüfe, ob OpenTodo in deinem Browser lädt. Dayline versucht es weiter. |
| **Wartet auf Anmeldung** | [Melde dich erneut an](fix-sign-in.md). |
| **Nicht synchron** | Wähle **Fehlgeschlagene Änderungen erneut senden**. |

## Die Serverversion ist zu alt

Dayline prüft die OpenTodo-Version erneut, sobald die Verbindung wieder da ist. Meldet der Server eine Version vor 1.6.0, bleiben deine ausstehenden Änderungen auf diesem Gerät. Bitte den Serverbetreiber, OpenTodo zu aktualisieren. Wähle danach **Erneut versuchen** im Hinweis oder **Jetzt synchronisieren** in den Einstellungen.

## Namensänderung nicht synchronisiert

Wenn ein Projekt, ein Abschnitt oder ein Label inzwischen einen verschlüsselten Namen hat, behält Dayline den Namen vom Server. Öffne **Anzeigen…** und wähle **Namen kopieren**. In der entsperrten OpenTodo-Web-App kannst du den Namen einfügen.

## Der Server hat eine Änderung abgelehnt

Das passiert zum Beispiel, wenn sich deine Rolle in einem geteilten Projekt geändert hat. Öffne die Meldung und vergleiche deine Änderung mit der Version des Servers. Kopiere, was du noch brauchst, und wähle dann **Version des Servers behalten …**.

## Verschlüsselte Synchronisierung ist pausiert

Das betrifft Konten mit Ende-zu-Ende-Verschlüsselung. Kann Dayline eine Änderung nicht senden, sendet die App für das ganze Konto keine Änderungen mehr und unten erscheint **Verschlüsselte Synchronisierung pausiert**. Deine Änderungen bleiben auf diesem Gerät. Liegt es an einer älteren Änderung, die die verschlüsselte Synchronisierung nicht unterstützt, kann Dayline weiterhin Änderungen vom Server empfangen. Bei anderen Ursachen ist das nicht immer möglich.

1. Lies den Grund in der Meldung. Geht es um den Projektzugriff, prüfe deine Rolle in der OpenTodo-Web-App. Ist eine Änderung zu groß, kürze den Titel oder die Notizen der Aufgabe.
2. Wähle **Erneut versuchen**.
3. Falls **Nicht synchronisierte Änderung prüfen** weiterhin angeboten wird, öffne die Prüfung. Mit **Ganzen Text anzeigen** liest du den Rest eines langen Textes. Mit **Text kopieren** kopierst du den gesamten Text nur auf diesem Gerät.
4. Wähle dort **Abbrechen**, um die Änderung zu behalten, oder **Änderung verwerfen**, um den zuletzt synchronisierten Stand wiederherzustellen. Das Verwerfen lässt sich nicht rückgängig machen und nimmt keine bereits geteilte Version zurück.

Bietet die Meldung stattdessen **Nicht synchronisierte Änderungen prüfen** an, folge den Schritten im nächsten Abschnitt. Nicht jede Änderung lässt sich prüfen. Bleibt die Synchronisierung pausiert, [hol dir Hilfe](get-support.md), bevor du dich abmeldest oder die App löschst.

Auch Kommentare, Wiederholungen und Erinnerungen werden in diesen Konten synchronisiert. Das gilt ebenso für **Aufgaben anderer anzeigen**, **Mit Unteraufgaben erledigen** und die eigene Reihenfolge in **Heute** und **Demnächst**. Einige Änderungen werden noch nicht unterstützt, vor allem in geteilten Projekten. Dayline speichert sie nicht. Verwende dafür die OpenTodo-Web-App. Siehe [In geteilten Projekten arbeiten](shared-projects.md) und [Eine Aufgabe wiederholen](repeating-tasks.md).

## Nicht synchronisierte Änderungen, die zusammengehören

Manche Änderungen lassen sich nur gemeinsam verwerfen, zum Beispiel eine offline erstellte Aufgabe und ihre Unteraufgaben. Dann bietet die Meldung **Nicht synchronisierte Änderungen prüfen** an.

1. Wähle **Nicht synchronisierte Änderungen prüfen**. Die Übersicht zeigt jede Änderung vollständig und den Wert, den jedes Feld danach wieder hat. **Ganzen Text anzeigen** öffnet einen langen Text.
2. Wähle **Alle Änderungen kopieren** und füge den Text an einem sicheren Ort ein. Die Kopie bleibt auf diesem Gerät und wird nicht an deine anderen Geräte weitergegeben. Schließt sich die Übersicht beim Wechsel der App, öffne sie erneut. Dabei geht nichts verloren.
3. Wähle **Alle Änderungen verwerfen** und bestätige. Um die Änderungen zu behalten, wähle **Abbrechen**.

Dayline verwirft entweder alle diese Änderungen oder keine. Hat sich seit dem Öffnen der Übersicht etwas daran geändert, wird nichts verworfen. Eine Aufgabe in der Übersicht, die es nur auf diesem Gerät gibt, wird entfernt. Das Verwerfen lässt sich nicht rückgängig machen und ändert nur dieses Gerät. Bereits Geteiltes wird nicht entfernt. Danach synchronisiert Dayline erneut und bietet eventuell weitere Änderungen zur Prüfung an.

In der Übersicht kannst du nichts senden oder freigeben, und Dayline gibt nie von sich aus eine Änderung frei. Ist eine Änderung in einem geteilten Projekt nicht mehr freigegeben, kopiere sie, verwirf sie und gib sie neu ein. Dayline fragt nach, bevor es die Änderung teilt.

## Geteilte Projekte nach einer Wiederherstellung des Servers

Wird ein Server aus einem Backup wiederhergestellt, kann dein Konto den Zugriff auf Projekte verlieren, die andere mit dir geteilt haben. Dayline entfernt diese Projekte dann von diesem Gerät. Über deinen Listen steht die Meldung: **Geteilte Projekte wurden von diesem Gerät entfernt.**

Die Meldung nennt die Projekte nicht. Wenn du sie noch brauchst, bitte den Eigentümer des Projekts oder den Betreiber deines Servers um Zugriff. **Schließen** blendet nur die Meldung aus und bringt die Projekte nicht zurück. Hast du wieder Zugriff, erscheinen sie nach der nächsten Synchronisierung. Verlierst du den Zugriff aus einem anderen Grund, verschwinden die Projekte ohne diese Meldung.

Bei Projekten, die dir gehört haben und die du geteilt hast, ist es anders. Kann Dayline nach der Wiederherstellung nicht bestätigen, dass ein Projekt noch dir gehört, lautet die Meldung: **Geteilte Projekte bleiben auf diesem Gerät geschützt.** Dayline behält das Projekt auf diesem Gerät, ohne darin etwas zu senden oder zu löschen, auch nachdem du **Schließen** gewählt hast. Du kannst es nicht selbst erneut an den Server senden. Bestätigt der Server, dass das Projekt dir gehört, erscheint keine Meldung.

Trifft beides zu, lautet die Meldung: **Einige geteilte Projekte bleiben auf diesem Gerät geschützt, andere wurden entfernt.** Melde dich nicht ab und lösche die App nicht, solange ein Projekt geschützt ist. Du würdest die Kopie auf diesem Gerät verlieren.

## Auf einem Gerät fehlt eine Aufgabe

- Synchronisiere beide Geräte, zuerst das, auf dem du etwas geändert hast.
- Prüfe, ob beide dasselbe Konto verwenden und denselben Arbeitsbereich geöffnet haben.
- Sieh in **Erledigt** und im **Papierkorb** nach.

## Änderungen kommen spät an

Bei **Live-Aktualisierungen** sollte **Verbunden** stehen, solange Dayline offen ist. Wenn nicht, fragt Dayline stattdessen alle 30 Sekunden nach. Manche Proxys vor einem Server verhindern Live-Aktualisierungen.

> [!IMPORTANT]
> Lösche die App nicht und melde dich nicht ab, um das Problem zu lösen, solange Änderungen warten. Sie gingen verloren.
