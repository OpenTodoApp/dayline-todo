<!-- keywords: not syncing, sync problem, stuck, missing tasks, refused change, error, retry, old data, failed, unsynced changes, discard changes, server restored, backup, shared project gone, protected project -->

# Fix sync problems

When something isn't synced, Dayline shows a message above your list. Start with the status in the settings.

## Check the status

1. Open **Settings** › **Sync**.
2. Look at **Status** and **Last problem**.
3. Choose **Sync Now**.

| Status | What to do |
| --- | --- |
| **Offline** | Connect to the internet. Your changes are kept. |
| **Server unreachable** | Check whether OpenTodo opens in your browser. Dayline keeps trying. |
| **Waiting for sign-in** | [Sign in again](fix-sign-in.md). |
| **Not synced** | Choose **Retry Failed Changes**. |

## The server version is too old

Dayline checks the OpenTodo version again when you reconnect. If the server reports a version earlier than 1.6.0, your pending changes stay on this device. Ask the server owner to update OpenTodo, then choose **Retry** in the message or **Sync Now** in Settings.

## Name change not synced

If a project, section or label now has an encrypted name, Dayline keeps the name from the server. Choose **Show…**, then **Copy Name**. You can paste your change in the unlocked OpenTodo web app.

## The server refused a change

This can happen when your role in a shared project changed. Open the message to compare your change with the server's version. Copy anything you need, then choose **Keep Server's Version…**.

## Encrypted sync is paused

This applies to accounts with end-to-end encryption. If Dayline can't send a change, it stops sending changes for the whole account and **Encrypted sync paused** appears at the bottom. Your changes stay on this device. If the cause is an older edit that encrypted sync doesn't support, Dayline can still receive changes from the server. With other causes, that isn't always possible.

1. Read the reason in the message. If it's about project access, check your role in the OpenTodo web app. If a change is too large, shorten the task's title or notes.
2. Choose **Try Again**.
3. If **Review Unsynced Edit** is still available, open it. For long edits, choose **Show Full Text** to read the rest. **Copy Text** copies the entire edit on this device.
4. In the review, choose **Cancel** to keep the edit, or **Discard Edit** to restore the last synced value. Discarding can't be undone and doesn't take back a version that was already shared.

If the message offers **Review Unsynced Changes** instead, follow the steps in the next section. Not every change can be reviewed. If sync stays paused, [get support](get-support.md) before you sign out or delete the app.

Comments, repetitions and reminders also sync in these accounts. So do **Show tasks assigned to others**, **Complete subtasks with parent** and the manual order of **Today** and **Upcoming**. Some changes aren't supported yet, mostly in shared projects. Dayline doesn't save them. Use the OpenTodo web app instead. See [Work in shared projects](shared-projects.md) and [Repeat a task](repeating-tasks.md).

## Unsynced changes that belong together

Some changes can only be discarded together, for example a task you created offline and its subtasks. The message then offers **Review Unsynced Changes**.

1. Choose **Review Unsynced Changes**. The review lists every change in full and the value each field goes back to. **Show Full Text** opens a long text.
2. Choose **Copy All Changes** and paste the text somewhere safe. The copy stays on this device and isn't passed to your other devices. If the review closes when you switch apps, open it again. Nothing is lost.
3. Choose **Discard All Changes** and confirm. To keep the changes, choose **Cancel**.

Dayline discards all of these changes or none. If anything about them has changed since you opened the review, nothing is discarded. A task in the review that exists only on this device is removed. Discarding can't be undone and only changes this device. It doesn't remove anything already shared. Dayline then syncs again and may offer more changes to review.

You can't send or approve anything from the review, and Dayline never approves a change for you. If a change in a shared project is no longer approved, copy it, discard it and enter it again. Dayline asks you before it shares the change.

## Shared projects after a server restore

When a server is restored from a backup, your account may lose access to projects that others shared with you. Dayline then removes these projects from this device. Above your lists, a message says: **Shared projects were removed from this device.**

The message doesn't name the projects. If you still need them, ask the project's owner or your server's owner for access. **Dismiss** only hides the message and doesn't bring the projects back. Once you have access again, they appear after the next sync. If you lose access for another reason, the projects disappear without this message.

It's different for projects that you owned and shared. If Dayline can't confirm after the restore that a project is still yours, the message says: **Shared projects stay protected on this device.** Dayline keeps the project on this device without sending or deleting anything in it, even after you choose **Dismiss**. You can't send it to the server again yourself. If the server confirms that the project is yours, there's no message.

If both happened, the message says: **Some shared projects stay protected on this device, others were removed.** Don't sign out or delete the app while a project is protected. You would lose the copy on this device.

## A task is missing on one device

- Sync both devices, first the one where you made the change.
- Check that both use the same account and have the same workspace open.
- Look in **Completed** and in the **Trash**.

## Changes arrive late

**Live updates** should say **Connected** while Dayline is open. If it doesn't, Dayline checks every 30 seconds instead. Some proxies in front of a server prevent live updates.

> [!IMPORTANT]
> Don't delete the app or sign out to fix a sync problem while changes are waiting. You would lose them.
