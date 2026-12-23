<!-- keywords: not syncing, sync problem, stuck, missing tasks, refused change, error, retry, old data, failed -->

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
3. If **Review Unsynced Edit** is still offered, copy the full text from the task first. The review may show only the beginning.
4. In the review, choose **Cancel** to keep the edit, or **Discard Edit** to restore the last synced value. Discarding can't be undone and doesn't take back a version that was already shared.

Not every change can be reviewed. If sync stays paused, [get support](get-support.md) before you sign out or delete the app.

Some controls are missing or off in these accounts because encrypted sync doesn't support them yet. Use the OpenTodo web app to write comments, change reminders, set repetitions, and complete or skip repeating tasks. You also can't change **Show tasks assigned to others**, **Complete subtasks with parent** or the manual order of **Today** and **Upcoming** in Dayline.

## A task is missing on one device

- Sync both devices, first the one where you made the change.
- Check that both use the same account and **Workspace**.
- Look in **Completed** and in the **Trash**.

## Changes arrive late

**Live updates** should say **Connected** while Dayline is open. If it doesn't, Dayline checks every 30 seconds instead. Some proxies in front of a server prevent live updates.

> [!IMPORTANT]
> Don't delete the app or sign out to fix a sync problem while changes are waiting. You would lose them.
