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

## Encrypted accounts in version 1.0

Dayline can't unlock encrypted text. It shows a placeholder for protected task titles, notes, project names, section names and label names. You can still change a due date or complete a task if you have permission.

Dayline doesn't encrypt new text with your account key. This includes text you add offline and sync later. Use the unlocked OpenTodo web app for personal content, including copies and moves between shared and personal projects. Shared projects use plain text. If you're unsure whether encryption is on, check in the web app before entering text.

## Encrypted accounts in version 1.1

Version 1.1 is in development and hasn't been released. The section above describes version 1.0. What's planned for 1.1 can still change:

- Dayline recognises an encrypted account when you sign in. You unlock it on this device in each new session with the passphrase or recovery key from the OpenTodo web app.
- Personal titles, notes and names are encrypted on the device before they sync.
- Shared projects stay in plain text. Dayline asks before personal content goes into a shared project and holds back changes it can't send safely.
- Widgets, Share, Spotlight, Siri, Apple Watch and notifications show no content from an encrypted account, even when it's unlocked. Quick Add recognition on the server and address search are off.
- Turning on encryption, moving existing tasks to it and changing the passphrase or recovery key stay in the web app.

## Keep Quick Add text on the device

Turn off **Recognise dates, priorities and #projects** under **Settings** › **Quick Add**. Your text is then sent only when you save the task.

## Other times something is handed over

- **Open in Maps** gives that one place to Apple Maps.
- **Report a Problem** opens GitHub in your browser with the app version, kind of device and system version filled in.
- **Copy Diagnostics** copies technical details for you to paste. They contain no task text, tokens or server address.

You find the same overview under **Settings** › **Privacy**, with a link to the [privacy policy](https://dayline-todo.app/privacy). This help is part of the app and works without a connection.
