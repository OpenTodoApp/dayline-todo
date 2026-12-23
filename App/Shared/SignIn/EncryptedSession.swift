import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// What the views need to know about an encrypted session (issue #81).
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

    /// Why an encrypted account did not complete or skip a repeating task that has a date: it
    /// needs a confirmation that can't be shown, or has other encrypted details such as a place. `nil` for
    /// every other failure, also a server that is too old for it, which has a text of its own
    /// (`AppError.contract`).
    static func refusedOccurrence(in failure: WriteFailure, isEncrypted: Bool) -> Text? {
        guard isEncrypted else { return nil }
        return switch failure.refusedOccurrence {
        case .completion:
            Text(
                "Dayline can’t complete this repeating task in an encrypted account yet. Complete it in the OpenTodo web app.",
                tableName: "AccountUnlock")
        case .skip:
            Text(
                "Dayline can’t skip this repeating task in an encrypted account yet. Skip it in the OpenTodo web app.",
                tableName: "AccountUnlock")
        case .undated, nil: nil
        }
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
