import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The controls follow the repository's encrypted write checks (issue #81).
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
        return properties
    }

    static func canChange(_ property: TaskDetailProperty, isEncrypted: Bool, isShared: Bool) -> Bool {
        guard isEncrypted else { return true }
        return isShared ? property == .when || property == .priority : true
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
