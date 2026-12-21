# Multi-server test for Dayline 1.1

## Regular account switcher

Use two disposable servers with a project and a task that have identical IDs but different titles on each. Keep personal accounts out of this check.

1. Sign in to A. Add B in Settings and give each server a local name. Switch back to A. Check that each remembers its workspace and that a switch changes every window.
2. On each ordinary account, pin a project. Group the pins, reorder them and relaunch. Open B’s favorite from A, then A’s from B. Verify the task title and Quick Add destination each time. Encrypted accounts must never cache project names as favorites.
3. Edit offline in A, switch to B, edit there and relaunch. Bring the servers back one at a time. Verify each pending change reaches only its intended server. Repeat with an expired token in A and verify B stays usable.
4. Sign out of A after it syncs. B’s data, pins and queued captures must survive. Check keyboard navigation, VoiceOver and large text across both sidebar layouts.

The simulator-only UI test `LabSidebarUITests.testServerFavoriteOpensOnlyItsOwnProject` exercises both directions with in-memory accounts. The regular picker and the Labs browser use different storage.

## Debug Labs

The [Debug-only Labs screen](labs-access.md) lets you edit in-memory sample tasks and browse connected servers read-only. Use dedicated test accounts. Connecting runs the real sign-in and sync clients. Normal Dayline windows, widgets, Watch, reminders and shortcuts keep using the normal account.

## Offline walkthrough

1. Open the multi-server test in Labs and choose **Try two sample servers**. This mode needs no credentials or network.
2. Open **Launch** under Alpha, then under Beta. Both projects and their tasks have identical IDs. Check that the task title always contains the correct server name.
3. Switch Beta to **Team**. **Today** should show Alpha's Launch task and Beta's Plan task. **Inbox** still shows Alpha's personal inbox. This choice does not change the project trees.
4. Each server's project tree shows all of its workspaces at first. Use the filter button beside the server name to show any number of them. **Today** and **Inbox** stay as they were. Fold **Launch** to hide **Checklist**, then fold the whole server. Filtering projects by name also finds folded ones.
5. Tap the star on both Launch projects. They appear under **Favorites** above the servers and stay in their trees, also while a server is folded or a workspace is filtered out. Move one above the other, hide one, then show hidden projects and restore it. Use the context menu if dragging is unavailable. Moving a project keeps it under its parent.
6. Create a view with an empty filter and add a project from each server via the context menu. A saved filter also includes matching projects. Check the source label when opening either row.

7. In **Today**, select **All Workspaces**. Look for both Launch and Plan on both servers. Save a workspace view containing only Alpha Personal and Beta Team. Check the same sources in **Inbox** and under **More Lists** in **Upcoming**, **Assigned to Me** and **Search**. Search for `Plan` and check that only Beta matches. Hiding a project in the sidebar leaves these lists alone. Losing a saved source should leave a gap, even if it was the last source.
8. Complete Alpha’s Launch task and undo it. Verify the identically numbered task on Beta remains open. Rename Beta’s task, open Alpha’s project and choose **Undo Rename**. Check both titles.
9. In a combined list, add a task. With several sources, choose the server and workspace. Set **Default Inbox** in the workspace menu and check that it only preselects a destination within the current selection. A project has a fixed target.
10. Start a task in Beta’s Launch project and choose **Keep Draft**. Relaunch the app, open Alpha’s Launch project and choose **Resume Draft**. Check that the destination still names Beta and save. Only Beta should have the new task. **Discard Draft** clears a draft after confirmation. The single sample draft and default Inbox are stored locally in preferences. Use fictional text only. Closing Labs resets sample tasks and Undo history.

## Connected walkthrough on macOS and iOS

1. Choose **Change test mode**, then **Connect test servers**. Add two distinct OpenTodo origins with confirmed user IDs. Verify duplicate enrolment and a different user during renewal are rejected.
2. Refresh, change one workspace, close and reopen Labs. Check the saved selection, favorites, folding and workspace filters. Disconnect one server and check the other can still refresh. Expire one test token and renew only that account.
3. Put the app in the background, then resume. Check that polling and live updates pause and resume. Try opening a second Labs session in another window. Only one should run at once.
4. Remove one server and reopen Labs. Verify the other account and the everyday account are intact. Remove remaining test accounts before ending the test if their local data should be deleted.

Closing the screen stops its sessions. Hiding Labs does not erase stored accounts. Labs uses a dedicated Keychain service and keeps its registry and databases in Application Support/OpenTodo/MultiServerLabs. Local sidebar preferences include saved names, filters and account-scoped references. Device backups may include preferences. Never paste tokens or private server data into a bug report.

## Routing checks still required for 1.1 (#54, #61)

Keep release enrolment disabled. The sample servers exercise colliding IDs for reads, capture, renaming, completion and undo in memory. `MultiServerOfflineTests` also exercises two temporary SQLite stores with identical task and command IDs, independent pending edits, restart, local undo and removal. Automatic sync is disabled for these tests. Use a gated build with two writable test accounts for the remaining checks, and record automated, simulator and device results separately.

- On Mac, restore two windows with matching project and task IDs. Alternate focus during edit, retry and undo. Revoke a project, remove an account and retry old links and cross-window drops. Verify both servers' change histories.
- On compact and wide iPhone, test search, pinned projects, capture, keyboard and VoiceOver. On a paired Watch and widgets, switch accounts with a detail open and a reminder pending. Check stale taps and completion actions.
- With different supported server versions, queue offline edits on both accounts. Restart, expire one token, interrupt removal and test a gate-off launch and rollback. Verify both queues and credential boundaries before reconnecting. Compare launch, scrolling, memory, battery and request counts with one account.
