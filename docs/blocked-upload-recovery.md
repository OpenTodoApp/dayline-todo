# Recovery of blocked encrypted uploads

An encrypted account sends a request whole or not at all. One queued change that can never be sent therefore holds back every other upload (issue #81). This page describes how a user gets out of that state without losing content unseen, and what the recovery refuses to do.

## Two reviews

| Review | Covers | Code |
|---|---|---|
| Review Unsynced Edit | One title or note, alone in its command ([rules](encrypted-shared-intent.md#integration), "Explicit local discard") | `BlockedTextDiscard` |
| Review Unsynced Changes | Changes that can only leave the outbox together | `BlockedUploadGroup` |

The single review is tried first, and its rules are unchanged. The group review is offered only when the single one is not. A pause offers at most one of them, for one edit or one group. After a discard, sync runs again and may offer the next group.

## What starts a group

A change that is proven unsendable by the parts that decide on sending:

- the resolver or the writer doesn't support its entity, field or value (for example a setting queued before the account was encrypted);
- its value is too large after encryption;
- it belongs to a shared project and its approval was revoked, or was never recorded;
- it is a move that would now take a task into or out of a shared project, and it provably never left this device. [More conditions](#moves-into-a-project-shared-meanwhile) apply.

A change that waits for evidence is not proven unsendable: stale memberships, a role that is missing for now, an unconfirmed owner or any other changed scope never start a group.

An older shared edit without an approval starts a pull with no outgoing changes, even when another edit already has approval. The fresh membership list lets Dayline check whether the old edit can be reviewed locally. It never grants permission to send that edit. If access was lost, the normal removal rules apply.

## What belongs to it

The group is the smallest set that can leave alone:

- **Commands stay whole.** All queued changes of a command go or none do. Changes without a command, such as settings, are grouped by entity and moment.
- **Earlier edits of the same field go too.** Otherwise a text the user already replaced would show again and be uploaded.
- **Later edits of the same field stay** if they can be sent, keep their approval and keep showing. A later edit that is blocked as well joins the group.
- **An item created offline goes with everything that refers to it.** If its creation is in the group, so are its other changes, its subtasks, reminders and comments, and each of their commands. This includes the manual order for Today if it mentions the new task, even when the order was queued after the current upload was planned. Adding such a reference invalidates an open review.
- **A move across a sharing boundary takes along** the task's other waiting moves across it and the section the user gave the task in the shared project afterwards. A later move to a private place stays, and so do edits of the title, notes or dates.

Every other change stays queued as it is.

## What the review guarantees

- Nothing about the changes shows until the user asks. The sync status, logs and descriptions never contain content.
- The review lists every change with its complete value and what the field holds after the discard. Long texts are folded, not cut. Fields this app has no name for appear under their protocol name.
- **Copy All Changes** copies the text for this device only, without Universal Clipboard. A queued value beginning with `enc:` is shown and copied literally because the old client could store those words. The check on iOS requires the pasteboard to change and contain text. It never reads back the contents. A failed copy leaves the review open.
- The only action is to discard the whole group. Nothing can be sent, approved or approved again from the review. To keep a revoked shared edit, copy it, discard it and enter it again: the new edit asks for approval like any other.
- In a single-edit review, **Copy Text** uses the same device-only clipboard. **Show Full Text** expands values longer than 512 characters in either review. Copying always uses the complete value.

### While a review is open

Automatic sync waits while a window reads, displays or discards an edit or group. Incoming changes wait too. When the last review closes, pending triggers cause one catch-up run. A sync already serving a request from Siri, a notification action or background refresh can still finish.

Closing or backgrounding the review leaves the edits queued. A manual retry, a sync requested by another user action, a lock, an account change or sign-out can invalidate the offer. A refused discard leaves an error until the next review or retry. The hold does not extend the five-minute limit on membership evidence.

**Discard All Changes** finds the group again inside the write transaction and compares it with the reviewed one. The comparison is a keyed digest over the account, device, cursor and server generation, every change in the group with its attempts, the registers, rows and remaining changes of the items it touches, the sharing records and the memberships. Any difference discards nothing. The key exists only in memory, so a review never survives a restart.

On success the same transaction removes the group, marks its commands as cancelled, rebuilds the rows from the last synced values and the remaining changes, removes items the group created and drops the group's sharing records, and only those. The cursor stays put, nothing is acknowledged and nothing is sent.

One kind of command is marked as refused instead of cancelled: a copy into a shared project that the user confirmed and that has at least one upload attempt, or was refused before. Dayline performs a cancelled command again when the same command is delivered again. The server may already have the copy, so that could create a second one. Every other command is still marked as cancelled, including a confirmed copy that was never attempted.

## Moves into a project shared meanwhile

Dayline moves a task into a shared project as a copy and a deletion, and asks first. A plain move is queued only while the target counts as private. If the project is shared before the move is sent, neither the server nor Dayline's own check accepts the move any more:

- If Dayline sends the move before it learns of the sharing, the server refuses that one change with `scope_change`. Everything else is uploaded, and **Keep Server's Version** settles the refused move.
- If Dayline learns of the sharing first, for example because an older shared edit needs fresh memberships, it sends nothing. This is the case the review covers.

Server 1.25.1 doesn't let an encrypted account share a project. The project therefore has to be shared before encryption is turned on, while the device with the waiting move is offline.

Discarding is safe only if the server doesn't have the move. It never sends a device its own changes back, so Dayline couldn't tell afterwards that the task is in the shared project. Attempts don't prove that either, because they are counted before the last checks. Dayline therefore notes each move when it is first planned, with its number of attempts, and drops the note in a separate write right before the request leaves. The same write looks whether the move is still queued. If the user discarded it in another session on the same database, this request isn't sent and Dayline plans it again without the move. The other changes keep their IDs. If an approved shared edit is among them, they wait for the next sync. A review needs all of the following:

- The move provably never left this device. A request whose connection or answer was lost after it was handed over, a move planned by an earlier version and a damaged note all count as possibly sent.
- The place the server has the task in is proven, either by a synced value or by the server's complete log ([tasks without a project](1.1-verification.md#encrypted-tasks-without-a-project-24-december-2026)).
- The current memberships name the shared project's owner and a known role.
- After the discard the task is in one proven place, and no restore has left that place or the project open.

The task then goes back to where the server has it. Nothing about the move is sent, and the task gets no new `project_id`. To share the task after all, the user moves it again. Dayline then asks and makes a copy.

### If the move may have been sent

If Dayline then learns of the sharing before it gets an answer, it offers no review. The move stays queued and every upload of the account stays paused, also after a restart. The device can't tell whether the server stored the move, refused it or never got it.

No way out without loss has been shown. Signing out and in again ended the pause in [nine runs on 1.25.1](1.1-verification.md#a-move-that-may-have-been-sent), but **it is no safe or normal remedy and must not be recommended as one**. It deletes this device's copy, including:

- all changes that were never sent;
- unsaved drafts;
- projects that were [kept aside after a restore](shared-project-restore-warning.md#kept-aside) and may exist only on this device.

The sign-out question gives the number of unsent changes. It warns about drafts and such projects, but can't say whether there are any. Going back to 1.0 doesn't help either: [signing in or out there isn't safe](architecture.md#returning-to-10).

The maintainer accepted this as a known limit on 25 December 2026, **for the internal TestFlight build of 1.1.0 only**, and decides again before the external beta. The way Dayline sends changes stays as it is. The [tester notes](../TestFlight/known-limits.en-US.txt) warn about it. If uploads pause and no review is offered:

- **Stay signed in and keep the app installed.** Saved changes stay queued on this device. The pause doesn't end by itself, and new changes aren't uploaded either. Text that isn't saved yet is [still lost when Dayline quits](1.1-development.md#encrypted-accounts).
- **Report it** with the platform, the build, the server version and the order in which the task was moved, the project shared and encryption turned on. Leave out names and texts of tasks and projects, addresses, passphrases and recovery keys. A screenshot can show them too.

## When no group is offered

Everything stays queued and the pause remains when:

- a change in the group failed or was refused earlier. Retry or dismiss it first;
- a change comes from another device and is not a copy of the last synced value;
- a shared change has no fresh memberships (from this session, at most five minutes old and applied to the store), the project's owner changed, the role is unknown, or the group reaches more than one shared project across its changes;
- a change was approved for sharing and is personal now, or crosses a sharing boundary and may already have been sent;
- a required value, such as a title, was never synced or cannot be decrypted, so there is nothing to go back to;
- none of the first 16 candidate groups of the request qualifies.

## Limits

- A discard is local. It cannot recall what the server or other members already received. If an earlier attempt reached the server but its answer was lost, the change stays there. The next pull doesn't bring it back to this device, because the server leaves out a device's own changes ([server contract](server-contract.md)). Other devices may show an item that is gone here. The review therefore says that a discarded item stays on the server if it already arrived there, never that it exists only on this device.
- Dayline counts an attempt before the encrypted transport checks the request, and the count doesn't show whether anything was posted. A discarded copy with an attempt counts as possibly posted even if it never left the device.
- Only the same command is kept from copying twice. If the user moves the task again after the discard, that is a new command. It asks again and creates another copy, even if the first one arrived.
- If part of a command was acknowledged before, only the rest of it can be discarded.
- A transferred project keeps its revoked edits blocked, as in the single review.
- The copies and recorded deletion and restore steps of a move between two shared projects are an exception. If their project is gone or has another owner, they and the changes that depend on them are left out of each request, so they don't pause other uploads ([Shared projects in encrypted accounts](encrypted-shared-intent.md#integration)). No review is offered for them until the project is back with the same owner.
- After a lost reply to a deletion, a later edit or a change of ownership of the project keeping the other copy can invalidate that deletion. The group review can discard the local request. The server may already have the deletion. Check both projects and the Trash before retrying the move or Undo.
- If the device clock goes back, review waits for a fresh membership check dated at least as late as the original approval. The old request stays revoked as the clock catches up.
- A shared edit without any approval gets a review only if the same sync run received memberships. The same goes for a move into a project shared meanwhile.
- A move that may have been sent, before or after the project was shared, stays queued and keeps the upload paused ([details](#if-the-move-may-have-been-sent)).
- If the target project was deleted for good while the move waited, Dayline offers no review, even if the move was never sent. With a simulated server the upload stayed paused when memberships had to be fetched first.
- Subtasks don't move with their parent. One that was created offline under the moved task is blocked as well and gets a review of its own, which discards it as a whole.
- If the target project was given to somebody else and this account then lost access to it, the review goes away and the upload stays paused. The task stays on the device. This was seen with a simulated server only.
