#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// What the row actions (WP-35, issue #64) need from the screen: the window's
/// ``TaskLists`` for the commands, and the sheets a row can open. Rows read it from the
/// environment (``EnvironmentValues/taskRowActions``); ``SwiftUI/View/taskRowActionsHost(lists:)``
/// installs it.
@Observable
@MainActor
final class TaskRowActionsModel {
    let lists: TaskLists
    /// The Move to Project sheet that is open.
    fileprivate(set) var moving: MoveSheet?
    /// The task whose priority dialog is open (VoiceOver's Priority action).
    var prioritizing: TaskItem?
    /// After a task was completed, moved or deleted from its row's menu or sheet, the
    /// focus goes to its row, or to the next one when it left the list (issue #411).
    @ObservationIgnored var rowFocus: RowFocusModel?

    /// A Move to Project sheet from when the user opened it.
    struct MoveSheet: Identifiable {
        let id = UUID()
        let task: TaskItem
        /// The projects that a choice in it is about (issue #81).
        let shown: ShownProjects
    }

    init(lists: TaskLists) {
        self.lists = lists
    }

    func toggleCompletion(_ task: TaskItem) {
        Task {
            await lists.toggleCompletionFromRow(task)
            rowFocus?.restore(task.id)
        }
    }

    func skip(_ task: TaskItem) {
        Task { await lists.skipFromRow(task) }
    }

    func apply(_ choice: WhenChoice, to task: TaskItem, calendar: Calendar, weekend: WhenWeekendDay) {
        Task { await lists.applyWhen(choice, to: [task], calendar: calendar, weekend: weekend) }
    }

    /// Opens the Move to Project sheet.
    func openMoveSheet(for task: TaskItem) {
        moving = MoveSheet(task: task, shown: lists.projects.shownNow)
    }

    /// The choice in `sheet`. Only the first one counts: another tap can come while the sheet closes.
    func move(in sheet: MoveSheet, to target: ShownProject?) {
        guard moving?.id == sheet.id else { return }
        moving = nil
        move(sheet.task, to: target)
    }

    func move(_ task: TaskItem, to target: ShownProject?) {
        Task {
            await lists.move(task, to: target)
            rowFocus?.restore(task.id)
        }
    }

    func setPriority(_ task: TaskItem, _ level: Int) {
        prioritizing = nil
        Task { await lists.setPriority([task], level) }
    }

    /// Deletes the task with its subtree (issue #148); the toast offers Undo.
    func delete(_ task: TaskItem) {
        Task {
            await lists.delete(task)
            rowFocus?.restore(task.id)
        }
    }
}

extension EnvironmentValues {
    /// The row actions of the enclosing ``TaskRowActionsHost``; `nil` outside one, where
    /// rows have no swipe actions or context menu.
    @Entry var taskRowActions: TaskRowActionsModel? = nil
}

extension View {
    /// Installs the row actions for every task row in this view: the commands, the When
    /// sheet (WP-37b, ``SwiftUI/View/whenPickerHost(lists:selectedTask:)``), the Move to
    /// Project sheet and the priority dialog. Install it once per tab, on the navigation
    /// stack, so pushed lists share it.
    func taskRowActionsHost(lists: TaskLists) -> some View {
        modifier(TaskRowActionsHost(lists: lists))
    }
}

struct TaskRowActionsHost: ViewModifier {
    let lists: TaskLists

    @State private var model: TaskRowActionsModel
    @Environment(\.rowFocus) private var rowFocus

    init(lists: TaskLists) {
        self.lists = lists
        _model = State(initialValue: TaskRowActionsModel(lists: lists))
    }

    func body(content: Content) -> some View {
        content
            .environment(\.taskRowActions, model)
            .onAppear { model.rowFocus = rowFocus }
            .whenPickerHost(lists: lists)
            .sheet(item: $model.moving) { sheet in
                TaskRowMoveSheet(
                    lists: lists, shown: sheet.shown, current: SharedValue(sheet.task.projectID)
                ) { target in
                    model.move(in: sheet, to: target)
                } onCancel: {
                    model.moving = nil
                }
            }
            .confirmationDialog(
                Text("Priority", tableName: "RowActions"),
                isPresented: isPrioritizing,
                titleVisibility: .visible,
                presenting: model.prioritizing
            ) { task in
                ForEach(TaskRowPriorityOption.options(current: task.priority)) { option in
                    Button {
                        model.setPriority(task, option.level)
                    } label: {
                        TaskRowPriorityName(level: option.level)
                    }
                }
                Button(role: .cancel) {
                    model.prioritizing = nil
                } label: {
                    Text("Cancel", tableName: "RowActions")
                }
            } message: { task in
                Text(verbatim: TaskTitlePresentation.text(task.title))
            }
            // The menu bar's commands are dimmed under these (audit E-1).
            .coversWindow(while: model.moving != nil || model.prioritizing != nil)
    }

    private var isPrioritizing: Binding<Bool> {
        Binding {
            model.prioritizing != nil
        } set: { isPresented in
            if !isPresented { model.prioritizing = nil }
        }
    }
}

/// "Priority 1" … "Priority 3", "No Priority".
struct TaskRowPriorityName: View {
    let level: Int

    var body: some View {
        if level == TaskItem.defaultPriority {
            Text("No Priority", tableName: "RowActions")
        } else {
            Text("Priority \(level)", tableName: "RowActions")
        }
    }
}

/// Move to Project from the row's swipe: No Project, then every project with
/// sub-projects indented, the current one checked. Also used for a batch selection and the
/// open task.
///
/// The sheet follows the window's projects while it is open, and a choice in it still means the
/// project from when it was opened. After a server restore another owner's can be in the same row
/// and look the same: it takes the tasks only once the sheet is opened again (issue #81).
struct TaskRowMoveSheet: View {
    let lists: TaskLists
    /// Taken when the user opened the sheet, not in a view: its state can start over meanwhile.
    let shown: ShownProjects
    /// The project that every task is in, checked in the list; `nil` when they are in different ones.
    let current: SharedValue<ProjectID?>?
    var canMoveTo: (ProjectID?) -> Bool = { _ in true }
    let onMove: (ShownProject?) -> Void
    let onCancel: () -> Void

    @ScaledMetric(relativeTo: .body) private var indent: CGFloat = 16

    var body: some View {
        NavigationStack {
            List(lists.moveOptions(current: current, in: shown), id: \.target) { option in
                Button {
                    onMove(option.target)
                } label: {
                    HStack(alignment: .firstTextBaseline) {
                        Label {
                            if let name = option.name {
                                Text(projectName: name)
                            } else {
                                Text("No Project", tableName: "RowActions")
                            }
                        } icon: {
                            Image(systemName: option.projectID == nil ? "tray" : "folder")
                                .accessibilityHidden(true)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, CGFloat(min(option.depth, 4)) * indent)
                        Spacer(minLength: 8)
                        if option.isCurrent {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.tint)
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(.rect)
                }
                .foregroundStyle(.primary)
                .disabled(!canMoveTo(option.projectID))
                .accessibilityAddTraits(option.isCurrent ? .isSelected : [])
                .accessibilityIdentifier("row-move-\(option.id)")
            }
            .navigationTitle(Text("Move to Project", tableName: "RowActions"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // Icon and title, like the When sheet's Cancel: on iPhone Duo's cover
                    // display sheets show their bars vertically, and only items with an
                    // icon go there (issue #187).
                    Button {
                        onCancel()
                    } label: {
                        Label {
                            Text("Cancel", tableName: "RowActions")
                        } icon: {
                            Image(systemName: "xmark")
                        }
                    }
                    .accessibilityIdentifier("row-move-cancel")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
#endif
