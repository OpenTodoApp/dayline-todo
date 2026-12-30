<!-- keywords: erfassen, neue aufgabe, natürliche sprache, erkennung, entwurf, hashtag, p1, anlegen, erstellen, ramble, sprache, diktieren, mikrofon, mehrere aufgaben -->

# Aufgaben mit der Schnelleingabe hinzufügen

Schreibe eine Aufgabe so, wie du sie sagen würdest. Dayline erkennt Datum, Uhrzeit, Deadline, Priorität, Wiederholung und Projekt und zeigt sie dir vor dem Sichern.

## Eine Aufgabe beginnen

- Tippe auf dem iPhone unten in einer Liste auf **Aufgabe hinzufügen**.
- Drücke auf dem Mac `⌘N`.
- Wähle in einem Projekt **Aufgabe hinzufügen** unter den Aufgaben, um direkt dort zu schreiben. Siehe [Abschnitte und direktes Hinzufügen](sections.md).

Es kommt darauf an, wo du beginnst. In einem Projekt landet die Aufgabe in diesem Projekt. **Heute** und **Demnächst** setzen den Tag. Alles andere kommt in den **Eingang**.

Hast du mehrere Server hinzugefügt und ist dein aktuelles Konto nicht verschlüsselt, zeigt ein Menü oben in der Schnelleingabe den Server und den Arbeitsbereich für die Aufgabe. Prüfe es, bevor du schreibst. Ändern kannst du es nur, solange die Schnelleingabe leer ist. Wählst du dort ein anderes Ziel, wechselt Dayline bei Bedarf den Server.

## Was Dayline versteht

| Was du willst | Was du schreibst |
| --- | --- |
| Einen Tag | `morgen` |
| Tag und Uhrzeit | `freitag um 15 Uhr` |
| Eine Deadline | `bis Freitag` |
| Eine Priorität von 1 bis 3 | `p1` |
| Ein Projekt | `#Zuhause` |
| Ein Unterprojekt | `#Zuhause/Garten` |
| Eine Wiederholung | `jeden Montag` |

Ein vollständiges Beispiel ist `Blumen gießen jeden Montag p3 #Balkon`. Deutsche Ausdrücke und englische wie `tomorrow at 9` funktionieren immer, egal in welcher Sprache die App läuft. Läuft sie in einer anderen Sprache, erkennt Dayline auf diesem Gerät auch häufige Tagesangaben, Uhrzeiten, Deadlines und einfache Wiederholungen in dieser Sprache. Komplexere Muster schreibst du weiterhin auf Deutsch oder Englisch.

Du kannst eine Tageszeit neben die Uhrzeit schreiben, wenn beide zusammenpassen. `morgen früh um 8` bedeutet morgen um 8:00 Uhr. `heute Abend um 8` erkennt Dayline nicht und lässt die Wörter im Titel, denn `um 8` ist 8 Uhr morgens. Schreibe stattdessen `heute Abend um 20 Uhr`. Das funktioniert auf Deutsch und Englisch.

## Vor dem Sichern prüfen

Erkannte Wörter erscheinen als Chips. Entferne einen Chip, um seine Wörter als normalen Text zu behalten. **Datum**, **Priorität** und Projekt kannst du auch von Hand wählen. Drücke zum Sichern den Zeilenschalter.

Passt ein Name zu mehreren Projekten, sagt Dayline das und rät nicht. Schreibe dann mehr vom Namen.

Bei der Servererkennung kann dein Server ein Projekt kennen, das noch nicht auf diesem Gerät ist, zum Beispiel eines, das du gerade in der Web-App angelegt hast. Dein Text bleibt dann in der Schnelleingabe. Sobald das Projekt synchronisiert ist, schreibe den Namen noch einmal oder wähle das Projekt. Der Text bleibt auch stehen, wenn der Server nicht antwortet und der Name nicht zu genau einem Projekt auf diesem Gerät passt. Eine Nummer wie `#4711` wird dann als normaler Text gesichert. Wähle **Eingang**, um den Namen als normalen Text zu sichern.

> [!NOTE]
> Beim nächsten Hinzufügen einer Aufgabe öffnet Dayline deinen letzten Entwurf wieder, auch nach einem Neustart. Für verschlüsselte Konten gilt eine Ausnahme. Neue Entwürfe bleiben nur im Arbeitsspeicher und gehen am Ende der Sitzung verloren, etwa wenn du Dayline beendest.

Die Erkennung schaltest du unter **Einstellungen** › **Schnelleingabe** mit **Daten, Prioritäten und #Projekte erkennen** aus. Wer den Text liest, steht unter [Was dein Gerät verlässt](privacy.md). Bei der Servererkennung wird dein Text während der Eingabe an deinen Server gesendet. Sonst bleibt er bis zum Sichern auf diesem Gerät. Du kannst auch nur **Servererkennung verwenden** ausschalten. Dann erkennt Dayline Wörter weiterhin auf diesem Gerät.

## Mehrere Aufgaben mit Ramble hinzufügen

Ramble findet mehrere Aufgaben in einer gesprochenen oder getippten Notiz. Wähle **Ramble** in der Schnelleingabe oder auf dem Mac *Ablage* › **Neue Aufgabe mit Ramble …** (`⌥⌘N`). Die Schnelleingabe schließt sich dann. Was du dort geschrieben hast, bleibt als Entwurf erhalten und wird nicht übernommen.

1. Wähle die Sprache, in der du sprichst, und dann **Aufnahme starten**. Beim ersten Mal fragt das System, ob Dayline das Mikrofon verwenden darf. Vorher wird nichts aufgenommen. Möchtest du die Notiz selbst schreiben, wähle **Stattdessen tippen**.
2. Wähle **Stoppen**, wenn du alles gesagt hast. **Aufnahme abbrechen** verwirft die Wörter dieser Aufnahme und lässt die Notiz, wie sie war. Die Aufnahme stoppt auch, wenn du auf dem Mac zu einer anderen App wechselst oder in einem anderen Fenster eine neue Aufnahme startest. Die bisherigen Wörter bleiben in der Notiz erhalten. Wähle **Mehr aufnehmen**, um weiterzumachen.
3. Lies die Notiz und korrigiere sie mit der Tastatur. Wähle dann **Aufgaben finden**.
4. Prüfe bei jeder Aufgabe Titel, Projekt, Datum und Uhrzeit. Wähle Aufgaben ab, die du nicht willst.
5. Mit **Hinzufügen** sicherst du die ausgewählten Aufgaben. Vorher wird nichts gesichert, und **Abbrechen** schließt Ramble, ohne etwas hinzuzufügen.

Deine Sprache wird auf diesem Gerät zu Text. Die Aufnahme wird weder aufbewahrt noch gesendet, und das Mikrofon ist nur an, während du aufnimmst. Vor der ersten Aufnahme in einer Sprache muss eventuell noch Apples Sprachmodell geladen werden. Auch Apple Intelligence sucht die Aufgaben auf diesem Gerät. Ist es nicht verfügbar, wird jede Zeile oder jeder Satz zu einer Aufgabe.

Jede Aufgabe in der Liste zeigt die Wörter, aus denen sie stammt. Wähle sie aus, um sie in der Notiz zu markieren. Sie werden auch unterstrichen, damit du nicht auf die Farbe angewiesen bist. VoiceOver springt zur Liste, sobald sie erscheint. Zu jeder Aufgabe hörst du, ob sie ausgewählt ist, welches Projekt und Datum sie hat und aus welchen Wörtern sie stammt.

## Was Ramble nicht kann

- Apple Intelligence kann eine Aufgabe übersehen oder zwei zusammenfassen. Vergleiche die Liste mit der Notiz, bevor du die Aufgaben hinzufügst.
- In anderen Sprachen als Deutsch und Englisch kann Ramble Datum und Uhrzeit übersehen. Lege Fehlendes in der Liste fest.
- Labels, Prioritäten, Deadlines, Wiederholungen und Angaben wie `#Balkon` werden nicht erkannt. Sie bleiben im Titel.
- Eine Aufnahme dauert höchstens 5 Minuten. Eine Notiz hat höchstens 20.000 Zeichen, und die Liste zeigt bis zu 30 Aufgaben.
- Die Notiz geht verloren, wenn du Ramble schließt. Es gibt keinen Entwurf.
- In der Schnelleingabe über anderen Mac-Apps, auf der Apple Watch und in der Kurzbefehle-App gibt es Ramble nicht.
