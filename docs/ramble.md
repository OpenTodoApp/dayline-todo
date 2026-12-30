# Ramble

Issue [#11](https://github.com/OpenTodoApp/dayline-todo/issues/11). Ramble turns one spoken or typed note into several tasks on iPhone, iPad and Mac. The user corrects the note, edits the tasks found in it, picks some or all, and adds them. Everything until **Add** happens on the device.

It opens from the **Ramble** chip in Quick Add and, on the Mac, from **File › New Task with Ramble…** (⌥⌘N). Quick Add closes first; what was typed there is not carried over.

## The flow

1. **Start.** The sheet says what Ramble does, that speech becomes text on this device, that the recording is not kept or sent, and that Dayline asks before it uses the microphone. Nothing has been asked or recorded yet. The user picks the spoken language and taps **Start Recording** or **Type Instead**. On a device that can't transcribe, the sheet opens at the note.
2. **Permission and speech model.** The system's microphone question comes only after **Start Recording**. If Apple's speech model for the language is missing, it is downloaded then; the start page says so before the tap.
3. **Recording.** The words appear as they are heard, with the elapsed time. **Stop** and **Cancel Recording** stay below the text however long it gets. Stop keeps the words. Cancel Recording drops them and leaves the note as it was.
4. **Note.** The transcript is editable. **Record More** adds a line. **Find Tasks** asks Apple's on-device model; **Split into Lines and Sentences** skips it. **Stop** goes back to the note, and an answer that arrives later is dropped.
5. **Review.** Each task shows its project and date and the words it comes from; tapping those marks them in the note. Title, project, date, time and time zone can be changed, tasks deselected, and own ones added.
6. **Add** checks the account, the workspace and the projects again, then creates the selected tasks.

Once there is a note or a list, a swipe no longer closes the sheet and **Cancel** asks before it discards. A recording stops, keeping its words, when the app goes to the background, when Cancel asks, when a call or another microphone interrupts it, and after five minutes.

On Mac, switching to another app, switching users, putting the Mac or display to sleep, or losing access to protected data also stops recording. Use **Record More** to continue. If permission or a speech model arrives while another app is active, recording waits until Dayline is in front.

Only one window can record at a time. Starting in another window stops the first recording and keeps the words in that window. If the previous microphone session takes more than ten seconds to stop, the new recording does not start. Changing accounts stops recording before the switch.

## Where the tasks come from

| Situation | Tasks |
|---|---|
| Model available | The model's tasks. One whose source words are not in the note is left out, and the list says how many were. |
| Apple Intelligence off, not ready, or no support for the device or language | The note's lines and sentences, with the reason |
| Note longer than 4,500 characters | The same, with the reason; the model isn't asked |
| The model fails, refuses, takes longer than 45 seconds or gives no usable task | The same, with **Try Again** |
| Sample data (`--fixtures`, previews, tests) | Always the lines and sentences, typed only |

**Try Again** keeps the listed tasks, with their edits and IDs, until the model has others. If it is stopped or fails again, they stay.

**The model** gets the note and the names of projects that share a word with it. It returns a title, a project name and the words of the note it used. The prompt follows the `inline-span` variant of `Spikes/RambleFM`: names inline, source words copied, no tools, no example words. Dayline accepts a proposed project only when its full name identifies one project and appears in the task’s own words or in a heading for that list. For example, “Projekt Garten: Samen kaufen, Rasen mähen” lets the model propose Garten for both tasks. A sentence boundary, a new line or another project ends the heading's scope. A mention in a different task is insufficient.

**Without a model** the note is split by `SubtaskSteps`, as in [Suggest Subtasks](subtask-suggestions.md), but into every sentence. "And"/"und" splits a sentence only when both parts name an action and a day of their own. A project is set only next to the word "project" or "Projekt". The same note always gives the same list.

**Dates** never come from the model. The device reads them from each task's source words with Quick Add's grammar (`LocalDuePhrase`), in English and German. After a correction ("Tuesday, no wait, Thursday"; "Dienstag, nein, Donnerstag") the later words count. Words that name several dates set none.

## Privacy

- **Audio** goes from the microphone into Apple's `SpeechTranscriber`, which runs on the device. It is never written to a file or logged. `SFSpeechRecognizer`, which may use a server, is not used.
- **The note** is only in memory, until the sheet closes. It is not stored, logged or sent, and it is lost when the app quits.
- **The model** is `SystemLanguageModel` on the device, never Private Cloud Compute or a server.
- **Network.** Ramble's only request before **Add** is the system's download of Apple's speech model. The added tasks sync like any others.
- **Permission.** `NSMicrophoneUsageDescription` is in `Config/OpenTodo-Info.plist` and `InfoPlist.xcstrings`; the sandboxed Mac app gets audio input from `ENABLE_RESOURCE_ACCESS_AUDIO_INPUT` in `project.yml`. If access was denied, the sheet says so, links to Settings and offers typing.

## Rules for adding

- **IDs.** A task gets its task ID and command ID once. They stay the same through edits and retries, so a repeated write can't create it twice.
- **Tasks.** A selected task blocks **Add** when its title is empty, too long or looks like an encrypted value, when its project can't be used, or when another selected task has the same title, project and date.
- **Account.** The open account is checked before anything is written and again with each task. Once another one is open, or the sheet is gone, nothing more is written.
- **Workspace.** If this device shows another workspace now, or the account left the one shown, nothing is written. **Use Current Workspace** moves the tasks there; a project that isn't in it gives way to the Inbox, and the user confirms again.
- **Projects** are read again. When one was deleted, archived or became read-only, nothing is written and its tasks are marked.
- **Undo.** One **Add** is one undo step: "Added: Buy milk (+2)".
- **Partial failures.** Stored tasks leave the list and stay undoable. The others stay with their IDs, and **Add** tries only those, with every check. The window's failure banner is not shown for them, because its Retry would skip the checks.
- **Unclear results.** If a write fails and the local copy can't be read afterwards, those tasks are locked. The next **Add** first finds out which are stored.
- After a partial save the note can't be read again, because that would propose the stored tasks a second time.

## Code

- `OpenTodoFeatures/Ramble/RambleProposals.swift`: splitting, source words, dates, projects and validation
- `OpenTodoFeatures/Ramble/RambleServices.swift`: what the app provides (speech, model) and the time limit
- `OpenTodoFeatures/Ramble/RambleModel.swift`: the flow, checks and writes
- `App/Shared/Ramble/`: the speech and model adapters, the sheet and `Ramble.xcstrings`

## Tests

| Tests | Cover |
|---|---|
| `RambleProposalsTests` | English and German notes, corrections, source words, projects, limits, validation |
| `RambleAudioPrivacyTests` | Switching accounts and windows, late microphone shutdown and a second recording |
| `RambleMicrophoneTests` | Closing the sheet and, on Mac, losing focus, sleep and session changes using simulated notifications |
| `RambleRecordingTests` | Permission asked and denied, Stop, Cancel at every stage, background, interruption, missing speech model, time limits |
| `RambleModelTests` | No model, bad answers, timeout, Stop, Try Again, subset and edits, partial and unclear saves, changed account, workspace and project |
| `RambleStringsTests` | The catalog holds exactly the texts the code uses |
| `QuickAddTests/testRambleReviewsAndAddsTasksFromTypedNote` (UI, iPhone) | From the chip through a typed English note to the chosen task. |
| `QuickAddTests/testRambleAddsOnlyTheCorrectedTaskInGerman` (UI, iPhone) | Recognize tomorrow, correct a title and check that only the selected task appears in Upcoming. |
| `QuickAddTests/testRambleCancelAddsNothingInGerman` (UI, iPhone) | Cancel a German review, discard the note and verify that neither task appears and there is nothing to undo. |
| `ReleaseBuildTests` (UI) | The chip is in Release builds |
| `ScreenSnapshotTests.rambleConfirmation(_:)` | The review list in light and dark, English and German |

They use a fake microphone and fixed answers, and never ask the real model.

To check on a device, because no test can: the microphone question, recording in English and German, the first download of a speech model, a call during a recording, another microphone, cancelling and restarting immediately on Bluetooth, locking the Mac with Control-Command-Q, VoiceOver while recording, and the model's tasks for real notes.

## Limits

- One recording is at most 5 minutes, a note 20,000 characters, a list 30 tasks. The model is asked for at most 12. The limits for the model's note (4,500 characters), answer (1,500 tokens) and time are estimates from the spike, not measurements of this code.
- The model's wording can change with a system update. It can also miss a task or join two; the note stays visible for that reason.
- Dates are read in English and German only. In other languages the user sets them.
- Labels, priorities, deadlines, repeats and `#project` in a note are not read. They stay in the title.
- The transcription is only as good as Apple's model for the language. The languages offered are the system's.
- A note that isn't added is lost with the sheet. There is no draft.
- **Change Note** gives up the listed tasks and their edits.
- Ramble is not in the Mac's Quick Entry panel, on the Watch, or in Shortcuts.
- In an encrypted account, the sharing question belongs above the open sheet. The sheet identifies the window it covers so that the window cannot claim the question on reactivation. Check the return from the background on a device with Ramble still open.

## Different from the first plan

`docs/design.md` (flows 2 and 5) describes Ramble before it was built. It differs in these points:

- Dates are read on the device, not with the server's quick-add rules, so no words are sent before **Add** and it works offline.
- Ramble is offered on every device, because typing and the line split need no Apple Intelligence. The plan hid it there.
- Tasks appear together when the model is done, not one by one.
- Tasks have a title, project and date, but no labels or priority.
- There is no **Start Ramble** shortcut.
