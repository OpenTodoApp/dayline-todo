# Mac windows and links in 1.1

Refs [#54](https://github.com/OpenTodoApp/dayline-todo/issues/54), checklist 2A. This covers two Mac windows when the account changes and both servers use the same project and task IDs. The [iPad](ipad-routing-1.1.md) has its own page.

One account is open at a time, in every window. A switch in one window changes the server under the others. A window that was on a project goes to Today, unless it is the one that asked for the switch. Lists every account has, such as the Inbox, stay. No window keeps a selected task.

## Tests

On 22 December 2026 all three `MacWindowAccountUITests` passed on macOS with Xcode 27.2 at `8fc5660f`. All 285 hosted tests passed in the same build, including the three `MacWindowLinkTests`. The app ran with fictional accounts. The hosted tests deliver the requests directly.

```
-only-testing:OpenTodoUITests/MacWindowAccountUITests
-only-testing:OpenTodoTests/MacWindowLinkTests
-only-testing:OpenTodoTests/MacWindowRestorationTests
-only-testing:OpenTodoTests/MacAccountChangeRoutingTests
-only-testing:OpenTodoTests/MacAccountStandInTests
```

| Test | What it checks |
| --- | --- |
| `testSwitchingInOneWindowNeverOpensTheMatchingTaskInTheOther` | Two windows of the running app. Each switches server while the other has the matching task open. Menu commands reach only the window brought to the front. |
| `testReopenedWindowTakesNothingFromTheClosedOne` | The window with Alpha's task is closed while Beta is open. A window opened afterwards starts on Today. |
| `testTaskPickedOnAnotherServerOpensOnlyInItsWindow` | A task picked in Combined Lists waits for the switch and opens only in the window that asked. |
| `MacWindowLinkTests` | Two hosted windows with the real shell. A link that arrives between two accounts waits for the window used last. A late link of the previous account is dropped. Links follow the window in use. |

The UI tests use `--switching-fixture` and keep the app's own restoration on. `OpenTodoResetNavigation` would send every window to Today after each switch and hide a mistake. The hosted windows are invisible and never take the keyboard focus. All data is invented and no URL is opened.

## While an account opens

The shell can briefly have the demo repository while a real account opens. With the Mac window guards removed, the seven hosted `MacAccountStandInTests` reported 14 failed expectations, including a lost link, a reminder consumed too soon, projects replaced with Today and a stale subtitle. All seven passed with the guards. The Mac and iOS shells now share [the same check](../App/Shared/SignIn/AccountStandIn.swift). The tests supply the placeholder directly. They do not measure the duration of a real transition.

## Not covered

- A relaunch by macOS with real scene storage. The UI tests start with `ApplePersistenceIgnoreState`, and "reopened" there means a new window in the same run.
- A link, widget tap or notification delivered by the system. The hosted tests start at `AppIntentBridge`.

## Check on a Mac

Use two test servers with the same project and task IDs.

1. On A, open a project in one window and another project in a second window. Quit and relaunch. Both should come back.
2. Switch to B in the second window. The first should show Today with nothing selected.
3. Click a widget task from A, then one from B. A's should open nothing. B's should open once, in the window used last.
4. Click a widget task from B while the switch to B is still running. It should open once B's tasks show.
5. Quit with B open and relaunch. Neither window should show A's project or task.
