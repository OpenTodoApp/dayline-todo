<!-- keywords: notification, alert, snooze, location, arrive, leave, place, badge, push, geofence, time sensitive, focus, encrypted account -->

# Get reminders

Dayline shows the reminders of your tasks as notifications. On iPhone it can also remind you at a place. Both are off until you turn them on.

## Reminders at a time

1. In the OpenTodo web app, add a reminder to the task or set your default reminders. In Dayline you can't add or change timed reminders by hand.
2. In Dayline, open **Settings** › **Notifications** and turn on **Reminders**.
3. Allow notifications when the system asks.

Once your default reminders have synced, Dayline adds the matching one when you create a task with a date or give a task its first date. There is one default for dates with a time and one for dates without. Reminders you've already set stay as they are.

Dayline schedules the reminders of the next seven days each time it syncs. From a notification you can complete the task or be reminded again later.

Snoozing changes only the alert. If **Move to Tomorrow** is available, confirming it changes the task’s due date and keeps its time.

Turn off **Show task titles** if others can see your screen. Notifications then say only that there is a reminder, and when the task is due. Notifications about shared tasks then say only “A shared task”.

## Reminders during a Focus

With **Time Sensitive Notifications**, reminders for a time you set can arrive right away, even during a Focus. You find the switch under **Settings** › **Notifications**. It's off by default, applies only to this device and can be changed only while **Reminders** is on.

- It covers reminders for a fixed time and reminders that depend on a due date with a time.
- If you choose **Snooze 10 Min** or **Snooze 1 Hour** for such a reminder, it stays time sensitive.
- **Tomorrow Morning**, reminders of tasks without a time, deadline reminders, reminders at a place and notifications about shared tasks always follow your Focus.

If these notifications are turned off for Dayline in the system settings, the switch has no effect.

## Reminders at a place

1. On your iPhone or iPad, open **Settings** › **Notifications** and turn on **On this device** under **Location Reminders**.
2. Allow location access and choose *Always*. With less, nothing can be watched while Dayline is closed.
3. Open a task, select the plus sign and choose **Where** to add the place.
4. Add a **Reminder** the same way and choose **When I arrive** or **When I leave**.

You can set up these reminders on the Mac as well. They go off on your iPhone.

## Reminders from several servers

If you use several servers, timed reminders and snoozes can come from all of them, not only from the selected one.

- The selected server syncs as usual. For reminders, Dayline syncs the others when you open it and when the system lets it refresh in the background, but not continuously. This can also send changes waiting there. It covers only accounts without encryption where you're still signed in.
- When you open a reminder, Dayline switches to its server. Unsaved work can prevent that, and an encrypted account has to be unlocked before the task opens. **Complete** and snoozing work without switching servers.
- The system keeps at most 64 scheduled notifications for Dayline. Reminders and snoozes from all servers share them. Later reminders are added when there's room.
- Notifications about shared tasks, reminders at a place and the number on the app icon come only from the selected server.

## Encrypted accounts

If your account uses end-to-end encryption, unlock it each time you start Dayline. You then get reminders, can snooze them and see the number on the app icon. Some things are different:

- Notifications never show a title, project, due date, comment or name, even if **Show task titles** is on. A reminder shows only its own time.
- Until you unlock the account, no new reminders are scheduled and the app icon shows no number. Reminders scheduled earlier can still arrive, even if you've completed the task on another device since. **Complete** in a notification changes nothing until you've unlocked the account.
- While another server is selected, your encrypted account stays locked. Reminders scheduled after an earlier unlock can still arrive, without task details. They can remain until you unlock the account again and Dayline has checked them.
- For tasks in shared projects, notifications have no **Complete** button, because Dayline asks you before it sends anything to the members. Complete these tasks in the app.
- You can change dates and deadlines in Dayline. The reminders that depend on them move along.
- Reminders at a place don't go off, even if a task has one. The system would otherwise store the coordinates of your places.

## The number on the app icon

Under **Settings** › **Notifications**, turn on **Today count on app icon**, or **Today count in the Dock** on the Mac. It counts the tasks in **Today**, including overdue ones.

No notification? See [Fix missing notifications](fix-notifications.md).
