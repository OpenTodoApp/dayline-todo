# iPad windows and links in 1.1

Refs [#54](https://github.com/OpenTodoApp/dayline-todo/issues/54), checklist 2A. This covers what an iPad window restores and which window opens a link when the account changes. The Mac has its own tests. The iPhone uses the same shell with one window.

## Already in place

- Stored navigation, task windows and open requests name their account. Another account's project, task or search text is dropped, even if the same ID exists.
- The window used last takes a request, and it keeps that role when the account changes in every window (`e447dff8`).
- A task window of an account that is not open says "Task not available". It opens nothing from the current account.

## Fixed

While one account closes and the next one opens, the app has only an empty repository that belongs to nobody. SwiftUI builds each window's content on it, either behind the fade or in full view when the same account reopens encrypted.

| Before | Now |
| --- | --- |
| That content took a waiting link, reminder or Quick Add request and dropped it. | It takes nothing. The request waits for the account's own content. |
| It saved its own state as the window's place. An account that reopened had lost its open project or task in every window. | It saves nothing. The window comes back to its place. |
| Content of a closed account could still write to the window's stored place. | Only the open account's content writes. |
| The correct window accepted a waiting task link, but the first layout could close the detail immediately. | The window registers its content and applies a waiting link to the restored navigation before it builds the columns. |
| After a switch or sign-out, a task window kept the previous task's title in the window list and app switcher. | The title goes with the task. An unavailable task's window is called "Task". |

`AccountStandIn.swift` has the rule. It applies only to the demo owner while an account is signed in, so the real demo still works.

## Tests

Run on an iPad simulator:

```
-only-testing:OpenTodoTests/PadWindowAccountTests
-only-testing:OpenTodoTests/TaskWindowTitleTests
-only-testing:OpenTodoTests/PadAccountRoutingTests
-only-testing:OpenTodoTests/ShellCommandsTests
-only-testing:OpenTodoTests/RequestWindowRoutingTests
```

`PadWindowAccountTests` hosts the real shell and task window for two accounts with the same project and task IDs. It uses invented data and its own store in place of scene storage. The link test opens the background window first, then the front one. It checks that the task stays open after the initial layout and that the background window never takes the request.

When two visible scenes become active together, the scene with keyboard focus takes the next request. The other scene remains available if that window closes. `PadAccountRoutingTests.resumeTogether` covers both activation orders and a late loss of focus from the previous window.

## Limitations

- While an account reopens encrypted, the main window still shows empty lists for a moment. The gate does not report that the database is opening.
- The tests set the scene phase themselves. They do not cover a relaunch by iPadOS, a link delivered by the system or real scene storage.

## Check on an iPad

Use two test servers with the same project and task IDs.

1. On A, open a project in one window and a task in its own window beside it. Quit from the app switcher and relaunch. Both should come back.
2. Switch to B. The first window should show only lists and the second "Task not available". The app switcher should not show A's task title.
3. Tap a widget task from A, then one from B. A's should open nothing. B's should open once, in the window used last.
4. Send one window to the background, switch accounts, then bring it back. It should show the current account and take the next link.
5. Go to the Home Screen with both windows visible, return and tap a link. Verify the window with the keyboard takes it. Move keyboard focus to the other window and repeat.
