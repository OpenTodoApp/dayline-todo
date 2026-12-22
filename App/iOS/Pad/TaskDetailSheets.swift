#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

extension View {
    /// The open task detail's sheets (``TaskDetailSheet``), presented by the shell or a task's
    /// own window rather than by the detail's screen. A window that crosses the size-class
    /// boundary replaces that screen; a sheet presented above the switch stays open, with what
    /// was typed in it (audit E-2).
    func taskDetailSheets(_ continuity: TaskDetailContinuity, lists: TaskLists) -> some View {
        modifier(TaskDetailSheets(continuity: continuity, lists: lists))
    }
}

private struct TaskDetailSheets: ViewModifier {
    let continuity: TaskDetailContinuity
    let lists: TaskLists

    func body(content: Content) -> some View {
        content
            .background {
                // In the background, so it doesn't meet the other sheets of the same view.
                Color.clear.sheet(item: sheet) { sheet in
                    if let model = continuity.model {
                        TaskDetailSheetContent(sheet: sheet, model: model, lists: lists) {
                            continuity.present(nil)
                        }
                    }
                }
            }
            // Kept, put away, or no longer in conflict: nothing is left to show.
            .onChange(of: continuity.isSheetSettled) { _, isSettled in
                if isSettled { continuity.present(nil) }
            }
            // The menu bar's commands are dimmed under it (audit E-1).
            .coversWindow(while: continuity.sheet != nil)
    }

    private var sheet: Binding<TaskDetailSheet?> {
        Binding {
            continuity.sheet
        } set: { sheet in
            continuity.present(sheet)
        }
    }
}

/// What a sheet of the task detail shows for `model`'s task. A choice applies through the
/// model at once and closes the sheet, so a task that the choice takes out of every list
/// (Someday) still shows its new plan in the detail.
struct TaskDetailSheetContent: View {
    let sheet: TaskDetailSheet
    let model: TaskDetailModel
    let lists: TaskLists
    let close: () -> Void

    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    /// Weekend's day (``WhenPreferences``), as the When picker reads it.
    @AppStorage(WhenPreferences.weekendDayKey) private var weekend = WhenWeekendDay.default

    var body: some View {
        switch sheet {
        case .when:
            // The When picker of WP-37b: a quick choice, a day or No Date applies at once.
            if let task = model.task {
                WhenPickerView(mode: .tasks([task]), style: .sheet) { choice, time in
                    close()
                    Task { await model.applyWhen(choice, time: time, calendar: calendar, weekend: weekend) }
                } onCancel: {
                    close()
                }
                .whenSheetPresentation()
            }
        case .deadline:
            // A choice, a day or No Deadline applies at once.
            if let task = model.task {
                TaskDetailDeadlineSheet(deadline: task.deadline) { day in
                    close()
                    Task { await model.setDeadline(day) }
                } onCancel: {
                    close()
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
        case .customRepeat:
            // Custom… of the Repeat chip (issue #312): a rule typed in upstream's grammar.
            if let task = model.task {
                RepeatCustomEditor(initial: task.serverFacts.recurrence) { rule in
                    close()
                    Task { await model.setRepeat(rule, calendar: calendar) }
                } onCancel: {
                    close()
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
        case .addToNote:
            TaskDetailAddToNote(lists: lists, taskID: model.taskID)
        case .refusedChange:
            // Keep Server's Version… (issue #299). Cancel keeps the user's values
            // (``TaskDetailSheet/closed(in:)``); keeping the server's version settles it.
            if let change = model.refusedChange {
                RefusedChangeSheet(
                    presentation: RefusedChangePresentation(
                        items: change.items, reason: change.reason, now: .now, calendar: calendar, locale: locale),
                    isFailed: model.keepServerVersionFailed,
                    onKeep: { _ = await model.keepServerVersion() },
                    onCancel: close)
            }
        case .noteConflict:
            // Compare Versions… (issue #27). The choice is for the versions shown: after
            // another change the model keeps both and the sheet shows the new ones.
            if let conflict = model.noteConflict {
                NoteDraftConflictSheet(
                    presentation: NoteDraftConflictPresentation(
                        draft: conflict.draft, storedNotes: conflict.storedNotes, locale: locale),
                    onKeep: { version in await model.resolveNoteConflict(conflict, keeping: version) },
                    onCancel: close)
            }
        case .subtaskSuggestions:
            // The model keeps the task it last saw, so the sheet stays when the task is
            // deleted meanwhile, and says so when the steps are added (issue #46).
            if let task = model.task {
                SubtaskSuggestionsSheet(lists: lists, detail: model, task: task)
            }
        }
    }
}

/// Add to Note… (issue #321) with a model of its own: it only queues the text, which the
/// detail's appends then list.
private struct TaskDetailAddToNote: View {
    @State private var appends: NoteAppendsModel

    init(lists: TaskLists, taskID: TaskID) {
        _appends = State(initialValue: lists.noteAppendsModel(taskID))
    }

    var body: some View {
        AddToNoteSheet(model: appends)
    }
}
#endif
