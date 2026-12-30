<!-- keywords: capture, new task, inline, natural language, recognition, draft, hashtag, p1, create, ramble, voice, speech, microphone, several tasks -->

# Add tasks with Quick Add

Type a task the way you'd say it. Dayline finds the date, time, deadline, priority, repetition and project and shows them before you save.

## Start a task

- On iPhone, tap **Add Task** at the bottom of a list.
- On the Mac, press `⌘N`.
- In a project, choose **Add Task** below the tasks to type right there. See [Sections and adding in place](sections.md).

Where you start matters. In a project the task goes to that project. **Today** and **Upcoming** set the day. Everything else goes to the **Inbox**.

If you've added several servers and your current account isn't encrypted, a menu at the top of Quick Add shows the server and workspace for the task. Check it before you type. You can change it only while Quick Add is empty. If you choose another server, Dayline switches to it.

## Words Dayline understands

| What you want | What to type |
| --- | --- |
| A day | `tomorrow` |
| A day and time | `friday at 3pm` |
| A deadline | `by Friday` |
| A priority from 1 to 3 | `p1` |
| A project | `#Home` |
| A sub-project | `#Home/Garden` |
| A repetition | `every monday` |

A full example is `Water the plants every monday p3 #Garden`. English phrases and German ones such as `morgen um 9` always work, whatever language the app is in. If the app is in another language, Dayline on this device also recognises common days, times, deadlines and simple repetitions in that language. More complex patterns still need English or German.

You can put a part of the day beside a time if the two agree. `tomorrow morning at 8` means 8:00 tomorrow. Dayline doesn't read `tomorrow evening at 8` and leaves the words in the title, because `at 8` is 8 in the morning. Type `tomorrow evening at 8pm` instead. This works in English and German.

## Check before you save

Recognised words appear as chips. Remove a chip to keep its words as plain text. You can also pick the **Date**, **Priority** and project by hand. Press Return to save.

If a name fits several projects, Dayline says so and doesn't guess. Type more of the name.

With server recognition on, your server can know a project that isn't on this device yet, such as one you've just made in the web app. Dayline then keeps your text in Quick Add. Once the project has synced, type its name again or choose the project. The text also stays if the server doesn't answer and the name doesn't match exactly one project on this device. A number such as `#4711` is then saved as plain text. To save the name as plain text, choose **Inbox**.

> [!NOTE]
> When you add a task, Dayline reopens your unfinished draft, even after you quit and restart the app. Encrypted accounts keep new drafts in memory only. Those drafts are lost when the session ends, including when you quit Dayline.

Recognition can be turned off under **Settings** › **Quick Add** with **Recognise dates, priorities and #projects**. [What leaves your device](privacy.md) explains who reads the text. Server recognition sends text as you type to your server. Otherwise, text stays on this device until you save. You can also turn off only **Use server recognition**. Dayline then still recognises words on this device.

## Add several tasks with Ramble

Ramble finds several tasks in one spoken or typed note. Choose **Ramble** in Quick Add or, on the Mac, *File* › **New Task with Ramble…** (`⌥⌘N`). Quick Add then closes. What you typed there stays as a draft and isn't carried over.

1. Choose the language you'll speak, then **Start Recording**. The first time, the system asks whether Dayline may use the microphone. Nothing is recorded before you allow it. To write the note yourself, choose **Type Instead**.
2. Choose **Stop** when you've said everything. **Cancel Recording** drops the words of this recording and leaves the note as it was. The recording also stops when you switch to another app on the Mac or start a new recording in another window. The words so far are kept in the note. To continue, choose **Record More**.
3. Read the note and correct it by typing. Then choose **Find Tasks**.
4. Check the title, project, date and time of each task. Deselect the tasks you don't want.
5. Choose **Add** to save the selected tasks. Nothing is saved before that, and **Cancel** closes Ramble without adding any.

Your speech becomes text on this device. The recording is neither kept nor sent, and the microphone is on only while you record. The first recording in a language may have to wait until Apple's speech model has been downloaded. Apple Intelligence looks for the tasks on this device too. Where it isn't available, each line or sentence becomes a task.

Each task in the list shows the words it comes from. Select them to mark them in the note. They are underlined as well, so you don't have to rely on colour. VoiceOver moves to the list when it appears. For each task it says whether it's selected, its project and date, and the words it comes from.

## What Ramble can't do

- Apple Intelligence can miss a task or join two. Compare the list with the note before you add the tasks.
- In languages other than English and German, Ramble can miss dates and times. Set any missing ones in the list.
- Labels, priorities, deadlines, repetitions and entries such as `#Garden` aren't read. They stay in the title.
- A recording can last up to 5 minutes. A note can have up to 20,000 characters, and the list shows up to 30 tasks.
- The note is lost when you close Ramble. No draft is kept.
- Ramble isn't available in Quick Entry on the Mac, on Apple Watch or in the Shortcuts app.
