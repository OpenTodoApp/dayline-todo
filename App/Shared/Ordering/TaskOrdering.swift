import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// A place VoiceOver's **Move to…** offers for a row (issue #336): another heading of the
/// project, or another day of Upcoming. The sidebar's projects and the Inbox are the row's
/// Move to Project action.
struct TaskMoveTarget: Identifiable {
    let id: String
    let title: Text
    let move: @MainActor (TaskItem) async -> Void
}

/// **Move Up** and **Move Down** of a row in its context menu (issue #390): the same moves
/// as a drag and as VoiceOver's actions, for everyone who does not drag. The row's
/// ordering modifier puts them into the environment; the iPhone's row menu
/// (``TaskRowActions``) and the Mac's (``MacTaskList``) show them.
///
/// A value that names what it moves rather than a closure, so SwiftUI can compare it and a
/// row's menu is not built again with every update of the list (a closure in an `@Entry`
/// can't be compared; ``PassRequestsOn``, ``WhenCommand``).
struct TaskReorderActions: Equatable, Sendable {
    private(set) var canMoveUp: Bool
    private(set) var canMoveDown: Bool
    private let target: Target
    #if os(macOS)
    /// The move waits until a sheet or a popover is no longer in front of the list
    /// (``MacSelectionKeys/perform(_:)``): the menu bar's, not the row's.
    private var checksListInFront = false
    #endif

    private enum Target: Equatable, Sendable {
        /// Among `list`, the heading's rows in manual order.
        case list(TaskItem, [TaskItem], TaskLists)
        /// In the day order of the page.
        case day(TaskItem, DayOrderPage, TaskLists)
        #if os(macOS)
        /// Task › Move Up and Move Down, run by the window (``MacWindowCommands``).
        case window(MacWindowCommands)
        #endif

        static func == (lhs: Target, rhs: Target) -> Bool {
            switch (lhs, rhs) {
            case let (.list(task, list, lists), .list(otherTask, otherList, otherLists)):
                lists === otherLists && task == otherTask && list == otherList
            case let (.day(task, page, lists), .day(otherTask, otherPage, otherLists)):
                lists === otherLists && task == otherTask && page == otherPage
            #if os(macOS)
            case let (.window(window), .window(other)):
                window === other
            #endif
            default:
                false
            }
        }
    }

    /// The moves of `task` among `list`, its heading's rows in manual order; `nil` when
    /// it cannot move at all.
    @MainActor
    static func list(_ task: TaskItem, in list: [TaskItem], lists: TaskLists) -> TaskReorderActions? {
        guard lists.canMove(task), list.contains(where: { $0.id == task.id }) else { return nil }
        return listed(task, in: list, lists: lists)
    }

    /// The same among the rows of `heading`, which knows its tasks: a row far down a long
    /// project does not go through all rows above it.
    @MainActor
    static func list(_ task: TaskItem, in heading: HeadingOrder, lists: TaskLists) -> TaskReorderActions? {
        guard lists.canMove(task), heading.contains(task.id) else { return nil }
        return listed(task, in: heading.rows, lists: lists)
    }

    /// What ``list(_:in:lists:)`` offers `task`, a row of `list` that can move.
    private static func listed(_ task: TaskItem, in list: [TaskItem], lists: TaskLists) -> TaskReorderActions? {
        let (up, down) = (list.first?.id != task.id, list.last?.id != task.id)
        guard up || down else { return nil }
        return TaskReorderActions(canMoveUp: up, canMoveDown: down, target: .list(task, list, lists))
    }

    /// The moves of `task` in the day order of `page`: among its group in Today, or its
    /// day in Upcoming. `nil` when it cannot move (Overdue, Upcoming's planned part, or
    /// alone in its group).
    @MainActor
    static func day(_ task: TaskItem, lists: TaskLists, page: DayOrderPage = .today) -> TaskReorderActions? {
        let up = lists.canReorderInDay(task, .up, page: page)
        let down = lists.canReorderInDay(task, .down, page: page)
        guard up || down else { return nil }
        return TaskReorderActions(canMoveUp: up, canMoveDown: down, target: .day(task, page, lists))
    }

    #if os(macOS)
    /// Task › Move Up and Move Down of the menu bar: `window` runs them on its selection
    /// (``MacTaskCommand/reorder(_:)``).
    static func window(_ window: MacWindowCommands, canMoveUp: Bool, canMoveDown: Bool) -> TaskReorderActions? {
        guard canMoveUp || canMoveDown else { return nil }
        return TaskReorderActions(canMoveUp: canMoveUp, canMoveDown: canMoveDown, target: .window(window))
    }

    /// These moves for the menu bar: each looks whether the list is in front at the moment
    /// it is chosen (``MacSelectionKeys/perform(_:)``).
    var ifListIsInFront: TaskReorderActions {
        var actions = self
        actions.checksListInFront = true
        return actions
    }
    #endif

    /// Moves the task one place up or down.
    @MainActor
    func move(_ step: ManualOrder.Step) {
        #if os(macOS)
        if checksListInFront {
            MacSelectionKeys.perform { perform(step) }
            return
        }
        #endif
        perform(step)
    }

    @MainActor
    private func perform(_ step: ManualOrder.Step) {
        switch target {
        case let .list(task, list, lists):
            Task { await lists.reorder(task, in: list, step) }
        case let .day(task, page, lists):
            Task { await lists.reorderInDay(task, step, page: page) }
        #if os(macOS)
        case let .window(window):
            window.run(.task(.reorder(step)))
        #endif
        }
    }
}

extension EnvironmentValues {
    /// Move Up and Move Down of the row, for its context menu; `nil` where the row has
    /// none.
    @Entry var taskReorderActions: TaskReorderActions? = nil
}

/// The Move Up and Move Down items of a row's context menu, those that apply.
struct TaskReorderMenuItems: View {
    let actions: TaskReorderActions

    var body: some View {
        if actions.canMoveUp {
            Button {
                actions.move(.up)
            } label: {
                Label {
                    Text("Move Up", tableName: "Ordering")
                } icon: {
                    Image(systemName: "arrow.up")
                }
            }
            .accessibilityIdentifier("row-action-move-up")
        }
        if actions.canMoveDown {
            Button {
                actions.move(.down)
            } label: {
                Label {
                    Text("Move Down", tableName: "Ordering")
                } icon: {
                    Image(systemName: "arrow.down")
                }
            }
            .accessibilityIdentifier("row-action-move-down")
        }
    }
}

extension View {
    /// Makes the row of `task` draggable and gives VoiceOver and the row's context menu
    /// the same moves (issues #336, #390): **Move Up** and **Move Down** in `list`, the
    /// heading's rows in manual order (`nil` where the list keeps its own sort: Upcoming,
    /// or a project sorted by date or priority), and VoiceOver's **Move to…** with
    /// `targets`. A task that cannot move (completed, or a viewer's task of a shared
    /// project) gets none of them.
    ///
    /// With `dayOrder` (a row of a day of Upcoming, issue #390) Move Up and Move Down are
    /// the day order's, within the row's day; the order is the user's own, so a viewer's
    /// task keeps those two and can be moved within its day, and only the drag to another
    /// place and Move to… need the right to edit it.
    func taskOrdering(
        _ task: TaskItem, lists: TaskLists, list: [TaskItem]?, targets: [TaskMoveTarget] = [],
        dayOrder: DayOrderPage? = nil
    ) -> some View {
        modifier(TaskOrdering(task: task, lists: lists, list: list, targets: targets, dayOrder: dayOrder))
    }

    /// The same in manual order among the rows of `heading`, which knows its first and last
    /// task: a row does not plan its moves among all of them.
    func taskOrdering(_ task: TaskItem, lists: TaskLists, heading: HeadingOrder) -> some View {
        modifier(TaskOrdering(task: task, lists: lists, list: heading.rows, heading: heading, targets: []))
    }

    /// Makes a row of Today's day order draggable and gives VoiceOver and the row's
    /// context menu **Move Up** and **Move Down** (issue #390). The order is the user's
    /// own, so a task of a project they may only view moves too. A row of Overdue gets
    /// none of it: don't apply this there.
    func dayOrdering(_ task: TaskItem, lists: TaskLists) -> some View {
        modifier(DayOrdering(task: task, lists: lists))
    }
}

#if os(macOS)
extension View {
    /// A row of the Mac's task list: ``dayOrdering(_:lists:)`` in Today's day order, else
    /// ``taskOrdering(_:lists:list:targets:dayOrder:)`` (with the day order in a day of
    /// Upcoming).
    /// - Parameter heading: The rows Move Up and Move Down move the task among in manual order:
    ///   the Inbox's, or its heading's in a project; `nil` where the list keeps its own order.
    /// - Parameter dragged: What a drag of the row takes along: the whole selection when the
    ///   row is part of it (``TaskLists/dragged(with:selection:in:)``). Read when a drag
    ///   starts.
    @ViewBuilder
    func macOrdering(
        _ task: TaskItem, lists: TaskLists, dayOrder: DayOrderPage?, heading: HeadingOrder?,
        targets: [TaskMoveTarget], dragged: @escaping () -> [TaskItem]
    ) -> some View {
        if dayOrder == .today {
            modifier(DayOrdering(task: task, lists: lists, dragged: dragged))
        } else {
            modifier(
                TaskOrdering(
                    task: task, lists: lists, list: heading?.rows, heading: heading, targets: targets,
                    dayOrder: dayOrder, dragged: dragged))
        }
    }
}
#endif

extension DynamicViewContent {
    /// The iPhone list's own way to reorder (issue #390): press a row, then drag it up or
    /// down among `rows`, the rows of this `ForEach`. `move` gets the dragged task and
    /// where it goes in `rows` as shown (which still hold it), as a drop does.
    ///
    /// Added for the tester's report in issue #390 (sorting by hand did nothing with the
    /// rows' `draggable` and the insert destination alone). Whether the drag reorders on
    /// iPhone with it is not confirmed on a Simulator yet (docs/architecture.md, "iPhone
    /// lists"). Drops from another list still arrive through
    /// ``taskInsertDestination(lists:_:)``. The Mac's list drags without it, so this adds
    /// nothing there.
    func taskMove(
        _ rows: [TaskItem], isEnabled: Bool = true, _ move: @escaping @MainActor (TaskItem, Int) async -> Void
    ) -> some DynamicViewContent {
        #if os(iOS)
        let action: ((IndexSet, Int) -> Void)? =
            isEnabled
            ? { source, destination in
                guard let from = source.first, rows.indices.contains(from) else { return }
                let task = rows[from]
                Task { @MainActor in await move(task, destination) }
            } : nil
        return onMove(perform: action)
        #else
        return self
        #endif
    }
}

private struct DayOrdering: ViewModifier {
    let task: TaskItem
    let lists: TaskLists
    /// What a drag takes along; `nil` for the row's task.
    var dragged: (() -> [TaskItem])?

    #if os(iOS)
    @Environment(\.phoneTaskSelection) private var selection
    #endif

    private var allowsOrdering: Bool {
        #if os(iOS)
        if selection?.isActive == true { return false }
        #endif
        return !task.isCompleted && !task.isDeleted
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if allowsOrdering {
            let actions = TaskReorderActions.day(task, lists: lists)
            content
                .draggable(TaskDragItem(dragged?() ?? [task], from: lists))
                .accessibilityActions {
                    if let actions {
                        TaskReorderMenuItems(actions: actions)
                    }
                }
                .environment(\.taskReorderActions, actions)
        } else {
            content
                .moveDisabled(true)
        }
    }
}

private struct TaskOrdering: ViewModifier {
    let task: TaskItem
    let lists: TaskLists
    let list: [TaskItem]?
    /// ``list`` as the Inbox and the Mac's project list have it, worked out once for all
    /// rows; `nil` elsewhere.
    var heading: HeadingOrder?
    let targets: [TaskMoveTarget]
    /// The page whose day order moves the row (Upcoming), or `nil`.
    var dayOrder: DayOrderPage?
    /// What a drag takes along; `nil` for the row's task.
    var dragged: (() -> [TaskItem])?

    @State private var choosesTarget = false
    #if os(iOS)
    @Environment(\.phoneTaskSelection) private var selection
    #endif

    private var allowsOrdering: Bool {
        #if os(iOS)
        if selection?.isActive == true { return false }
        #endif
        return lists.canMove(task)
    }

    /// Move Up and Move Down for the row's context menu and VoiceOver: the day order's
    /// in a day of Upcoming, else the list's in manual order only.
    private var reorderActions: TaskReorderActions? {
        if let dayOrder { return TaskReorderActions.day(task, lists: lists, page: dayOrder) }
        if let heading { return TaskReorderActions.list(task, in: heading, lists: lists) }
        return list.flatMap { TaskReorderActions.list(task, in: $0, lists: lists) }
    }

    private func canReorder(in list: [TaskItem], _ step: ManualOrder.Step) -> Bool {
        if let heading { return lists.canReorder(task, in: heading, step) }
        return lists.canReorder(task, in: list, step)
    }

    /// The day order is the user's own: an open task they may only view still moves
    /// within its day (not while selecting).
    private var allowsDayOrderOnly: Bool {
        #if os(iOS)
        if selection?.isActive == true { return false }
        #endif
        return dayOrder != nil && !task.isCompleted && !task.isDeleted
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if allowsOrdering {
            let actions = reorderActions
            content
                .draggable(TaskDragItem(dragged?() ?? [task], from: lists))
                // The list's own reorder (``taskMove(_:isEnabled:_:)``) only in manual
                // order and in the day order.
                .moveDisabled(list == nil && dayOrder == nil)
                .environment(\.taskReorderActions, actions)
                .accessibilityActions {
                    if dayOrder != nil, let actions {
                        TaskReorderMenuItems(actions: actions)
                    }
                    if let list, canReorder(in: list, .up) {
                        Button {
                            Task { await lists.reorder(task, in: list, .up) }
                        } label: {
                            Text("Move Up", tableName: "Ordering")
                        }
                    }
                    if let list, canReorder(in: list, .down) {
                        Button {
                            Task { await lists.reorder(task, in: list, .down) }
                        } label: {
                            Text("Move Down", tableName: "Ordering")
                        }
                    }
                    if !targets.isEmpty {
                        Button {
                            choosesTarget = true
                        } label: {
                            Text("Move to…", tableName: "Ordering")
                        }
                    }
                }
                .confirmationDialog(
                    Text("Move “\(TaskTitlePresentation.text(task.title))” to", tableName: "Ordering"),
                    isPresented: $choosesTarget,
                    titleVisibility: .visible
                ) {
                    ForEach(targets) { target in
                        Button {
                            Task { await target.move(task) }
                        } label: {
                            target.title
                        }
                    }
                    Button(role: .cancel) {
                    } label: {
                        Text("Cancel", tableName: "Ordering")
                    }
                }
        } else if allowsDayOrderOnly {
            let actions = reorderActions
            content
                .moveDisabled(actions == nil)
                .environment(\.taskReorderActions, actions)
                .accessibilityActions {
                    if let actions {
                        TaskReorderMenuItems(actions: actions)
                    }
                }
        } else {
            content
                .moveDisabled(true)
        }
    }
}
