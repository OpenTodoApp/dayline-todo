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
}
#else
/// The iPhone and the iPad select a filter's tasks as every list's (``SelectableTaskList``).
struct FiltersWindowList {
    func show(_ rows: [TaskItem]) {}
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
    @ViewBuilder
    private var overview: some View {
        let list = List { rows() }.accessibilityIdentifier(FiltersIdentifiers.overview)
        if let window {
            list.focused(window.focus, equals: .list)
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
