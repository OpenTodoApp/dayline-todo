#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// A task in a list: the design system's `TaskRow` (checkmark, full title, due date,
/// deadline, project with its colour dot, label chips, sync status; VoiceOver order and
/// named actions) inside a navigation link to the task's detail. No disclosure chevron:
/// a task is not a settings row, and the circle stays the one visible control
/// (docs/ux-concept.md §3.1).
///
/// `context` is what the screen already says (`TaskRowContext`), for example the day
/// of an Upcoming heading, so the row leaves it out.
struct TaskListRow: View {
    let task: TaskItem
    let projectName: String?
    /// The project's `color` as the server sends it, for the dot before its name.
    var projectColor: String?
    /// The names of the task's labels, in list order (`lists.labels.names(for:)`).
    var labelNames: [String] = []
    var context = TaskRowContext.standard
    /// Also offer Do Today (a row of Upcoming's planned part, issue #188).
    var offersDoToday = false
    let onToggleCompletion: @MainActor () async -> Void
    let onRetrySync: @MainActor () async -> Void

    @Environment(\.scrollTracker) private var tracker
    /// The window's team (issue #159): the assignee, and whether the task is read-only.
    @Environment(\.teamModel) private var team
    @Environment(\.phoneTaskSelection) private var selection

    /// The user may only view the task's project (a viewer, owner decision Q6): no
    /// completion, no row actions; the detail still opens.
    private var isReadOnly: Bool { team?.isReadOnly(task) ?? false }

    var body: some View {
        Group {
            if let selection, selection.isActive {
                let selected = selection.ids.contains(task.id)
                Button {
                    selection.toggle(task.id)
                } label: {
                    row(selectionMark: selected)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .disabled(selection.isApplying)
            } else {
                TaskRowLink(task: task.id) {
                    row()
                }
                .pointerHighlight()
                .taskRowActions(for: task, offersDoToday: offersDoToday, isEnabled: !isReadOnly)
            }
        }
        .taskListRowInsets()
        // VoiceOver continues here after the task's detail closes (issue #411).
        .modifier(RowFocusReceiver(row: task.id.rawValue))
        .accessibilityIdentifier("task-row-\(task.id.rawValue)")
        .id(task.id.rawValue)
        .tag(task.id)
        .onAppear { tracker?.appeared(task.id.rawValue) }
        .onDisappear { tracker?.disappeared(task.id.rawValue) }
    }

    private func row(selectionMark: Bool? = nil) -> some View {
        // The assignee's picture or initial at the trailing edge, only in a shared project
        // (issue #397); a row without one builds nothing for it.
        let avatar = team?.rowAvatar(of: task)
        return HStack(spacing: 8) {
            // Refreshes due texts, so "Today" becomes "Overdue since yesterday" at midnight.
            MinuteTimeline { now in
                TaskRow(
                    task: task,
                    projectName: projectName,
                    projectColor: projectColor,
                    labelNames: labelNames,
                    assigneeName: TeamText.rowName(of: team?.rowAssignee(of: task)),
                    isAssignedToUser: avatar?.isUser ?? false,
                    context: context,
                    now: now,
                    selectionMark: selectionMark,
                    isCompletionEnabled: !isReadOnly,
                    onToggleCompletion: { Task { await onToggleCompletion() } },
                    onRetrySync: { Task { await onRetrySync() } }
                )
            }
            if let avatar {
                TaskRowAvatar(avatar: avatar)
            }
        }
    }
}

/// How a list looks (docs/ux-concept.md §3.1, owner decision Q4).
enum ListKind {
    /// Task lists: a plain list on the system background, no cards.
    case tasks
    /// Grouped lists (Projects, search suggestions and Trash): inset-grouped.
    case navigation
}

/// The frame shared by every task list: placeholders on first load, the
/// "unavailable" state without a local copy, the empty state, or the rows with the
/// status banners (failed write, sync) above them (App/iOS/Status). "Sign in again"
/// comes first, above all of them and above the waiting and empty states (issue #311,
/// ``SignInAgainBanner``). It also remembers and restores the scroll position, and gives
/// the focus back to the row a task's detail was opened from (issue #411,
/// ``SwiftUI/View/restoresRowFocus(rowIDs:)``).
struct TaskListScaffold<Rows: View, Empty: View>: View {
    let phase: ListPhase
    let status: StatusModel
    /// The row IDs in display order, for the scroll position.
    let rowIDs: [String]
    /// The rows that are tasks, where `rowIDs` has others too; `nil` when all of them are.
    var taskIDs: [TaskID]?
    @Binding var scrollAnchor: String?
    var kind = ListKind.tasks
    /// Set to a view ID to scroll it to the top (for example a day of the week strip);
    /// reset to `nil` once done.
    var scrollRequest: Binding<String?> = .constant(nil)
    @ViewBuilder let empty: () -> Empty
    @ViewBuilder let rows: () -> Rows

    @State private var tracker = ScrollTracker()
    @State private var didRestore = false
    @Environment(SignInGateModel.self) private var gate: SignInGateModel?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        switch phase {
        case .loading where status.localDataNotice != nil:
            // Nothing arrives until the local copy can be read: say so, with Retry.
            VStack(spacing: 0) {
                ListStatusBanners(status: status)
                LoadingList(kind: kind)
            }
        case .loading:
            LoadingList(kind: kind)
        case let .unavailable(error):
            UnavailableView(error: error) { await status.retryFailedChanges() }
        case .waitingForSignIn:
            VStack(spacing: 0) {
                placeLine
                SignInAgainBanners()
                WaitingForSignInView()
            }
        case .empty:
            VStack(spacing: 0) {
                placeLine
                SignInAgainBanners()
                ListStatusBanners(status: status)
                empty()
                    .scrollsWhenTooTall()
            }
        case .content:
            ScrollViewReader { proxy in
                SelectableTaskList(
                    tasks: taskIDs ?? rowIDs.map { TaskID(rawValue: $0) }, isSelectable: kind == .tasks
                ) {
                    AccountPlaceSection()
                    SignInAgainSection()
                    ListStatusSection(status: status)
                    rows()
                }
                .listKind(kind)
                .restoresRowFocus(rowIDs: rowIDs)
                // A completed row, its circle filled and its title struck through from the tap
                // (TaskRow), slides out once the completion is stored (issue #36); with Reduce
                // Motion the list doesn't animate.
                .animation(reduceMotion ? nil : .default, value: rowIDs)
                .syncRefreshable()
                .environment(\.scrollTracker, tracker)
                .onChange(of: rowIDs, initial: true) { _, ids in
                    tracker.order = ids
                }
                .onChange(of: scrollRequest.wrappedValue) { _, id in
                    guard let id else { return }
                    withAnimation(reduceMotion ? nil : .snappy) {
                        proxy.scrollTo(id, anchor: .top)
                    }
                    scrollRequest.wrappedValue = nil
                }
                .onAppear { restore(with: proxy) }
                .onDisappear(perform: rememberPosition)
                .onChange(of: scenePhase) { _, phase in
                    if phase != .active { rememberPosition() }
                }
            }
        }
    }

    /// The open server and workspace, at the accessibility text sizes (``AccountPlaceLine``).
    private var placeLine: some View {
        AccountPlaceLine()
            .padding(.horizontal, Spacing.l)
    }

    private func restore(with proxy: ScrollViewProxy) {
        guard !didRestore else { return }
        didRestore = true
        // Restoring a task to the top would scroll the account notice out of view.
        guard !SignInAgainBanner.isVisible(gate), let anchor = scrollAnchor, rowIDs.contains(anchor) else {
            tracker.isRecording = true
            return
        }
        Task { @MainActor in
            // Let the list lay out its rows first.
            await Task.yield()
            proxy.scrollTo(anchor, anchor: .top)
            tracker.isRecording = true
        }
    }

    private func rememberPosition() {
        guard tracker.isRecording else { return }
        scrollAnchor = tracker.firstVisible
    }
}

/// Which rows of a list are on screen, to remember the first visible one.
@MainActor
final class ScrollTracker {
    var order: [String] = []
    /// Off until the remembered position has been restored, so the rows that show
    /// first don't overwrite it.
    var isRecording = false
    private var visible: Set<String> = []

    func appeared(_ id: String) { visible.insert(id) }
    func disappeared(_ id: String) { visible.remove(id) }

    /// The first visible row in display order.
    var firstVisible: String? {
        order.first { visible.contains($0) }
    }
}

extension EnvironmentValues {
    /// The content margin beside the sidebar. Elsewhere use the system default.
    @Entry var taskListLeadingMargin: CGFloat? = nil

    /// The scroll tracker of the enclosing task list, if any.
    @Entry var scrollTracker: ScrollTracker? = nil
}

extension View {
    /// The list style for `kind`: plain for tasks, inset-grouped for navigation. A task
    /// list's one-line rows default to 48 pt high (design review L-2).
    @ViewBuilder
    func listKind(_ kind: ListKind) -> some View {
        switch kind {
        case .tasks:
            plainTaskList().modifier(TaskListHeight())
        case .navigation: listStyle(.insetGrouped)
        }
    }

    func plainTaskList() -> some View {
        modifier(PlainTaskListStyle())
    }

    /// The insets of a task row (design review L-2): 8 pt above and below by default, the list's own
    /// margins at the sides, so the completion circle's leading edge sits on the margin
    /// where the headings and the large title start.
    func taskListRowInsets() -> some View {
        modifier(TaskRowSizing())
    }
}

/// Keep a full 44 pt tap target even at the smallest task size.
private struct TaskListHeight: ViewModifier {
    @AppStorage(TextSizePreference.key) private var value: Int?

    func body(content: Content) -> some View {
        content.environment(\.defaultMinListRowHeight, TextSizePreference.scale(value) < 1 ? 44 : 48)
    }
}

private struct PlainTaskListStyle: ViewModifier {
    @Environment(\.taskListLeadingMargin) private var margin
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var hasLeadingInset = false

    func body(content: Content) -> some View {
        content
            .listStyle(.plain)
            // An overlay sidebar (e.g. portrait iPad) takes no space from the list.
            // There the system already supplies the full margin.
            .contentMargins(.leading, hasLeadingInset ? margin : nil, for: .scrollContent)
            // The compact-height sidebar leaves just 8 pt of visible list inset.
            // Reserve the remaining space for the heading and completion circle together.
            .safeAreaPadding(.leading, margin == nil ? 0 : (verticalSizeClass == .compact ? 12 : 8))
            .onGeometryChange(for: Bool.self) { proxy in
                proxy.safeAreaInsets.leading > 0
            } action: {
                hasLeadingInset = $0
            }
    }
}
#endif
