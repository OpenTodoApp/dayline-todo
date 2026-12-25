import Foundation
import OpenTodoDesignSystem
import OpenTodoFeatures

extension UndoActionText {
    /// The app's status text, also announced by both window shells after a write.
    static func announcement(for action: UndoAction) -> String {
        switch action {
        case let .completed(title):
            TaskActionFeedback.completion(title: title, isCompleted: true, locale: TaskActionFeedback.appLocale)
        case let .reopened(title):
            TaskActionFeedback.completion(title: title, isCompleted: false, locale: TaskActionFeedback.appLocale)
        default:
            localized(action)
        }
    }

    static func localized(_ action: UndoAction) -> String {
        // An encrypted title is named "Encrypted title", never by its stored value; an
        // encrypted name "Encrypted project" (or section, label, issue #32).
        let text = UndoActionText(
            action.showingTitles { TaskTitlePresentation.text($0) }.showingNames(StructureText.shownName))
        let format = Bundle.main.localizedString(forKey: text.key, value: nil, table: text.table)
        return text.filling(format, locale: .current)
    }
}

extension TaskActionFeedback {
    @MainActor
    static func postReversal(of action: UndoAction, isRedo: Bool) {
        ActionAnnouncement.success(reversalText(of: action, isRedo: isRedo)).post()
    }

    /// For changes with a known inverse, say what was restored or reopened. Other
    /// edits report the reversal with the original change's description.
    static func reversalText(of action: UndoAction, isRedo: Bool) -> String {
        let locale = appLocale
        return switch (isRedo, action) {
        case (false, let .completed(title)):
            completion(title: title, isCompleted: false, locale: locale)
        case (false, let .completedOccurrence(occurrence)):
            completion(title: occurrence.title, isCompleted: false, locale: locale)
        case (false, let .reopened(title)):
            completion(title: title, isCompleted: true, locale: locale)
        case (false, let .completedTasks(count)):
            UndoActionText.localized(.reopenedTasks(count: count))
        case (false, let .reopenedTasks(count)):
            UndoActionText.localized(.completedTasks(count: count))
        case (false, let .deleted(title)):
            restored(title: title, locale: locale)
        case (false, let .deletedTasks(count)):
            restored(count: count, locale: locale)
        default:
            reversal(UndoActionText.announcement(for: action), isRedo: isRedo, locale: locale)
        }
    }
}
