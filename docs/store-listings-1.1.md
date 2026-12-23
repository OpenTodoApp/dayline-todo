# Dayline 1.1 store listing drafts

Refs [#33](https://github.com/OpenTodoApp/dayline-todo/issues/33). Written on 23 December 2026 at `fc30b19d`.

**Candidate drafts for the owner to review.** Nothing here has been published, submitted or approved. The text comes only from this repository: the app, [Help](help/README.md), tests, the [1.0 evidence review](1.0-evidence-review.md) and the [1.1 distribution review](1.1-distribution.md). App Store Connect and the App Store were not opened, so these drafts say nothing about any existing listing. No 1.1 candidate has been selected.

The four drafts are iOS (iPhone, iPad and Apple Watch) and macOS, each in US English and German. Text to paste is in the code blocks. The iOS and Mac apps share a bundle identifier, so the drafts assume one app record with the same name and subtitle on both platforms.

## iOS, US English

App name

```text
Dayline for OpenTodo
```

Subtitle

```text
Tasks on your own server
```

Description

```text
Dayline brings OpenTodo to iPhone, iPad and Apple Watch. OpenTodo is the open-source task manager you host yourself. Your tasks sync with a server that you, or someone you trust, runs. You don't need a Dayline account.

TAKE A LOOK FIRST
Choose “Try the Demo Data” on the welcome screen. The sample tasks stay on your device, and your changes to them are gone when you quit Dayline. Widgets, Siri, the Share sheet, reminders and Apple Watch need a signed-in account.

CAPTURE
• Type “Call the plumber tomorrow at 9 p1 #Home”. Dayline finds the date, time, priority and project and shows them before you save.
• Speak or type a longer note and let Ramble suggest several tasks. Edit them and choose which ones to add.
• Add tasks with Siri, the Share sheet or Control Center.

PLAN
• Today puts overdue tasks first. Upcoming shows the next seven days.
• Switch Today to a timeline to see tasks, free time and, if you allow it, calendar events hour by hour.
• Add deadlines, repeats, labels, notes and subtasks.
• Get a reminder when you arrive at or leave a place.

ON ALL YOUR SCREENS
• On iPad, keep the sidebar, your list and the open task side by side.
• Check off tasks in the Today widget.
• On Apple Watch, see Today, your Inbox, the next seven days and up to three favorite projects. Check off tasks or dictate new ones.

OFFLINE AND PRIVATE
Read, add and edit tasks without a connection. Changes sync when Dayline reaches your server again. Dayline has no ads, analytics or tracking. Ramble works on your device and doesn't keep the recording.

END-TO-END ENCRYPTION
If your OpenTodo account already uses end-to-end encryption, unlock it in each new session with your passphrase or recovery key. Personal titles, notes and names are encrypted before they sync. Dates, priorities and other planning details aren't. Shared projects are never encrypted, and Dayline asks before it shares your changes there.
With an encrypted account, widgets show only a number and notifications don't name tasks. Location reminders, Spotlight and combined lists aren't available. Siri, Shortcuts and Apple Watch have limits. Encryption setup, some repeating tasks and some changes in shared projects need the OpenTodo web app.

GOOD TO KNOW
• Requires iOS 26 or iPadOS 26. The Watch app requires watchOS 26 and a paired iPhone with Dayline.
• Requires OpenTodo 1.6.0 or later and an API token.
• Completing or skipping a repeating task needs a connection. In encrypted accounts it also needs OpenTodo 1.25.1 or later.
• Set timed reminders in the OpenTodo web app. Dayline delivers them as notifications.
• Where Apple Intelligence isn't available, Ramble turns each line or sentence into a suggestion. If your device can't transcribe your language, type the note.
• The interface is available in 16 languages. Typed and spoken dates are recognized in English and German.

All features are free. Optional one-time tips support development and don't unlock anything.
```

What's new

```text
Version 1.1 works with encrypted OpenTodo accounts and adds new ways to capture and plan.

• Unlock an account that already uses end-to-end encryption and work with your personal tasks, even offline. Some features are limited. Settings › Help explains which.
• Turn one spoken or typed note into several tasks with Ramble. Nothing is added until you've reviewed it.
• See Today as a timeline. Set times and durations by dragging or from a menu.
• Allow calendar access to find free time with Plan Today. Break a task into steps with Suggest Subtasks.
• Connect several OpenTodo servers and switch between them. Only the selected one syncs and sends reminders. Combined Lists shows tasks from accounts without encryption together.
• Open your Inbox, the next seven days and up to three favorite projects on Apple Watch.
• Allow links to other apps in Settings › Privacy. The first time on each device, Dayline shows the full address and asks before opening one.
• Let timed reminders through a Focus if your system settings allow it. This is off until you turn it on.
• Quick Add recognizes text on your device by default and understands phrases like “tomorrow morning at 8”.
• Use Dayline in 14 more languages, for 16 in total.
```

Keywords

```text
todo,list,planner,daily,reminders,self-hosted,offline,open source,timeline,widget,projects,watch
```

## iOS, German

App name

```text
Dayline for OpenTodo
```

Subtitle

```text
Aufgaben auf deinem Server
```

Description

```text
Dayline bringt OpenTodo auf iPhone, iPad und Apple Watch. OpenTodo ist der Open-Source-Aufgabenmanager, den du selbst hostest. Deine Aufgaben werden mit einem Server synchronisiert, den du oder jemand, dem du vertraust, betreibt. Ein Dayline-Konto brauchst du nicht.

ERST EINMAL UMSEHEN
Wähle auf dem Willkommensbildschirm „Demodaten ausprobieren“. Die Beispielaufgaben bleiben auf deinem Gerät. Deine Änderungen daran sind weg, sobald du Dayline beendest. Für Widgets, Siri, das Teilen-Menü, Erinnerungen und die Apple Watch musst du angemeldet sein.

ERFASSEN
• Schreibe „Klempner anrufen morgen um 9 p1 #Zuhause“. Dayline erkennt Datum, Uhrzeit, Priorität und Projekt und zeigt sie dir vor dem Sichern.
• Sprich oder tippe eine längere Notiz und lass dir von Ramble mehrere Aufgaben vorschlagen. Bearbeite sie und wähle aus, welche du hinzufügst.
• Füge Aufgaben mit Siri, über das Teilen-Menü oder das Kontrollzentrum hinzu.

PLANEN
• „Heute“ zeigt überfällige Aufgaben zuerst, „Demnächst“ die nächsten sieben Tage.
• Als Zeitleiste zeigt „Heute“ Aufgaben, freie Zeit und, wenn du es erlaubst, Kalendertermine Stunde für Stunde.
• Ergänze Deadlines, Wiederholungen, Labels, Notizen und Unteraufgaben.
• Lass dich erinnern, wenn du an einem Ort ankommst oder ihn verlässt.

AUF ALLEN DISPLAYS
• Auf dem iPad stehen Seitenleiste, Liste und geöffnete Aufgabe nebeneinander.
• Hake Aufgaben im Widget „Heute“ ab.
• Auf der Apple Watch siehst du „Heute“, den Eingang, die nächsten sieben Tage und bis zu drei Lieblingsprojekte. Hake Aufgaben ab oder diktiere neue.

OFFLINE UND PRIVAT
Lies, ergänze und bearbeite Aufgaben ohne Verbindung. Änderungen werden synchronisiert, sobald Dayline deinen Server wieder erreicht. Dayline kommt ohne Werbung, Analyse und Tracking aus. Ramble arbeitet auf deinem Gerät und bewahrt die Aufnahme nicht auf.

ENDE-ZU-ENDE-VERSCHLÜSSELUNG
Nutzt dein OpenTodo-Konto bereits Ende-zu-Ende-Verschlüsselung, entsperrst du es in jeder neuen Sitzung mit deiner Passphrase oder deinem Wiederherstellungsschlüssel. Persönliche Titel, Notizen und Namen werden vor dem Synchronisieren verschlüsselt. Datumsangaben, Prioritäten und andere Planungsdetails bleiben unverschlüsselt. Geteilte Projekte sind nie verschlüsselt. Dayline fragt nach, bevor es deine Änderungen dort teilt.
Bei verschlüsselten Konten zeigen Widgets nur eine Zahl, und Mitteilungen nennen keine Aufgaben. Ortserinnerungen, Spotlight und kombinierte Listen sind nicht verfügbar. Siri, Kurzbefehle und die Apple Watch sind eingeschränkt nutzbar. Zum Einrichten der Verschlüsselung, für manche wiederkehrenden Aufgaben und manche Änderungen in geteilten Projekten brauchst du die OpenTodo-Web-App.

GUT ZU WISSEN
• Benötigt iOS 26 oder iPadOS 26. Für die Watch-App brauchst du watchOS 26 und ein gekoppeltes iPhone mit Dayline.
• Benötigt OpenTodo 1.6.0 oder neuer und ein API-Token.
• Wiederkehrende Aufgaben kannst du nur mit Verbindung erledigen oder überspringen. In verschlüsselten Konten brauchst du dafür auch OpenTodo 1.25.1 oder neuer.
• Erinnerungen mit Uhrzeit legst du in der OpenTodo-Web-App an. Dayline zeigt sie als Mitteilungen.
• Ist Apple Intelligence nicht verfügbar, macht Ramble aus jeder Zeile oder jedem Satz einen Vorschlag. Kann dein Gerät deine Sprache nicht in Text umwandeln, tippst du die Notiz.
• Die Oberfläche gibt es in 16 Sprachen. Getippte und gesprochene Datumsangaben werden auf Deutsch und Englisch erkannt.

Alle Funktionen sind kostenlos. Mit einem freiwilligen einmaligen Beitrag unterstützt du die Entwicklung. Er schaltet nichts frei.
```

What's new

```text
Version 1.1 unterstützt verschlüsselte OpenTodo-Konten und bietet neue Wege zum Erfassen und Planen.

• Entsperre ein Konto, das bereits Ende-zu-Ende-Verschlüsselung nutzt, und bearbeite deine persönlichen Aufgaben, auch offline. Einige Funktionen sind eingeschränkt. Welche das sind, steht unter „Einstellungen“ › „Hilfe“.
• Mache mit Ramble aus einer gesprochenen oder getippten Notiz mehrere Aufgaben. Hinzugefügt wird erst etwas, wenn du es geprüft hast.
• Sieh „Heute“ als Zeitleiste. Uhrzeit und Dauer änderst du durch Ziehen oder über ein Menü.
• Finde mit „Heute planen“ freie Zeit, wenn du den Kalenderzugriff erlaubst. Teile Aufgaben mit „Unteraufgaben vorschlagen“ in Schritte auf.
• Verbinde mehrere OpenTodo-Server und wechsle zwischen ihnen. Nur der ausgewählte wird synchronisiert und kann dich erinnern. „Kombinierte Listen“ zeigt Aufgaben aus Konten ohne Verschlüsselung zusammen.
• Öffne auf der Apple Watch den Eingang, die nächsten sieben Tage und bis zu drei Lieblingsprojekte.
• Erlaube Links zu anderen Apps unter „Einstellungen“ › „Datenschutz“. Beim ersten Mal auf jedem Gerät zeigt Dayline die vollständige Adresse und fragt vor dem Öffnen nach.
• Lass Erinnerungen mit Uhrzeit auch während eines Fokus zu, wenn deine Systemeinstellungen es erlauben. Das ist aus, bis du es einschaltest.
• Die Schnelleingabe erkennt Text standardmäßig auf deinem Gerät und versteht Angaben wie „morgen früh um 8“.
• Nutze Dayline in 14 weiteren Sprachen, insgesamt sind es 16.
```

Keywords

```text
todo,liste,planer,erinnerung,self-hosted,offline,open source,zeitleiste,widget,projekte,notizen
```

## macOS, US English

App name

```text
Dayline for OpenTodo
```

Subtitle

```text
Tasks on your own server
```

Description

```text
Dayline is a native Mac app for OpenTodo, the open-source task manager you host yourself. Your tasks sync with a server that you, or someone you trust, runs. You don't need a Dayline account.

TAKE A LOOK FIRST
Choose “Try the Demo Data” on the welcome screen. The sample tasks stay on your Mac, and your changes to them are gone when you quit Dayline. Quick Entry, widgets, Siri and reminders need a signed-in account.

CAPTURE FROM ANY APP
• Press Control-Option-Command-Space to open Quick Entry over the app you're using. Type a task, press Return and carry on. You can choose your own shortcut.
• Type “Call the plumber tomorrow at 9 p1 #Home”. Dayline finds the date, time, priority and project and shows them before you save.
• Turn selected text into a task from the Services menu.
• Speak or type a longer note and let Ramble suggest several tasks. Edit them and choose which ones to add.

PLAN YOUR DAY
• Today puts overdue tasks first. Upcoming shows the next seven days.
• Switch Today to a timeline to see tasks, free time and, if you allow it, calendar events hour by hour.
• Add deadlines, repeats, labels, notes and subtasks.
• Keep Today on your desktop or in Notification Center with the widget.

STAY ON THE KEYBOARD
• Work in the sidebar, list and inspector, and open several windows.
• Press Command-K to find tasks, or to schedule, prioritize or move the ones you've selected.
• Select several tasks and change them together. Undo takes back the last change.

OFFLINE AND PRIVATE
Read, add and edit tasks without a connection. Changes sync when Dayline reaches your server again. Dayline has no ads, analytics or tracking. Ramble works on your Mac and doesn't keep the recording.

END-TO-END ENCRYPTION
If your OpenTodo account already uses end-to-end encryption, unlock it in each new session with your passphrase or recovery key. Personal titles, notes and names are encrypted before they sync. Dates, priorities and other planning details aren't. Shared projects are never encrypted, and Dayline asks before it shares your changes there.
With an encrypted account, the widget shows only a number and notifications don't name tasks. Spotlight, combined lists, and printing or copying tasks from a list aren't available. Siri and Shortcuts have limits. Encryption setup, some repeating tasks and some changes in shared projects need the OpenTodo web app.

GOOD TO KNOW
• Requires macOS 26.
• Requires OpenTodo 1.6.0 or later and an API token.
• Completing or skipping a repeating task needs a connection. In encrypted accounts it also needs OpenTodo 1.25.1 or later.
• Set timed reminders in the OpenTodo web app. Dayline delivers them as notifications.
• Where Apple Intelligence isn't available, Ramble turns each line or sentence into a suggestion. If your Mac can't transcribe your language, type the note.
• The interface is available in 16 languages. Typed and spoken dates are recognized in English and German.

All features are free. Optional one-time tips support development and don't unlock anything.
```

What's new

```text
Version 1.1 works with encrypted OpenTodo accounts and adds new ways to capture and plan.

• Unlock an account that already uses end-to-end encryption and work with your personal tasks, even offline. Some features are limited. Help › Dayline Help explains which.
• Turn one spoken or typed note into several tasks with Ramble. Nothing is added until you've reviewed it.
• See Today as a timeline. Set times and durations by dragging, from a menu or with the keyboard.
• Press Command-K to find tasks, or to schedule, prioritize or move the ones you've selected.
• Allow calendar access to find free time with Plan Today. Break a task into steps with Suggest Subtasks.
• Connect several OpenTodo servers and switch between them. Only the selected one syncs and sends reminders. Combined Lists shows tasks from accounts without encryption together.
• Allow links to other apps in Settings › Privacy. The first time on each device, Dayline shows the full address and asks before opening one.
• Let timed reminders through a Focus if your system settings allow it. This is off until you turn it on.
• Quick Add recognizes text on your Mac by default and understands phrases like “tomorrow morning at 8”.
• Use Dayline in 14 more languages, for 16 in total.
```

Keywords

```text
todo,list,planner,daily,reminders,self-hosted,offline,open source,timeline,shortcut,menu bar
```

## macOS, German

App name

```text
Dayline for OpenTodo
```

Subtitle

```text
Aufgaben auf deinem Server
```

Description

```text
Dayline ist eine native Mac-App für OpenTodo, den Open-Source-Aufgabenmanager, den du selbst hostest. Deine Aufgaben werden mit einem Server synchronisiert, den du oder jemand, dem du vertraust, betreibt. Ein Dayline-Konto brauchst du nicht.

ERST EINMAL UMSEHEN
Wähle auf dem Willkommensbildschirm „Demodaten ausprobieren“. Die Beispielaufgaben bleiben auf deinem Mac. Deine Änderungen daran sind weg, sobald du Dayline beendest. Für die Schnelleingabe über anderen Apps, Widgets, Siri und Erinnerungen musst du angemeldet sein.

AUS JEDER APP ERFASSEN
• Drücke Control-Option-Befehl-Leertaste, um die Schnelleingabe über der aktuellen App zu öffnen. Aufgabe tippen, Zeilenschalter drücken, weitermachen. Den Kurzbefehl kannst du ändern.
• Schreibe „Klempner anrufen morgen um 9 p1 #Zuhause“. Dayline erkennt Datum, Uhrzeit, Priorität und Projekt und zeigt sie dir vor dem Sichern.
• Mache über das Menü „Dienste“ aus markiertem Text eine Aufgabe.
• Sprich oder tippe eine längere Notiz und lass dir von Ramble mehrere Aufgaben vorschlagen. Bearbeite sie und wähle aus, welche du hinzufügst.

DEN TAG PLANEN
• „Heute“ zeigt überfällige Aufgaben zuerst, „Demnächst“ die nächsten sieben Tage.
• Als Zeitleiste zeigt „Heute“ Aufgaben, freie Zeit und, wenn du es erlaubst, Kalendertermine Stunde für Stunde.
• Ergänze Deadlines, Wiederholungen, Labels, Notizen und Unteraufgaben.
• Mit dem Widget hast du „Heute“ auf dem Schreibtisch oder in der Mitteilungszentrale.

MIT DER TASTATUR ARBEITEN
• Arbeite mit Seitenleiste, Liste und Inspektor und öffne mehrere Fenster.
• Drücke Befehl-K, um Aufgaben zu finden oder die ausgewählten zu planen, zu priorisieren oder zu verschieben.
• Wähle mehrere Aufgaben aus und ändere sie gemeinsam. Die letzte Änderung kannst du widerrufen.

OFFLINE UND PRIVAT
Lies, ergänze und bearbeite Aufgaben ohne Verbindung. Änderungen werden synchronisiert, sobald Dayline deinen Server wieder erreicht. Dayline kommt ohne Werbung, Analyse und Tracking aus. Ramble arbeitet auf deinem Mac und bewahrt die Aufnahme nicht auf.

ENDE-ZU-ENDE-VERSCHLÜSSELUNG
Nutzt dein OpenTodo-Konto bereits Ende-zu-Ende-Verschlüsselung, entsperrst du es in jeder neuen Sitzung mit deiner Passphrase oder deinem Wiederherstellungsschlüssel. Persönliche Titel, Notizen und Namen werden vor dem Synchronisieren verschlüsselt. Datumsangaben, Prioritäten und andere Planungsdetails bleiben unverschlüsselt. Geteilte Projekte sind nie verschlüsselt. Dayline fragt nach, bevor es deine Änderungen dort teilt.
Bei verschlüsselten Konten zeigt das Widget nur eine Zahl, und Mitteilungen nennen keine Aufgaben. Spotlight, kombinierte Listen sowie das Drucken und Kopieren von Aufgaben aus einer Liste sind nicht verfügbar. Siri und Kurzbefehle sind eingeschränkt nutzbar. Zum Einrichten der Verschlüsselung, für manche wiederkehrenden Aufgaben und manche Änderungen in geteilten Projekten brauchst du die OpenTodo-Web-App.

GUT ZU WISSEN
• Benötigt macOS 26.
• Benötigt OpenTodo 1.6.0 oder neuer und ein API-Token.
• Wiederkehrende Aufgaben kannst du nur mit Verbindung erledigen oder überspringen. In verschlüsselten Konten brauchst du dafür auch OpenTodo 1.25.1 oder neuer.
• Erinnerungen mit Uhrzeit legst du in der OpenTodo-Web-App an. Dayline zeigt sie als Mitteilungen.
• Ist Apple Intelligence nicht verfügbar, macht Ramble aus jeder Zeile oder jedem Satz einen Vorschlag. Kann dein Mac deine Sprache nicht in Text umwandeln, tippst du die Notiz.
• Die Oberfläche gibt es in 16 Sprachen. Getippte und gesprochene Datumsangaben werden auf Deutsch und Englisch erkannt.

Alle Funktionen sind kostenlos. Mit einem freiwilligen einmaligen Beitrag unterstützt du die Entwicklung. Er schaltet nichts frei.
```

What's new

```text
Version 1.1 unterstützt verschlüsselte OpenTodo-Konten und bietet neue Wege zum Erfassen und Planen.

• Entsperre ein Konto, das bereits Ende-zu-Ende-Verschlüsselung nutzt, und bearbeite deine persönlichen Aufgaben, auch offline. Einige Funktionen sind eingeschränkt. Welche das sind, steht unter „Hilfe“ › „Dayline-Hilfe“.
• Mache mit Ramble aus einer gesprochenen oder getippten Notiz mehrere Aufgaben. Hinzugefügt wird erst etwas, wenn du es geprüft hast.
• Sieh „Heute“ als Zeitleiste. Uhrzeit und Dauer änderst du durch Ziehen, über ein Menü oder mit der Tastatur.
• Drücke Befehl-K, um Aufgaben zu finden oder die ausgewählten zu planen, zu priorisieren oder zu verschieben.
• Finde mit „Heute planen“ freie Zeit, wenn du den Kalenderzugriff erlaubst. Teile Aufgaben mit „Unteraufgaben vorschlagen“ in Schritte auf.
• Verbinde mehrere OpenTodo-Server und wechsle zwischen ihnen. Nur der ausgewählte wird synchronisiert und kann dich erinnern. „Kombinierte Listen“ zeigt Aufgaben aus Konten ohne Verschlüsselung zusammen.
• Erlaube Links zu anderen Apps unter „Einstellungen“ › „Datenschutz“. Beim ersten Mal auf jedem Gerät zeigt Dayline die vollständige Adresse und fragt vor dem Öffnen nach.
• Lass Erinnerungen mit Uhrzeit auch während eines Fokus zu, wenn deine Systemeinstellungen es erlauben. Das ist aus, bis du es einschaltest.
• Die Schnelleingabe erkennt Text standardmäßig auf deinem Mac und versteht Angaben wie „morgen früh um 8“.
• Nutze Dayline in 14 weiteren Sprachen, insgesamt sind es 16.
```

Keywords

```text
todo,liste,planer,erinnerung,self-hosted,offline,open source,zeitleiste,kurzbefehl,menüleiste
```

## Lengths

Counted locally with a script that reads the code blocks above. Text fields are in characters, including spaces and line breaks. Keywords are in UTF-8 bytes, so “ü” counts twice. Recount after every edit.

| Listing | App name | Subtitle | Description | What's new | Keywords |
|---|---|---|---|---|---|
| Limit | 30 | 30 | 4,000 | 4,000 | 100 bytes |
| iOS, US English | 20 | 24 | 2,955 | 1,227 | 96 |
| iOS, German | 20 | 26 | 3,567 | 1,486 | 95 |
| macOS, US English | 20 | 24 | 3,034 | 1,252 | 92 |
| macOS, German | 20 | 26 | 3,702 | 1,512 | 94 |

Checked on 23 December 2026 against Apple's [app information](https://developer.apple.com/help/app-store-connect/reference/app-information/app-information/) and [platform version fields](https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information/). All four drafts fit. Each comma-separated keyword has at least three characters. App Store Connect still needs to validate the final text.

## Proposed screenshots

Eight scenes to capture later. None exists yet, and this list is not evidence that a screen was checked. Capture each scene in English and German if both languages get their own set.

| # | Listing | Device | Scene | Invented content |
|---|---|---|---|---|
| 1 | iOS | iPhone | Today as a list, light | “Renew passport” overdue, “Call the plumber about the dripping kitchen tap” today, “Pack the gym bag” under This Evening |
| 2 | iOS | iPhone | Quick Add with recognized chips, dark | “Call the plumber tomorrow at 9 p1 #Home” |
| 3 | iOS | iPhone | Ramble review before anything is added | A typed note with three errands and the suggestions the build really returns |
| 4 | iOS | iPad | Sidebar, Upcoming and an open task side by side, landscape | “Dentist appointment” with a note and two subtasks |
| 5 | iOS | iPad | Today as a timeline | Three timed tasks, two events from an invented calendar and a free slot |
| 6 | iOS | Apple Watch | Lists with Inbox, Next 7 Days and a favorite project | The projects Home and Garden |
| 7 | macOS | Mac | Main window with sidebar, Today and inspector, light | The tasks from scene 1 |
| 8 | macOS | Mac | Quick Entry over another app, dark | “Water the plants every monday p3 #Garden” over an empty text document |

- Use the selected 1.1 build with a disposable account and server. Enter the invented tasks from [`Fixtures.swift`](../Packages/OpenTodoKit/Sources/OpenTodoFixtures/Fixtures.swift), which has them in both languages. Widgets, the Watch and Quick Entry don't follow the demo data.
- Leave out the demo's “Caschys Blog” project, because it names a real site. Show no real names, addresses, calendars, server addresses, tokens or notifications from other apps.
- Show the app as it is. Don't edit in results, and don't show Ramble recording or finding tasks with Apple Intelligence unless that build and device did it.
- For each image, record platform, language, display size, build and date in the [evidence log](1.1-checklist.md#evidence-log). Confirm the accepted display sizes in App Store Connect before capturing.

## Before using a draft

- [ ] Compare every sentence with the selected candidate. Encrypted accounts, app links, Ramble and Time Sensitive reminders are still open in the [approved scope](1.1-checklist.md#2f-approved-scope-and-remaining-work). Remove a line if its feature changes or is left out.
- [ ] Choose the German name. The repository only uses “Dayline for OpenTodo”. “Dayline für OpenTodo” would also fit, with 20 characters.
- [ ] Decide whether the macOS drafts are needed. The repository doesn't record the outcome of the 1.0 macOS submission, so no draft claims that Dayline is on the Mac App Store or points from one platform to the other.
- [ ] Decide whether the 14 languages added in 1.1 need listings of their own. The checklist still lists new app texts awaiting native review.
- [ ] Compare the privacy statements with the [App privacy answers](app-review.md#app-privacy-answers) and the published policy.
- [ ] Complete the [export decision](1.1-distribution.md#export-decision). Submitting a listing needs its own approval.
