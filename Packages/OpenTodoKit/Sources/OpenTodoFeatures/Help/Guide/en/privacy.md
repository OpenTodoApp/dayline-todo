<!-- keywords: data, tracking, analytics, security, location, calendar, encryption, gdpr, who can see, passphrase, recovery key, encrypted account -->

# What leaves your device

Dayline talks to the server you connect, and to no service of its own. There is no Dayline account, no advertising and no analytics.

## Where your data is

| Data | Where it goes |
| --- | --- |
| Tasks, projects and comments | Your server and this device |
| What you search for | Stays on this device |
| Quick Add text while you type | On this device by default. Your server only with server recognition on. |
| Address search | Your server and its map provider |
| Your position | Stays on this device |
| Calendar events | Stay on this device |
| Sign-in details | This device's Keychain and your server |

If your server is behind Cloudflare, the connection runs through Cloudflare. Whoever runs your server can have access to what is stored on it.

With several accounts, the share sheet has to know where it can save. For that, Dayline keeps the names of your unencrypted accounts, their workspaces and **Default for New Tasks** in a folder on this device that only Dayline and its extensions can read. When Siri asks which Inbox you mean, it gets these names too. Encrypted accounts are never named in either case.

A task you add with Siri or Shortcuts can wait in this folder too. This happens if its account isn't open and Dayline can't confirm with the server in time that the workspace still exists. The task's title and any due date then stay there unencrypted until the task is added to the account or you sign out of that account.

## Encrypted accounts

If your account uses end-to-end encryption, Dayline shows your tasks only after you unlock it. A new session starts, for example, when you quit and reopen Dayline or switch servers. Dayline doesn't save your passphrase or recovery key.

- Dayline recognises an encrypted account when you sign in. You unlock it on this device in each new session with the passphrase or recovery key from the OpenTodo web app.
- Personal titles, notes and names are encrypted on the device before they sync.
- Shared projects stay in plain text. Dayline asks before personal content goes into a shared project and holds back changes it can't send safely.
- Dayline gives no task text to widgets or Spotlight, so none of it is saved, indexed or previewed there. The **Today** widget gets only the number of tasks in Today after you unlock the account. That number can stay there until your day ends, even after Dayline quits. When you save from another app, the new task waits encrypted on this device until Dayline can add it to the unlocked account. Signing out deletes waiting tasks. Notifications never name a task. Quick Add recognition on the server and address search are off, and reminders at a place don't arrive.
- Once the account is unlocked, search in Dayline also finds encrypted titles and notes. Siri, Shortcuts, Quick Entry on the Mac and Apple Watch then work too, but not with every task. The Watch doesn't save the tasks it shows. What you dictate, tell Siri or put in a shortcut goes through the system before Dayline can encrypt it. **Copy Text** in the share sheet puts the text on the clipboard unencrypted. Other apps can read it there until you copy something else. New Quick Add drafts stay in memory only and are lost when the session ends.
- Turning on encryption, moving existing tasks to it and changing the passphrase or recovery key stay in the web app.

## Limits of encrypted accounts

These limits apply even after you unlock the account:

- Widgets show only a number. Your tasks don't appear in Spotlight, and reminders at a place don't go off.
- The account never appears in **Combined Lists** and can't be the **Default for New Tasks**.
- If a change to a shared project itself also affects other projects, use the OpenTodo web app, for example to archive a project with active sub-projects. You can still move a task [directly to another shared project](shared-projects.md) while you're online.
- To complete or skip a personal [repeating task](repeating-tasks.md) with a place, use the OpenTodo web app.

## Keep Quick Add text on the device

By default, Dayline recognises dates, priorities and projects on this device. If you've turned on server recognition, turn off **Use server recognition** under **Settings** › **Quick Add**. Your text is then sent only when you save the task. **Recognise dates, priorities and #projects** can stay on.

## Other times something is handed over

- **Open in Maps** gives that one place to Apple Maps.
- **Report a Problem** opens GitHub in your browser with the app version, kind of device and system version filled in.
- **Copy Diagnostics** copies technical details for you to paste. They contain no task text, tokens or server address.

Links to other apps in notes, comments and task origins open only if you have allowed the app. The list **Links to Other Apps** under **Settings** › **Privacy** is empty at first and syncs with your account. Before a link opens, Dayline shows its full address and asks you. You can turn this question off for an app on this device. To be asked again, turn on **Ask before opening on this device**. If you remove an app from the list, its links become text again on all your devices.

You find the same overview under **Settings** › **Privacy**, with a link to the [privacy policy](https://dayline-todo.app/privacy). This help is part of the app and works without a connection.
