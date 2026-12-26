#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI
import UIKit

/// The Task menu's actions on the open task, in the shell and in a task's own window. They
/// go through the detail's model, so they take turns with what is being typed there.
@Observable
@MainActor
final class OpenTaskActions {
    let continuity: TaskDetailContinuity
    /// The task to open when the open one leaves the list beside it.
    let handOver = OpenTaskHandOver()
    /// The sheets of When… and Move to Project….
    fileprivate var scheduling: Target?
    fileprivate(set) var moving: MoveSheet?

    /// The detail a sheet acts on. It stays the same when another task opens meanwhile.
    fileprivate struct Target: Identifiable {
        let model: TaskDetailModel
        var id: ObjectIdentifier { ObjectIdentifier(model) }
    }

    /// Move to Project… from when the user opened it, for the detail of that moment.
    struct MoveSheet: Identifiable {
        let id = UUID()
        let model: TaskDetailModel
        /// The projects that a choice in it is about (issue #81).
        let shown: ShownProjects
    }

    init(continuity: TaskDetailContinuity) {
        self.continuity = continuity
    }

    var isCovered: Bool { scheduling != nil || moving != nil }

    /// What the Task menu shows for the open task; `nil` without one.
    var state: PadTaskState? {
        guard let model = continuity.model, let task = model.task else { return nil }
        let canEdit = !model.isReadOnly
        let canComplete = task.isCompleted ? model.team?.reopenDecision(for: task).isAllowed ?? true : true
        return PadTaskState(
            isCompleted: task.isCompleted,
            isSkipped: task.isSkippedOccurrence,
            priority: task.priority,
            canToggleCompletion: canEdit && canComplete,
            canSkip: canEdit && task.canActOnOccurrence,
            canEdit: canEdit,
            canEditTitle: canEdit && task.canEditTitle,
            // ⌘⌫ deletes text while the keyboard is in a field, as on the Mac (issue #422).
            canDelete: canEdit && task.canDelete && continuity.editedField == nil)
    }

    // MARK: - The Task menu's commands, on the open task. Each does nothing when it can't run.

    func toggleCompletion() {
        guard state?.canToggleCompletion == true, let model = continuity.model else { return }
        toggleCompletion(model)
    }

    func skip() {
        guard state?.canSkip == true, let model = continuity.model else { return }
        Task { await model.skipOccurrence() }
    }

    /// When….
    func schedule() {
        guard state?.canEdit == true, let model = continuity.model else { return }
        scheduling = Target(model: model)
    }

    /// Move to Project….
    func move() {
        guard state?.canEdit == true, let model = continuity.model else { return }
        moving = MoveSheet(model: model, shown: model.projects.shownNow)
    }

    func setPriority(_ level: Int) {
        guard state?.canEdit == true, let model = continuity.model else { return }
        Task { await model.setPriority(level) }
    }

    func editTitle() {
        guard state?.canEditTitle == true else { return }
        continuity.edit(.title)
    }

    /// - Parameter close: Closes the detail once the task is deleted, unless the next row of
    ///   the list opens in its place.
    func delete(close: @escaping @MainActor () -> Void) {
        guard state?.canDelete == true, let model = continuity.model else { return }
        delete(model, close: close)
    }

    private func toggleCompletion(_ model: TaskDetailModel) {
        let wasCompleted = model.task?.isCompleted
        handOver.expectRemoval(of: model.taskID)
        Task {
            await model.toggleCompletion()
            // Nothing was stored: the row stays, and so does the open task. A repeating task
            // stays open too and moves to its next date, which can also take its row.
            if model.task?.isCompleted == wasCompleted, model.task?.isRecurring != true { handOver.cancel() }
        }
    }

    private func delete(_ model: TaskDetailModel, close: @escaping @MainActor () -> Void) {
        let route = SelectionCommandRoute.delete(
            isEditingText: FirstResponder.isEditingText, isCovered: isCovered || WindowCover.isPresented)
        guard route == .selection else { return }
        let handsOver = handOver.expectRemoval(of: model.taskID)
        Task {
            if await model.delete() {
                // Beside a list its next row opens instead (``OpenTaskHandOver``).
                if !handsOver { close() }
            } else {
                handOver.cancel()
            }
        }
    }

    /// The choice in `sheet`. Only the first one counts: another tap can come while the sheet closes.
    func move(in sheet: MoveSheet, to target: ShownProject?) {
        guard moving?.id == sheet.id else { return }
        moving = nil
        let model = sheet.model
        handOver.expectRemoval(of: model.taskID)
        Task { await model.move(to: target) }
    }
}

/// What the Task menu shows for the open task (``OpenTaskActions/state``), compared by value.
struct PadTaskState: Equatable {
    /// Complete reads Mark as Not Done.
    var isCompleted: Bool
    var isSkipped: Bool
    /// 1 (highest) to 4 (none).
    var priority: Int
    var canToggleCompletion: Bool
    var canSkip: Bool
    /// When…, Move to Project… and Priority.
    var canEdit: Bool
    var canEditTitle: Bool
    var canDelete: Bool
}

extension View {
    /// The sheets of When… and Move to Project… in the Task menu.
    func openTaskSheets(_ actions: OpenTaskActions, lists: TaskLists) -> some View {
        modifier(OpenTaskSheets(actions: actions, lists: lists))
    }
}

private struct OpenTaskSheets: ViewModifier {
    @Bindable var actions: OpenTaskActions
    let lists: TaskLists

    @Environment(\.calendar) private var calendar
    @AppStorage(WhenPreferences.weekendDayKey) private var weekend = WhenWeekendDay.default

    func body(content: Content) -> some View {
        content
            .background {
                Color.clear.sheet(item: $actions.scheduling) { target in
                    let model = target.model
                    if let task = model.task {
                        WhenPickerView(mode: .tasks([task]), style: .sheet) { choice, time in
                            actions.scheduling = nil
                            Task { await model.applyWhen(choice, time: time, calendar: calendar, weekend: weekend) }
                        } onCancel: {
                            actions.scheduling = nil
                        }
                        .whenSheetPresentation()
                    }
                }
            }
            .background {
                Color.clear.sheet(item: $actions.moving) { sheet in
                    if let task = sheet.model.task {
                        TaskRowMoveSheet(
                            lists: lists, shown: sheet.shown, current: SharedValue(task.projectID)
                        ) { target in
                            actions.move(in: sheet, to: target)
                        } onCancel: {
                            actions.moving = nil
                        }
                    }
                }
            }
    }
}

/// Whether a sheet, a popover or a menu covers the window in use: also one the shell doesn't
/// know, such as the detail's Deadline sheet.
@MainActor
enum WindowCover {
    static var isPresented: Bool {
        isPresented(in: UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows))
    }

    /// The window in use is the key window, which has the keyboard. Several windows can be in
    /// the foreground side by side, and the app's scenes are a set without an order: the
    /// first active one was any of them (audit E-5).
    static func isPresented(in windows: [UIWindow]) -> Bool {
        windows.first(where: \.isKeyWindow)?.rootViewController?.presentedViewController != nil
    }
}
#endif
