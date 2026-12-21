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
  ↑/↓ pick a row and skip dimmed ones, Return or Run runs it, a click runs a row at once, and
  Esc or Cancel closes without a change.
- **Schedule**: Today, Tomorrow, Next Week and No Date for one task; the When choices for several.
- **Priority**: Priority 1 to 3 and No Priority. The current one is checked.
- **Move to Project**: No Project and every project the Task menu offers. The current one is
  checked.
- **Search for “…”**: the last row once something is typed. It runs the toolbar's search.

The rows run the Task menu's own commands, so each change is one Edit › Undo step with the
same name. With several tasks selected it changes all of them in one step.

## When commands are dimmed

Commands stay listed and dimmed, and a line under the heading says why:

| Case | What still works |
|---|---|
| No task is selected | Search |
| A selected task is in a project you may only view, or an archived one | Search |
| The selection changed while the palette was open, for example after a sync | Search; close and open it again for the rest |
| Several tasks are selected and all are completed | Priority, Move to Project and Search |

## Safeguards

- The window works each command out again when it runs. If the selected tasks are no longer the
  ones the palette was opened for, or the project is no longer offered, nothing is changed.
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

## Quick Entry's draft

Quick Entry already keeps its draft when it is invoked again, so its code is unchanged: while the
panel is open the same form comes to the front, and after closing the draft is there
again. `QuickEntryPanelTests.secondInvocationKeepsTheDraft` covers both.

## Tests

`MacCommandPaletteTests` covers the rows, the dimmed cases, a changed selection, filtering and the
arrow keys. `MacWindowCommandsTests` covers ⌘K under a sheet. They use invented data only.

## Manual checks pending

None of these has been done yet:

- [ ] ⌘K, type, ↑/↓, Return and Esc with a hardware keyboard, and a click on a row.
- [ ] ⌘K while editing a title, the notes and the search field: the text and the insertion point
      are still there after Esc.
- [ ] Undo and Redo after scheduling, a priority and a move, with one task and with several.
- [ ] Two windows with different selections: only the key window's tasks change.
- [ ] A sync that removes the selected task while the palette is open.
- [ ] An account change while the palette is open.
- [ ] VoiceOver: the heading, the picked row, "Current" and dimmed rows; Full Keyboard Access.
- [ ] Japanese, Chinese or Korean input: Return and Esc finish the composition first.
- [ ] Arabic layout, German and Russian text lengths, dark mode and increased contrast.
- [ ] A native speaker's review of the new texts.
