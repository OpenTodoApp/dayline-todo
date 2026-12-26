# Shared projects after a server restore

Issue [#81](https://github.com/OpenTodoApp/dayline-todo/issues/81). When a server is restored from a backup, it may no longer list projects that this account knew as shared. What Dayline does depends on whose project it was:

- **A project of somebody else:** the account's access ended. Dayline removes the project from the device and sends nothing of it.
- **The account's own project, with proof that it still is:** it stays, now as a personal project, with everything in it. Changes the backup lacks are sent again.
- **The account's own project, without proof:** Dayline keeps it on the device, but doesn't show, send or delete it ([below](#when-the-account-owns-the-project)). Nothing the server says later deletes it.
- **A project whose former owner the device can't tell:** treated like the account's own project without proof, and never brought back ([below](#when-the-former-role-is-not-known)).

The owner decided that the app says when projects were removed:

> **Shared projects were removed from this device.**
> After the server was restored from a backup, you no longer have access to one or more shared projects. If you still need them, ask the project's owner or your server's owner.

For the account's own project the owner decided: keep it back on the device, send and delete nothing, and say that the confirmation is missing. Bringing it back by hand can follow later. This holds for good: also after **Dismiss**, a relaunch, another restore or a later purge marker.

A project that is kept without proof needs its own words: nothing of it was removed or deleted. `RestoreAccessNotice` says which case it is, and both can be true at once: `hasRemovedProjects` and `hasUnconfirmedOwnership`.

The banner has one button, **Dismiss**. It appears above the lists with the other status banners on iPhone, iPad and Mac. It never names or counts the projects.

## When it appears

| What happens | On the device | Notice |
|---|---|---|
| The restored server does not list a project of somebody else that was shared before | Removed with the first answer of the new pull that lists memberships | Yes, with the removal |
| That pull is delayed: offline, app closed, or no memberships listed yet | Not before the pull | Not before the pull |
| The same with the account's own project, and the server proves the ownership | Out of sight until the pull after the proof is complete, normally in the same sync | None is left once the project is back |
| The same without a proof | Kept aside with the first answer that lists memberships | Yes, `hasUnconfirmedOwnership` |
| The restored server lists the account's own project under another owner, or with another role than owner | What this device had is kept aside. The server's project is shown like any shared one | Yes, `hasUnconfirmedOwnership` |
| It lists a project of somebody else under another owner than before | What this device had is removed. The server's project is [shown instead](#when-somebody-elses-project-has-another-owner) | No |
| Access ends without a restore, or after a restore that kept it | Removed at once | No |
| The server deleted the project for good, and a restore left nothing open about it | Removed at once | No |
| The same for a project of somebody else that a restore left undecided | Removed at once | No |
| The same for the account's own project without a proof, before or after it was kept aside | Kept aside | Yes, `hasUnconfirmedOwnership`. It isn't repeated after **Dismiss** |

The notice never delays or causes anything. It only records what happened. **Dismiss** ends the notice and nothing else: a project that is kept aside stays so.

It stays until **Dismiss**, also after a relaunch, or until the projects are listed as shared again or proven to be the account's own. Further syncs don't repeat it. A later restore that takes more projects replaces it with a new one.

The notice about deleted tasks with unsent changes (issue #299) can appear next to it. It says something else: that changes were lost.

## How it works

`RestoreAccessLoss` (OpenTodoSync) runs in the transaction that stores a sync answer:

1. The answer with a new `generation` removes nothing. Shared projects of others it does not list are kept as *awaited*, or all of them if it lists no memberships. Until they are decided, nothing of them is sent.
2. The next answer that lists memberships decides. An awaited project that is still missing was lost in the restore. Any other one that leaves is an ordinary revocation.
3. The account's own projects that are kept aside are noted with the answer that does it, and taken off when they come back. A purge marker doesn't take them off.

The state is one value in `sync_meta` of the account's own store: project IDs and the warning's own ID, no names or content. It is deleted when the warning goes. Each account has its own, and nothing is sent to a server.

`Repository.restoreAccessNotice()` passes the warning to `StatusModel`, which the banners read. Dismissing names the warning's ID, so a late tap in another window cannot hide a newer one.

## What keeps the projects away

The pull from zero can have more pages after the one that decides, and another device can send its copy back weeks later. Either can hold ops of a project that was just removed. `RestoreAccessGuard` (OpenTodoSync) removes them in the transaction that stores the answer, so nothing of them is kept, shown or announced, and the warning stays.

- **Which projects.** Every project that leaves `memberships` between the restore and the end of the pull from zero (or the first answer that lists memberships, if that comes later). This includes a project whose access ended while the pull was running, which gets no warning. Access that ends after that is an ordinary revocation, handled as before.
- **What is dropped.** The project, its tasks, sections and notes, and comments on those tasks and notes. An op names only its own item, so a task's title can come on another page than its project. The guard therefore keeps the IDs of what went with the project and adds the ones it finds later.
- **Tasks that name no project yet.** While pages are missing, a new task without a `project_id` is stored but not shown. A later page can put it in a removed project, and then it is deleted. Otherwise it appears with the last page.
- **The account's own projects** that are kept aside are guarded in the same way, so no page shows a part of one.
- **How long.** Until an answer lists the project in `memberships`. One of the account's own that is kept aside stays guarded until it is back, also while it is listed as the account's own and pages are still missing. Listed under another owner, it is let in at once, as a different project. Nothing else ends the guard: not **Dismiss**, a relaunch, another restore or returned content.

The state is one value in `sync_meta` of the account's own store, separate from the warning's: IDs of projects, tasks, sections, notes and comments, no names or content. If it cannot be read, the sync fails instead of going on without it. Purge markers work as before.

## When a restore cuts off a pull

A page can hold the title of a new task, and a later one its `project_id`. The same goes for sections, notes and comments. If the server is restored in between, the device has a title that nothing places. Every stored field is queued again after a restore, so a task of somebody else's project could be created in this account's Inbox.

`UnplacedItems` (OpenTodoSync) prevents that, in an account that has or had shared projects:

- **What is noted.** While pages are missing, the IDs of items that are new in the pull and name no place yet. That changes nothing by itself: they are shown and synced as usual.
- **What a restore does.** Those that still have no place are neither sent nor shown from then on, and neither is what hangs on them: subtasks, comments, attachments. That includes what another device puts below them later, for as long as it is there. Their fields stay in the store. The user's changes to them wait in the outbox with their operation IDs. The place counts as known if the item names a project, or the Inbox with `null`, or if the task or note it is on has a known place.
- **Outside the lists.** They count as hidden for [notifications and the Watch](#notifications-and-the-watch-after-a-restore) and for [Undo](#undo-and-redo-after-a-restore). Unsaved text typed into such a task stays in the draft file and is back with the task.
- **How it ends.** Item by item, by what the restored server says. If a page names an accessible project or the Inbox, the item is back at once and its fields and changes are sent. If the pull is complete and brought the item without a place, it belongs in the Inbox. If it belongs to a project that is gone or kept aside, it goes with that project. If the server deleted it, it goes too, and the user's own subtasks of it are ordinary tasks again.
- **How long.** An item the server doesn't bring stays protected, also in later syncs and further restores.

**What is never held back this way:** items this device made, whether they name a project, the Inbox or nothing at all, and items of an earlier, complete pull. They are sent as after every restore.

The state is one value in `sync_meta` of the account's own store: IDs only. If it can't be read, the sync fails instead of going on without it. `UnplacedItemsRestoreTests` covers it.

## When somebody else's project has another owner

The backup may not have a project that was shared with this account. A former member's old client can then send its copy first, own the project and share it with this account again. The project and its tasks have the same IDs as before, but they belong to another account now. The servers allow this.

`FormerShares` (OpenTodoSync) tells the two apart:

- **What is remembered.** While the account has no access to a project of somebody else: the IDs of the tasks this device had of it, and whose it was. The owner is a short hash that can only be compared.
- **What decides.** The first listing after the restore. Under the same owner it is the same project. Under another one, or if either listing names no owner, each of these task IDs gets a mark. It stays for good, over syncs, relaunches and further restores, because nobody knows how long a change waits. Each owner has a different one. [Changes from outside the app](#changes-made-there-that-were-still-waiting) and [an open task](#an-open-task) are compared with it.
- **What waits inside the app.** The record also lists every time a project got another owner this way (`takeovers`). An open form, a step of the undo history and a failed change remember how far that list was when they were made (`RestoreProtection.Mark`). Whatever got another owner since is out of their reach: the project's ID and the IDs of the tasks this device had of it. It works like [another owner's project under the ID of one kept aside](#undo-and-redo-after-a-restore), only that nothing is kept aside here.
- **Listed at once.** The first answer can already list the project under the other owner. What the device has of the earlier one is then removed as if it had not been listed, and the listed one is pulled from the start. Nothing of the earlier one is sent: no stored field and no waiting change. There is no warning, because the project is listed. The notice about deleted tasks with unsent changes covers what was lost. If an owner is not named, nothing is removed.
- **Without a restore.** An owner can give a project to another member. That is still the same project, also if the access ended in between. Nothing is marked or removed.
- **Late answers.** Two runs on the same store can get their answers in the wrong order. The one that arrives late is dropped if it lists other shared projects, owners or roles, or is from before the restore, and Dayline asks again. So it can't bring back a former owner, change what is remembered or make this device send fields of the other owner's project.
- **The account's own again.** If the restored server names this account as the owner, the backup is from before it gave the project away. The copy and unsent changes stay, and nothing is marked.

The state is one value in `sync_meta` of the account's own store: IDs of projects and tasks, hashes and marks, no names, titles or account IDs. It is not sent. If it can't be read, the sync and the comparison fail instead of going on without it.

## Notifications and the Watch after a restore

A delivered notification can still show the task, project, place or comment. The iPhone also keeps rows for tasks completed on the Watch today. `RestoreHiddenTasks` checks the account's restore records before removing either. A missing row on its own does not establish that a restore hid the task.

- After each plan, `ReminderCoordinator` checks delivered reminders, snoozes, follow-ups, team notifications and location alerts. It groups them by account before matching task IDs, so a task with the same ID on another server keeps its notifications.
- `PhoneWatchBridge` removes the affected rows from the next snapshot. Lists, Today and the complication update when the Watch receives it.

### Changes made there that were still waiting

Complete and Mark as not done on the Watch, in a widget or on a notification reach the app later, sometimes after a restart. They name the task by its ID. Another task can have that ID by then: the account's own project was kept aside in between and another owner's has its IDs, or [somebody else's project has another owner](#when-somebody-elses-project-has-another-owner) since the restore. Such a change is about the earlier task and not about the one in the store.

- **What tells them apart.** A row or notification of a task that has the ID of an earlier one carries a short mark (`TaskNamesake`), and the change brings it back (`namesake`). For a project kept aside, the mark is made from the keys of what is kept aside and the server's generation, and it goes when the project is back. For somebody else's project it is made from the new owner and stays. It has no title and no content, and it is not sent to the server. Every other task has none.
- **Writing.** The mark has to be the one that counts in the transaction that writes, for the task and each of its subtasks (`UndoProtection`, `WithheldTasks.isShown`). A subtask with another mark still goes along if the new owner has put it below the task. So a restore between taking the change in and writing it stops it too. Completing a repeating task goes to the server as a request of its own. It is checked right before that request.
- **Older changes.** A change without a mark, from before the restore, from an older Watch app or already in a queue, is not about another owner's task that has the ID.
- **Encrypted accounts.** The Watch gets their rows and sends their changes only in [live messages](watch-lists.md#encrypted-accounts) while the account is unlocked. Both carry the mark in the same way. It is needed there too: an ID can go from another owner's shared task, which the Watch can't change, to the account's own private one. A change that waited since before the account was encrypted keeps its mark.
- **What a refusal does.** Nothing is written or sent, and what is kept aside stays as it is. The Watch is told that the change was rejected, and the row says "Not synced". A widget's change is dropped and not counted as stored, and its task is open again. A notification's action counts as one on a task that is gone.
- **Move to Tomorrow.** This action of a notification asks first, so a restore can come while the question is open or after the answer. The confirmed move carries the mark of its notification up to the write (`ScheduleReview.shown`), next to the title, date, reminder and other facts that have to be unchanged. Those facts alone are not enough: the other owner's project can be a copy with the same text and dates. A refusal changes neither the due date nor the reminder's time, doesn't remove the notification, and the banner says that the task changed in the meantime. Retry and snoozing keep the mark. So a move meant for the other owner's task doesn't reach the account's own one either. Series are never offered this action.
- **New changes.** Completing or moving the other owner's task from a row or notification that shows it works. So does everything about other tasks, and in other accounts with the same IDs. When the account's own project is back, a waiting change reaches it as usual.

## Undo and Redo after a restore

The undo history lives as long as the app runs. Its steps hold the values of every change, and titles and names that the Undo button, its VoiceOver value, Shake to Undo and the iPad's Edit menu show. An old step could therefore show, bring back, send or delete something that a restore took out of reach.

- **Writing.** `UndoProtection` checks every Undo and Redo in the transaction that writes, and once more before a question to the user or a request to the server. If anything the step is about, or would put back, is protected (`RestoreProtection`), or is in a project the account has no access to any more, the whole step is refused and nothing is written. It stays in the repository's history and works again once the project is back. Other steps are not affected.
- **Another project with the same ID.** Each step remembers what was kept away when it was made, and which projects had another owner by then. So an old step doesn't write into another owner's project that has the same ID now, whether the earlier one was the account's own or [somebody else's](#when-somebody-elses-project-has-another-owner). New steps in that project can be undone.
- **Uploads.** `ExchangePlan.closedEntities` checks every upload by ID as well, so a change that is already waiting isn't sent either.
- **Names.** Every window withdraws such steps from its Undo, its Redo and the system's undo stack as soon as the sync that applied the restore is stored (`UndoCoordinator.followReach()`). **Dismiss** makes no difference. A later sync can do the same: when the server puts a task below an item [without a known place](#when-a-restore-cuts-off-a-pull), the steps about that task go too. Other steps stay in their order, and so do those of another account with the same IDs.
- **Several tasks in one step.** A step that names an item goes when one of its tasks is out of reach. One that only counts, like "Completed 3 tasks", stays while any of them can be undone.
- **Failed changes.** The Retry of a change that was never stored is dropped when the restore keeps its task, parent or project aside, or when another owner has it since the change (`WriteFailure.mark`). A change that fails again counts from its first try. It asks again before it writes, and every write checks once more in its own transaction (`Repository.performUnlessKeptAway(_:since:on:)`), because a sync can apply the restore in between. What the same Retry stored before that stays, and the rest is dropped. If the records can't be read when it asks, it writes nothing and stays.
- **Encrypted accounts.** A change to a shared project asks before it is written, and so does its Retry. Dayline looks first at what is kept aside, so the question never names another owner's project that has the ID now. It looks again when it writes, because a restore can come while the question is open.
- **A move that stopped halfway.** The message that a task may be in both shared projects stays after a restore. It offers no Retry and names neither project.
- **The text of a subtask that was not stored.** Only its Retry and the task's draft file hold it. When the Retry goes, the text stays in the file and is back in the field with the project. Another project's task with the same ID never gets it. A subtask that can't be stored there returns to that task's field, because Retry writes nothing about an ID that is kept aside.
- **A subtask whose parent was deleted meanwhile** is not stored, neither at once nor by Retry. Without the parent no list would show it.

## An open task

A task's detail, its comments, its suggested subtasks and Add to Note can be open while a sync applies a restore. Another owner's task can have the ID then, even with the same values. The same happens the other way round when the account's own project comes back, and when [somebody else's project has another owner](#when-somebody-elses-project-has-another-owner).

- **Every change names the task it was made on.** The screen asks which task has the ID when it shows it (`Repository.openedTask(_:)`) and passes that on with every change (`OpenedTask`, `Repository.perform(_:on:)`). The write compares it in its own transaction, so a restore between the user's tap and the write counts too. If the ID stands for another task by then, nothing is written, no message names the first one, and the text goes on the device. This covers the screen that hasn't heard of the restore yet, an encrypted account's question that is still open, Retry, and Keep Server's Version.
- **The project a task is moved to** is compared as well: a task doesn't go into another owner's project that took the place of the one the user chose, whether that was the account's own or [somebody else's](#when-somebody-elses-project-has-another-owner). It also isn't written while the project is gone, between the answer without it and the one that lists it again. Such a move would wait and then be sent about the new owner's project, which the servers refuse. The user is told that it was not made, without Retry. A project under the same owner still takes the move, and so does the new owner's once the user chooses it on a screen that knows it.
- **The open screen starts over.** It looks again after every change of what is kept aside, because a task with the same values brings no news of its own. Its fields, subtasks and reminders are the other task's then, and changes that were still waiting are dropped. Text on the device is touched only once it is known whose task the new values belong to, so it never meets the other task's as a conflict. An edit that is being written at that moment is put on the device first.
- **The other owner's task can be changed as ever**, by a screen that shows it.
- **Somebody else's project under another owner.** Nothing is kept aside then, so the owner's mark tells the two tasks apart, for good. Each further owner has a different one, and after a restore under the same owner nothing changes: a change made before it is stored. Retry works for the new owner's task and compares the mark once more in the write. A subtask is compared by itself, because it can go into another project while the task is open.

`LiveRestoreOpenDetailTests` covers this with the real repository and sync against a simulated server, with the database in memory and in SQLite, `LiveRestoreFormerMemberDetailTests` the same for somebody else's project under another owner, with moves into it, and `WithheldRetryTests` the fields, Retry and the draft file. A move and a new title from screens that were open before the restore also ran against disposable 1.6.0, 1.14.0 and 1.25.1 servers ([protocol](1.1-verification.md#open-forms-and-open-tasks-in-the-combined-version-24-december-2026)). The other changes have not been tested with a real server, and none of them in the running app or on a device.

## A move from a list

Move to Project on a row, the same for several tasks, and a drop on a project, on one of its headings or between its rows go into a project that the user has just chosen, without a task being open. A sync can apply a restore before the move is written. If its first answer already lists the project under another owner, the private tasks would go to that account.

- **What was shown counts.** A menu can be open, or a row highlighted in Move to Project… (⇧⌘M) or the command palette (⌘K), while a sync applies a restore. Another owner's project can then have the same ID, name and color, and can come in the same update that took the earlier one away. So each project that a window lists knows what had been heard of a restore when the window began to list it (`ProjectRow.shown`, `ShownProject`). The window reads the projects and that knowledge in one transaction (`Repository.listedProjects()`). It doesn't matter which part of the window hears of a restore first.
- **An earlier entry stays an earlier entry.** A menu item, a highlighted row or a drop target passes on the project it showed. If the window has heard since that another owner has it, nothing is moved (`UndoCoordinator.moving(to:heard:_:)`). The menu above an [open task](#an-open-task) and its sheet do the same. In Move to Project… and the palette, the highlight goes and no other project takes its place. An update never highlights a project by itself.
- **A menu for a move that is open** when a restore comes doesn't offer the next owner's project. That one can be chosen only once the menu is opened again. The context menu of a list keeps the projects it was opened with by itself, on the Mac and the iPhone. SwiftUI updates the menu above an open task while it is open, even the highlighted item, so that menu becomes another one when its projects change (`TaskDetailBreadcrumbMenu`). On the Mac the open one keeps its projects then. On the iPhone and the iPad it closes, and the task stays where it is. The menu opened again doesn't say that the project has another owner.
- **The Move to Project sheet on the iPhone and the iPad** opens from a row's swipe, from Select mode and for the open task (⇧⌘M). It follows the window's projects while it is open. So its row for the user's project became the next owner's, with the same name, and a tap moved private tasks there. Now everything in the sheet stands for the projects from when it was opened (`ShownProjects`, `TaskLists.moveOptions(current:in:)`). If another owner has the project since, a tap closes the sheet and moves nothing, without a message. A project that comes with the restore isn't in the open sheet, because it can have the name of one that was. Opened again, the sheet offers the projects as they are now. Without a restore it shows new, renamed and deleted projects as before.
- **A drag counts from when it began.** A task can be held over a project while a sync applies a restore. The row, the heading or the rows under it are the next owner's by the time the user lets go. Dayline records the restore state when it creates the drag (`TaskDragItem`, `DragStart`). At the drop, Dayline compares what was known of a restore then, and what the window under it knows, with the records in the database (`TaskLists.dropping(since:_:)`). If another owner has the project since, nothing is moved, written or asked, nothing waits to be sent, and no message comes. It makes no difference whether the project was missing in between, or whether the drag came from another window. This covers one task and several, on a project, on a heading and between rows, on the iPhone, the iPad and the Mac. A dragged task that is another owner's since then counts as gone, wherever it is dropped. A drag that begins after the restore works, and so does an earlier one into another project or into one under the same owner.
- **What a drag carries.** The account, the IDs of the tasks and a random ID for the start. It has no title and says nothing of projects that are kept aside: on the Mac, other apps can read dragged data. What the random ID stands for stays in the app's memory, for all its windows. A start that the app doesn't know counts as older than every restore.
- **The time until the write counts too.** A move takes along what the window's list of projects knew when the user chose, before Dayline looks up the dragged tasks and reads their subtasks (`UndoCoordinator.asChosenNow(_:)`). The write compares it with the chosen project in its own transaction (`Repository.perform(_:chosenAt:)`), and an encrypted account also before its question. This holds whether the earlier project was the account's own or [somebody else's](#when-somebody-elses-project-has-another-owner), and for a window that hasn't heard of the restore yet.
- **If the project has another owner by then**, nothing is written or sent, nothing is offered for Undo or Retry, and no message comes. The tasks stay where they were. Of several tasks, the ones that were moved before the restore and sent are not taken back, and the rest stay. A move that was written before the restore and not sent yet is lost with the project, and its task is back where it was, such as in the Inbox.
- **While the project is gone**, the user is told that the move was not made, without Retry.
- **Only the chosen project is compared.** Moves into other projects go on during a restore, and so does one into a project under the same owner, also from a menu that was open before. There is one exception: while the account's own project is still kept aside, a further restore makes the other owner's project count as replaced, even if the owner stays the same. An entry from before that restore is refused then, and choosing the project again works. The new owner's project takes the task once the user chooses it where the window shows it now.

`LiveRestoreListMoveTests` covers nine ways to move a task with the lists, the real repository and sync against a simulated server, most of them with the database in memory and in SQLite. `LiveRestoreShownTargetTests` has the project shown before the restore and picked after it, for one task, several, an open one and a drop.

- `LiveRestoreOpenMoveSheetTests` keeps the sheet open across a restore for a row, a selection and the open task. `OpenMoveSheetTests` checks the row and the open task with the app's models.
- `LiveRestoreDragTests` covers holding a drag across a restore, including drops between windows and across accounts. `DragStartTests` checks what the app remembers. `AccountDragPayloadTests` checks the transferred data and how the app hands a drop to the lists.

The new sheet and drag tests still await execution. The rows of the Mac's sheet and palette are in `MacMoveToProjectTests` and `MacCommandPaletteTests`. `OpenProjectMenuTests` opens the menu above an open task and the one in Quick Add on iOS ([results](1.1-verification.md#project-menus-open-on-iphone-and-ipad-during-a-restore-25-december-2026)). The verification log has the results for [the time until the write](1.1-verification.md#moves-from-a-list-after-a-restore-24-december-2026) and for [projects shown before](1.1-verification.md#moves-into-a-project-shown-before-a-restore-24-december-2026), also on disposable servers.

## Open Quick Add and Ramble forms

A form can stay open while a sync takes its project away. The sync can apply a restore, or the end of the access to a shared project without one. Either way the task isn't stored in that project and nothing of it is sent. The form says that the project is unavailable and keeps the text. It doesn't move the text to the Inbox. The user chooses again.

- **After a restore.** The Quick Add draft and each Ramble task remember what was kept aside, and which projects had another owner, when their project was chosen (`RestoreMark`), the Quick Add draft also over a relaunch. So the text doesn't go into another owner's project that has the same ID now, unless the user chooses that one. The earlier project can have been the account's own or [somebody else's](#when-somebody-elses-project-has-another-owner). A draft from an earlier version doesn't say when its project was chosen and counts as from before the restore.
- **What was shown counts.** Quick Add shows projects in its menu and below the line while a `#` is typed. Either can be on screen from before a restore when the user picks one. As with [a move from a list](#a-move-from-a-list), the pick passes on the project as it was shown (`QuickAddModel.shownProject`, `accept(_:of:)`), not only its ID. If another owner has it by then, the form says that the project is unavailable. Picked where the form shows it now, the other owner's project takes the text.
- **A menu that is open** doesn't offer the next owner's project, like a [menu for a move](#a-move-from-a-list). SwiftUI would update it while it is open, so it becomes another menu when its projects change (`QuickAddView`). On the Mac the open one keeps the projects it was opened with. On the iPhone and the iPad it closes, and the text and the earlier choice stay. The next owner's project can be chosen only once the menu is opened again. The suggestions follow the list of projects.
- **A name typed by hand counts from when it was typed.** Quick Add reads the line only when typing pauses for a quarter of a second, or when the task is saved. It remembers for every character what was known of a restore then (`QuickAddTyping`), and the `#word` decides whose project is meant. Typing before or after it changes nothing, whether or not the line was read before the restore. A name that was begun before the restore still means the earlier project. Deleted and typed again, it means the project that has the name now. So does a name that was read as another project, or as one of several, and is finished after the restore. A name that no project had has to be typed again as a whole.
- **Another project with the same name.** The restored server can also have the name under another ID. The line remembers which projects the window listed when it was typed. If a reading, on the device or by the server, takes the words for another project, they are looked up once in that list (`QuickAddModel.earlierProject(than:in:isOnDevice:)`). They keep the project they meant if it is gone from the device, or if a server was restored since. A project that is gone counts as unavailable, also without a restore. One that only has another name now takes the text. Otherwise the words mean the project that has the name now, if this device had it when they were typed (next point but one). No key asks a server or reads the database for this.
- **Nothing tells what the words meant.** A line can be stored before it was read and opened only after the restore was synced. Some names only the server knows, and some no project had when they were typed: one that has the name after the restore can be the user's new one or another owner's from the backup. So the draft also remembers what was known of a restore when its `#words` were typed (`QuickAddDraft.typedMark`): IDs and hashes, no name and no list of projects. If a server was restored since, such words name no project of this device any more (`QuickAddModel.untoldProject`). The form says that the project is unavailable and keeps the text until the user types the name again or chooses. A draft that doesn't say when it was typed counts as older only if a restore took projects away.
- **A project that isn't here yet.** The server can name a project that this device doesn't have: a new one, or one that a restore has brought. Its answer looks the same for both. So the text stays in the form, also without a restore, and also if the words are short for a project of this device, "#Re" for "Reno". Nothing is stored or waits to be sent, and the text doesn't go to the Inbox instead. The sync alone doesn't change that, and neither do a later reading, typing on, a corrected letter, another Add or a relaunch. Once the project is here, the user types the whole `#word` again or chooses the project (`QuickAddModel.unconfirmedProject(in:line:isOnDevice:)`). The project's ID decides, compared with the window's list when the word was typed, so a project of this device that got the name is no new one. The draft keeps a hash of the IDs of that list (`QuickAddDraft.typedAmong`), no name and no list. A stored line that was not read yet and doesn't have the hash asks again as well. *Decided by the owner in December 2026. Until then such a project took the text at once.*
- **A draft of an earlier version.** Dayline 1.0 asked the server about every line unless the user had turned that off, and stored a project that only the server knew in the draft at once. Until this rule came, 1.1 did so with server recognition on. Those drafts don't say whether the device had the project. So when one is opened, the project that its words gave it is taken out and the words wait like any others (`QuickAddDraft.holdUnprovenProject()`): the text stays in the form until the user types the `#word` again or chooses. A project chosen in the menu, the Inbox, and the project the form was opened in stay as they are. A draft whose task was already stored is still recognised and dropped (next point). The draft notes that this is settled (`isProjectProven`, yes or no), so nothing is asked twice.
- **A draft whose task is already stored.** The app can end after it stored a task and before it removed the draft. The next session asks the database for the task and drops the draft if both say the same. Until the answer is there, the app itself can change the draft, without the user: it takes out the project of an earlier version (previous point), the words are text if recognition was switched off since, and "tomorrow" is another date on another day. So the draft keeps the ID of the project that was taken out (`heldProject`), until its text is changed or the user chooses a project or the Inbox. Once a reading changes what would be saved, it also keeps the draft as the store had it (`found`), until the user changes anything. So the task is recognised also if the app ends once more before the answer. Both are only compared with the stored task: the text never goes to a project because of them, words that wait go on to wait, and text without recognition stays text. What the user typed or chose is not dropped. It stays as a task of its own ([results](1.1-verification.md#drafts-whose-task-is-already-stored-25-december-2026)).
- **Add before the server answered.** With server recognition on, a `#word` can name a project that only the server knows, and nobody has said so yet when the user presses Add. If the device can't settle the word, the save waits for the answer that is on its way, or asks once, for at most three seconds (`QuickAddModel.readBeforeSaving(in:since:)`). Whatever happens meanwhile, what the draft has by then is checked once more before it is saved. So a restore that the device learns of in between counts, also for a line that was read long before. The device can't settle a word that names no project or several, that is short for one, or that could go on: "#Paper&Work" and "#Paper Work" next to a project "Paper". Nor can it settle a line that names two of its projects. If the server names no project either, the words are text, as after a pause. If there is no answer, because the device is offline or the server is slow, the text stays in the form. The user can press Add again later, choose the Inbox or a project, or put the word in quotes. Saved without an answer are a short name, which goes to the project it has on this device, a line that names a project of this device, which goes there, and a word without letters, `#4711`, which is text. Not so if the server could take another project than the one the device reads in the line (`QuickAddModel.unansweredProject(_:in:of:)`), and only in two forms: a word that could name a project stands before it, "#Haus #Work" with "Work" on the device, or the word goes on without a space, "#Paper&Work" with "Paper" on the device. Then the text stays as well. A word behind the project, "#Work #Haus", more words behind its name, "#Paper Work", and a mark that ends a sentence, a quote or a bracket, "#Work.", change nothing. With server recognition off, which is the default, and in encrypted accounts nobody is asked and nothing waits.
- **Several `#words`, and marks in a name.** A 1.25.1 server takes the first `#word` from the left that it has a project for, and calls every other one `unmatched`, also if it has a project for that one ([contract](server-contract.md#quick-add-parse-issue-313)). So its answer is kept for each word by itself (`QuickAddModel.noteServerWords`). With "Haus" only on the server, "#Haus #Work" waits, also after another change of the title, offline and once the project is here, and doesn't go to "Work" instead. In "#Work #Haus" the server says nothing of "#Haus", so that word is asked about once "#Work" is deleted. A name ends for the server at the next space, but not at a mark: "#Paper&Work" is asked about and doesn't mean "Paper", and what was said of "#Haus." isn't said of "#Haus". A word that the server has no project for is text, or the project it names on this device, as before.
- **After the access ended.** Quick Add and Ramble save only into a project that is on the device. One that is missing is gone, or not here yet.
- **In between.** `Repository.create(_:id:chosenAt:isKnown:)` checks both again in the transaction that writes, so a sync after the form's own check counts too. An encrypted account checks before its question as well, and asks nobody about a project that is gone.

`LiveRestoreOpenFormTests` and `LiveRevokedOpenFormTests` cover this with the real repository and sync against a simulated server, most cases with the database in memory and in SQLite. They include a project that is shared again, another account that has the same project ID, and somebody else's project under another owner. `LiveRestoreShownQuickAddTests` has the project shown before the restore and picked after it, in the menu and as a suggestion ([results](1.1-verification.md#projects-that-quick-add-showed-before-a-restore-24-december-2026)). `LiveServerOnlyProjectTests` and `QuickAddUnansweredProjectTests` have projects that only the server knows, before and after the sync and the answer ([results](1.1-verification.md#projects-only-the-server-knows-in-quick-add-25-december-2026)). `LiveRestoreTypedProjectTests` has the one typed by hand, key by key ([results](1.1-verification.md#projects-typed-by-hand-in-quick-add-25-december-2026)), and `LiveRestoreNamesakeTests` another project that has its name after the restore ([results](1.1-verification.md#a-namesake-of-a-typed-project-after-a-restore-25-december-2026), [stored lines, server names and short names](1.1-verification.md#stored-lines-server-names-and-short-names-after-a-restore-25-december-2026), [unknown names and earlier server answers](1.1-verification.md#unknown-names-and-earlier-server-answers-after-a-restore-25-december-2026)). Both rules were [checked together](1.1-verification.md#both-rules-for-typed-projects-together-25-december-2026) as well. `LiveEarlierDraftTests` has the drafts of earlier versions ([results](1.1-verification.md#drafts-of-earlier-versions-in-quick-add-25-december-2026)) and the ones whose task is already stored ([results and what is still open](1.1-verification.md#drafts-whose-task-is-already-stored-25-december-2026)).

Seven cases also ran with Dayline's package sources and databases on disk against disposable 1.25.1 servers on the Mac, three times in a row ([protocol](1.1-verification.md#open-forms-on-a-real-server-24-december-2026)). They cover a removed member, a removal between the form's check and its write, a `#project` only the server knew, and a restore for a member and for the owner. That was before a project that isn't here yet had to be named again. The refused text was in no writing request, in neither device's database and in none of the server's files.

Limits:

- A pick counts for the project that is on screen at that moment, as with [moves](#limits). If the menu, opened after the restore, or the suggestions already show the other owner's project, that one is chosen, and nothing in the form names its owner. For the menu this is [accepted](#a-project-menu-opened-after-the-restore).
- If the name of a `#project` is gone after the restore, or two projects have it, a line that was not read before goes to the Inbox with the `#project` in its title. One that was read stays in the form.
- With server recognition off, in an encrypted account or with recognition off, nobody says that a `#word` names a project of the server. Dayline can't tell it from a title that just has a `#` in it, so the task goes to the Inbox, or to the project the form was opened in, with the word in its title. Quick Add says below the line that no project matches, once typing has paused.
- With server recognition on and no answer, two cases can't be told from an ordinary line either: a project of the server that has a number as its name ("#2027"), and one whose name is short for a project of this device or begins with its whole name and a space ("#Paper Work"). "#Haus #Work" and "#Paper&Work" were cases like that, too. Their text stays now ([results](1.1-verification.md#no-answer-for-several-names-and-marks-in-a-name-in-quick-add-25-december-2026)).
- Written with its spaces, a project of several words that only the server has can't be told from its first word. A 1.25.1 server reads "#Paper" of "#Paper Work", whatever follows, and asking again doesn't change that. If there is a project "Paper", the task goes there, with "Work" in its title. Only if "Paper Work" is the one project that begins like this does the server name it, and the text waits.
- What the user types while Add waits for the server becomes part of the task, as it did while the device read the line.
- A line that was stored before it was read asks again for every `#project` if a server was restored since, or if any project came or went. The hash in the draft says only that the projects changed, not which.
- A line in an open form asks again if the window didn't list the project when its name was typed. That can be the user's own project, one that a sync brought in between or that was made in another window. After a restore the form also asks if the name fitted several projects when it was typed.
- If a `#project` named nothing when the line was read, it is text. Added after the restore without typing on, the task goes to the Inbox with the `#project` in its title.
- A draft of an earlier version asks once for every `#project` that was read, also for one the device had all along and for one picked from the suggestions. 1.0 stored the same for all of them. With several workspaces, a draft of 1.0 waits in the one that is shown when it is first opened, not in the one of that project.
- What an earlier version had already saved when the user pressed Add is a task, not a draft, and is sent to the project it was saved for.
- If the user changed a draft before its stored task was recognised, the text can become a second task. The same `#word` typed again is enough. This is intended: the app can't tell a correction from a new task, and the text must not be lost. Opening Quick Add from another list counts as a change, too, if the draft takes over its project or day.
- A draft that was rewritten by a version without `heldProject` and `found` doesn't say what it was, so its stored task can go unrecognised. A draft of 1.0 is compared with the task as it is now. If that was changed or deleted since, the text stays in the form.
- A name that was only shortened after the restore, "#Renovation" to "#Reno", counts as begun before it. If that project has another owner now, the user has to choose it again.
- While a line is typed, an ordinary account sends it to its own server to be read (`quick-add/parse`). That continues after the project is gone. An encrypted account doesn't do this.
- Until the device has synced, it can't know that the access ended.
- On 1.6.0 and 1.14.0 only a project of somebody else that got another owner after a restore was tried ([protocol](1.1-verification.md#open-forms-and-open-tasks-in-the-combined-version-24-december-2026)).
- The running app was checked on iPhone and iPad simulators with a project menu open during a restore, in [Quick Add and above an open task](1.1-verification.md#project-menus-open-on-iphone-and-ipad-during-a-restore-25-december-2026) and in [Ramble](1.1-verification.md#rambles-project-menu-open-during-a-restore-25-december-2026). The running Mac app, signed builds, the system Keychain and devices have not been tested.

## Add Task in Shortcuts with a fixed project

A shortcut or an automation can have Add Task with a project that was picked long before a restore. It runs without a form, and an automation runs again and again. Shortcuts keeps the project's ID and the account it was picked in, nothing about when that was or whose project it was.

- **It counts as picked before every restore.** If another owner has a project with that ID since a restore, it gets no task (`IntentTarget.create(_:)`). It doesn't matter whether the earlier project was the account's own or [somebody else's](#when-somebody-elses-project-has-another-owner), or which version the shortcut was made with.
- **The write decides.** The check is the one for [open forms](#open-quick-add-and-ramble-forms), in the transaction that writes. So a sync after Add Task looked the project up counts too, and so does a project that is gone by then, also without a restore. In an encrypted account nobody is asked about it.
- **What a refusal does.** Nothing is stored, waits or is sent, and the task doesn't go to the Inbox instead. Add Task says "Couldn't add the task. Open Dayline and try again.", and the shortcut stops there. The text isn't kept: it was only in the shortcut.
- **What stays as it was.** A project under the same owner, one given to another member without a restore, every other project, Add Task without a project, and other accounts, also with the same project ID. The setting of the shortcut isn't changed.

**The way out is the app.** Picking the next owner's project again in the shortcut doesn't help: it has the same ID, and Shortcuts can't tell Dayline that it was picked again. It stays refused on this device for as long as the account is signed in. In the app, the project can be chosen in Quick Add as before, and takes the task. A shortcut can use another project, or none.

`LiveRestoreShortcutTests` covers this with the real repository and sync against a simulated server, `SiriRestoredProjectTests` that the app's Add Task asks for the check ([results](1.1-verification.md#add-task-in-shortcuts-after-a-restore-25-december-2026)).

## When the account owns the project

The backup can be from before the account shared its own project. The restored server then holds it as a personal project, so `memberships` does not list it. It looks the same when the backup doesn't have the project at all.

The difference matters because of what the server does with items it doesn't know: it puts them into the personal account of **whoever sends them first**, and later refuses the real owner's copy with `forbidden`. A former member's device that sent everything back could therefore take over the project, and would then look like its owner.

### The proof

Dayline takes a project back only when all of this holds:

1. The server names a new `generation`, and an answer lists `memberships` without the project.
2. The last memberships before the restore named this account as the project's owner. If the store records the account's ID, it has to be the same.
3. `GET /api/v1/projects/{id}/members` names this account as owner and only member, without groups.
4. `GET /api/v1/projects/{id}/history` contains the operation that created the project (`created_at`), under the **operation ID remembered from before the restore**. Older pages are read with `before` until it is found; the cursor has to fall with every page.
5. The answers that follow name the same generation as the answer before these requests.
6. The pull that follows is complete, and neither it nor an earlier one of this generation held a purge marker for the project. So the project comes back with the last page, not the first.

The members route alone proves nothing: it says "owner" for every item in the caller's personal account, also for one that a client just sent again. That copy has new operation IDs, though, which is why the history decides. A missing operation ID, a page about something else, a page that leads nowhere or a refusal is no proof.

**Where the remembered ID comes from** (`ProjectAnchors`). At the end of a sync the engine reads the history of each of the account's own shared projects once, at most 20 per run, also for projects shared before this version. It stores the IDs only after another answer named the same generation, and only for that generation.

**A second restore before they are read again.** The first restored server can still list the project as this account's own, and the next restore comes after one exchange, from a backup before the sharing. The IDs from before the first restore are therefore carried over (`ProjectAnchors.earlier`), but only for a project that the restored server lists with the role owner and the same owner ID as before. The proof stays complete: the server of the moment has to name this account as the only member, and its history has to contain the remembered operation. A copy that another client sent has another one.

The IDs carried over are given up for good when

- an answer lists the project with another owner or role, or not at all, also if a later one takes that back,
- a purge marker names the project, or
- the history was read under the new generation. Only what was found there counts from then on, also if it was nothing.

They stay when another owner's project had the ID and its copy is removed because the account's own is listed again. That deletes nothing of the account's own.

**No request with changes before that** (`ExchangePlan`). While the account has shared projects, or has some kept aside, the first request of every run is empty. Its answer shows whether the server was restored. This is one more request for a run with changes. If the answer takes something away while changes wait (a purge marker, or access that ended without a restore), it is not stored: the next request carries the changes and brings the same answer together with their outcome. An encrypted account is not asked this way, because it checks its access before it uploads shared content.

### Kept aside

Without the proof, and until it is there, `RestoredProjects` and `WithheldProjects` keep the project aside, in the transaction that finds it missing:

- **What.** The project, its tasks, subtasks, sections, notes, comments and everything else that links to them, with all fields, clocks and rows. Also every change that waits to be sent or was refused, with its operation ID. A task that an unsent change would move into the project stays where the server last had it, and the change is kept aside. A new task that Siri or the Watch still puts into the project waits on the device with it.
- **Where.** In `sync_meta` of the account's own store. No list, search, reminder, widget, export or request reads it there. It is deleted with the account's data; the warning before that counts it (`unsentChangeCount()`).
- **How long.** Until the proof is there, or the memberships list the project as shared with this account as its owner; both count with the last page of a pull. Relaunches, later pulls, further restores, purge markers, other memberships and **Dismiss** change nothing. Every run asks for the proof again if there was no answer (offline, a server error, a rate limit). After a definite answer Dayline asks again after a restore or a relaunch.
- **Coming back.** The fields are merged with what the server has now, by the usual winner rule. Then each field that still wins is queued with its old clock, and the user's waiting changes with their own operation IDs. The pull starts from zero again, because the pages before were applied without the project.
- **What the server refuses then** stays on the device as a refused change: a comment of a former member, an assignment to one, or a task that another client took over in the meantime. Nothing is created a second time under a new ID.

There is no button to bring a project back by hand yet. That is a later decision.

**Projects that came back as personal** are not published by the next restore either. If a later backup lists such a project as shared, it is kept aside, and the listing alone does not bring it back.

**Encrypted accounts.** The project was shared in clear text, and Dayline never sends clear text for a personal project of an encrypted account. It is kept aside, the server is not asked, and only a listing as the account's own shared project brings it back, without sending the old fields again.

### When the former role is not known

Whose project it was comes from the team directory: the memberships as the last answer before the restore listed them. A project counts as somebody else's, and is removed, only if its entry says so:

- it names this account as admin, editor or viewer, or
- it has no role, or one this version doesn't know, and names an owner other than the recorded account, or
- it names another owner than the recorded account, although the role is owner.

If the directory can't be read, has no entry for the project, or the entry has no owner ID, no role, or a member's role for the account that is recorded as the owner, the device can't tell. Removing the project could then delete the owner's only copy. So it is kept aside like the account's own, with the same notice. Nothing confirms it: the server is not asked about it, and a listing as the account's own project does not bring it back. If the server lists a project with this ID, only the server's content is shown.

This stays so for everything kept aside under the same ID, also for a later part whose owner is known.

### What the server says later

**A purge marker** never reaches what is kept aside, whether it names the project or a part of it.

- If it names a project that is still undecided, the project is kept aside in the same transaction, before the marker is applied. While the server lists no memberships, a marker for any part does the same with the whole project.
- The server discards operations for deleted items. So the project doesn't come back while the same generation goes on, even if the server proves or lists it. Another restore can bring it back.
- If only a part was deleted and the project comes back, the pull that starts again deletes that part here too. This is an ordinary deletion in a confirmed project.

**A membership** counts only if it names this account as the owner (`role` and `ownerId`). Under another owner, or with another role, it is a different project that has the same ID.

- The old content and the waiting changes go aside, or stay there. That includes a new task that waited for the project. None of it is sent to the listed project or mixed with it.
- A waiting change doesn't always name the project: a step for one field, such as a task's labels or its deletion, only has the item's ID. The guard remembers these IDs. In the transaction that ends it, before anything of the other project arrives, such changes go aside too, with new items below them and with a private task's move into the project.
- What the server confirmed below one of these items meanwhile stays: it belongs to the project that is listed now.
- The listed project is shown with what the server has, and new changes to it are sent as usual.
- When that access ends, everything the server had of it is removed, sections and notes too. What was kept aside stays, and its IDs are guarded again.
- If the same generation later names this account as the owner, nothing is merged: it may still be the other project. Only another restore opens the question again. If the restored server then lists the project as this account's own, what the device has of the other one is removed first and never sent.

**A task that another device moves into the project** while it is kept aside goes aside as well, with its unsent changes. So do changes that wait for an item of the project when the server sends something of that item, or a purge marker for it: the guard drops the item, and they would be lost with it.

All of this applies only to projects that a restore left without a proof. A confirmed project follows the ordinary rules again: a purge marker or the end of the access removes it.

### What only the server can solve

These cases stay open without a change to the server:

- **A restore between the empty request and the next one.** A sync request cannot say which generation it is meant for. If the server is restored in the moment between, a request with changes still reaches the restored one. It would need an expected generation in the request, refused if it doesn't match.
- **Other clients.** The web app or an older Dayline of any former member can send its copy first. Items that are newer than the backup then belong to that account, and the owner's copy is refused. The server would have to refuse unknown items that name a project the sender cannot see, or keep the scope of an item with its operations.
- **A project the backup doesn't have.** Nothing on the server says whose it was. Dayline keeps it aside and cannot do more.
- **The same operation sent twice.** If the account's own first request for a new project got no answer and is repeated after a restore, the operation ID is the right one although the backup didn't have the project. It is this account's own creation in both cases, so nothing reaches the wrong account.
- **Members after the backup.** Someone who was removed from a project after the backup has access again when the restored server lists them.

`RestoredOwnProjectTests` covers the proof and what is kept aside, `WithheldProjectProtectionTests` purge markers and memberships that prove nothing, `WithheldProjectReleaseTests` the changes that wait when the protection ends, `ProtectedUploadTests` the check before every upload, `RestoreProtectionTests`, `LiveRestoreUndoTests` and `LiveRestoreConfirmedUndoTests` Undo and Redo, `LiveUndoReachTests` and `UndoReachTests` the names of their steps and Retry, `RestoreHiddenTasksTests` the tasks to remove from notifications and Watch snapshots, `LiveRestoreDelayedActionTests` waiting changes from the Watch, widgets and notifications, `LiveRestoreFormerMemberActionTests` the same for somebody else's project under another owner, `LiveRestoreProtectedWatchTests` the Watch of an encrypted account, `FormerSharesTests` what is remembered of it, `WatchNamesakeTests` and `WidgetNamesakeTests` the marks, `UnknownFormerRoleTests` the former role that is not known, `SecondRestoreTests` two restores in a row, `GenerationFirstTests` the empty first request, `RestoreAccessLossTests` the projects of others, `ProjectOwnershipTests` the two routes, and `LiveRestoreAccessTests` the way through the repository.

`OwnerRestoreLoopbackTests` runs with real servers through [`scripts/qa/owner_restore_loopback.py`](../scripts/qa/owner_restore_loopback.py): a backup from before the sharing, with and without the project, two devices of the owner and one of a former member, in both orders. It reads what is kept aside from the database file and looks for the project in every other table. [What it showed on 1.6.0, 1.14.0 and 1.25.1](1.1-verification.md#dayline-clients-against-restored-servers), and what it doesn't cover, is in the verification log.

## Limits

### A project menu opened after the restore

In a project menu opened after the restore, choosing a project is enough, even if a project with the same name belongs to another owner by now. The menu doesn't say so. **The task then goes to that owner's project, where the owner and the other members can read it.**

The maintainer accepted this on 25 December 2026 for the internal TestFlight build of 1.1.0, without a further question. The external beta isn't covered. What was on screen before the restore and names typed by hand stay protected as described for [moves](#a-move-from-a-list) and [open forms](#open-quick-add-and-ramble-forms), with the limits named there.

### Other limits

- Without a remembered operation ID there is no proof: the restore came before the first sync with this version, or the server had already thinned out the history. The project is kept aside.
- A project that an earlier version removed after a restore does not come back by itself. It does when it is shared again, or when the owner signs out and in again.
- A project whose former role is not known stays aside for good. Nothing in the app can bring it back or export it yet. If the device was only a member's, the copy stays until the account's data is deleted.
- While a project is kept aside, a task that another device moves into it is not shown here. Neither is one that was in it and is moved out.
- Until the restored server lists memberships, its changes to an undecided project are merged into this device's copy, and that copy is what is kept aside. The server's documentation says that every answer lists them, so this should not happen.
- A device that never knew the project as shared cannot tell that a restore shared it again.
- A project under another owner after the restore is shown like any shared project, but a pull never returns what this device itself once wrote. Such fields are missing there. They are in what was kept aside.
- If somebody else took over the project and made this account its owner before the first sync after the restore, the listing can't be told from the account's own project.
- A project that was private again after one restore and is listed as shared after a later one stays out of sight, also under another owner.
- When a project is listed under another owner, a new task that was created on this device for it and never sent can't be told from one for the account's own project if that access ended in between. It goes aside.
- When a project is listed again, the ops dropped before are not requested again. The project is complete only if the server sends its content to the account again.
- Until a page says where it belongs, the text of a new task, section, note or comment is in the local database, though not shown. If no page ever says so, a task appears in the Inbox when the pull is complete. It is deleted when a later answer puts it in a removed project.
- If a restore cut off a pull and the restored server doesn't have an item whose place is not known, the item stays hidden on the device for good. There is no notice about it. An own task that was moved below such an item offline, or that another device moves there later, waits out of sight as well.
- If the server puts such an item into another owner's project that has the ID of one kept aside, it isn't shown there: nobody can tell whether it was in the account's own. The user's changes to it wait. When the access to that project ends, they go with it, and the notice about deleted tasks with unsent changes says so.
- A pull that an earlier version started leaves no note of what is not placed yet. If the server is restored before that pull is complete, such an item is sent as before.
- If the server listed no shared project before the restore, nothing is protected this way. A project that was shared with this account only after its last answer is not known here.
- A new task that the server first returns with another project, or with none, is shown there until a later page puts it in a removed project.
- The removal itself is the ordinary one: the project, its tasks and their comments. Sections and notes that were already on the device stay in the database, not shown, until an answer touches them. Every ordinary revocation leaves them there. After a restore they go too, so that nothing of them is sent.
- Reminders on a removed task stay in the database, because they are the account's own.
- Unsent changes to a project of somebody else are lost with it, and so is the unsent move of another task into it; that task stays where it was. The notice about deleted tasks with unsent changes covers the first case.
- The guard starts with a restore that this version processes. A project that an earlier version removed is not guarded.
- If the restored server lists no memberships for a while, access that is revoked in that time counts as lost in the restore.
- A restore that an older version of the app had already processed gives no warning after the update.
- A notification stays until the app has synced after the restore. If its account is locked, needs a new sign-in or can't be read, it stays until the account can be read again. The same goes for an account that isn't open while reminders are off or not allowed.
- A notification that names no account, from a very old version, can't be assigned to one and stays.
- A Watch that the iPhone can't reach shows its last snapshot until the next one arrives. A notification mirrored to the Watch goes when the system removes it there. Words dictated on the Watch stay in its own list until it drops them.
- [Add Task in Shortcuts](#add-task-in-shortcuts-with-a-fixed-project) with a fixed project knows only what this device recorded of a restore. If an earlier version processed it, nothing tells the next owner's project from the earlier one, and the next owner's takes the task. It doesn't know of a restore before the next sync either. A task added until then is stored, and the sync doesn't send it to the next owner: it is lost with somebody else's project, or kept aside with the account's own.
- A withdrawn undo step is not offered again when its project comes back, although the repository would undo it. Neither is a change whose Retry was dropped.
- The Retry of several changes goes as a whole when one of them is about something kept aside. It also goes for a change to a project of somebody else that has the ID of one kept aside.
- A refused change from the Watch, a widget or a notification is not kept. It has to be made again: on the task that is shown now, or on the account's own once its project is back.
- Rows and notifications made before the restore have no mark, and an older Watch app never sends one. Their Complete, Mark as not done and Move to Tomorrow are refused for every task that has a mark, also when the user meant that task. It can be completed in the app, or from a row that has been updated since. For somebody else's project under another owner this doesn't end, so an older Watch app can't complete these tasks at all.
- The record of somebody else's projects starts with this version. If the access ended or the server was restored before the update, a waiting change can still reach another owner's task that has the ID.
- It has the tasks that were on the device when the access ended. If a task was deleted before that and the other owner's copy still has it, a change that waited all that time is not recognised.
- A backup from before an ordinary change of owner looks the same as another project. Waiting changes from outside the app are refused, unsent ones are lost with the notice, and the content is pulled again. The same goes for a project that comes back to its first owner in a further restore: changes made while that owner had it are refused as well.
- If the other owner makes this account the owner before its first sync after the restore, the project can't be told from one the account had given away.
- What this device wrote into the earlier project is missing here after the new pull, as for every project under another owner. The server has it if the other owner sent it.
- Completing a repeating task on the Watch is checked right before the request. If the server is restored after that check and before it gets the request, only the server could refuse it.
- Text that was only in a field of an open task, and never saved or put on the device, is gone when the task's project is kept aside or has another owner.
- Text typed into a task of somebody else's project that has another owner since is not offered again. If the project was missing in between, the text went with it. If the first answer already listed the other owner, it stays in the draft file, and the question before signing out counts it.
- A [move from a list](#a-move-from-a-list) checks the destination project again at write time. A drop also checks the dragged tasks when the user lets go. If another owner's task takes a dragged ID between that check and the write, the move can affect the replacement task. A move from a menu or sheet checks only the destination project.
- The iPhone's and the iPad's own way to reorder rows within one list (`taskMove(_:isEnabled:_:)`) doesn't say when the drag began. Held over a restore, it can change the order of the rows that the list shows at the drop, also in the next owner's project. No task gets into a project this way.
- A drag that began in a window before it had heard of a restore does nothing in a project that got another owner in it, and has to be repeated.
- A move counts for the project that is on screen at the moment of the click or the key. If the window has already replaced the earlier project by the other owner's, that one is chosen, and nothing on screen tells the two apart: they can have the same name, and neither the menus nor the question of an encrypted account name the owner. For a project menu this is [accepted](#a-project-menu-opened-after-the-restore). A menu for a move that was already open still stands for the earlier one, or closes. A drop counts from when the drag [began](#a-move-from-a-list) instead.
- A window that was just opened treats a choice as older than every restore until it has read what is kept aside. A move into a project that got another owner earlier does nothing then and has to be repeated.
- A `#project` that nobody had read yet when its project went away names nothing any more. It is text, like the name of any unknown project: the task goes to the Inbox with the words in its title.
- A project that is shared again takes a draft for it only after the next sync. If its name was typed while it was away, it has to be typed again.
- What VoiceOver has already announced can't be taken back.
