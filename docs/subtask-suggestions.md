# Suggest Subtasks

Issue [#46](https://github.com/OpenTodoApp/dayline-todo/issues/46). **Suggest Subtasks…** is under "Add subtask" in the task detail on iPhone, iPad and Mac. It turns a text into at most eight steps. The user edits them, picks some or all, and adds them as subtasks. It is offered wherever "Add subtask" is: on an open task the user may edit.

## The flow

1. **Text.** The sheet opens with a copy of the notes, or of the title when there are no notes. The user can edit the copy or keep only a selected passage, up to 2,000 characters. Switching between **Notes** and **Title** keeps what was typed in both. The task's own text never changes. Encrypted titles and notes are never offered.
2. **Suggest Steps** asks Apple's on-device model. **Split into Lines and Sentences** skips it. **Stop** goes back to the text, or to the listed steps after **Try Again**, and an answer that arrives later is dropped.
3. **Review.** Each step shows the words it comes from; tapping them marks them in the text. Steps can be edited, deselected and added by hand.
4. **Add** checks the task again and creates the selected subtasks after the existing ones.

Once the text is edited or steps are listed, a swipe or a tap outside no longer closes the sheet. **Cancel** always does, without asking, except while steps are being added.

## The order of the list

At the largest text size one sentence fills most of an iPhone's screen, so only what needs the user comes before the steps:

1. **Add** left something out: the reason. The list scrolls to it, and VoiceOver announces it.
2. The model failed: the message and **Try Again**, which replaces the steps once the model has others. If it is stopped or fails again, the steps stay with their edits and IDs. After an **Add** that left something out, **Try Again** is no longer shown, because it would replace the steps still to be added.
3. The steps.
4. Under the steps, why Apple Intelligence was not used. There is nothing to do about it in the sheet.

When the list appears, VoiceOver starts at the first step, or at the failure when there is **Try Again**.

## Where the steps come from

| Situation | Steps |
|---|---|
| Model available | The model's steps. One whose source words are not in the text is dropped, and so are repeats. |
| Apple Intelligence off, not ready, or no support for the device or language | The text's lines and sentences, with the reason |
| The model fails, refuses, or gives no usable step | The text's lines and sentences, with **Try Again** |
| Sample data (`--fixtures`, previews, tests) | Always the lines and sentences, so results don't depend on the device |

The split without a model is `SubtaskSteps.lineProposals(in:)`. It takes one step per line, without bullets, numbers and checkboxes. It leaves out checked-off lines, and headings when there is other text. A single paragraph, or a line longer than 200 characters, is split into sentences; English and German abbreviations and dates such as "3. Mai" don't end one.

## Privacy

Suggesting reads the text and the task's local subtasks. It writes nothing and makes no request. `OnDeviceSubtaskSteps.swift` uses `SystemLanguageModel` only, never Private Cloud Compute or a server, and gives the model no tools. The added subtasks sync like any others.

## Rules for adding

- **IDs.** A proposal gets its subtask ID and command ID once. They stay the same through edits and retries, so a repeated write can't add a step twice.
- **Steps.** A selected step is refused when it is empty, longer than 200 characters, looks like an encrypted value, or says the same as another selected step or an existing subtask, open or completed. Case, spacing and closing punctuation don't count; accents do.
- **The task.** Before writing, the stored task is read again. A deleted or completed task, or a project that is now read-only or archived, stops everything. If the task moved to another project, the sheet says so and the user has to confirm again, because other people may see that project.
- **Undo.** One **Add** is one undo step. The toast names the first subtask and how many more: "Subtask added: Clear the bed (+2)".
- **Refused by the project.** When the write itself is refused for the project and nothing was stored, the sheet says the project is read-only and keeps the steps.
- **Partial failures.** Stored steps leave the list and stay undoable. The others stay in the sheet, and **Add** tries only those, with every check. That retry is an undo step of its own. The window's failure banner is not shown for them, because its Retry would skip the checks.

## Code

- `OpenTodoFeatures/TaskDetail/SubtaskSteps.swift`: splitting, source words and validation
- `OpenTodoFeatures/TaskDetail/SubtaskSuggestionsModel.swift`: the flow, checks and writes
- `App/Shared/SubtaskSuggestions/`: the model adapter, the sheet and `SubtaskSuggestions.xcstrings`
- Tests: `SubtaskStepsTests`, `SubtaskSuggestionsModelTests`, `SubtaskEntryGuardTests`, `SubtaskSuggestionsStringsTests` (package), and `SubtaskSuggestionsTests` and `SubtaskSuggestionsLayoutTests` (app)

## Limits

- The model's wording can change with a system update. Tests use fixed answers and never ask it.
- Steps get a title only, no dates, priorities or labels.
- The sheet keeps separate copies of **Notes** and **Title** as you switch between them. Only the selected copy is used to suggest steps. Both drafts are in memory only and belong to this sheet. They are discarded when it closes, when another task or account is opened, or when the app quits.
- **Change Text** gives up the listed steps, including edited ones and those a failed **Add** left.
- In an end-to-end encrypted session, Dayline refuses to create subtasks in shared projects. This applies to both **Add subtask** and **Suggest Subtasks**. The repository checks the parent chain before saving or queuing the new task because sharing approval does not yet cover parent relationships.
- The translations other than English and German have not been reviewed by native speakers.

## Encrypted accounts

The shared-project outbox does not support creating a subtask with a parent.
Dayline hides both ways to add a subtask in that case
(`TaskDetailModel.offersSubtaskEntry(under:)`), also when a task has no project of
its own and a task above it is in a shared one. The write transaction
checks the project's membership again, including inherited projects, so a change
during review cannot leave a blocked creation in the queue. The sheet first asks
to confirm the new project, then says that nothing was added and keeps the steps.
Personal projects and ordinary accounts retain subtask entry.

The detail reads the tasks above it whenever the task itself changes. If only a task
above it moves while the detail is open, both ways to add stay visible until then,
and the write is refused. A refused **Add subtask** without Retry keeps the typed
title as a draft. If a second title is already in the field, it stays there and the
first waits separately. Encrypted accounts keep these drafts only in the open session.
