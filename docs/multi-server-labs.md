# Multi-server test for Dayline 1.1

## Regular account switcher

Use two disposable servers with a project and a task that have identical IDs but different titles on each. Keep personal accounts out of this check.

1. Sign in to A. Add B in Settings › Account & Server (on the Mac Settings › Account or File › Add Server…) and give each server a name in its details there. Switch back to A. Check that each remembers its workspace and that a switch changes every window.
2. On each ordinary account, pin a project. Group the pins, reorder them and relaunch. Open B’s favorite from A, then A’s from B. Verify the task title and Quick Add destination each time. Encrypted accounts must never cache project names as favorites.
3. Edit offline in A, switch to B, edit there and relaunch. Bring the servers back one at a time. Verify each pending change reaches only its intended server. Repeat with an expired token in A and verify B stays usable.
4. Choose Customize Sidebar… (Customize Entries… in the iPhone’s Projects tab, under Edit) and hide Filters & Labels. Under Show Favorites From turn off A, and turn off Group Favorites. Check the same choices in another window and after relaunch. Choose Reset to Default…. Names, groups, pins and their order must survive.
5. On a paired Watch, queue a completion and a dictated task for A without connectivity. Switch to B on the phone and reconnect. B must receive neither action. Return to A and verify that both arrive once. Repeat with a queued widget or Share extension action.
6. Sign out of A after it syncs. B’s data, pins and queued captures must survive. Check keyboard navigation, VoiceOver and large text across both sidebar layouts.

The simulator-only UI test `LabSidebarUITests.testServerFavoriteOpensOnlyItsOwnProject` exercises both directions with in-memory accounts. The regular picker and the Labs browser use different storage. The companion test `testRegularSidebarCanHideAndRestoreFiltersAcrossServers` switches servers in the account menu with a hidden standard list.

After opening two ordinary accounts, open the account menu on iPhone or iPad, or the menu of the sidebar’s header on the Mac, and choose a workspace under the other server. Its Inbox should open in the initiating window. The other windows change accounts too. The menu shows the last known Inbox and Today counts from this launch. It keeps workspace names and counts in memory only for active accounts known to be unencrypted. A server with no snapshot still has a switch button. Dayline checks the workspace against the reopened account's local directory before selecting it. Changes made remotely while offline become visible on sync.

`testChooseInactiveWorkspaceOpensOnlyItsInbox` uses identical Team workspace and task IDs on Alpha and Beta. It checks both sections and verifies the Inbox title after switching in each direction. `AccountSessionServerWorkTests` checks SQLite queues, Undo, late edits from old windows, drafts and remembered workspaces across switches and simulated restarts.

### Combined lists

Try a favorite, workspace or task shortcut while the current account has a draft that cannot be saved or a pending extension save. Resolve the specific problem in the alert and try again. A target that needs new credentials should ask for sign-in. A removed project or workspace should still report that it is unavailable.

Use two accounts confirmed as unencrypted. Open each once on this build. Give A a personal workspace and a team workspace, and B a team workspace with the same ID as A’s. Make the titles distinguishable. Combined Lists is in the account menu on iPhone and iPad, and in the sidebar’s Favorites and the View menu on the Mac.

1. Choose Combined Lists. Check that All Workspaces shows three sources. Create a view containing just the two team workspaces. Compare Inbox, Today, Upcoming, Assigned to Me and a search with the individual lists. Each source shows its own count. Recurring tasks appear once in Upcoming. Device calendar events appear once per day outside the server groups, using the active account’s day start for Today and the next seven days.
2. Edit the view, hide a server’s favorites in Customize Sidebar…, close and reopen the app. The saved view and its membership should survive. Delete the view and check that All Workspaces returns.
3. Edit on the selected server in a second window. The list should update live. Refresh reads the other accounts’ local copies, including pending edits. It must leave the active server, sync and credentials alone. Check an overdue task across each account’s day boundary.
4. Force a sign-in failure on one account. Its entry should be unavailable while other servers remain usable. A missing workspace on a readable server has a separate message. Remove the last account in a saved selection while keeping two others enrolled. Its selection must stay empty. Encrypted and unverified accounts are excluded.
5. Tap the Team task on B. All windows switch to B. Check its title in task detail, edit it and use Undo. Repeat with completion. Return to A and verify that the identically named ID on A never changed. Remove the workspace on B while its row is visible and verify that opening a stale result fails safely.
6. With both sources visible, choose New Task and select B’s Team. Verify the destination in Quick Add before typing. Save offline, switch to A and return to B. Check for one new task in B’s Team. Repeat with a default Inbox, set in the New Task menu or in Settings › Quick Add, and with a saved view that contains just A’s Team. A single available route in a complete one-source view wins over the default. Choose Ask Every Time to clear the default.
7. Begin a draft in B’s Team, then select Personal in a second window. The draft must retain Team. Try saving, relaunch and return to Team. Check that the draft only saves there unless you explicitly change its destination. Repeat in Quick Entry on Mac. A server change opens that account’s own form. The destination menu locks once editing starts.

The simulator tests `testCombinedResultOpensOnlyItsOwnTask` and `testCombinedCaptureRequiresDestinationAndSavesOnBeta` cover entry into the detail and capture flows. The test `testCombinedRegularListsKeepSearchInSavedWorkspace` uses identical task IDs, chooses only Beta’s Team and searches inside the saved view. `testCombinedListsIdentifyServersAtLargestTextSize` scrolls to the two tasks and checks the German interface exposes each task’s server and workspace at the largest accessibility text size. `AccountSessionServerWorkTests` exercises separate SQLite files without a network.

### Capture retries and shortcuts

1. In Quick Add on A, pick a project, type a title and check that the server menu locks. Remove the project before saving. Save must leave the text in the form, with no new Inbox task. Repeat on a server with no workspaces.
2. Interrupt a save after the task reaches the local database but before its draft is removed. Reopen A. An unchanged draft should disappear. Repeat with a changed title, including one shortened to the first word. The edited draft should survive with a new ID. Check both accounts after saving it.
3. Start a switch in Mac Quick Entry. Try typing during the switch and send text through Services during a save. Check that the text sent during the save reaches the next draft. A refused switch should explain the failure and return focus to the title.
4. Save an Add Task shortcut with a project on A. Select B, which has a project with the same ID. Run the shortcut. It must ask for a new selection and leave both Inboxes unchanged. Repeat after archiving the project on A. Switch accounts while Complete Task is looking up a task, and again before using Undo. Check that B receives neither write.
5. Give A and B a project of the same name and name both servers in Dayline. Pick the project in Shortcuts on each. The account's name must appear below it. Run Add Task on the Mac with and without a project. The reply must name the account that received the task. On iPhone, run it with Siri from the Lock Screen and from another app. The reply must name neither the project nor the account. Sign out of B and check that the account's name is gone from the picker and the reply. Clear both server names and check that a saved shortcut shows no server address.
6. Use **Complete Task** with identically named tasks in both accounts. With local server names set, look for the correct name in the picker and the completion card. Try a task with no project. Check that switching during lookup hides old choices and that Reopen in B cannot undo a completion in A. Clear both local names when both accounts use the same user name. The picker and the card should omit the address.

`QuickAddDestinationRetryTests` and `LiveQuickAddRelaunchTests` simulate the interrupted save. Recovery depends on the stored task or its command record still being available. `QuickEntryAccountChangeTests` covers the Mac panel. `SiriTwoAccountTests`, `SiriAccountNameTests` and `CompletionWriteGateTests` exercise the app and repository checks. Run the saved shortcut separately in Shortcuts to verify system parameter resolution.

### Offline capture and completion

Run `python3 scripts/qa/multi_server_loopback.py /path/to/verified/opentodo` from the repository root for the offline test. The launcher creates two disposable local servers with identical user and task IDs. It checks token isolation, local edits, reopening both databases, reconnecting in stages, revocation on A while B continues working, and renewal of A. It uses synthetic data and in-memory credentials. By default both servers run the same version. A physical Watch and a system Keychain upgrade remain separate checks.

The same command also checks an account that is not open (issue #60): capture and sharing into its workspace with reminders off, one reminder plan for both accounts, the notification buttons and a revoked token. See the [results](1.1-verification.md#accounts-that-are-not-open-with-two-servers).

The first test disconnects a client of A, saves through Quick Add and completes the task. An independent client of A must see nothing before reconnection and exactly one completed task after the first pull and the next one. The server log must contain one creation and one non-null completion. B's log must be unchanged. The separate iPhone simulator test `QuickAddTests.testOfflineQuickAddAndCompleteInInbox` covers the offline UI with fixtures. The simulator does not connect to the local servers.

To exercise different server versions with the same task and user IDs, start with the older release. Only the second temporary database is upgraded.

```sh
python3 scripts/qa/multi_server_loopback.py /path/to/verified/opentodo-1.6.0 \
    --second-binary /path/to/verified/opentodo-1.25.1
```

The test passed on macOS with two 1.6.0 servers, two 1.14.0 servers and a 1.6.0 / 1.25.1 pair. Both sign-ins must report the expected user and explicitly report encryption off. The test uses ordinary accounts. It does not check encrypted sync on the older releases. `OrdinaryAccountTests.blocked` covers an absent or malformed encryption flag separately and checks that the client sends no sync or search payload.

### Returning to single-account mode

Run `swift test --package-path Packages/OpenTodoKit --filter singleServerRollback`. The test uses a temporary account list and two SQLite databases. It creates a project, a task and an offline edit on each server with the same IDs but different titles. It runs once with A selected and once with B selected.

On the immediate switch back to A, the test also checks the reopened queue before the simulated restart. The previous connection can still be finishing a write or closing the write-ahead log. The ordinary SQLite pool writer waits up to 500 ms for a busy database. `SQLiteLocalStoreTests.briefWriterOverlap` holds a competing write transaction and checks that the original user can reopen the database and a different user is refused.

With multiple accounts disabled, the session reports that storage is unavailable. Retry must leave the registry byte-for-byte unchanged and retain both credentials. Re-enabling multiple accounts must restore the selected account, both titles and every pending operation on its original server. No network request is expected.

Both 1.0.0 tags (`macos/1.0.0` and `app-store/1.0.0`) use the same registry codec and the same check in `AccountManager.loadList` for refusing a multi-account file when support is disabled. The test exercises the current build with that setting and in-memory credentials. A signed downgrade still needs a disposable install with real Keychain access. Keep the two queues offline through the downgrade and verify them again after reinstalling 1.1 without deleting the data.

### Reauthentication and stale windows

On Mac, iPad and iPhone, turn on Show Completed for a project on A. The project with the same ID on B should still hide completed tasks. Switch back to A and relaunch. A should remember its choice. The old device preference had no account ID, so after upgrading, each account starts with Show Completed off.

On Mac, put two windows side by side and switch accounts in Settings. Open a reminder or widget link for the selected account. Only the last window used should take it. Repeat with a link for the previous account. Neither window should open a matching task ID. A drag begun on A must not move anything on B. On iPad repeat with two visible windows, including one showing a single task. Put one in the background and check the other takes the next request.

The app tests use synthetic windows and account data. `MacWindowRestorationTests` checks the owner and destination written to scene storage. `MacAccountChangeRoutingTests` checks window order and delayed task reads. `PadAccountRoutingTests` changes the content in two hosted views in reverse focus order. `AccountDragPayloadTests` checks the encoded drag and `AccountRoutingTests` exercises the drop against matching IDs. These checks do not drive system link delivery or an OS-managed relaunch.

1. Keep A selected with an unsent change and B enrolled. Revoke A’s token. In Sign In Again, enter B’s server with another user. Dayline should explain that the server is already connected before it offers to remove anything. Verify A’s pending task and both accounts after relaunch.
2. Repeat with B’s own user. Switch to B to renew B. No action on B should retire A’s widget or Share queue.
3. Leave an old sign-out confirmation open while changing servers in another window. Confirming it must never sign out the new server, including when neither account exposes extension saves.

The automated cases are in `AccountSessionServersTests`. The two-server network test exercises credentials and replay separately from the picker.

### Request volume on the regular account switcher

Run `swift test --package-path Packages/OpenTodoKit --filter 'MultiServerRequestVolumeTests|SyncTriggerTests'` from the repository root. The test uses two temporary SQLite accounts, the regular session and sync engines, and a scripted transport. It compares the first server alone with that same server after enrolling another account.

| Action | Profile checks | Sync exchanges | Version checks |
| --- | ---: | ---: | ---: |
| Launch, add a server, or switch | 1 | 1 | 1 |
| Manual refresh with an empty queue or three edits | 1 | 1 | 0 |
| Two quick edits | 1 | 1 | 0 |
| One poll | 1 | 1 | 0 |
| Pull three pages | 3 | 3 | 0 |
| Upload, lose the reply and refresh once | 2 | 2 | 1 |
| Read all five combined lists twice | 0 | 0 | 0 |

Only the server being opened or used receives requests. A manual upload that finishes before its edit timer fires cancels that timer. A failed upload leaves the timer in place, and the refresh cannot cancel a timer set while the request was in flight. Each page uses the cursor from the last reply. Losing contact makes a version check due on reconnect. The retry sends the identical operations, including their IDs, and a duplicate acknowledgement drains the queue. These ordinary-account counts exclude live event streams and automatic backoff. They do not measure energy use.

### Simulator screenshots

These pictures predate the account menu. The server row and Edit Sidebar… are no longer in Projects: servers and workspaces are in the menu of the account button, and Customize Entries… is under Edit.

The regular Projects tab shows two projects named Launch. The account name below each title identifies its server. The iPhone 17e simulator uses the in-memory Alpha and Beta accounts on iOS 27.2.

| Light | Dark | German, largest text |
| --- | --- | --- |
| ![Alpha and Beta favorites on the Projects tab](images/multi-server/light.png) | ![The same two favorites in dark mode](images/multi-server/dark.png) | ![Both account names at the largest accessibility text size](images/multi-server/large-de.png) |

`testGermanServerFavoritesAtLargestTextSize` checks the spoken labels, then opens the editor from Edit and closes it. It does not exercise VoiceOver itself.

The iPhone 18 Pro simulator shows the same two Team workspaces in the regular picker. At accessibility text sizes and with VoiceOver enabled, the server name travels with each workspace button so it stays identifiable when its section heading scrolls away.

| Light | Dark | German, largest text |
| --- | --- | --- |
| ![Beta and Alpha with workspace counts](images/multi-server/workspaces-light.png) | ![Both groups in dark mode](images/multi-server/workspaces-dark.png) | ![The inactive Team button includes its server name](images/multi-server/workspaces-large-de.png) |

Combined Lists uses one section per server and identifies each task by server and workspace. Within each workspace, Today separates Overdue, Today and This Evening. Upcoming labels each day, including tasks listed by a deadline or start alone. These headings follow the day start of the account that supplies the rows. An inactive account has a Local copy label. Refresh reads the local databases again. Other eligible accounts can sync independently for reminders or to send captured tasks. The time is the last successful sync, so a local edit can be newer than that time.

| Light | Dark | German, largest text |
| --- | --- | --- |
| ![All workspaces across two servers](images/multi-server/combined-light.png) | ![The combined Inbox in dark mode](images/multi-server/combined-dark.png) | ![The task and its source at the largest text size](images/multi-server/combined-large-de.png) |

On iPhone 17e, the library card has only a deadline. The two Upcoming samples below predate the change to wrapping menu labels. Its day is still shown above the task on both servers.

| Today | Upcoming, dark | Upcoming, largest text |
| --- | --- | --- |
| ![Overdue and today's tasks](images/multi-server/combined-today.png) | ![Deadline on two servers](images/multi-server/combined-upcoming.png) | ![Weekday and date wrap above the task](images/multi-server/combined-upcoming-large.png) |

The Arabic iPhone and the iPad mini tests open the Beta task from Alpha and check its title in the detail view. On iPad the test also checks the list beside it. Both servers use the same task ID.

| Arabic, iPhone 17e | iPad mini |
| --- | --- |
| ![Right-to-left list with English task and server names](images/multi-server/combined-ar.png) | ![Combined Lists over the sidebar and Today on iPad](images/multi-server/combined-ipad.png) |

When several workspaces are in view, the New Task menu pairs each workspace with its server. The two Team entries below lead to separate Inboxes.

| Light | Dark |
| --- | --- |
| ![Choose a server and workspace before typing](images/multi-server/destination-light.png) | ![Choose a destination or set a default in dark mode](images/multi-server/destination-dark.png) |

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

The 1.1 development build exposes the server picker in the regular app. Complete the following checks before broad distribution. The sample servers exercise colliding IDs for reads, capture, renaming, completion and undo in memory. `MultiServerOfflineTests` also exercises two temporary SQLite stores with identical task and command IDs, independent pending edits, restart, local undo and removal. Automatic sync is disabled for these tests. Use a test build with two writable disposable accounts for the remaining checks, and record automated, simulator and device results separately.

- On Mac, restore two windows with matching project and task IDs. Alternate focus during edit, retry and undo. Revoke a project, remove an account and retry old links and cross-window drops. Verify both servers' change histories.
- On compact and wide iPhone, test search, pinned projects, capture, keyboard and VoiceOver. On a paired Watch and widgets, switch accounts with a detail open and a reminder pending. Check stale taps and completion actions.
- With different supported server versions, queue offline edits on both accounts. Restart, expire one token, interrupt removal and test a gate-off launch and rollback. Verify both queues and credential boundaries before reconnecting. Compare launch, scrolling, memory, battery and request counts with one account.
