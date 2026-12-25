#if os(macOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The inspector: the selected task's details, "3 Tasks Selected" for several (issue
/// #194), or a hint to select one.
struct MacInspector: View {
    let lists: TaskLists
    let taskID: TaskID?
    let initialTask: TaskItem?
    /// How many tasks the list has selected; from 2 on, the inspector says so instead of
    /// showing one task.
    var selectedCount = 0
    var focus: FocusState<MacFocus?>.Binding
    /// Schedule › Pick Date…: counts up when the When popover should open.
    var whenRequest = 0
    /// Hears which task is shown, for the Task menu (audit F-1).
    var shownTasks: MacShownTasks?
    /// Shows another task here: a subtask that no list shows (issue #136).
    var onOpenTask: ((TaskID) -> Void)?

    var body: some View {
        Group {
            if selectedCount > 1 {
                ContentUnavailableView {
                    Label {
                        Text("\(selectedCount) Tasks Selected", tableName: "Selection")
                    } icon: {
                        Image(systemName: "checklist")
                            .accessibilityHidden(true)
                    }
                } description: {
                    Text(
                        "Choose an action in the Task menu or the context menu to apply it to all of them.",
                        tableName: "Selection")
                }
                .accessibilityIdentifier("inspector-multiple")
            } else if let taskID {
                MacTaskDetail(
                    lists: lists, taskID: taskID, initialTask: initialTask, focus: focus, whenRequest: whenRequest,
                    shownTasks: shownTasks, onOpenTask: onOpenTask
                )
                .id(taskID)
            } else {
                ContentUnavailableView {
                    Label {
                        Text("No Task Selected", tableName: "Mac")
                            .foregroundStyle(Color.primary)
                    } icon: {
                        Image(systemName: "sidebar.trailing")
                            .accessibilityHidden(true)
                    }
                } description: {
                    Text("Select a task to see its details.", tableName: "Mac")
                        .foregroundStyle(.secondaryTextOnFill)
                }
            }
        }
        .accessibilityIdentifier("inspector")
    }
}

/// One task's details, laid out as on iPhone (issue #318): "Project › Section" above the
/// title (``TaskDetailBreadcrumbMenu``), the title, completion and notes, then the chips
/// of what is set with a + chip for the rest (``TaskDetailChipRow``). When and Deadline
/// open popovers on the chips; Repeat (issue #312), Priority and Labels are menus; the
/// location's menu has **Edit Location…** (the Where editor in a sheet) and **Open in
/// Maps**. The location reminders follow in sections of their own, with "Fires on your
/// iPhone": the Mac adds and changes them, the iPhone watches them.
///
/// Every edit saves immediately and can be undone with ⌘Z (docs/design.md, "View and
/// edit details"): the title on Return or when it loses focus (Escape puts back the saved
/// title), the notes when they lose focus, everything else as soon as it changes. No Save
/// button, no hidden unsaved state. Selecting another task saves what was typed, except a
/// note draft that meets another version (issue #27): when another device changed the
/// note during editing, or the note became read-only, nothing is written over it; a
/// notice under the notes says so, and the draft waits for the user's choice, also when
/// the task is selected again (``NoteDraftNotice``).
///
/// A note that became a document in the OpenTodo web app (or is end-to-end encrypted) is
/// read-only; **Add to Note…** under a document queues text for its end (issue #321,
/// ``AddToNoteSheet``).
///
/// Teams (issue #159): the Assignee chip is a menu of the members (``TaskDetailChipRow``).
/// In a project the user may only view, a note says so and only the user's own location
/// reminders can change (owner decision Q6). **Comments** come last
/// (``TaskCommentsSection``).
struct MacTaskDetail: View {
    @State private var model: TaskDetailModel
    @State private var appends: NoteAppendsModel
    @State private var isAddingToNote = false
    @State private var isEditingWhere = false
    /// The Repeat menu's Custom… editor (issue #312).
    @State private var isEditingCustomRepeat = false
    @State private var reminderForm: LocationReminderFormRequest?
    /// The When chip's popover.
    @State private var isPickingWhen = false
    /// Both versions of a note that another device changed during editing (issue #27).
    @State private var isComparingNoteVersions = false
    /// The task Suggest Subtasks… was opened for (issue #46).
    @State private var suggestingSubtasks: TaskItem?
    var focus: FocusState<MacFocus?>.Binding
    let whenRequest: Int

    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    /// The author of new comments (issue #159).
    @Environment(\.commentAccountID) private var commentAccountID

    private let lists: TaskLists
    /// Hears which task is shown, for the Task menu (audit F-1).
    private let shownTasks: MacShownTasks?
    private let onOpenTask: ((TaskID) -> Void)?

    init(
        lists: TaskLists, taskID: TaskID, initialTask: TaskItem?, focus: FocusState<MacFocus?>.Binding,
        whenRequest: Int, shownTasks: MacShownTasks? = nil, onOpenTask: ((TaskID) -> Void)? = nil
    ) {
        self.lists = lists
        _model = State(initialValue: lists.detailModel(taskID, initialTask: initialTask))
        _appends = State(initialValue: lists.noteAppendsModel(taskID))
        self.focus = focus
        self.whenRequest = whenRequest
        self.shownTasks = shownTasks
        self.onOpenTask = onOpenTask
    }

    var body: some View {
        Group {
            switch model.phase {
            case .loading:
                ProgressView()
            case .missing:
                ContentUnavailableView {
                    Label {
                        Text("Task not available", tableName: "Mac")
                    } icon: {
                        Image(systemName: "questionmark.circle")
                            .accessibilityHidden(true)
                    }
                } description: {
                    // Its own key: the project list's text with the same English words is
                    // neuter in German ("Es wurde …"), a task is feminine ("Sie wurde …").
                    Text(
                        String(
                            localized: "Task Deleted Elsewhere",
                            defaultValue: "It may have been deleted on another device.", table: "Mac",
                            comment: "The inspector's description under \"Task not available\"."))
                }
            case .loaded:
                if let task = model.task {
                    form(task)
                }
            }
        }
        .task { await model.run() }
        #if DEBUG
        .fixtureNoteConflict(model, lists: lists)
        #endif
        .task(id: model.taskID) {
            // After a move into or out of a shared project the detail follows the copy
            // (issue #334): the note's appends are the copy's.
            if appends.taskID != model.taskID { appends = lists.noteAppendsModel(model.taskID) }
            await appends.run()
        }
        // Opening the task removes its snoozed reminder notification (issue #336).
        .task(id: model.taskID) { await AppReminders.shared.responses.taskOpened(lists.ref(model.taskID)) }
        .onChange(of: whenRequest) { isPickingWhen = true }
        .onChange(of: focus.wrappedValue) { old, new in
            if old == .title, new != .title { Task { await model.commitTitle() } }
            if old == .notes, new != .notes { Task { await model.commitNotes() } }
            // Leaving the "Add subtask" field adds what was typed, as on the iPhone.
            if old == .subtask, new != .subtask { Task { await model.commitSubtask() } }
        }
        // The Task menu acts on the task shown here also where no list shows its row.
        .onChange(of: model.task, initial: true) { _, task in shownTasks?.inspected = task }
        .onDisappear {
            // Another task was selected while editing: save what was typed. Saving an
            // unchanged title or note does nothing.
            model.leave()
            shownTasks?.inspectorClosed(model.taskID)
        }
        .opensAppLinks(lists.appLinks)
    }

    /// The notes (issues #391 and #401): formatted when reading, the raw text in the
    /// field while it has the focus, the "Notes" field for a task without notes, and a
    /// placeholder for an end-to-end encrypted note (``TaskDetailNotesMode``).
    ///
    /// The field stays in place under the formatted notes, collapsed and unseen, so a
    /// double-click on the notes, or Tab, can give it the focus; having the focus is what
    /// makes it the editor. Escape, or a click elsewhere, shows the formatted notes again.
    @ViewBuilder
    private func notes(_ task: TaskItem) -> some View {
        let mode = TaskDetailNotesMode(
            task: task, draft: model.notesDraft, isEditing: focus.wrappedValue == .notes,
            isReadOnly: model.isReadOnly)
        if mode == .encrypted {
            EncryptedValueLabel(.notes)
                .accessibilityIdentifier("task-notes-encrypted")
        } else {
            let isFormatted = mode.isFormatted
            let canEdit = mode.canEdit
            ZStack(alignment: .topLeading) {
                // The insertion point stays put when the stored note changes while it is
                // edited, as in the title.
                SelectionKeepingTextField(
                    text: $model.notesDraft,
                    // Notes are primary text and the empty field's prompt is secondary, so
                    // neither reads as the other (audit H-2).
                    prompt: Text("Notes", tableName: "Mac").foregroundStyle(.secondaryText)
                ) {
                    Text("Notes", tableName: "Mac")
                }
                .labelsHidden()
                .lineLimit(3...)
                .focused(focus, equals: .notes)
                .onExitCommand { focus.wrappedValue = .list }
                .disabled(!canEdit)
                .accessibilityIdentifier("task-notes-field")
                // Collapsed under the formatted notes: no height, not seen, not clicked
                // and not read, but still there to take the focus.
                .frame(maxHeight: isFormatted ? 0 : nil)
                .opacity(isFormatted ? 0 : 1)
                .allowsHitTesting(!isFormatted)
                .accessibilityHidden(isFormatted)

                if isFormatted {
                    FormattedNotes(NotesMarkdown(model.notesDraft))
                        .foregroundStyle(.primary)
                        .contentShape(Rectangle())
                        // A click on a link opens the link; a double-click anywhere else
                        // opens the raw text. Notes that can't be changed here stay as
                        // they are.
                        .onTapGesture(count: 2) {
                            if canEdit { focus.wrappedValue = .notes }
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityAction(named: Text(verbatim: FormattedNotes.editActionName(locale: locale))) {
                            if canEdit { focus.wrappedValue = .notes }
                        }
                        .accessibilityIdentifier("task-notes-formatted")
                }
            }
        }
    }

    private func form(_ task: TaskItem) -> some View {
        Form {
            if model.isReadOnly {
                // A project the user may only view (issue #159, owner decision Q6): the
                // fields are off, the location reminders stay the user's own.
                Section {
                    ViewerNote(isArchived: model.isInArchivedProject)
                }
            }

            Section {
                if let breadcrumb = model.breadcrumb(calendar: calendar) {
                    TaskDetailBreadcrumbMenu(
                        task: task, breadcrumb: breadcrumb, section: model.rows(calendar: calendar)?.section,
                        projectOptions: model.projectOptions, model: model)
                    // A viewer can't move the task (owner decision Q6).
                    .disabled(model.isReadOnly)
                }

                if task.isTitleEncrypted {
                    // An end-to-end encrypted title: a placeholder, never the stored value
                    // (issue #401). The draft is empty and nothing is saved.
                    EncryptedValueLabel(.title)
                        .font(.title3.weight(.semibold))
                        .accessibilityIdentifier("task-title-encrypted")
                } else {
                    TaskDetailTitleField(text: $model.titleDraft)
                        .focused(focus, equals: .title)
                        .onSubmit { focus.wrappedValue = .list }
                        .onChange(of: model.titleDraft) { _, text in
                            // A title is one line: a pasted line break ends editing and saves.
                            guard text.contains(where: \.isNewline) else { return }
                            model.titleDraft = text.filter { !$0.isNewline }
                            focus.wrappedValue = .list
                        }
                        .onExitCommand {
                            // Escape: put back the saved title and return to the list.
                            if let title = model.task?.editableTitle { model.titleDraft = title }
                            focus.wrappedValue = .list
                        }
                        .accessibilityIdentifier("task-title-field")
                        // As on iPhone: a title that can't be edited is not a field to type in.
                        .disabled(!task.canEditTitle || model.isReadOnly)
                }

                // A date or time typed into the title, offered for When (issue #350).
                TaskDetailWhenSuggestionChip(model: model)

                completionButton(task)
                    .disabled(model.isReadOnly)

                if task.syncState != .synced {
                    SyncStatusBadge(
                        state: task.syncState,
                        onRetry: { Task { await model.retrySync() } },
                        // Offered for "Change refused" only (issue #299).
                        onKeepServerVersion: { Task { await model.showRefusedChange(calendar: calendar) } })
                }

                notes(task)

                if model.origin != .absent {
                    TaskOriginRow(origin: model.origin)
                }

                // A draft that could not simply be saved (issue #27): another device changed
                // the note, or it became read-only. The user decides what happens to it.
                if model.noteConflict != nil || model.unsavedNoteDraft != nil {
                    NoteDraftNotice(model: model) { isComparingNoteVersions = true }
                }

                if task.serverFacts.hasNoteDocument, !task.areNotesEncrypted {
                    if let note = model.offlineNote {
                        OfflineNoteNotice(model: model, note: note)
                    }
                    NoteAppendsView(appends: appends.appends) { isAddingToNote = true }
                }

                if let chips = model.chips(calendar: calendar) {
                    TaskDetailChipRow(
                        task: task, chips: chips, model: model,
                        actions: TaskDetailChipActions(
                            customRepeat: { isEditingCustomRepeat = true },
                            location: { isEditingWhere = true }),
                        showsReminders: false,
                        isPickingWhen: $isPickingWhen)
                }
            } footer: {
                let created = task.createdAt.formatted(.dateTime.day().month(.abbreviated).year())
                Text("Created \(created)", tableName: "TaskDetail")
            }

            if let rows = model.rows(calendar: calendar) {
                LocationReminderSections(
                    reminders: rows.reminders,
                    actions: WhereActions(model: model),
                    form: $reminderForm,
                    onAddLocation: task.canEditLocation && !model.isReadOnly ? { isEditingWhere = true } : nil
                )
            }

            // The direct subtasks, open and completed, above the comments (issue #408):
            // the open subtasks of a completed task are reviewed here. An open task also
            // gets the "Add subtask" field, as in the iPhone's detail.
            let canAddChild = model.offersSubtaskEntry(under: AppIntegrationPrivacy.current)
            if !model.checklist.isEmpty || canAddChild {
                MacTaskSubtasks(
                    rows: model.checklist,
                    canChange: { model.canChange($0) },
                    onOpen: onOpenTask,
                    canAdd: canAddChild,
                    draft: $model.subtaskDraft,
                    focus: focus,
                    onToggle: { subtask in Task { await model.toggleSubtask(subtask) } },
                    onAdd: { Task { await model.commitSubtask() } },
                    onSuggest: { suggestingSubtasks = task }
                )
            }

            // The task's comments, read and written by every member, viewers included
            // (issue #159).
            TaskCommentsSection(
                lists: lists, taskID: task.id, accountID: commentAccountID ?? lists.team.team.me?.rawValue)
                // A copy that took the task's place (issue #334) has its own comments.
                .id(task.id)
        }
        .formStyle(.grouped)
        // The sheets hang on the whole form: one attached to a section inside it is not
        // reliably presented (issue #93).
        .sheet(isPresented: $isEditingWhere) {
            MacWhereSheet(model: model, isPresented: $isEditingWhere)
        }
        .sheet(item: $suggestingSubtasks) { task in
            SubtaskSuggestionsSheet(lists: lists, detail: model, task: task)
        }
        .sheet(isPresented: $isAddingToNote) {
            AddToNoteSheet(model: appends)
        }
        .sheet(isPresented: $isEditingCustomRepeat) {
            RepeatCustomEditor(initial: model.task?.serverFacts.recurrence) { rule in
                isEditingCustomRepeat = false
                Task { await model.setRepeat(rule, calendar: calendar) }
            } onCancel: {
                isEditingCustomRepeat = false
            }
        }
        .locationReminderForm(
            $reminderForm, placeName: model.rows(calendar: calendar)?.reminders.placeName,
            actions: WhereActions(model: model))
        .refusedChangeSheet(model)
        .noteDraftConflictSheet(model, isPresented: $isComparingNoteVersions)
    }

    private func completionButton(_ task: TaskItem) -> some View {
        // A skipped occurrence reads "Skipped" and offers Undo Skip (issue #417).
        let presentation = CompletionPresentation(
            isCompleted: task.isCompleted, isSkipped: task.isSkippedOccurrence, locale: locale)
        return Button {
            Task { await model.toggleCompletion() }
        } label: {
            Label {
                Text(verbatim: presentation.actionName)
            } icon: {
                Image(systemName: presentation.symbolName)
                    .foregroundStyle(
                        task.isCompleted && !presentation.isSkipped
                            ? AnyShapeStyle(.accentText) : AnyShapeStyle(.secondary))
            }
        }
        .accessibilityValue(presentation.statusText.map { Text(verbatim: $0) } ?? Text(verbatim: ""))
        .accessibilityIdentifier("task-completion-button")
    }
}

/// The task's direct subtasks as a checklist, as in the iPhone's detail (issue #408): the
/// circle completes or reopens a subtask, and a completed one stays, struck through.
/// VoiceOver reads each as its title, priority and state; activating it toggles it.
/// Under a completed task they are everything below it, as on the iPhone (issue #136).
///
/// Below them, on an open task, the "Add subtask" field: Return adds the subtask at the
/// end and keeps the field focused for the next one; leaving the field adds what was
/// typed; Escape drops it and returns to the list. Each added subtask is one undo step.
struct MacTaskSubtasks: View {
    let rows: [SubtaskChecklist.Row]
    /// Whether the user may complete or reopen a row's task (``TaskDetailModel/canChange(_:)``).
    let canChange: (TaskItem) -> Bool
    /// Opens a task that no list shows (``SubtaskChecklist/Row/isKept``); `nil` where nothing can.
    let onOpen: ((TaskID) -> Void)?
    /// Shows the "Add subtask" field.
    let canAdd: Bool
    @Binding var draft: String
    var focus: FocusState<MacFocus?>.Binding
    let onToggle: (TaskItem) -> Void
    let onAdd: () -> Void
    /// Suggest Subtasks… under the field (issue #46).
    let onSuggest: () -> Void

    @Environment(\.locale) private var locale

    var body: some View {
        Section {
            ForEach(rows) { row in
                let subtask = row.task
                let canToggle = canChange(subtask)
                let open = row.isKept ? onOpen : nil
                let presentation = CompletionPresentation(
                    isCompleted: subtask.isCompleted, priority: subtask.priority, locale: locale)
                HStack(alignment: .firstTextBaseline, spacing: CompletionButton.titleSpacing) {
                    CompletionButton(isCompleted: subtask.isCompleted, priority: subtask.priority) {
                        onToggle(subtask)
                    }
                    .disabled(!canToggle)
                    if let open {
                        // No list shows this task, so its row opens it (issue #136).
                        Button {
                            open(subtask.id)
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                                title(subtask)
                                Image(systemName: "chevron.forward")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.secondaryText)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    } else {
                        title(subtask)
                    }
                    // "P1" beside a circle that only its colour marks, with Differentiate
                    // Without Color, as in the iPhone's checklist.
                    PriorityCue(priority: subtask.priority, isCompleted: subtask.isCompleted)
                        .font(.subheadline)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: Self.spokenLabel(of: subtask, locale: locale)))
                .accessibilityValue(Text(verbatim: Self.spokenValue(of: subtask, locale: locale)))
                .accessibilityHint(canToggle ? Text(verbatim: presentation.actionName) : Text(verbatim: ""))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction {
                    if canToggle { onToggle(subtask) } else { open?(subtask.id) }
                }
                // The same under its name in VoiceOver's actions; the hint alone named it.
                .accessibilityAction(named: Text(verbatim: presentation.actionName)) {
                    if canToggle { onToggle(subtask) }
                }
                .accessibilityActions {
                    if let open {
                        Button {
                            open(subtask.id)
                        } label: {
                            Text("Open Task", tableName: "TaskDetail")
                        }
                    }
                }
                .accessibilityIdentifier("task-detail-subtask-\(subtask.id.rawValue)")
                .disabled(!canToggle && open == nil)
                .padding(.leading, CGFloat(min(row.depth, 6)) * 16)
            }
            if canAdd {
                addField
                SuggestSubtasksButton(action: onSuggest)
            }
        } header: {
            Text("Subtasks", tableName: "TaskDetail")
        }
    }

    private func title(_ subtask: TaskItem) -> some View {
        // An end-to-end encrypted title is the placeholder, never `enc:v1:…` (audit F-2).
        Text(taskTitle: subtask.title, locale: locale)
            .strikethrough(subtask.isCompleted)
            .foregroundStyle(subtask.isCompleted ? AnyShapeStyle(.secondaryText) : AnyShapeStyle(.primary))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// What VoiceOver reads for a subtask: its title, or "Encrypted title" for one that is
    /// end-to-end encrypted (``TaskTitlePresentation``).
    static func spokenLabel(of subtask: TaskItem, locale: Locale) -> String {
        TaskTitlePresentation.text(subtask.title, locale: locale)
    }

    /// What VoiceOver reads after the title: the priority, which the circle shows as a
    /// colour only, then the state ("Priority 1, Completed").
    static func spokenValue(of subtask: TaskItem, locale: Locale) -> String {
        [
            PriorityPresentation(priority: subtask.priority, locale: locale)?.accessibilityLabel,
            CompletionPresentation(isCompleted: subtask.isCompleted, locale: locale).statusText,
        ]
        .compactMap { $0 }.joined(separator: ", ")
    }

    /// A plus where the checklist has its circles, then the field.
    private var addField: some View {
        HStack(alignment: .firstTextBaseline, spacing: CompletionButton.titleSpacing) {
            Image(systemName: "plus")
                .font(.body.weight(.medium))
                .foregroundStyle(.tint)
                .frame(width: CompletionButton.circleSize)
                .accessibilityHidden(true)
            TextField(text: $draft, prompt: Text("Add subtask", tableName: "TaskDetail").foregroundColor(.readablePrompt)) {
                Text("Add subtask", tableName: "TaskDetail")
            }
            .labelsHidden()
            .focused(focus, equals: .subtask)
            .onSubmit {
                onAdd()
                // Stay in the field for the next subtask.
                focus.wrappedValue = .subtask
            }
            .onExitCommand {
                // Escape: drop what was typed and return to the list.
                draft = ""
                focus.wrappedValue = .list
            }
            .accessibilityHint(Text("Adds a subtask to the end of the checklist", tableName: "TaskDetail"))
            .accessibilityIdentifier("task-detail-add-subtask")
        }
    }
}

/// The Where editor in a sheet over the inspector: a choice saves and closes it,
/// **Cancel** closes it without a change.
private struct MacWhereSheet: View {
    let model: TaskDetailModel
    @Binding var isPresented: Bool

    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale

    var body: some View {
        NavigationStack {
            WhereEditor(
                current: model.rows(calendar: calendar)?.location ?? TaskDetailWhere.none,
                actions: WhereActions(model: model),
                language: WhereEditor.searchLanguage(locale),
                onFinish: { isPresented = false }
            )
            .formStyle(.grouped)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        isPresented = false
                    } label: {
                        Text("Cancel", tableName: "TaskDetail")
                    }
                }
            }
        }
        .frame(minWidth: 400, minHeight: 460)
    }
}
#endif
