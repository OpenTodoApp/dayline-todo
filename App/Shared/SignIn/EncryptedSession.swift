import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// What the screens don't offer while the open account syncs encrypted (issue #81). The
/// encrypted transport refuses these changes, and one that is queued pauses the account's
/// whole sync:
/// - a repeat rule on a task outside shared projects (removing one is sent),
/// - every change of a reminder, and of a preference that syncs: "Show tasks assigned to
///   others", "Complete subtasks with parent" and the order by hand of Today and Upcoming,
/// - a new comment.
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

    /// Whether a repeat rule can be chosen. A subtask that is shared only through its parent
    /// counts as not shared.
    static func allowsRepeatRule(isEncrypted: Bool, isShared: Bool) -> Bool { !isEncrypted || isShared }

    /// What the + chip of a task's detail offers of `properties`.
    static func addable(
        _ properties: [TaskDetailProperty], isEncrypted: Bool, isShared: Bool
    ) -> [TaskDetailProperty] {
        properties.filter { property in
            switch property {
            case .repeat: allowsRepeatRule(isEncrypted: isEncrypted, isShared: isShared)
            case .reminder: !isEncrypted
            default: true
            }
        }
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
