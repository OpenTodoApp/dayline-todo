# Mac menu commands and keyboard shortcuts

Every command of the Dayline Mac app is in the menu bar, with its keyboard shortcut
(docs/design.md, "Platform layouts › Mac"). This page lists them with the English and
German menu wording. A command that needs a selected task is dimmed until a task is
selected. With several tasks selected (see "Several tasks at once"), the Task menu acts on
all of them.

Source of truth for the menus: `App/macOS/MacCommands.swift` and `App/macOS/MacServerCommands.swift`;
strings: `App/macOS/Mac.xcstrings`, and `App/Shared/Workspaces/Servers.xcstrings` for servers, favorites
and the sidebar.

## File (Ablage)

| Command (EN) | Befehl (DE) | Shortcut | What it does |
|---|---|---|---|
| New Task | Neue Aufgabe | ⌘N | Quick Add in the current list: the selected project, due today on Today, on the selected task's day in Upcoming (tomorrow without a selection), otherwise the Inbox. With no task window in front (all are closed, or Help is), it opens Quick Entry. |
| New Task with Ramble… | Neue Aufgabe mit Ramble … | ⌥⌘N | Open Ramble to review several tasks from one spoken or typed note. |
| New Window | Neues Fenster | ⇧⌘N | Another window with its own list, selection, search and undo history. |
| New Project… | Neues Projekt … | – | A new top-level project: its name and colour. Undo deletes it again. |
| Labels… | Labels … | – | The labels: add (New Label… / Neues Label … under the list), edit, delete and drag them into order. |
| Add Server… | Server hinzufügen … | – | Signs in to a further server. Dimmed on the demo data. |

## Edit (Bearbeiten)

| Command (EN) | Befehl (DE) | Shortcut | What it does |
|---|---|---|---|
| Undo *action* | *Aktion* widerrufen | ⌘Z | Undoes the last change and names it, for example "Undo Complete", "Undo Move" or "Undo Priority". While a text field has the keyboard, it undoes whichever is newer, the typing there ("Undo Typing") or the last task change, and always the one it names. In a window without tasks, such as the sign-in form or Help, it undoes typing. Tasks completed one right after the other are undone together. After completing, the window also shows "Completed: …" with an Undo button at the bottom for a few seconds; it undoes the same step. A deletion that was restored from the Trash is no longer offered. |
| Redo *action* | *Aktion* wiederholen | ⇧⌘Z | Does the undone change again. |
| Copy | Kopieren | ⌘C | With the keyboard in the task list: copies the titles of the selected tasks as text, a line each. Also in the context menu. |
| Delete | Löschen | ⌫ | With the keyboard in the task list: as Task › Delete. |
| Find… | Suchen … | ⌘F | Puts the cursor in the toolbar's search field. Return then moves the keyboard to the results; without a match it stays in the field. |
| Command Palette… | Befehlspalette … | ⌘K | Search for tasks or schedule, prioritize or move the window’s selected tasks. |

## View (Darstellung)

| Command (EN) | Befehl (DE) | Shortcut | What it does |
|---|---|---|---|
| Inbox | Eingang | ⌘1 | Shows the Inbox and puts the keyboard in the list. This and the lists below also open while the sidebar, or their row in it, is hidden. |
| Today | Heute | ⌘2 | Shows Today (Overdue, the day's tasks, This Evening). |
| Upcoming | Demnächst | ⌘3 | Shows Upcoming: the next seven days, then later days with tasks. |
| Completed | Erledigt | ⌘4 | Shows every completed task, newest first, by the day it was completed. Show More (Mehr anzeigen) at the end lists 50 older ones at a time. |
| Projects | Projekte | ⌘5 | Shows the project overview: ↑/↓ pick a project, Return opens it with the keyboard in its tasks. |
| Switch Server | Server wechseln | – | Opens a server, or one of its workspaces, in all windows. The open one is checked. A server marked Sign In Again (Erneut anmelden) opens with its sign-in. |
| Combined Lists | Kombinierte Listen | – | Opens the combined lists over this window. Dimmed when they are not available, for example while the open account is end-to-end encrypted. |
| Favorites | Favoriten | – | Opens a pinned project on its own server, in the sidebar's groups. Dimmed without favorites. |
| Workspaces | Arbeitsbereiche | – | Switches the workspace in all windows. The open one is checked. In place of Switch Server while one server with several workspaces is signed in. |
| Assigned to me | Mir zugewiesen | – | Shows the open tasks assigned to you. In the menu only while a project is shared. |
| Filters & Labels | Filter & Labels | – | Shows the workspace's filters and labels. |
| Reporting | Berichte | – | Shows the reports. |
| Trash | Papierkorb | – | Shows what was deleted and can be restored. |
| Show Completed | Erledigte anzeigen | ⇧⌘H | Also lists the selected project's completed tasks below its open ones, with how many there are. Checked while on; kept for each project on this Mac. Dimmed when no project is selected. |
| Show Inspector / Hide Inspector | Inspektor einblenden / Inspektor ausblenden | ⌥⌘I | Shows or hides the task's details on the right. |
| Show Sidebar / Hide Sidebar | Seitenleiste einblenden / Seitenleiste ausblenden | ⌃⌘S | The system's sidebar toggle. |
| Customize Sidebar… | Seitenleiste anpassen … | – | Chooses which lists the sidebar shows. Works with one account and while the sidebar is hidden. Dimmed on the demo data. |
| Refresh | Aktualisieren | ⌘R | Syncs with your server now: sends your changes and fetches everyone else's. Dimmed while signed out. |

Switch Server, Combined Lists and Favorites are in the menu only while several servers are signed in,
Workspaces only while the one server has several. They work with the sidebar hidden, and are dimmed
while the account changes or a sheet covers the window. With one server and one workspace the menu has
none of them. With Favorites available, pressing F in the open View menu selects Favorites before
Filters & Labels. This also works in German (Favoriten before Filter & Labels).

## Task (Aufgabe)

| Command (EN) | Befehl (DE) | Shortcut | What it does |
|---|---|---|---|
| Complete / Mark as Not Done | Erledigen / Als nicht erledigt markieren | ⌘↩ | Completes the selected task, or reopens a completed one. A repeating task moves on to its next date, as in the web app. On a skipped occurrence, which Search shows as Skipped (Übersprungen), the command is Undo Skip (Überspringen widerrufen): it opens the occurrence again. |
| Skip | Überspringen | – | Skips the current occurrence of a repeating task: it moves on to its next date without being completed. Dimmed for other tasks. |
| When… | Wann … | ⌘S | Opens the When popover at the selected task: Today, This Evening, Tomorrow, Weekend, Next Week, Someday, a date from the calendar, an optional time, or No Date (Heute, Heute Abend, Morgen, Wochenende, Nächste Woche, Irgendwann, Kein Datum). The arrow keys pick a choice, Return applies it, Esc closes. |
| Schedule › Today, Tomorrow, Next Week, Pick Date…, No Date | Planen › Heute, Morgen, Nächste Woche, Datum wählen …, Kein Datum | – | Sets or removes the due date. Pick Date… opens the date in the inspector. |
| Move to Project… | In Projekt verschieben … | ⇧⌘M | Opens a sheet: type to filter the projects, ↑/↓ to pick one (or No Project), Return to move, Esc to cancel. |
| Priority › Priority 1 | Priorität › Priorität 1 | ⌥⌘1 | Sets the highest priority (red circle). The current priority is checked. |
| Priority › Priority 2 | Priorität › Priorität 2 | ⌥⌘2 | Sets priority 2 (orange circle). |
| Priority › Priority 3 | Priorität › Priorität 3 | ⌥⌘3 | Sets priority 3. |
| Priority › No Priority | Priorität › Keine Priorität | ⌥⌘4 | Removes the priority (priority 4 on the server). |
| Move Up / Move Down | Nach oben / Nach unten | ⌥⌘↑ / ⌥⌘↓ | Moves the selected task one row in a list you order by hand: the Inbox, a project's heading, Today or a day of Upcoming. Dimmed elsewhere, at the edge and for several tasks. |
| Edit Title | Titel bearbeiten | – | Puts the cursor in the title in the inspector. |
| Delete | Löschen | ⌘⌫ | Deletes the selected task with all its subtasks, without asking; ⌘Z ("Undo Delete") brings them back. Works wherever the keyboard focus is in the window; in a text field with the insertion point ⌘⌫ deletes text as usual, and under a sheet it does nothing. Dimmed for a repeating task's occurrence record. |
| Retry Sync | Synchronisierung wiederholen | – | Sends changes that failed to sync again. Dimmed when there are none. |

With several tasks selected, Complete, When…, Schedule, Move to Project…, Priority and
Delete act on all of them; Skip, Move Up, Move Down and Edit Title are dimmed. Schedule then offers the When
choices (Today, This Evening, Tomorrow, Weekend, Next Week, Someday, No Date).

While Quick Add, a sheet or a popover is in front of the list, the Task menu's commands are
dimmed or do nothing, so a shortcut never changes a task you can't see. In Quick Add, ⌘↩
adds the task, as Return does.

Every change in the Task menu can be undone with ⌘Z. A priority change is undone as
one step ("Undo Priority", "Prioritätsänderung widerrufen"), however many tasks it
changed.

On Today, the Overdue heading has a Reschedule menu (Neu planen): Move All to Today (Alle
auf heute legen) and Reschedule All… (Alle neu planen …), which opens the When popover
for every overdue task. Each task can be undone on its own with ⌘Z.

## Project (Projekt)

For the project selected in the sidebar; dimmed without one. The same commands as in the
project's context menu, see "In the sidebar". What your role in a shared project doesn't allow
is dimmed.

| Command (EN) | Befehl (DE) | What it does |
|---|---|---|
| Edit… | Bearbeiten … | The project's name and colour. |
| New Sub-project… | Neues Unterprojekt … | A new project in this one. |
| Sections… | Abschnitte … | Adds, renames, deletes and orders its sections. |
| Add to Favorites / Remove from Favorites | Zu Favoriten hinzufügen / Aus Favoriten entfernen | Pins or unpins the project. In the menu only while several servers are signed in; dimmed if the project's account can't have favorites, such as an encrypted one. |
| Move Up / Move Down | Nach oben / Nach unten | Moves it among the projects beside it. |
| Archive… / Restore | Archivieren … / Wiederherstellen | Archives the project, or brings an archived one back. |
| Delete… | Löschen … | Moves the project to the Trash, after asking. |

## Help (Hilfe)

| Command (EN) | Befehl (DE) | Shortcut | What it does |
|---|---|---|---|
| Dayline Help | Dayline-Hilfe | ⌘? | Opens the [user guide](README.md) in its own window. It is built in and works offline. |

## In the task list

These keys act on the selected task while the list has the keyboard focus. They are
list keys, not menu shortcuts, so they never take a space or a Return away from a text
field.

| Key | What it does |
|---|---|
| ↑ / ↓ | Selects the task above or below; the inspector shows it. |
| Space | Completes the selected task (as ⌘↩); the selection moves to the next task. In Completed, and on a project's completed tasks, it marks the task as not done. |
| Return, or a double-click | Edits the title in the inspector. |
| Shift-click, Shift-↑ / Shift-↓ | Selects a range of tasks. |
| Command-click | Adds a task to the selection, or takes it out. |
| ⌘A | Selects every task in the list (Edit › Select All, Alles auswählen). |
| Esc | Clears the selection. |
| Tab | Moves the keyboard focus: sidebar → list → inspector. |

The context menu of a task (Control-click) has Complete (Erledigen), Skip (Überspringen, only
for a repeating task), Schedule (Planen), Move to Project (In Projekt verschieben, a submenu
of all projects), Priority (Priorität), Move Up and Move Down (Nach oben, Nach unten, where
the list is ordered by hand), Edit Title (Titel bearbeiten), Copy (Kopieren) and Delete
(Löschen).

## In the sidebar

The order of the lists is fixed. With several servers, or several workspaces on one, the sidebar
starts with a header that stays in place while the lists scroll. It names the open server and
workspace. Its menu switches them and has Add Server… (Server hinzufügen …), Manage Servers…
(Server verwalten …), which opens Settings › Account, and Customize Sidebar… (Seitenleiste
anpassen …). With one server and one workspace there is no header: use the File and View menus.

The context menu of a list (Control-click) has Hide “…” („…“ ausblenden) and Customize Sidebar….
The Inbox can't be hidden. For a moment after hiding a list, Undo (Widerrufen) above Help brings it
back; ⌘Z doesn't. In the Customize Sidebar sheet, Return chooses Done (Fertig) and Esc closes it.

With several servers, the context menu of a favorite moves it (Move Up, Move Down, Move to Group:
Nach oben, Nach unten, In Gruppe verschieben) or removes it from the favorites. The context menu of
a group renames, moves or deletes it. Deleting a group keeps its favorites.

The context menu of a project has Edit… (Bearbeiten …: name and colour), New Sub-project… (Neues
Unterprojekt …), Sections… (Abschnitte …: add, rename, delete and drag the project's sections), Move
Up (Nach oben), Move Down (Nach unten), Archive… (Archivieren …) and Delete… (Löschen …). With
several servers it starts with Add to Favorites (Zu Favoriten hinzufügen), as long as the project's
account can have favorites. Deleting moves the project to the Trash with its tasks and moves its
sub-projects up a level; it can be restored from the Trash (Papierkorb) at the end of the sidebar. In
a project shared with you, only what your role allows is offered, and a shared project is deleted in
the web app. Every change to a project can be undone with ⌘Z. Adding or removing a favorite can't.

## Several tasks at once

Select several tasks with Shift-click or Command-click in Today, Inbox, Upcoming, a
project, the search results or Completed. The inspector then says "3 Tasks Selected" („3
Aufgaben ausgewählt“). The Task menu, Space and the context menu act on all of them:

| Command (EN) | Befehl (DE) | What it does to the selected tasks |
|---|---|---|
| Complete | Erledigen | Completes the open ones, each with its open subtasks; completed ones stay as they are. In Completed, when all are completed: Mark as Not Done (Als nicht erledigt markieren). |
| Schedule › Today … Someday, No Date | Planen › Heute … Irgendwann, Kein Datum | Plans the open ones with that When choice. ⌘S opens the When popover for them. |
| Move to Project | In Projekt verschieben | Moves them, each with its subtasks. |
| Priority | Priorität | Sets the same priority on all of them. |
| Delete | Löschen | Deletes them with their subtasks, without asking. A repeating task's occurrence record is not deleted. |

Dragging one of the selected tasks takes all of them along: between the rows of a list, onto
a section, a day of Upcoming, the Inbox or a project in the sidebar. They keep their order.

Each is one step for ⌘Z ("Undo Complete" undoes every task of it), and a selected subtask
whose parent is selected too is changed once, with its parent. Completing a repeating
task needs a connection to your server: offline, the other tasks are completed, and the
banner says which changes couldn't be saved ("Couldn't save 2 changes", „2 Änderungen
konnten nicht gespeichert werden“), with one Retry for all of them.

After you complete the last open subtask of a task, a bar below the list asks
"Complete “…” too?" („…“ auch erledigen?) with Keep Open (Offen lassen) and Complete
(Erledigen). The task is never completed without you; the bar goes away when the task is
completed elsewhere or a subtask is reopened.

## In the Dock

The menu of Dayline's Dock icon (Control-click) has New Task (Neue Aufgabe), which opens Quick
Entry over the app in front, and Today (Heute) and Inbox (Eingang), which show that list.
