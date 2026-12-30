#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI
import UIKit

/// The detail of one task, as a document (WP-37, issue #66; docs/ux-concept.md §3.2
/// "Task detail"; issue #318): "Project › Section" above the title
/// (``TaskDetailBreadcrumbMenu``), the title with its completion circle and the notes,
/// then the chips of what is set with a + chip for the rest (``TaskDetailChipRow``: When,
/// Deadline, Repeat, Priority, Assignee, Labels, Where and Reminder), then the subtasks as
/// a checklist with "Add subtask". The Assignee chip (issue #159) pushes the member picker
/// (``TaskDetailAssigneeList``). In a project the user may only view, a note says so and
/// only the user's own reminders can change (owner decision Q6).
///
/// Every edit saves immediately and offers undo (docs/design.md "View and edit
/// details"): title and notes when the field loses focus or Return is pressed; a new
/// subtask on Return (the field stays open for the next one) or when the field loses
/// focus; When, deadline, priority, project, section, labels, location, location
/// reminders and completion as soon as they change. There is no Save button and no
/// hidden unsaved state. Undo is in the toolbar, with what it undoes as
/// the subtitle (the shell's `DetailUndo`), because the bottom accessory is off on a
/// pushed detail. Text still in a field when the app goes to the background is saved too,
/// except a subtask or comment being written, which is kept on the device
/// (``TaskEditDraftStore``).
///
/// The one thing not saved on its own is a note draft that meets another version (issue
/// #27): when another device changed the note during editing, or the note became
/// read-only, a notice under the notes says so and the user chooses (``NoteDraftNotice``).
///
/// **Comments** (issue #159) follow the subtasks: the threads and a field for a new comment
/// (``TaskCommentsSection``).
///
/// **Delete** (issue #148) is the last row: it deletes the task with its subtree, without
/// confirmation, closes the screen, and the list's accessory offers Undo ("Deleted: …").
/// It is not offered for a task this client cannot delete (an occurrence record).
///
/// The When chip opens the When picker (WP-37b) as a sheet, and the choice is applied
/// through the screen's model, so a task that the choice takes out of every list (Someday)
/// still shows its new plan here. The window presents the detail's sheets, not this screen
/// (``TaskDetailContinuity``): a window that changes its layout replaces the screen, and the
/// sheet stays open (audit E-2). Where and the location reminders are pushed.
///
/// A note that became a document in the OpenTodo web app is read-only here; **Add to
/// Note…** under it queues text for its end (issue #321, ``AddToNoteSheet``).
///
/// The view stays in App/iOS/ (not App/iOS/TaskDetail/) while PR #122 changes this
/// file; its parts are in App/iOS/TaskDetail/.
struct TaskDetailScreen: View {
    @State private var model: TaskDetailModel
    /// Text added to a note document (issue #321).
    @State private var appends: NoteAppendsModel
    /// The sheet of a screen outside the shell (a preview). In the shell and in a task's own
    /// window the window presents it (``TaskDetailContinuity``), so it outlasts a change of
    /// layout (audit E-2).
    @State private var ownSheet: TaskDetailSheet?
    /// The Where editor, the location reminders or the member picker, pushed from their
    /// chips.
    @State private var pushed: Pushed?
    /// The form's width, for its readable width on wide layouts (design review D-7).
    @State private var formWidth: CGFloat = 0
    @FocusState private var focusedField: Field?
    /// The formatted notes were tapped: the field replaces them and takes the focus.
    @State private var opensNotes = false

    @Environment(\.calendar) private var calendar
    @Environment(\.dismiss) private var dismiss
    /// Closes the detail in the inspector or in its own window; `nil` on a navigation stack.
    @Environment(\.closeTaskDetail) private var closeDetail
    /// Opens a subtask that no list shows (issue #136); `nil` outside the shell.
    @Environment(\.openTaskDetail) private var openTaskDetail
    @Environment(\.scenePhase) private var scenePhase
    /// The author of new comments (issue #159).
    @Environment(\.commentAccountID) private var commentAccountID
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale

    /// The text being edited. Internal, not private: the checklist's "Add subtask" field
    /// (``TaskDetailSubtasks``) takes part in the same focus.
    enum Field: Hashable {
        case title
        case notes
        case subtask
    }

    private let lists: TaskLists
    private let openedID: TaskID
    /// Keeps the model and the edited field while the layout changes; `nil` outside the shell.
    private let continuity: TaskDetailContinuity?

    /// What a chip pushes.
    enum Pushed: Hashable {
        case location
        case reminders
        /// The member picker (issue #159).
        case assignee
    }

    init(lists: TaskLists, taskID: TaskID, initialTask: TaskItem?, continuity: TaskDetailContinuity? = nil) {
        self.lists = lists
        self.continuity = continuity
        openedID = taskID
        let make = { lists.detailModel(taskID, initialTask: initialTask) }
        _model = State(initialValue: continuity?.model(for: taskID, make: make) ?? make())
        _appends = State(initialValue: lists.noteAppendsModel(taskID))
    }

    var body: some View {
        Group {
            switch model.phase {
            case .loading:
                ProgressView()
            case .missing:
                ContentUnavailableView {
                    Label {
                        Text("Task not available")
                    } icon: {
                        Image(systemName: "questionmark.circle")
                    }
                } description: {
                    Text("It may have been deleted on another device.")
                }
            case .loaded:
                if let task = model.task {
                    form(task)
                }
            }
        }
        .navigationTitle(Text("Task"))
        .navigationBarTitleDisplayMode(.inline)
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
        .onChange(of: focusedField) { old, new in
            continuity?.edited(new)
            commit(old)
            // Return or Escape: the list beside the detail takes the keyboard back. A field
            // that took the keyboard instead keeps it (``SelectableTaskList``).
            if old == .title, new == nil { continuity?.returnKeyboardToList() }
        }
        .onAppear { continuity?.opened(openedID, model: model) }
        // Edit Title, and the field that was edited before the window changed its layout.
        .onChange(of: continuity?.requestedField, initial: true) { editRequestedField() }
        .onDisappear {
            commit(focusedField)
        }
        .onChange(of: scenePhase) { _, phase in
            // This window only: on iPad another one can stay in front.
            if phase == .background { model.enterBackground() }
        }
        .sheet(item: $ownSheet) { sheet in
            TaskDetailSheetContent(sheet: sheet, model: model, lists: lists) { ownSheet = nil }
        }
        // As the window does with its sheets (``TaskDetailContinuity/present(_:)``).
        .onChange(of: ownSheet) { closed, _ in closed?.closed(in: model) }
        .onChange(of: ownSheet?.isSettled(in: model) == true) { _, isSettled in
            if isSettled { ownSheet = nil }
        }
        // The menu bar's commands are dimmed under it (audit E-1).
        .coversWindow(while: ownSheet != nil)
        .opensAppLinks(lists.appLinks)
    }

    /// Opens `sheet` (``TaskDetailSheetContent``), or closes the open one with `nil`.
    private func show(_ sheet: TaskDetailSheet?) {
        if let continuity { continuity.present(sheet) } else { ownSheet = sheet }
    }

    /// The widest the form gets (about 70 characters of body text, design review D-7).
    static let readableWidth: CGFloat = 672

    /// The side margins that keep the form at ``readableWidth``; `nil` (the system's
    /// margins) where the screen is narrower.
    private var readableMargin: CGFloat? {
        let margin = (formWidth - Self.readableWidth) / 2
        return margin > 20 ? margin : nil
    }

    /// Whether the completion circle sits above the title instead of beside it.
    private var isTitleStacked: Bool { dynamicTypeSize.isAccessibilitySize }

    /// Whether the screen draws the notes field's prompt instead of the field (issue #407).
    /// The field draws its prompt at the system's text size whatever `dynamicTypeSize(_:)`
    /// says around it, so the limit for the empty field never held: at AX5 "Notes" stood
    /// as large as typed notes. At the standard sizes there is nothing to limit, and the
    /// field keeps its own prompt.
    private var drawsNotesPrompt: Bool { dynamicTypeSize.isAccessibilitySize }

    private var titleLayout: AnyLayout {
        isTitleStacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: CompletionButton.titleSpacing))
    }

    private func form(_ task: TaskItem) -> some View {
        Form {
            WriteFailureSection()

            // A task in a project the user may only view (issue #159, owner decision Q6):
            // nothing but the user's own reminders can be changed.
            if model.isReadOnly {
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

                // At accessibility text sizes the circle sits above the title, which then
                // has the row's whole width for its words (issue #268).
                titleLayout {
                    CompletionButton(
                        isCompleted: task.isCompleted, isSkipped: task.isSkippedOccurrence, priority: task.priority
                    ) {
                        Task { await model.toggleCompletion() }
                    }
                    .disabled(model.isReadOnly)
                    .accessibilityIdentifier("task-completion-button")

                    if task.isTitleEncrypted {
                        // An end-to-end encrypted title: a placeholder, never the stored
                        // value (issue #401). The draft is empty and nothing is saved.
                        EncryptedValueLabel(.title)
                            .font(.title3.weight(.semibold))
                            .accessibilityIdentifier("task-title-encrypted")
                    } else {
                        TaskDetailTitleField(
                            text: $model.titleDraft, isFocused: focusedField == .title,
                            onFocusChange: { editing in
                                if editing {
                                    focusedField = .title
                                } else if focusedField == .title {
                                    focusedField = nil
                                }
                            },
                            onEscape: cancelTitle)
                        .focused($focusedField, equals: .title)
                        .onChange(of: model.titleDraft) { _, text in
                            // A title is one line: Return ends editing and saves.
                            guard text.contains(where: \.isNewline) else { return }
                            model.titleDraft = text.filter { !$0.isNewline }
                            focusedField = nil
                        }
                        .disabled(!task.canEditTitle || model.isReadOnly)
                    }
                }

                // A date or time typed into the title, offered for When (issue #350).
                TaskDetailWhenSuggestionChip(model: model)
                    .padding(.leading, isTitleStacked ? 0 : CompletionButton.titleInset)

                notes(task)

                if model.origin != .absent {
                    TaskOriginRow(origin: model.origin)
                        .padding(.leading, isTitleStacked ? 0 : CompletionButton.titleInset)
                }

                // A draft that could not simply be saved (issue #27): another device changed
                // the note, or it became read-only. The user decides what happens to it.
                if model.noteConflict != nil || model.unsavedNoteDraft != nil {
                    NoteDraftNotice(model: model) { show(.noteConflict) }
                        .padding(.leading, isTitleStacked ? 0 : CompletionButton.titleInset)
                }

                if task.serverFacts.hasNoteDocument, !task.areNotesEncrypted {
                    if let note = model.offlineNote {
                        OfflineNoteNotice(model: model, note: note)
                            .padding(.leading, isTitleStacked ? 0 : CompletionButton.titleInset)
                    }
                    NoteAppendsView(appends: appends.appends) { show(.addToNote) }
                        .padding(.leading, isTitleStacked ? 0 : CompletionButton.titleInset)
                }

                if task.syncState != .synced {
                    SyncStatusBadge(
                        state: task.syncState,
                        onRetry: { Task { await model.retrySync() } },
                        // Offered for "Change refused" only (issue #299).
                        onKeepServerVersion: {
                            Task {
                                await model.showRefusedChange(calendar: calendar)
                                if model.refusedChange != nil { show(.refusedChange) }
                            }
                        })
                }

                if let chips = model.chips(calendar: calendar) {
                    TaskDetailChipRow(
                        task: task, chips: chips, model: model,
                        actions: TaskDetailChipActions(
                            when: { show(.when) },
                            deadline: { show(.deadline) },
                            customRepeat: { show(.customRepeat) },
                            location: { pushed = .location },
                            reminders: { pushed = .reminders },
                            assignee: { pushed = .assignee }))
                }
            } footer: {
                let created = task.createdAt.formatted(.dateTime.day().month(.abbreviated).year())
                Text("Created \(created)", tableName: "TaskDetail")
            }
            .listRowSeparator(.hidden)

            let canAddChild = model.offersSubtaskEntry(under: AppIntegrationPrivacy.inApp)
            if !model.checklist.isEmpty || canAddChild {
                TaskDetailSubtasks(
                    rows: model.checklist,
                    canChange: { model.canChange($0) },
                    onOpen: openTaskDetail.map { action in { action($0) } },
                    canAdd: canAddChild,
                    draft: $model.subtaskDraft,
                    focusedField: $focusedField,
                    onToggle: { subtask in Task { await model.toggleSubtask(subtask) } },
                    onAdd: { Task { await model.commitSubtask() } },
                    onSuggest: { show(.subtaskSuggestions) }
                )
            }

            // The task's comments, read and written by every member, viewers included
            // (issue #159).
            TaskCommentsSection(
                lists: lists, taskID: task.id, accountID: commentAccountID ?? lists.team.team.me?.rawValue)
                // A copy that took the task's place (issue #334) has its own comments.
                .id(task.id)

            if task.canActOnOccurrence, !model.isReadOnly {
                // A repeating task: skip today's occurrence without completing it (#221).
                Section {
                    Button {
                        Task { await model.skipOccurrence() }
                    } label: {
                        Label {
                            Text("Skip Occurrence")
                        } icon: {
                            Image(systemName: "forward.end")
                        }
                    }
                    .accessibilityIdentifier("task-skip-button")
                }
            }

            if task.canDelete, !model.isReadOnly {
                Section {
                    Button(role: .destructive) {
                        delete()
                    } label: {
                        Label {
                            Text("Delete", tableName: "TaskTrees")
                        } icon: {
                            Image(systemName: "trash")
                                .foregroundStyle(.red)
                        }
                    }
                    .accessibilityIdentifier("task-delete-button")
                }
            }
        }
        .listSectionSpacing(.compact)
        // On a wide layout (the open iPhone Duo) the form keeps a readable width, centred,
        // instead of spreading values across 950 pt (design review D-7).
        .contentMargins(.horizontal, readableMargin, for: .scrollContent)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            formWidth = width
        }
        .navigationDestination(item: $pushed) { destination in
            switch destination {
            case .location: TaskDetailWhereScreen(model: model)
            case .reminders: TaskDetailRemindersScreen(model: model)
            case .assignee: TaskDetailAssigneeList(model: model)
            }
        }
        // A keyboard ToolbarItem creates an invalid frame in SwiftUI's InputAccessoryBar
        // on iOS 26.1, even if installed only on focus. Let the keyboard safe area place
        // Done above the keyboard and reserve its space in the form.
        .safeAreaBar(edge: .bottom, alignment: .trailing, spacing: 0) {
            if focusedField != nil {
                Button {
                    focusedField = nil
                } label: {
                    Label {
                        Text("Done")
                    } icon: {
                        Image(systemName: "keyboard.chevron.compact.down")
                    }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.large)
                .accessibilityIdentifier("task-detail-end-editing")
                .padding(.horizontal)
                .padding(.vertical, 4)
            }
        }
    }

    /// The notes (issues #391 and #401): formatted when reading, the raw text in the
    /// field while it has the focus, the "Notes" field for a task without notes, and a
    /// placeholder for an end-to-end encrypted note (``TaskDetailNotesMode``).
    ///
    /// A tap on the formatted notes puts the field in their place and gives it the focus;
    /// once the focus leaves it, the formatted notes return. While reading, the field is
    /// not there at all, so VoiceOver and UI tests never meet the raw text.
    @ViewBuilder
    private func notes(_ task: TaskItem) -> some View {
        let mode = TaskDetailNotesMode(
            task: task, draft: model.notesDraft, isEditing: focusedField == .notes, isReadOnly: model.isReadOnly)
        let inset: CGFloat = isTitleStacked ? 0 : CompletionButton.titleInset
        if mode == .encrypted {
            EncryptedValueLabel(.notes)
                .padding(.leading, inset)
                .accessibilityIdentifier("task-notes-encrypted")
        } else {
            // A tap on the formatted notes asks for the field (`opensNotes`); it takes the
            // focus as it appears, and the formatted notes return once it loses it.
            let isFormatted = mode.isFormatted && !opensNotes
            let canEdit = mode.canEdit
            Group {
                if isFormatted {
                    // Notes are primary text and the empty field's prompt is secondary, so
                    // neither reads as the other (audit H-2).
                    FormattedNotes(NotesMarkdown(model.notesDraft))
                        .foregroundStyle(.primary)
                        .contentShape(Rectangle())
                        // A tap on a link opens the link; a tap anywhere else opens the
                        // raw text. Notes that can't be changed here stay as they are.
                        .onTapGesture {
                            if canEdit { opensNotes = true }
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityAction(named: Text(verbatim: FormattedNotes.editActionName(locale: locale))) {
                            if canEdit { opensNotes = true }
                        }
                        .accessibilityIdentifier("task-notes-formatted")
                } else {
                    // The insertion point stays put when the stored note changes while it is
                    // edited, as in the title (issue #49).
                    TaskDetailNotesField(
                        text: $model.notesDraft,
                        // At the accessibility text sizes the screen draws the prompt itself
                        // (``TaskDetailNotesPrompt``), so the field has none of its own there.
                        prompt: drawsNotesPrompt ? Text(verbatim: "") : Text("Notes").foregroundStyle(.secondaryText)
                    )
                    .lineLimit(1...)
                    .focused($focusedField, equals: .notes)
                    // The empty field's placeholder stops at the largest standard text size, so
                    // at AX5 it doesn't stand as large as the title (design review D-8); notes
                    // being typed use the reader's size.
                    .overlay(alignment: .leading) {
                        if drawsNotesPrompt, model.notesDraft.isEmpty {
                            TaskDetailNotesPrompt(isCapped: focusedField != .notes)
                        }
                    }
                    .disabled(!canEdit)
                    .accessibilityIdentifier("task-notes-field")
                    .onAppear {
                        if opensNotes { focusedField = .notes }
                    }
                }
            }
            .onChange(of: focusedField) { old, new in
                if old == .notes, new != .notes { opensNotes = false }
            }
            .padding(.leading, inset)
        }
    }

    /// Escape in the title puts back the saved title and ends editing, as on the Mac (audit
    /// E-4).
    private func cancelTitle() {
        if let title = model.task?.editableTitle { model.titleDraft = title }
        focusedField = nil
    }

    /// Deletes the task with its subtree and goes back to the list, where Undo is offered.
    private func delete() {
        // A title or note being edited is saved first (the model waits for it).
        commit(focusedField)
        focusedField = nil
        Task {
            guard await model.delete() else { return }
            if let closeDetail { closeDetail() } else { dismiss() }
        }
    }

    private func editRequestedField() {
        // Another tab can keep its own detail; only the open one answers.
        guard let continuity, continuity.requestedField != nil, continuity.model === model else { return }
        Task {
            // The field has to be on screen before it can take the keyboard.
            await Task.yield()
            guard let field = continuity.takeRequestedField() else { return }
            if field == .notes { opensNotes = true }
            focusedField = field
        }
    }

    private func commit(_ field: Field?) {
        switch field {
        case .title: Task { await model.commitTitle() }
        case .notes: Task { await model.commitNotes() }
        case nil: break
        case .subtask: Task { await model.commitSubtask() }
        }
    }
}

/// "Notes" over the empty notes field at the accessibility text sizes (issue #407), in
/// the body font of a fixed size: the largest standard size while the field is not being
/// edited, the reader's size once it is, where the first typed line takes its place. In
/// secondary text, as the field's own prompt (audit H-2). Decorative: VoiceOver reads the
/// field's own label.
private struct TaskDetailNotesPrompt: View {
    /// Stop at the largest standard text size.
    let isCapped: Bool

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Text("Notes")
            .font(.system(size: pointSize))
            .foregroundStyle(isEnabled ? AnyShapeStyle(.secondaryText) : AnyShapeStyle(.tertiary))
            .lineLimit(1)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }

    /// The body font's size at the text size the prompt uses. A fixed size, so nothing
    /// around the prompt can scale it again.
    private var pointSize: CGFloat {
        let size = isCapped ? min(typeSize, DynamicTypeSize.xxxLarge) : typeSize
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
        return UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).pointSize
    }
}
#endif
