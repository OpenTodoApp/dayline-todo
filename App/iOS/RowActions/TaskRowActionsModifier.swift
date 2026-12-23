#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

extension View {
    /// The row actions of `task` (WP-35, issue #64; docs/design.md "Row actions"):
    ///
    /// - a full swipe right completes, with the list's haptic and Undo;
    /// - swiping left offers **Schedule** (orange, the When sheet) and **Move** (indigo,
    ///   the Move to Project sheet);
    /// - a long press opens the context menu: Complete, on iPad Open in New Window
    ///   (``OpenTaskInWindowButton``), Schedule (the When quick
    ///   choices, Pick Date…, No Date), Move to Project, Move Up and Move Down where the
    ///   list is ordered by hand (issue #390, ``TaskReorderActions``), Skip (a repeating
    ///   task's current occurrence, issue #221), then Priority, then Delete (destructive,
    ///   with the subtree, no confirmation: Undo restores it; issue #148);
    /// - VoiceOver offers the swipe actions as the row's actions (SwiftUI does that for
    ///   swipe actions), Skip, Priority, which opens a dialog with the four levels, and
    ///   Delete.
    ///
    /// The order is ``TaskRowAction``'s. Needs a ``SwiftUI/View/taskRowActionsHost(lists:)``
    /// above it; without one it adds nothing.
    ///
    /// With `offersDoToday` (a row of Upcoming's planned part, issue #188), **Do Today**
    /// comes first in the trailing swipe and right after Complete in the context menu:
    /// the When choice Today (``TaskRowAction/doTodayKey``), the same command as
    /// Schedule › Today, so the sector is cleared in the same change and Undo restores it.
    /// Schedule stays the "Date…" action (the When sheet).
    ///
    /// With `isEnabled` off (a task in a project the user may only view, issue #159) the
    /// row has none of them.
    func taskRowActions(for task: TaskItem, offersDoToday: Bool = false, isEnabled: Bool = true) -> some View {
        modifier(TaskRowActions(task: task, offersDoToday: offersDoToday, isEnabled: isEnabled))
    }
}

struct TaskRowActions: ViewModifier {
    let task: TaskItem
    var offersDoToday = false
    var isEnabled = true

    @Environment(\.taskRowActions) private var model
    @Environment(\.phoneTaskSelection) private var selection
    @Environment(\.whenPresenter) private var whenPresenter
    /// Move Up and Move Down, where the row's list is ordered by hand (issue #390).
    @Environment(\.taskReorderActions) private var reorder
    @Environment(\.isEncryptedSession) private var isEncryptedSession
    @Environment(\.calendar) private var calendar
    /// The accent the user chose, for Complete's swipe button.
    @Environment(\.accentColorChoice) private var accent
    /// Weekend's day (``WhenPreferences``), as the When picker reads it.
    @AppStorage(WhenPreferences.weekendDayKey) private var weekend = WhenWeekendDay.default

    @ViewBuilder
    func body(content: Content) -> some View {
        if let model, isEnabled {
            content
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    ForEach(TaskRowAction.leadingSwipe) { action in
                        swipeButton(action, model: model)
                    }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if offersDoToday {
                        doTodayButton(model: model)
                            .tint(.blue)
                    }
                    ForEach(TaskRowAction.trailingSwipe) { action in
                        swipeButton(action, model: model)
                    }
                }
                .contextMenu {
                    PhoneSelectTaskButton(taskID: task.id)
                    ForEach(TaskRowAction.contextMenu.filter { isOffered($0) }) { action in
                        menuItem(action, model: model)
                            .accessibilityIdentifier("row-action-\(action.rawValue)")
                        if offersDoToday, action == .complete {
                            doTodayButton(model: model)
                        }
                        if action == .complete { OpenTaskInWindowButton(task: task.id) }
                        if action == .move, let reorder {
                            TaskReorderMenuItems(actions: reorder)
                        }
                    }
                }
                .accessibilityActions {
                    PhoneSelectTaskButton(taskID: task.id)
                    ForEach(TaskRowAction.accessibilityActions.filter { isOffered($0) }) { action in
                        Button {
                            perform(action, model: model)
                        } label: {
                            name(action)
                        }
                    }
                }
        } else if selection != nil {
            // A task the user may only view still has its place in their own day order.
            content
                .contextMenu {
                    PhoneSelectTaskButton(taskID: task.id)
                    OpenTaskInWindowButton(task: task.id)
                    if let reorder {
                        TaskReorderMenuItems(actions: reorder)
                    }
                }
                .accessibilityActions { PhoneSelectTaskButton(taskID: task.id) }
        } else {
            content
        }
    }

    // MARK: - Do Today

    /// Do Today (issue #188): the When choice Today on this task.
    private func doTodayButton(model: TaskRowActionsModel) -> some View {
        Button {
            model.apply(.today, to: task, calendar: calendar, weekend: weekend)
        } label: {
            Label {
                Text("Do Today", tableName: "RowActions")
            } icon: {
                Image(systemName: WhenChoice.today.symbolName)
            }
        }
        .accessibilityIdentifier("row-action-do-today")
    }

    // MARK: - Swipe

    private func swipeButton(_ action: TaskRowAction, model: TaskRowActionsModel) -> some View {
        Button {
            perform(action, model: model)
        } label: {
            Label {
                swipeName(action)
            } icon: {
                Image(systemName: symbol(action))
            }
        }
        .tint(tint(action))
        .accessibilityIdentifier("row-action-\(action.rawValue)")
    }

    /// Short names for the narrow swipe buttons.
    private func swipeName(_ action: TaskRowAction) -> Text {
        switch action {
        case .move: Text("Move", tableName: "RowActions")
        case .complete, .skip, .schedule, .priority, .delete: name(action)
        }
    }

    /// The swipe buttons' fills. Complete is the accent the user chose, as a `Color` (the
    /// system draws a swipe button from one), not the asset catalog's accent colour, which
    /// is the system blue (issue #296). Its white symbol keeps at least 3:1 on every
    /// accent (``AccentPalette``).
    private func tint(_ action: TaskRowAction) -> Color {
        switch action {
        case .complete: accent.dynamicColor
        case .skip: .gray
        case .schedule: .orange
        case .move: .indigo
        case .priority, .delete: .red
        }
    }

    // MARK: - Context menu

    @ViewBuilder
    private func menuItem(_ action: TaskRowAction, model: TaskRowActionsModel) -> some View {
        switch action {
        case .complete:
            Button {
                model.toggleCompletion(task)
            } label: {
                Label {
                    name(action)
                } icon: {
                    Image(systemName: symbol(action))
                }
            }
        case .skip:
            Button {
                model.skip(task)
            } label: {
                Label {
                    name(action)
                } icon: {
                    Image(systemName: symbol(action))
                }
            }
        case .schedule:
            Menu {
                ForEach(TaskRowScheduleItem.menu) { item in
                    scheduleItem(item, model: model)
                }
            } label: {
                Label {
                    name(action)
                } icon: {
                    Image(systemName: symbol(action))
                }
            }
        case .move:
            Menu {
                Picker(selection: projectBinding(model)) {
                    ForEach(model.lists.rowProjectOptions(for: task)) { option in
                        projectName(option)
                            .tag(option.projectID)
                    }
                } label: {
                    name(action)
                }
                .pickerStyle(.inline)
            } label: {
                Label {
                    name(action)
                } icon: {
                    Image(systemName: symbol(action))
                }
            }
        case .priority:
            Menu {
                Picker(selection: priorityBinding(model)) {
                    ForEach(TaskRowPriorityOption.options(current: task.priority)) { option in
                        Label {
                            TaskRowPriorityName(level: option.level)
                        } icon: {
                            Image(systemName: option.isNone ? "flag" : "flag.fill")
                        }
                        .tag(option.level)
                        .accessibilityIdentifier("row-priority-\(option.level)")
                    }
                } label: {
                    name(action)
                }
                .pickerStyle(.inline)
            } label: {
                Label {
                    name(action)
                } icon: {
                    Image(systemName: symbol(action))
                }
            }
        case .delete:
            if isOffered(action) {
                Divider()
                Button(role: .destructive) {
                    model.delete(task)
                } label: {
                    Label {
                        name(action)
                    } icon: {
                        Image(systemName: symbol(action))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func scheduleItem(_ item: TaskRowScheduleItem, model: TaskRowActionsModel) -> some View {
        switch item {
        case let .choice(choice):
            Button(role: choice == .noDate ? .destructive : nil) {
                model.apply(choice, to: task, calendar: calendar, weekend: weekend)
            } label: {
                Label {
                    choice.title
                } icon: {
                    Image(systemName: choice.symbolName)
                }
            }
        case .pickDate:
            Button {
                whenPresenter?.present([task])
            } label: {
                Label {
                    Text("Pick Date…", tableName: "RowActions")
                } icon: {
                    Image(systemName: "calendar")
                }
            }
        }
    }

    private func projectName(_ option: TaskRowProjectOption) -> Text {
        guard let name = option.name else { return Text("No Project", tableName: "RowActions") }
        return Text(verbatim: String(repeating: "    ", count: min(option.depth, 4)) + StructureNamePresentation.text(.project, name))
    }

    private func projectBinding(_ model: TaskRowActionsModel) -> Binding<ProjectID?> {
        Binding {
            task.projectID
        } set: { projectID in
            model.move(task, to: projectID)
        }
    }

    private func priorityBinding(_ model: TaskRowActionsModel) -> Binding<Int> {
        Binding {
            task.priority
        } set: { level in
            model.setPriority(task, level)
        }
    }

    // MARK: - Shared

    private func perform(_ action: TaskRowAction, model: TaskRowActionsModel) {
        switch action {
        case .complete: model.toggleCompletion(task)
        case .skip: model.skip(task)
        case .schedule: whenPresenter?.present([task])
        case .move: model.moving = task
        case .priority: model.prioritizing = task
        case .delete: model.delete(task)
        }
    }

    /// Delete is not offered for a task this client cannot delete (an occurrence record),
    /// Skip only for a repeating task's current occurrence (``TaskRowAction/applies(to:)``)
    /// and not in an encrypted session.
    private func isOffered(_ action: TaskRowAction) -> Bool {
        EncryptedSession.offers(action, for: task, isEncrypted: isEncryptedSession)
    }

    /// The action's name in menus and for VoiceOver.
    private func name(_ action: TaskRowAction) -> Text {
        switch action {
        case .complete:
            // A skipped occurrence is reopened like a done one; the name says what it undoes
            // (issue #417).
            task.isSkippedOccurrence
                ? Text("Undo Skip", tableName: "RowActions")
                : task.isCompleted
                    ? Text("Mark as Not Done", tableName: "RowActions") : Text("Complete", tableName: "RowActions")
        case .skip: Text("Skip", tableName: "RowActions")
        case .schedule: Text("Schedule", tableName: "RowActions")
        case .move: Text("Move to Project", tableName: "RowActions")
        case .priority: Text("Priority", tableName: "RowActions")
        case .delete: Text("Delete", tableName: "TaskTrees")
        }
    }

    private func symbol(_ action: TaskRowAction) -> String {
        switch action {
        case .complete: task.isCompleted ? "arrow.uturn.backward.circle" : "checkmark.circle"
        case .skip: "forward.end"
        case .schedule: "calendar"
        case .move: "arrow.right.square"
        case .priority: "flag"
        case .delete: "trash"
        }
    }
}
#endif
