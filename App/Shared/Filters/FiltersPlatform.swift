import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

// What differs between iPhone and Mac in Filters & Labels: the list with its states, and
// the task row. Each uses its platform's own components.

/// What the Mac's list does with its selected row. The iPhone's rows carry their actions.
struct FilterRowCommands {
    let open: (TaskID) -> Void
    /// Completes the row; `nil` when it can't be.
    let complete: (TaskID) -> (() -> Void)?
}

/// The row of the Mac's overview the arrow keys are on; Return opens it, as in the project
/// overview. A click opens a row at once, on every platform.
struct FiltersHighlight {
    let row: Binding<FiltersDestination?>
    /// The rows shown, without those the search field hides.
    let shown: [FiltersDestination]
    let open: (FiltersDestination) -> Void

    /// What Return opens: never a row that isn't shown any more.
    var target: FiltersDestination? {
        row.wrappedValue.flatMap { shown.contains($0) ? $0 : nil }
    }
}

#if os(macOS)
/// The Mac window's task list, which a filter's or label's tasks are (audit F-1): its
/// selection, which the inspector and the Task menu act on, its place in the keyboard's
/// Tab order, and the rows the Task menu knows.
struct FiltersWindowList {
    let selection: Binding<Set<TaskID>>
    let focus: FocusState<MacFocus?>.Binding
    let shown: MacShownTasks

    /// The page shows `rows` now, in display order; none when it closes.
    @MainActor
    func show(_ rows: [TaskItem]) {
        if shown.filterRows != rows { shown.filterRows = rows }
    }

    /// A filter or label opens, or Back leaves it: the page's list goes away, and the keyboard
    /// with it. The next page's list takes it. The keyboard stays where it is outside the list,
    /// such as in the sidebar or a search field.
    @MainActor
    func keepsKeyboardInNextList() {
        shown.filtersListTakesKeyboard = focus.wrappedValue == .list
    }

    /// A list of the page appeared: a label's comes after its tasks have been read. While
    /// SwiftUI still counts the closed list as focused, asking for the keyboard would do nothing
    /// and AppKit would then give it to the search field: ``focusChanged(to:)`` asks instead.
    @MainActor
    func listAppeared() {
        Task {
            await Task.yield()
            takeKeyboard()
        }
    }

    /// The keyboard went somewhere else while a list of the page is there: at a change of the
    /// page, the closed list has let go of it only now.
    @MainActor
    func focusChanged(to place: MacFocus?) {
        guard shown.filtersListTakesKeyboard else { return }
        guard place == nil else {
            // The user went on, to the sidebar or the inspector.
            if place != .list { shown.filtersListTakesKeyboard = false }
            return
        }
        Task {
            // Not in the update that takes the focus away: that one would win.
            await Task.yield()
            takeKeyboard()
        }
    }

    /// Once per change of the page, and only a keyboard that is nowhere else.
    @MainActor
    private func takeKeyboard() {
        guard shown.filtersListTakesKeyboard, focus.wrappedValue == nil else { return }
        shown.filtersListTakesKeyboard = false
        focus.wrappedValue = .list
    }

    /// Filters & Labels closed: no later list takes the keyboard for it.
    @MainActor
    func closed() { shown.filtersListTakesKeyboard = false }
}
#else
/// The iPhone and the iPad select a filter's tasks as every list's (``SelectableTaskList``).
struct FiltersWindowList {
    func show(_ rows: [TaskItem]) {}
    func keepsKeyboardInNextList() {}
    func closed() {}
}
#endif

/// The list, or its loading, unavailable and sign-in states, with the sync and write banners.
struct FiltersScaffold<Rows: View>: View {
    let lists: TaskLists
    let phase: ListPhase
    /// The rows whose scroll position is kept (iPhone), by view ID.
    let rowIDs: [String]
    @Binding var anchor: String?
    /// The overview, rather than a list of tasks.
    var isNavigation = false
    var selection: Binding<Set<TaskID>> = .constant([])
    var commands: FilterRowCommands?
    /// The Mac window's list the rows are (audit F-1); `nil` keeps `selection`.
    var window: FiltersWindowList?
    /// The overview's highlighted row on the Mac.
    var highlight: FiltersHighlight?
    @ViewBuilder let rows: () -> Rows

    #if os(iOS)
    var body: some View {
        TaskListScaffold(
            phase: phase, status: lists.status, rowIDs: rowIDs, scrollAnchor: $anchor,
            kind: isNavigation ? .navigation : .tasks
        ) {
            // Never asked for: without tasks the page is content with its scope.
            EmptyView()
        } rows: {
            rows()
        }
        // A container of its own, so the identifier does not replace the banners' (issue #105).
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(isNavigation ? FiltersIdentifiers.overview : FiltersIdentifiers.taskList)
    }
    #else
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        switch phase {
        case .loading:
            MacLocalLoadingList(status: lists.status)
        case let .unavailable(error):
            MacUnavailableView(error: error) { await lists.status.retryFailedChanges() }
        case .waitingForSignIn:
            WaitingForSignInView()
        case .empty, .content:
            VStack(spacing: 0) {
                banners
                if isNavigation {
                    overview
                } else {
                    taskList
                }
            }
        }
    }

    /// The filters and labels: the window's list too, for View › Filters & Labels and Tab.
    /// ↑ and ↓ move through them and Return opens one, as in the project overview.
    @ViewBuilder
    private var overview: some View {
        let list = List(selection: highlight?.row ?? .constant(nil)) { rows() }
            .onKeyPress(.return) {
                guard let highlight, let target = highlight.target else { return .ignored }
                highlight.open(target)
                return .handled
            }
            .accessibilityIdentifier(FiltersIdentifiers.overview)
        if let window {
            list.focused(window.focus, equals: .list)
                .onAppear { window.listAppeared() }
                .onChange(of: window.focus.wrappedValue) { _, place in window.focusChanged(to: place) }
        } else {
            list
        }
    }

    /// Return or a double-click opens the row, Space completes it.
    @ViewBuilder
    private var taskList: some View {
        if let window {
            // The window's list, as Today's or a project's (audit F-1).
            rowList(selection: window.selection)
                .focused(window.focus, equals: .list)
                .onAppear { window.listAppeared() }
                .onChange(of: window.focus.wrappedValue) { _, place in window.focusChanged(to: place) }
        } else {
            rowList(selection: selection)
        }
    }

    private func rowList(selection: Binding<Set<TaskID>>) -> some View {
        List(selection: selection) { rows() }
            .animation(reduceMotion ? nil : .default, value: rowIDs)
            .contextMenu(forSelectionType: TaskID.self) { ids in
                if ids.count == 1, let id = ids.first, let commands {
                    Button {
                        commands.open(id)
                    } label: {
                        Text("Open", tableName: "Filters")
                    }
                    if let complete = commands.complete(id) {
                        Button(action: complete) {
                            Text("Complete", tableName: "Filters")
                        }
                    }
                }
            } primaryAction: { ids in
                guard ids.count == 1, let id = ids.first else { return }
                commands?.open(id)
            }
            .onKeyPress(.space) {
                let ids = selection.wrappedValue
                guard ids.count == 1, let id = ids.first, let complete = commands?.complete(id) else {
                    return .ignored
                }
                complete()
                return .handled
            }
            .accessibilityIdentifier(FiltersIdentifiers.taskList)
    }

    @ViewBuilder
    private var banners: some View {
        if lists.undo.failure != nil || lists.status.purgeNotice != nil || lists.status.banner != nil
            || lists.status.localDataNotice != nil || lists.status.restoreAccessNotice != nil
            || lists.status.stoppedMoveNotice != nil
        {
            PinnedStatusBanners {
                VStack(spacing: 8) {
                    if let failure = lists.undo.failure {
                        MacWriteFailureBanner(failure: failure, undo: lists.undo)
                    }
                    MacLocalDataBanner(status: lists.status)
                    if let notice = lists.status.restoreAccessNotice {
                        MacRestoreAccessNoticeBanner(notice: notice) {
                            await lists.status.dismissRestoreAccessNotice(notice)
                        }
                    }
                    if let notice = lists.status.stoppedMoveNotice {
                        MacStoppedMoveNoticeBanner { await lists.status.dismissStoppedMoveNotice(notice) }
                    }
                    if let notice = lists.status.purgeNotice {
                        MacPurgeNoticeBanner(notice: notice) { await lists.status.dismissPurgeNotice() }
                    }
                    if let banner = lists.status.banner {
                        MacStatusBanner(banner: banner) { await lists.status.retryFailedChanges() }
                    }
                }
                .padding()
            }
        }
    }
    #endif
}

/// Gives a row the view ID the iPhone's list restores its scroll position with.
struct ScrollTracked: ViewModifier {
    let id: String

    #if os(iOS)
    @Environment(\.scrollTracker) private var tracker

    func body(content: Content) -> some View {
        content
            .id(id)
            .onAppear { tracker?.appeared(id) }
            .onDisappear { tracker?.disappeared(id) }
    }
    #else
    func body(content: Content) -> some View { content }
    #endif
}

/// A task of a filter or label. It opens through `onOpen` instead of a `ListRoute`, which is
/// why the iPhone does not use `TaskListRow` here; row actions, the assignee and the read-only
/// rule are the same.
struct FilterTaskRow: View {
    let lists: TaskLists
    let task: TaskItem
    let labelNames: [String]
    let isSelected: Bool
    let onToggleCompletion: @MainActor () async -> Void
    let onOpen: () -> Void

    private var project: Project? { task.projectID.flatMap { lists.projects.project($0) } }
    private var isReadOnly: Bool { lists.team.isReadOnly(task) }

    #if os(iOS)
    @Environment(\.wideTaskList) private var wide

    var body: some View {
        // A button, as every list's row (``TaskRowLink``), not a tap gesture: at regular
        // width the list's selection is the open task, so the arrow keys and Return move
        // through the filter's tasks too (audit VU-1).
        Button(action: onOpen) {
            row
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(wide?.openTask == task.id ? .isSelected : [])
        .pointerHighlight()
        .taskRowActions(for: task, isEnabled: !isReadOnly)
        .taskListRowInsets()
        .modifier(RowFocusReceiver(row: task.id.rawValue))
        .accessibilityIdentifier("task-row-\(task.id.rawValue)")
        .modifier(ScrollTracked(id: task.id.rawValue))
    }

    private var row: some View {
        let avatar = lists.team.rowAvatar(of: task)
        return HStack(spacing: 8) {
            // Refreshes due texts at midnight, as in every list.
            MinuteTimeline { now in
                TaskRow(
                    task: task,
                    projectName: project?.name,
                    projectColor: project?.color,
                    labelNames: labelNames,
                    assigneeName: TeamText.rowName(of: lists.team.rowAssignee(of: task)),
                    isAssignedToUser: avatar?.isUser ?? false,
                    now: now,
                    isCompletionEnabled: !isReadOnly,
                    onToggleCompletion: { Task { await onToggleCompletion() } },
                    onRetrySync: { Task { await lists.status.retryFailedChanges() } }
                )
            }
            if let avatar {
                TaskRowAvatar(avatar: avatar)
            }
        }
    }
    #else
    var body: some View {
        MacTaskRow(
            task: task,
            projectName: project?.name,
            projectColor: project?.color,
            labelNames: labelNames,
            assigneeName: TeamText.rowName(of: lists.team.rowAssignee(of: task)),
            assigneeAvatar: lists.team.rowAvatar(of: task),
            context: .standard,
            isSelected: isSelected,
            isCompletionEnabled: !isReadOnly,
            onToggleCompletion: { Task { await onToggleCompletion() } },
            onRetrySync: { Task { await lists.status.retryFailedChanges() } },
            onOpen: onOpen
        )
    }
    #endif
}
