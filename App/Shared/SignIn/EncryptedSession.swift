import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The controls follow the repository's encrypted write checks (issue #81).
/// Personal repeat rules can be removed. Shared edits require an explicit approval
/// that covers the particular change. Neither path supports adding a rule.
///
/// Completing or skipping an occurrence of a repeating task goes through the server, which
/// an encrypted session doesn't ask; it is refused before anything is queued.
///
/// What is stored still shows. Accounts without encryption keep every control
/// (``SwiftUI/EnvironmentValues/isEncryptedSession`` is `false`).
enum EncryptedSession {
    /// Whether the open account syncs encrypted: its sign-in says so, or its session found
    /// out. A session still asking the server (`verifying`) doesn't count by itself.
    static func isOpen(encryptionEnabled: Bool?, status: EncryptedSessionStatus?) -> Bool {
        if encryptionEnabled == true { return true }
        return switch status {
        case nil, .verifying, .ordinary: false
        case .locked, .unlocked, .transferPaused, .blocked: true
        }
    }

    /// Of the properties in the chip menu, shared edit approval covers dates and priorities.
    static func addable(
        _ properties: [TaskDetailProperty], isEncrypted: Bool, isShared: Bool
    ) -> [TaskDetailProperty] {
        guard isEncrypted else { return properties }
        if isShared { return properties.filter { $0 == .when || $0 == .priority } }
        return properties.filter { $0 != .repeat && $0 != .reminder }
    }

    static func canChange(_ property: TaskDetailProperty, isEncrypted: Bool, isShared: Bool) -> Bool {
        guard isEncrypted else { return true }
        return isShared ? property == .when || property == .priority : property != .reminder
    }

    /// Whether a row offers `action` for `task`: never Skip in an encrypted session.
    static func offers(_ action: TaskRowAction, for task: TaskItem, isEncrypted: Bool) -> Bool {
        action.applies(to: task) && !(isEncrypted && action == .skip)
    }

    /// Why a control is off, in the words of the "Encrypted sync paused" banner.
    static var unsupportedChange: Text {
        Text("Encrypted sync does not support this change yet.", tableName: "AccountUnlock")
    }

    /// ``unsupportedChange`` as a string, for VoiceOver's announcements and `Text(verbatim:)`.
    static func unsupportedChangeText(locale: Locale) -> String {
        String(localized: "Encrypted sync does not support this change yet.", table: "AccountUnlock", locale: locale)
    }

    // MARK: - What to do instead

    /// Why Quick Add cannot save a repeating task.
    static func refusedRepeatText(locale: Locale) -> String {
        String(
            localized:
                "Dayline can’t repeat tasks in an encrypted account yet. Remove the repetition to add this task.",
            table: "AccountUnlock", locale: locale)
    }

    /// Why a repeating task, with a date or without, was not completed.
    static var refusedCompletion: Text {
        Text(
            "Dayline can’t complete this repeating task in an encrypted account yet. Complete it in the OpenTodo web app.",
            tableName: "AccountUnlock")
    }

    /// Why a task's comments have no field for a new one.
    static func refusedCommentText(locale: Locale) -> String {
        String(
            localized: "Dayline can’t add comments in an encrypted account yet. Add them in the OpenTodo web app.",
            table: "AccountUnlock", locale: locale)
    }
}

extension AccountSession {
    /// Whether the open account syncs encrypted (``EncryptedSession``).
    var isEncryptedSession: Bool {
        EncryptedSession.isOpen(
            encryptionEnabled: account?.account.encryptionEnabled, status: encryptedSessionStatus)
    }
}

extension EnvironmentValues {
    /// Whether the window's account syncs encrypted (``EncryptedSession``); `false` on
    /// fixture and demo data.
    @Entry var isEncryptedSession = false
}
