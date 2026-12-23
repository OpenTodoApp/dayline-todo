<!-- keywords: team, collaborate, assign, assignee, comment, member, role, viewer, editor, invite, share, move task, copy -->

# Work in shared projects

Projects that you share with others in OpenTodo appear in Dayline with a people symbol. What you can do depends on your role.

## Review activity

Open **Reporting** in the sidebar or under **Projects** on iPhone. Choose a period and narrow the list by project, person or type of change. Select an entry to open its task.

When the server cannot provide a history, Dayline shows changes recorded on this device. The list may be incomplete. Changes with no known author stay unattributed.

## Share a project

Invite people and change their roles in the OpenTodo web app. Dayline shows the result after the next sync.

## Assign tasks

Open a task, select the plus sign and choose **Assignee**. Your own tasks are collected under **Assigned to me**.

**Today** and **Upcoming** leave out tasks that are assigned to others. To include them, turn on **Show tasks assigned to others** in the menu at the top of the list.

## Comment

Comments are at the end of a task's details. Everyone in the project can write one, even people who may only view it. You can delete your own comments.

If your account uses end-to-end encryption, you can write and delete comments too. On personal tasks they're encrypted before they sync. Shared projects aren't encrypted, so Dayline asks before it sends or deletes a comment there.

## Hear about changes

Under **Settings** › **Notifications** › **Shared Tasks**, choose what you want to know about: new assignments, completed tasks or comments. These notifications arrive when your device syncs, so they can be late.

## Move tasks into or out of a shared project

Move the task as usual. Dayline puts a copy with all subtasks in the new place and moves the original to the **Trash**. Comments and reminders stay with the original. The assigned person stays only if they can be assigned in the new place. **Undo** takes the move back.

You need permission to edit in both places. If your account uses end-to-end encryption, Dayline asks before a task goes into a shared project, also when Undo puts it back there. Undo may not be available if the task or its copy has changed since.

With end-to-end encryption, you can also move a task directly from one shared project to another:

1. Unlock the account and make sure you're online. Without a connection, the move doesn't start.
2. Move the task. Dayline names both projects and asks first, because members of the new project can then read the task with its subtasks and notes.
3. Confirm. Dayline copies the task first. It deletes the original for all members of the previous project only after the server has accepted the copy.

Comments, reminders and the location stay with the original in the **Trash**. If the move or Undo is interrupted, the task may be in both projects, or one copy may already be in the **Trash**. Check both projects and the **Trash** before you try the move or Undo again. If Dayline offers **Review Unsynced Changes**, discarding them only changes this device. It doesn't undo anything that already reached the server.

**Undo** asks again too and needs a connection. It's only available until the account is locked or Dayline restarts.

## If you can't change something

With the role **Viewer** you can read tasks but not edit them. Ask the owner of the project for another role.

If your account uses end-to-end encryption, Dayline asks before it shares a change in a shared project. Once the account is unlocked, you can:

- add, complete, reopen, delete or restore tasks and subtasks
- change the title, notes, date, duration, deadline, priority, labels, place or assignee
- set, change or remove a repeat rule, or reschedule the whole series
- reorder tasks, or move them to another section of the same project or to no section
- move tasks directly to another shared project while you're online
- add, rename, reorder or delete sections
- rename, archive or restore the project itself, or change its colour or position, if you're its owner or an admin

If you cancel, nothing changes. If you move several tasks, or if neighbouring tasks need a new position too, Dayline can ask several times. If you cancel one of the later questions, the changes you've already confirmed stay. Dayline may also ask again when you undo a change that was already sent. A change to the project itself can't be undone once the same detail has been changed again. The same goes for a project's first colour once it's been sent. Your reminders are only yours and aren't shared.

With end-to-end encryption, other changes in shared projects need the OpenTodo web app: deleting a project, adding or changing a sub-project, archiving a project with active sub-projects, and reordering projects when others need a new position too. Dayline doesn't save unsupported changes. One that was already waiting to sync can still pause sync for your whole account. See [Fix sync problems](fix-sync.md).
