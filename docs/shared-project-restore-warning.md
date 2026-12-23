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

## Limits

- If the restored server lists no memberships for a while, access that is revoked in that time counts as lost in the restore.
- A restore that an older version of the app had already processed gives no warning after the update.
