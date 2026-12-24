# Mac command palette

Edit › Command Palette… (⌘K) in the regular Mac app, for 1.1.0 (issue #47). It schedules,
prioritizes or moves the selected tasks, or starts a search, with the keyboard only.

Code: `App/macOS/CommandPalette/`; strings: `MacCommandPalette.xcstrings` there, in all 16
shipped languages. Words the menus already use come from the `Mac`, `When` and `Selection`
catalogs.

## What it does

- It is a sheet of the window it was opened in. The heading names the task it acts on, or
  says how many are selected.
- Type to filter: every word must be in a row's heading or name ("priority 1", "move garden").
  The first match is picked. ↑/↓ pick another row, Return or Run runs it, a click runs a row
  at once, and Esc or Cancel closes without a change.
- Nothing is picked while the filter is empty, and Run is dimmed. ↓ then picks the first row and
  ↑ the last.
- VoiceOver says the picked row at once after ↑/↓, and half a second after the last change to
  the filter.
- **Schedule**: Today, Tomorrow, Next Week and No Date for one task; the When choices for several.
- **Priority**: Priority 1 to 3 and No Priority. The current one is checked.
- **Move to Project**: No Project and every project the Task menu offers. The current one is
  checked.
- **Search for “…”**: the last row once something is typed. It runs the toolbar's search.

The rows run the Task menu's own commands, so each change is one Edit › Undo step with the
same name. With several tasks selected it changes all of them in one step.

## Command availability

The palette omits unavailable actions and explains why below the heading.

| Case | What still works |
|---|---|
| No task is selected | Search |
| A selected task is in a project you may only view, or an archived one | Search |
| The selection changed while the palette was open, for example after a sync | Search; close and open it again for the rest |
| Several tasks are selected and all are completed | Priority, Move to Project and Search |

## Safeguards

- ⌘K and Return alone change nothing: a command runs only after typing, an arrow key or a click.
- While an input method composes text (Japanese, Chinese, Korean), Return only accepts the text and
  ↑/↓ stay with the input method. The next Return runs the picked row, also in Korean, where many
  apps need only one. A click still runs a row at once.
- The window works each command out again when it runs. If the selected tasks are no longer the
  ones the palette was opened for, or the project is no longer offered, nothing is changed. After
  a server restore another owner's project can have the ID and the name of the highlighted one. It
  counts as another project ([why](shared-project-restore-warning.md#a-move-from-a-list)).
- When a sync takes the highlighted row away, a row that matches what was typed can be highlighted
  in its place, but never one that moves the tasks. Typing or an arrow key picks one.
- Each window has its own palette. An account change rebuilds the window, and a closed window
  refuses commands.
- ⌘K does nothing while Quick Add, Quick Entry, a sheet or a popover is in front of the list. While
  the palette is open, the Task menu is dimmed.
- ⌘K was not used by another command in the app, and is not one of the Mac's standard
  text-editing keys. The palette adds no other shortcut.
- After closing, the keyboard returns to the list if it was there, and after a search. Otherwise
  the palette leaves it where it was, such as in a title being edited.
- An encrypted project name shows as its placeholder, and its stored value can't be searched for.

## Limits

- No Complete, Skip, Delete, Edit Title, Pick Date… or view switching. They stay in the menus.
- No typed dates ("next friday"), no ranking by use and no fuzzy matching.
- It acts on the selection only; it does not pick a task by name. Search first, select the task,
  then press ⌘K again.
- Only in the main window, not in Quick Entry or Settings.
- Esc has no guard of its own while text is composed. If it closes the palette instead of ending
  the composition, nothing is changed.

## Quick Entry's draft

Quick Entry already keeps its draft when it is invoked again, so its code is unchanged: while the
panel is open the same form comes to the front, and after closing the draft is there
again. `QuickEntryPanelTests.secondInvocationKeepsTheDraft` covers both.

## Tests

`MacCommandPaletteTests` covers the rows, unavailable commands, a changed selection, filtering, the
arrow keys, the empty filter, which Return runs a command, and the delayed announcement.
`MacWindowCommandsTests` covers ⌘K under a sheet. They use invented data only.

`MacKeyboardUITests` presses the keys in the real window: Return on an empty filter, ↓ and Return,
Esc, search, scheduling, a priority and a move with Undo and Redo, two selected tasks with the sidebar
hidden, and Return and Esc in Move to Project…. XCUITest sends the key presses, so the hardware
keyboard check below stays open.

The View menu test hides the sidebar with ⌃⌘S and uses the pointer to open a favorite on
each of two servers. The projects and tasks share IDs. The test checks the task title
after each switch. Debug builds on Mac and the iOS Simulator can use these two sample
accounts with `--fixtures --switching-fixture`.

`testKeyboardOpensTheOtherServersFavoriteWithTheSidebarHidden` opens the same two favorites with
key presses only: ⌃F2, → to View, ↓, F for Favorites, → and Return. It checks the project and
the task's server, that the next ↓ selects that task, and that the sidebar stays hidden. macOS
must have "Move focus to the menu bar" (⌃F2) turned on under Keyboard Shortcuts, as it is by
default. Both the pointer and keyboard tests passed on 23 December 2026 with Xcode 27.2.
Both checked the hidden sidebar after each switch.

Input methods, spoken VoiceOver and interactions between two windows still need manual checks.

## Manual checks pending

None of these has been done yet:

- [ ] ⌘K, type, ↑/↓, Return and Esc with a hardware keyboard, and a click on a row.
- [ ] ⌘K and Return at once, and again after typing and deleting the text: nothing changes and the
      palette stays open. ↓ and Return then run the first row.
- [ ] ⌘K while editing a title, the notes and the search field: the text and the insertion point
      are still there after Esc.
- [ ] View › Favorites with ⌃F2 on a hardware keyboard while the sidebar is hidden: the project
      opens on its own server and ↓ selects its first task.
- [ ] Undo and Redo after scheduling, a priority and a move, with one task and with several.
- [ ] Two windows with different selections: only the key window's tasks change.
- [ ] A sync that removes the selected task while the palette is open.
- [ ] An account change while the palette is open.
- [ ] VoiceOver: the heading, the picked row, "Current" and unavailable actions, Full Keyboard Access.
      Fast typing is followed by one announcement of the picked row.
- [ ] Japanese, Chinese and Korean input: Return and Esc finish the composition first, ↑/↓ choose
      candidates, and the next Return runs the picked row.
- [ ] Arabic layout, German and Russian text lengths, dark mode and increased contrast.
- [ ] A native speaker's review of the new texts.
