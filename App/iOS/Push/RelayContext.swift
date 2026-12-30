#if os(iOS)
import Foundation
import OpenTodoFeatures

/// A web session can register push only for the same server and user as the open API session.
/// A server-wide relay for a different app cannot wake this app's APNs topic.
struct RelayContext: Equatable, Sendable {
    static let trustedRelay = "https://push.dayline-todo.app"
    let environment: String
    let accountID: String
    let server: String
    let userID: String

    init?(account: StoredAccount, relay: String?, environment: String?) {
        guard relay == Self.trustedRelay, let environment,
            environment == "development" || environment == "production",
            account.status == .active, account.account.connectionMode == .tunnelOnly,
            let userID = account.account.userID, !userID.isEmpty
        else { return nil }
        guard let origin = RelayOrigin(account.account.server.url.absoluteString) else { return nil }
        self.environment = environment
        self.accountID = account.id.rawValue
        self.userID = userID
        server = origin.value
    }

    /// An isolated web sign-in that could not be adopted should not leave a usable
    /// session on the server. An unreachable server will expire it on its own.
    func endSession(_ cookie: String) {
        guard
            let client = try? RelayClient(
                server: server, relay: Self.trustedRelay, userID: userID, sessionCookie: cookie)
        else { return }
        Task { await client.endSession() }
    }

    /// A fresh process has no decryption key yet. Preserve this user's enrollment until
    /// unlock, without contacting the server or making another account eligible.
    func waitsForUnlock(_ access: NotificationPrivacy.Access, saved: RelayOwner) -> Bool {
        (access == .waiting || access == .locked) && owner(deviceID: saved.deviceID) == saved
    }

    func owner(deviceID: String) -> RelayOwner {
        RelayOwner(
            accountID: accountID, server: server, relay: Self.trustedRelay,
            userID: userID, environment: environment, deviceID: deviceID)
    }
}

/// No task, credential, account or destination ever comes from a notification.
nonisolated enum RelayWake: Equatable {
    case refresh, due

    init?(_ info: [AnyHashable: Any]) {
        func one(_ value: Any?) -> Bool {
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return false }
            return number == 1
        }
        guard one(info["v"]), let aps = info["aps"] as? [String: Any] else { return nil }
        if one(aps["content-available"]), aps["alert"] == nil, aps["category"] == nil {
            self = .refresh
        } else if one(aps["mutable-content"]), aps["category"] as? String == "opentodo.reminder",
            let alert = aps["alert"] as? [String: Any],
            alert["title-loc-key"] as? String == "PUSH_DUE_TITLE",
            alert["loc-key"] as? String == "PUSH_DUE_BODY"
        {
            self = .due
        } else {
            return nil
        }
    }
}
#endif
