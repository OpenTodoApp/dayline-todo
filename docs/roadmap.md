<!--
Dayline's public roadmap. This file is the source: website/roadmap.html is generated from it.

After every edit run

    python3 scripts/release/roadmap.py

and commit docs/roadmap.md and website/roadmap.html together. A test fails while the page
differs from this file, so a stale page can't be merged. Never edit website/roadmap.html by hand.

What the generator understands: one "# " title, "## " sections, "### " sub-headings, paragraphs,
"- " list items (one line each), **bold** and [text](https://… or /path) links. Anything else
(tables, nested lists, images) stops it with an error. HTML comments like this one are never
shown on the website; text that looks like HTML is shown as text.

Writing for the public page
- Now, Next, Later. Short lines a user understands. No release dates.
- No issue numbers, work package names, pull requests or github.com links outside comments
  (the generator refuses them). The one exception is the public feedback tracker,
  https://github.com/OpenTodoApp/dayline-todo: links to it, its issue list and its two forms
  are allowed.
- An item that came from a request in the tracker links it at its end, with the word
  "requested" as the link text, before the item's comment if it has one:

      - Saved filters. ([requested](https://github.com/OpenTodoApp/dayline-todo/issues/12))

  Only "- " items may link an issue, only issues of that repository, and the text must be
  "requested". Several requests: one link each. Label the issue on-roadmap there.
- Nothing is called done that isn't merged. When an item ships, remove it here; the changelog
  tells that story. Move items between sections as plans change.
- Items that need something from the OpenTodo server say so.
- Every item under "From the OpenTodo web app" ends with a comment naming the upstream version
  that introduced the feature and the comparison topic. See docs/v1-plan.md.
- When OpenTodo releases a new version, compare again and update the "Compared with" line
  (docs/release.md, "Roadmap").

Compared with OpenTodo v1.20.0 on 2026-12-14. Selected release notes through
v1.35.0 reviewed on 2027-01-01. A full comparison after v1.20.0 is pending.
The historical v0.20.0 feature comparison and the server compatibility checks are separate in docs/v1-plan.md.
Keep 1.1 items here until the release. Track release evidence in the linked issues.
-->

# Roadmap

See what we’re working on for Dayline and what may come next. Plans can change. Find released features in the [changelog](/changelog).

Missing something? Suggest a feature, or vote for one with a 👍, in the [public feedback tracker](https://github.com/OpenTodoApp/dayline-todo/issues?q=is%3Aissue+is%3Aopen+sort%3Areactions-%2B1-desc).

Dayline connects to your own OpenTodo server. It requires OpenTodo 1.6.0 or later. We’ve tested syncing with 1.6.0, 1.14.0, 1.15.0 and 1.25.1.

## Now

**Version 1.1 is in development.** [Preview the new screens](/#preview) or [get version 1.0.0](/start) for iPhone, iPad, Mac and Apple Watch.

### In the 1.1 development build

- Use Dayline in 16 languages. The 1.1 development build adds 14 languages to English and German.
- Sign in to accounts that already use end-to-end encryption, unlock them on the device with the passphrase or recovery key from the web app, and read and edit personal tasks, also offline. Personal text is encrypted before it syncs. Shared projects stay in plain text, and Dayline asks before personal content goes into one. When you unlock the account, you can use Siri, Shortcuts, Quick Entry on the Mac and a nearby Apple Watch for supported tasks. The Share sheet can encrypt a new task for your Inbox. Widgets can show a count. Notifications omit task names and Spotlight leaves these tasks out. Turning on encryption and changing keys stay in the web app. ([requested](https://github.com/OpenTodoApp/dayline-todo/issues/81)) <!-- OpenTodo v0.1.0; gap analysis: "End-to-end encryption, assistant, closed-app push" -->
- Use Ramble to turn a spoken or typed note into tasks. Check the transcript, edit the suggestions and decide what to save. ([requested](https://github.com/OpenTodoApp/dayline-todo/issues/11))
- Plan Today on a timeline. Set a time and duration, then move or resize tasks by dragging or using the menu. Changes sync when you’re back online. ([requested](https://github.com/OpenTodoApp/dayline-todo/issues/68))
- Open links to apps you’ve allowed. The list starts empty. Dayline shows the full address and asks every time before opening a link, until you turn the question off for that app on this device. ([requested](https://github.com/OpenTodoApp/dayline-todo/issues/120))
- Let reminders for a specific time and short snoozes through a Focus when your system settings allow it. Time Sensitive notifications start off. ([requested](https://github.com/OpenTodoApp/dayline-todo/issues/44))
- Combine a matching part of the day and time in Quick Add, such as “tomorrow morning at 8”. ([requested](https://github.com/OpenTodoApp/dayline-todo/issues/42))
- Switch between OpenTodo servers and pin projects from different servers together. ([requested](https://github.com/OpenTodoApp/dayline-todo/issues/51))
- Choose which list or project opens in a new window. ([requested](https://github.com/OpenTodoApp/dayline-todo/issues/105))
- See where a task came from and open its original web link. ([requested](https://github.com/OpenTodoApp/dayline-todo/issues/113))
- Open your Inbox, the next seven days and up to three favorite projects on Apple Watch. ([requested](https://github.com/OpenTodoApp/dayline-todo/issues/97))
- Show Today, the Inbox or a project in each widget. Adjust text size and row spacing. For encrypted accounts, widgets show only a count for Today.
- Press ⌘K on the Mac to search, schedule, move or change the priority of selected tasks. ([requested](https://github.com/OpenTodoApp/dayline-todo/issues/47))
- Apply your account’s default time reminder when scheduling a task. ([requested](https://github.com/OpenTodoApp/dayline-todo/issues/138))
- Keep a local copy you can retrieve if the web app converts a note to a document while your edit is offline.
- Keep your text when a project becomes read-only while you’re adding a task.

### What we’re testing

- Receive optional reminders on iPhone while Dayline is closed. Your server administrator must enable the Dayline relay. The relay and delivery on a phone still need verification.
- Check that larger text fits and that VoiceOver reads controls clearly in English and German.

## Next

- Mark a task as “Won’t do” without counting it as completed, and reopen it later. Requires server support introduced in OpenTodo 1.32. ([requested](https://github.com/OpenTodoApp/dayline-todo/issues/148)) <!-- OpenTodo v1.32.0; gap analysis: "Won’t do and Reopen" -->
- We plan to support Homebrew for installing and updating Dayline on Mac. ([requested](https://github.com/OpenTodoApp/dayline-todo/issues/145))
- A Focus timer and time tracking, using the time entries of your OpenTodo server. <!-- OpenTodo v0.6.0; gap analysis: "Advanced project and planning tools" -->
- More options for repeating tasks, such as changing a single occurrence while offline. <!-- OpenTodo v0.19.0; gap analysis: "Repeating tasks and occurrence exceptions" -->
- A place to manage your saved places. <!-- OpenTodo v0.10.0; gap analysis: "Locations, saved places and arrival/departure"; also "Home Assistant zones as saved places" (v1.17.0) -->

### From the OpenTodo web app

Things the OpenTodo web app can do and Dayline can’t yet. Until then, they keep working in the web app next to Dayline.

- Quick Add that recognises everything the web app does, such as reminders and the person a task is for. <!-- OpenTodo v0.10.0, v1.17.0 and v1.18.0; gap analysis: "Quick Add with preview and an editable draft" and "Broader Quick Add grammar" -->
- Add, change and remove individual time reminders on a task. <!-- OpenTodo v0.17.0; gap analysis: "Time reminders, account defaults and snooze" -->
- Moving a project under another one and merging labels. <!-- OpenTodo v0.1.0 and v0.2.0; gap analysis: "Project, section and label management" -->
- Replies, edits, mentions and reactions in comments, and one place for your notifications. <!-- OpenTodo v0.1.0; gap analysis: "Comments and team notifications" -->
- Follow your server’s setting for showing all workspaces in Today and Upcoming. Needs OpenTodo 1.17 or later. <!-- OpenTodo v1.17.0; gap analysis: "All workspaces in Today, Upcoming and Calendar" -->
- Sections in the Inbox. Needs OpenTodo 1.17 or later. <!-- OpenTodo v1.17.0; gap analysis: "Inbox sections" -->
- Completed tasks that stay in their place in a project. <!-- OpenTodo v1.18.0; gap analysis: "Completed rows in place, note previews, priority circles and combined activity" -->
- Your account’s display settings, such as 12 or 24-hour time and the style of the priority circles. Needs OpenTodo 1.18 or later. <!-- OpenTodo v1.18.0; gap analysis: "Account time format, settings regrouping and official mobile beta" and "Completed rows in place, note previews, priority circles and combined activity" -->

## Later

Ideas we’re exploring. Nothing here is decided.

- Choose one place to keep your tasks. Use OpenTodo, store tasks locally in Dayline or work with Apple Reminders.

### From the OpenTodo web app

Also in the OpenTodo web app today and not in Dayline. These are further out.

- Templates, reusable lists, a weekly review and statistics. <!-- OpenTodo v0.5.0, v0.6.0 and v0.21.0; gap analysis: "Templates, reusable lists, guided review, statistics" -->
- Saved views and filters. <!-- OpenTodo v0.1.0; gap analysis: "Inbox, Today, Upcoming, projects, labels, Completed, local search" -->
- Boards, dependencies between tasks and estimates. <!-- OpenTodo v0.1.0 and v0.5.0; gap analysis: "Advanced project and planning tools" -->
- Habits with streaks, objectives and custom fields. <!-- OpenTodo v0.6.0; gap analysis: "Advanced project and planning tools" and "Global custom fields and synced calendar colours" (v1.17.0) -->
- Goals with a pace tracker. Needs OpenTodo 1.18 or later. <!-- OpenTodo v1.18.0; gap analysis: "Goals and pace trackers" -->
- A calendar view, calendar accounts connected through your server, and your tasks as a calendar feed. <!-- OpenTodo v0.1.0, v0.5.0 and v0.14.0; gap analysis: "Calendars and time blocking" and "Global custom fields and synced calendar colours" (v1.17.0) -->
- Editing rich notes that were written in the web app, standalone notes and attachments. <!-- OpenTodo v0.5.0 and v0.19.0; gap analysis: "Task notes opened on the web" -->
- A journal for notes, voice notes and conversations about a passage. Needs OpenTodo 1.20 or later. <!-- OpenTodo v1.20.0; gap analysis: "Note comments, presence, shelving and resurfacing" -->
- The history of changes to a task, and an activity timeline. <!-- OpenTodo v0.1.0 and v1.18.0; gap analysis: "Trash, restore and per-entity history" and "Activity, public links and guest pages" -->
- The OpenTodo assistant. <!-- OpenTodo v0.3.0; gap analysis: "End-to-end encryption, assistant, closed-app push" -->
- Inviting people, managing members and sharing a project with its sub-projects. <!-- OpenTodo v0.1.0 and v1.17.0; gap analysis: "Shared projects, viewers, assignment and Assigned to me" and "Share and remove access across sub-projects" -->
- Creating workspaces and groups. <!-- OpenTodo v0.10.0; gap analysis: "Workspace switching" -->
- Public links to a project. <!-- OpenTodo v0.5.0; gap analysis: "Activity, public links and guest pages" -->
- Your email-to-task address in Settings. <!-- OpenTodo v0.1.0; gap analysis: "Email, shared URLs and voice capture" -->
- Billable work and invoice text. Needs OpenTodo 1.16 or later. <!-- OpenTodo v1.16.0; gap analysis: "Billable work and reusable invoice text" -->
- Service desk requests. Needs OpenTodo 1.17 or later. <!-- OpenTodo v1.17.0 and v1.18.0; gap analysis: "Service desks, request forms and public replies" -->
- Handing tasks to agent accounts. Needs OpenTodo 1.18 or later. <!-- OpenTodo v1.18.0; gap analysis: "Agent accounts and A2A delegation" -->
- Custom colour themes and the option to try a routine before it runs. <!-- OpenTodo v0.20.0; gap analysis: "Themes and routines" -->
- Import, export and integrations such as Obsidian. Server administration stays in the web app. <!-- OpenTodo v0.1.0 and v0.20.0; gap analysis: "Obsidian capture and folder sync" -->

