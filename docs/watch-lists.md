# Lists on Apple Watch

Issue #97. Next to Today, the Watch shows the Inbox, the next seven days and up to three favorite projects. Today stays the first screen, and the complications show what they showed before.

## Navigation

```
Today ── Lists (top left) ──┬─ Inbox ─────────┬─ task
  └─ task                   ├─ Next 7 Days ───┤
                            └─ up to 3 projects
```

- **Lists** is a toolbar button on Today. It is there only while the iPhone sends lists, so with an older iPhone app nothing changes. It opens a menu that names the workspace (only for accounts with several) and gives each list's open tasks in words. The symbols share one column, as wide as the widest of them, so the names line up. At the accessibility text sizes the symbol moves above the text when a word does not fit beside it; a long word in a project's name then has the whole width before it is hyphenated.
- **Next 7 Days** runs from tomorrow to today + 7, on the account's day, with one section per day. What is due today is in Today.
- A **task** opens the same screen as from Today, with Complete and Mark as not done. VoiceOver has both as actions on the row.
- New tasks are added from Today. The list screens have no "+", because a task dictated on the Watch always goes to the Inbox of the default workspace.
- A tapped reminder and the New Task complication still go to Today first (`path` is replaced).
- `WatchRoute.valid` cuts the path when its account, workspace or project is gone. A stale screen of another account can't be left open or act.

The favorites are the ones the iPhone already has (`ServerFavorites`). The first three of the current workspace that are not archived or encrypted are used. The project menu offers favorites only with two or more accounts, so **Settings › Apple Watch › Projects on Apple Watch** on the iPhone lets everyone choose them.

## What the iPhone shares

The lists are the optional `lists` field (`WatchLists`) of the `TodaySnapshot` that already goes to the Watch. There is no second message, so account, order, freshness, sign-out and withholding apply to them without rules of their own.

| Field | Content |
|---|---|
| `workspace` | ID, name and whether it is the default one; missing with one workspace or none |
| `tasks` | every listed task once, with the same fields as a Today row |
| `lists` | `inbox`, `upcoming`, `project:<id>`: a project's name, task IDs (by day in `upcoming`), and the number of open tasks |

Notes, labels, assignees and server addresses are not sent.

**Source.** `WatchListsFeed` reads the account's repository and applies one `WorkspaceScope` to all lists at once, so a workspace switch never mixes two. The workspace is the one chosen on the iPhone. Tasks assigned to others are left out as in Today. `PhoneWatchLists` in the app adds the stored workspace choice and the favorites, and changes neither.

**Compatibility.** The schema version stays 2. An older Watch ignores the field. An older iPhone does not send it. A list kind this build does not know is skipped, and lists that can't be read don't cost the Watch its Today.

**Repeating tasks (#10).** A repeating task keeps its ID when it moves on, so the ID alone doesn't say which occurrence was completed. Two more optional fields say it, for Today and for the lists:

| Message | Field | Content |
|---|---|---|
| Row of a snapshot | `isRepeating` | `true` for a repeating task, otherwise missing |
| Complete, Mark as not done | `shown` | `due`, the date the row showed, and its `isRepeating` |

A Watch or iPhone app without these fields ignores them. What happens to a change then is under [Changes and reconnecting](#changes-and-reconnecting).

**After a server restore (#81).** A row can also have `namesake`, a short mark, and Complete and Mark as not done send it back. It is there only for a task that has the ID of [an earlier one](shared-project-restore-warning.md#changes-made-there-that-were-still-waiting): one that is kept aside, or one from the same project under another owner. A change with the wrong mark, or without the one it needs, is rejected. An [encrypted account](#encrypted-accounts) has the same mark, in the replies and the changes of its live messages.

## Limits

- 3 projects, 25 rows per list, 5 of them completed on the Watch that day.
- 24 KiB for all lists, within the 60 KiB of a snapshot. Long titles are shortened, then rows leave from the end of the longest list, no more than needed. The number of rows is found by halving, so even full lists are encoded at most eight times (`withinWireLimit`). If the snapshot is still too big, the lists go before any row of Today. The phone tries progressively larger cuts, then halves the interval to find the smallest cut that fits. Even a full snapshot takes at most 16 encodings of the body after the separate list check.
- `openCount` always counts every open task; what did not fit reads "3 more on iPhone".

## Privacy

- Signed out, locked, encrypted, or [reported as encrypted](account-data-privacy-1.1.md#when-the-encryption-is-turned-on-in-the-web-app): the stored snapshot carries no lists. Both `setLists(_:)` and the decoder enforce it, and the Watch replaces its stored copy. An unlocked encrypted account's lists reach the Watch another way, see [Encrypted accounts](#encrypted-accounts).
- In Always On, task titles, project names and the workspace's name are redacted. A navigation title can't be redacted, so a project's screen is then called "Project".
- The complications and the Smart Stack get nothing of the lists. A change to the lists alone does not reload them.
- Accounts with encryption have no favorites. Their projects are chosen for the Watch alone, see [Encrypted accounts](#encrypted-accounts).

## Encrypted accounts

Issue #81. The Watch keeps an ordinary account's Today in a file, and WatchConnectivity keeps the last application context and queued transfers. None of that may hold anything of an encrypted account. While such an account is open, the Watch asks the iPhone for its tasks when the user looks, and holds them in memory for at most a minute. The account's `IntegrationPrivacy` stays unknown; widgets, Siri suggestions and complications get nothing. No key ever goes to the Watch.

| Direction | Mechanism | Message |
|---|---|---|
| iPhone → Watch | application context | `TodaySnapshot`, withheld, with `protected: true`: no content |
| Watch → iPhone | `sendMessage` with a reply handler | `ProtectedWatchRequest`: the account, the unlocked period it knows, one change or none |
| iPhone → Watch | the reply to it | `ProtectedWatchReply`: Today and the lists, or why not, and what became of the change |
| iPhone → Watch | `sendMessage` | `ProtectedWatchNotice`: ended or available, no content |

The three live messages are not `WatchInbound` cases, so neither app can store, queue or resend one. The schema version stays 2. An older Watch app ignores the marker and shows the withheld state as before. With an older iPhone app the marker is missing and the Watch never asks.

**On the iPhone** (`ProtectedWatchAccess`, connected in `ProtectedWatchPort.swift`)

- It answers only while the account's session is verified and unlocked, on that account's own repository. It asks the session again after every read, right before a write and right before the reply.
- A random session ID names one unlocked period. Locking, closing or switching ends it and tells a Watch in reach. A change made on what an earlier period showed is refused.
- Without `PhoneWatchLink.followEncryption(of:)` at launch there is no marker, and encrypted accounts stay withheld.
- **Projects** are chosen under **Settings › Apple Watch › Projects on Apple Watch** while the account is unlocked. `ProtectedWatchProjects` keeps their IDs, and no name, in the account's folder, which sign-out deletes. `ServerFavorites` still has nothing of an encrypted account. The names and tasks come from the repository for each answer, within the same limits as above.
- **Completed rows.** The IDs of the listed tasks the Watch completed, and the lists they were in, stay in memory until the unlocked period ends. Each answer reads these tasks again and leaves out those that were reopened, deleted or completed on another day.

**On the Watch** (`ProtectedWatchStore`, `WatchProtectedModel`)

- It asks only while the app is in front, and again every 30 seconds. An answer is shown for at most 60 seconds from the question, on a clock that setting the time does not move.
- Only the answer to a question that is still open, about the account that is still open, is used.
- The tasks go at once when the iPhone locks the account, opens another one or is out of reach, and when the app goes to the background. While the app is inactive (wrist down) they are not drawn at all.
- In place of the tasks the list says that it is asking, that the account is locked, that the iPhone is not reachable, or that it did not answer, with **Try Again**.

**Changes**

- A change goes to the iPhone at once or not at all. Its row says "Waiting to sync" until the iPhone has stored it. Without a confirmation the row turns back and an alert says so. Nothing is queued on the Watch.
- A dictated task closes the sheet only once the iPhone stored it. Otherwise the words stay on the review page and nowhere else. A retry of the same words has the same IDs, so a task whose answer got lost is not added twice.
- A task completed from a list stays there, completed, and can be reopened there until the iPhone locks the account, its app restarts or the day ends.
- After a server restore another task can have the ID of an earlier one. The row then has the mark described under [What the iPhone shares](#what-the-iphone-shares), and Complete and Mark as not done bring it back. The mark says nothing about the task and is sent only in the live messages. A change made on the other task is refused, also one that waited since before the account was encrypted.
- Repeating tasks and tasks in shared projects can't be changed from the Watch. Only the server moves a repeating task on, and members of a shared project would get unencrypted text without the question Dayline asks in its windows.
- Changes that waited on the Watch when the account became encrypted leave the system's queue and go out one at a time over the live messages. Until then they stay in the Watch's file, as they were. Those the iPhone had already taken in are deleted.

**Limits**

- Without the iPhone in reach there is nothing to see and nothing to add.
- If the notice about a lock is lost, the tasks stay until their minute is up.
- The iPhone answers while the account is unlocked in Dayline, also with the iPhone's own screen locked. Whoever holds an unlocked Watch next to it can read the tasks.
- Dictation is the system's own input. Dayline controls the words only after watchOS hands them over.
- After a lock the completed rows are gone from the lists. Those tasks are then reopened on the iPhone, or in Today if they were due.

## Changes and reconnecting

For ordinary accounts:

- Completing a listed task uses the same durable queue as Today, with the same command IDs and account keys. Out of range the row reads "Saved on Watch". The iPhone applies each ID once.
- Completing a repeating task is for the date its row showed, however late the change arrives and also after a relaunch of either app. If the task stands on another date by then, because it was completed, skipped or moved elsewhere, the iPhone refuses the change and completes nothing. The same holds if the task no longer repeats, or if the iPhone has to move it off a date that is already done. The next occurrence never reads as completed or as "Saved on Watch" because of an earlier one.
- Mark as not done reopens the occurrence the row showed, not the one completed last.
- If the row didn't say that the task repeats (an older iPhone app, or the rule came later), the iPhone looks whether it repeats now. A task that doesn't repeat is completed although its date changed.
- A change without `shown` comes from an older Watch app, waited in its queue before the update, or belongs to a task without a due date. For it only the earlier check applies: more than a minute after the tap, a completion is refused if the due date changed since.
- The snapshot after a change waits up to two seconds until all lists show it, so a completed row does not turn back for a moment. A relaunched iPhone app waits just as long for its lists before it sends the first snapshot.
- A row completed on the Watch stays, completed, for the rest of the day, or until the task is open again. The iPhone keeps these rows in memory: if its app is restarted, they leave the lists.
- A dictated task without a date is in the Watch's Inbox at once. When the iPhone's Inbox has it, that copy takes its place (same task ID).
- With another account open, its lists replace the old ones. Unsent changes of an account that is still signed in wait unseen, as before.
- Lists from an earlier day say "As of …" and never "No open tasks". Days that have come leave Next 7 Days; their tasks are in Today.

## Known differences

- Today on the Watch covers all workspaces of the account, as before. The lists cover the current one.
- The order of the favorites can be changed only in the iPhone's Favorites section, which needs two or more accounts.

## Tests and previews

The [Watch screen tests](../Tests/OpenTodoWatchSnapshotTests/WatchScreenSnapshotTests.swift) render the list chooser, pinned projects and next seven days in English and German at 40 and 46 mm. The three variants check normal text, accessibility size AX3 and Always On. The images use the production sections and sample data. They cover the visible portion of a scrollable list. They do not simulate device lock or physical pairing.

Eight additional AX3 snapshots cover a long project name. In English the symbol sits above the [name on 40 mm](../Tests/__Snapshots__/WatchScreenSnapshotTests/longProjectName.40mm-ax3-en.png) and beside it on [46 mm](../Tests/__Snapshots__/WatchScreenSnapshotTests/longProjectName.46mm-ax3-en.png). The [German name](../Tests/__Snapshots__/WatchScreenSnapshotTests/longProjectName.40mm-ax3-de.png) wraps beside the symbol even at 40 mm. [Always On at AX3](../Tests/__Snapshots__/WatchScreenSnapshotTests/longProjectName.40mm-alwaysOn-ax3-de.png) masks every line of the name and keeps the count visible.

| 40 mm | Normal | Large text | Always On |
|---|---|---|---|
| Lists | [English](../Tests/__Snapshots__/WatchScreenSnapshotTests/lists.40mm-default-en.png) | [German](../Tests/__Snapshots__/WatchScreenSnapshotTests/lists.40mm-ax3-de.png) | [English](../Tests/__Snapshots__/WatchScreenSnapshotTests/lists.40mm-alwaysOn-en.png) |
| Projects | [English](../Tests/__Snapshots__/WatchScreenSnapshotTests/favoriteProjects.40mm-default-en.png) | [German](../Tests/__Snapshots__/WatchScreenSnapshotTests/favoriteProjects.40mm-ax3-de.png) | [English](../Tests/__Snapshots__/WatchScreenSnapshotTests/favoriteProjects.40mm-alwaysOn-en.png) |
| Next 7 Days | [English](../Tests/__Snapshots__/WatchScreenSnapshotTests/nextSevenDays.40mm-default-en.png) | [German](../Tests/__Snapshots__/WatchScreenSnapshotTests/nextSevenDays.40mm-ax3-de.png) | [English](../Tests/__Snapshots__/WatchScreenSnapshotTests/nextSevenDays.40mm-alwaysOn-en.png) |

- `WatchListsTests` in `OpenTodoWatchBridgeTests`: wire format, limits, privacy, queue, bridge. `WatchListsLimitTests` next to it: the byte limit leaves out exactly what encoding again after every row did, on lists from fixed seeds. `WatchSnapshotLimitTests` compares the complete snapshot with the original row-by-row cut at the 60 KiB boundary and checks the encoding count. `WatchListsFeedTests` in `OpenTodoFeaturesTests`: workspace, favorites, live changes. `WatchListsTests` in `OpenTodoWatchTests`: navigation, model, complications, and the layout of a row in the choice of lists.
- `WatchOccurrenceTests` in `OpenTodoWatchBridgeTests` (three suites) and `LiveWatchReceiptTests` in `OpenTodoRepositoryTests`: a change to a repeating task stays with the date shown, through late and repeated delivery, relaunches, a lost reply and older apps.
- Encrypted accounts: `ProtectedWatchAccessTests`, `ProtectedWatchListsTests`, `ProtectedWatchLinkTests`, `ProtectedWatchStoreTests`, `ProtectedWatchQueueTests` and `ProtectedWatchMessageTests` in `OpenTodoWatchBridgeTests` cover the answers, projects, reopening from a list, identity, expiry, clearing, what is on disk, and the wire format. `LiveRestoreProtectedWatchTests` in `OpenTodoRepositoryTests` covers a server restore with an encrypted session and a simulated server. `ProtectedWatchProjectsTests` in `OpenTodoFeaturesTests` covers the stored choice of projects. `WatchProtectedModelTests` in `OpenTodoWatchTests` covers the Watch model, and `ProtectedWatchPortTests` in `OpenTodoTests` the repository behind it. No test covers a real pair of devices.
- Previews in `Watch/Lists/WatchListsView.swift` use the fictional fixtures: 40 mm, German at AX3 (also with long project names), Always On, an old snapshot, empty. The Debug prototype (`--prototype`) has the lists too.
