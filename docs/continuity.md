# Capture and focus across devices

Design decision for [#48](https://github.com/OpenTodoApp/dayline-todo/issues/48), part of #35.
This is a proposal for the [Focus timer](roadmap.md) work. No capability, entitlement, server
endpoint or timer is enabled by this document.

## One task, one explicit continuation

1. On the Watch, dictate “Pick up blue paint”, check the transcript and save. Use the existing
   account-bound Watch queue. The iPhone acknowledges the original command exactly once.
   On an iPhone or Mac, Quick Add can start the same workflow. Unsaved text stays at its source.
2. Wait until sync confirms the saved task. The source offers **Continue on another device**
   only while the owner is signed in, the task is visible, the screen is unlocked and the person
   has opted in. Skip this offer for encrypted, unverified or restricted accounts. Keep it separate
   from the ordinary Save button.
3. A future resolver on the user's own OpenTodo server issues a random, single-use reference
   with a five-minute deadline. Bind it to the authenticated user, server, workspace, task and
   current access. Only the authenticated source can request or revoke it. An authenticated
   target with the same account must redeem it atomically. Possessing the reference alone
   must grant no access. Do not copy device-local account identifiers across installations.
4. The activity has a generic “Continue in Dayline” title and the opaque reference only. No
   server address, stable IDs, title, dates, notes, search keywords, previews or URLs. Exclude it
   from indexing and prediction. Never record the reference in logs, analytics or persistent
   history. Withdraw it on cancellation, lock, sign-out or account change.
5. The receiving app opens a neutral screen after unlock. The person selects the matching
   account if necessary. Contact only the explicitly selected, trusted server. Never try every
   enrolled server. Require verified identity, current workspace membership and a readable,
   live task in that account's own repository. Recheck after every asynchronous lookup.
   On success show the task with its origin and an optional **Start focus** button. Opening a
   task never edits, completes or starts timing it.
6. On expiry, replay, deletion, wrong account, privacy restriction, offline lookup or missing
   capability, show “Open Dayline to find your task” and ordinary local search after unlock.
   Keep the current selection. Never substitute a task with the same ID or name, duplicate the
   capture, reveal why another account was refused or send a failed lookup to a different host.

Dayline currently has no shared resolver contract for this flow. Keep cross-device continuation
off until the server can enforce the binding, revocation and expiry. A normal sync and manual
search already work without it. Do not hand over a draft by putting it in an activity.

## Focus is a temporary view

The user can choose one verified account and one workspace or project for a Focus Filter.
Keep its local identifiers on that device. Apply the filter as an intersection with current read
permissions. Do not write to saved views, change the default workspace, redirect Quick Add,
hide pending edits or broaden a query. Identify the filter above the list and offer **Show all**
for this Focus session. If the destination disappears or another account opens, withhold rows
until the person chooses a valid destination or removes the filter. Offline, use the account's
available local data with a stale indication. Never fall back to another workspace.

Keep the prior route and selection per window in memory. Ending Focus, disabling the filter or
choosing Show all removes the overlay. Restore the prior selection only if the account, workspace
and task remain valid and the person has not navigated away. Otherwise preserve the new route
or return to a safe list in the same account. Switching Focus replaces one overlay, without
stacking or overwriting the original selection. No Focus event starts a timer.

## Timer lifecycle

Use one session ID and the same state transitions for the in-app timer and any future time entry.
The timer's owning device is the only writer. Handoff opens the task, never transfers timer
ownership. Cross-device timer control needs server arbitration and idempotent time entries first.

| Event | In-app result | Lock Screen and StandBy |
| --- | --- | --- |
| Start after the user picks a duration | One running timer. Record start and deadline, at most 60 minutes in this proposal. | On an opted-in iPhone only, show a generic countdown with no task content. |
| Stop before the deadline | Freeze elapsed time, offer a review before saving any time entry. | End the activity and remove its content immediately. |
| Deadline or relaunch past deadline | Mark finished once, cap elapsed time at the chosen duration. Never start the next timer automatically. | A fixed end date stops the countdown. Mark stale at expiry and dismiss as soon as the app can run. |
| Cancel, sign out, lose access or switch accounts | End without writing an entry. Suppress stale callbacks by session ID. | End and dismiss. An old cached view contains only the generic timer. |

Use monotonic elapsed time while running and reconcile the bounded deadline on wake. Repeated
Stop, Cancel or expiration callbacks are harmless. Require unlock for controls. A running timer
can finish offline. Keep the result local until review, verify the same owner again, and do not
retry an ambiguous server write until the time-entry API supports deduplication. No background
polling or push tokens are needed. With Live Activities disabled, the in-app timer is sufficient.

## Fictional walkthrough

These are design checks on paper. They do not claim a simulator or physical-device run.

| Surface and input | Walkthrough result |
| --- | --- |
| Watch offline, “Pick up blue paint” | Capture remains queued under A. No continuation is advertised. Reconnection delivers one save. The complication follows existing redaction. |
| Mac with A and B, both with “Pick up blue paint” | Selecting B cannot redeem A's reference. A new valid reference resolved on A opens only A's task. Mac uses the in-app timer and no Live Activity in this design. |
| iPhone locked, “Call Dr Green”, 25 minutes | Only a generic countdown can show. No name or action reveals the task. After expiry an undismissed view can show only an ended countdown. |
| StandBy, same timer, account revoked | No title, project, identity or artwork on the shared display. Reconciliation ends the activity and discards the session without a server write. |
| iPad offline with Focus on a removed project | Once the removal is known, the filtered list withholds rows. Removing Focus returns to a valid list. No Live Activity or remote timer control is proposed here. |
| All options off, “Pack samples” | Save normally, sync normally, open the desired account and search on the next device. No resolver request, filter or system activity. |

Treat other surfaces, including direct Watch redemption, as unsupported for this first proposal.
Before enabling anything, verify the resolver with two accounts, duplicate references and an
expired token. Then exercise locked and Always On displays, denied permissions, interrupted
connectivity and expiry while suspended on real devices with fictional data.
