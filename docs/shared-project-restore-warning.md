# Warning about shared projects lost in a server restore

Issue [#81](https://github.com/OpenTodoApp/dayline-todo/issues/81). When a server is restored from a backup, the account may no longer have access to projects that were shared with it. Dayline then removes them from the device. The owner decided that the app says so:

> **Shared projects were removed from this device.**
> After the server was restored from a backup, you no longer have access to one or more shared projects. If you still need them, ask the project's owner or your server's owner.

The banner has one button, **Dismiss**. It appears above the lists with the other status banners on iPhone, iPad and Mac. It never names or counts the projects.

## When it appears

| What happens | Removed from the device | Warning |
|---|---|---|
| The restored server does not list a project that was shared before | With the first answer of the new pull that lists memberships | Yes, with the removal |
| That pull is delayed: offline, app closed, or no memberships listed yet | Not before the pull | Not before the pull |
| The backup is from before the account shared its own project | With the first answer of the new pull that lists memberships | Yes, although the project is the account's own ([below](#when-the-account-owns-the-project)) |
| Access ends without a restore, or after a restore that kept it | At once | No |
| The server deleted the project | At once | No |

The warning never delays a removal. It only records why the project went.

It stays until **Dismiss**, also after a relaunch, or until the projects are back, shared or personal. Further syncs don't repeat it. A later restore that takes more projects replaces it with a new one.

The notice about deleted tasks with unsent changes (issue #299) can appear next to it. It says something else: that changes were lost.

## How it works

`RestoreAccessLoss` (OpenTodoSync) runs in the transaction that stores a sync answer:

1. The answer with a new `generation` removes nothing. Shared projects it does not list are kept as *awaited*, or all of them if it lists no memberships.
2. The next answer that lists memberships decides. An awaited project that is still missing was lost in the restore. Any other one that leaves is an ordinary revocation.

The state is one value in `sync_meta` of the account's own store: project IDs and the warning's own ID, no names or content. It is deleted when the warning goes. Each account has its own, and nothing is sent to a server.

`Repository.restoreAccessNotice()` passes the warning to `StatusModel`, which the banners read. Dismissing names the warning's ID, so a late tap in another window cannot hide a newer one.

## When the account owns the project

**Open gap.** The backup can be from before the account shared its own project. The restored server then holds it as a personal project, so `memberships` does not list it. Dayline removes it like any other project that left the list, together with what the same answer returned of it, and moves the cursor on. The owner sees the warning, although the project is still theirs.

This is not changed for now. A device cannot tell this case from lost access, and it cannot fetch the project again completely:

- **Returned content proves nothing.** After a restore every device sends back what it stored, with the original clocks and device IDs ([server-contract.md](server-contract.md#cursor-semantics)). If the backup does not have the project at all, what a pull returns can be what another device of a former member sent back. The contract does not say that the server refuses that. Keeping it would keep content after access ended.
- **The old owner entry proves nothing.** The stored list is from before the restore. The new answer has no entry for a personal project.
- **A second pull from zero is incomplete.** The server never returns a device's own ops, and removing the project deletes the only local copy of them. A task trashed on this device would come back as open, and a repeating task could come back without its rule. Nothing would say so, because the warning goes when the project is back.
- **Not sending the project back costs changes.** It would keep a former member's copy out of the pull. For the owner it would also drop every change made after the backup.

What the owner still has:

- **On the server:** what the backup holds, and what this device sent back before the answer that removed the project. That is one request, about 500 changes with the default settings, and unsent changes go first. Changes after the backup that were not in it are lost with this device's copy. An encrypted account sends nothing back for a project that was shared.
- **On this device:** signing out and in again creates a new database with a new device ID, so it loads everything the server has for the account. Changes that were not sent yet are lost.

Closing the gap needs one of these first:

- The server says that a project is now personal, or why it left `memberships`, and can return a device's own ops in a pull from zero.
- The owner of Dayline decides that content the server returns outside `memberships` counts as the account's own, also when another device sent it back. A complete pull would then still need a new device ID, which the contract keeps for the lifetime of an installation.

`RestoreAccessLossTests` covers this: `ownersProject`, `pullLeavesOutOwnChanges` and `replayOfAnotherDevice`.

## Limits

- Only the answer that decides removes the project. If the pull from zero has more pages, later ones can bring parts of the project back as a personal one, and the warning goes. For an owner such a project can be incomplete. For a former member it can be the copy this device sent back, if the server accepted it.
- If the restored server lists no memberships for a while, access that is revoked in that time counts as lost in the restore.
- A restore that an older version of the app had already processed gives no warning after the update.
