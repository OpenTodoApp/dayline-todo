import OpenTodoCredentials
import OpenTodoDesignSystem
import OpenTodoFeatures
import SwiftUI

/// What a row about a signed-in server says of it. Only what this device knows for certain: of
/// a server that is not open that is its sign-in, never whether it can be reached.
struct ServerStatus: Equatable {
    enum Kind: Equatable {
        /// Its sign-in stopped working. Its data stays on this device.
        case needsSignIn
        /// The windows show it, and the device has no network connection.
        case offline
        /// The windows show it.
        case open
        case signedIn
    }

    let kind: Kind

    /// - Parameter needsSignIn: The open server's gate asks for a sign-in, although the stored one
    ///   works (issue #81).
    init(status: AccountStatus, needsSignIn: Bool = false, isOpen: Bool, isOffline: Bool) {
        if needsSignIn || status != .active {
            kind = .needsSignIn
        } else if isOpen {
            kind = isOffline ? .offline : .open
        } else {
            kind = .signedIn
        }
    }

    @MainActor
    static func of(_ server: StoredAccount, in accounts: AppAccounts?) -> ServerStatus {
        ServerStatus(
            status: server.status, needsSignIn: accounts?.session?.needsSignIn(to: server) == true,
            isOpen: accounts?.session?.account?.id == server.id,
            isOffline: accounts?.isOffline == true)
    }

    var needsSignIn: Bool { kind == .needsSignIn }

    var text: Text {
        switch kind {
        case .needsSignIn: Text("Sign In Again", tableName: "Servers")
        case .offline: Text("Offline", tableName: "Settings")
        case .open: Text("Currently Open", tableName: "Servers")
        case .signedIn: Text("Signed in", tableName: "Settings")
        }
    }

    /// An SF Symbol, where the state wants attention.
    var symbol: String? {
        switch kind {
        case .needsSignIn: "exclamationmark.triangle.fill"
        case .offline: "wifi.slash"
        case .open, .signedIn: nil
        }
    }

    /// Orange only for what the user can do something about.
    var style: AnyShapeStyle {
        needsSignIn ? AnyShapeStyle(StatusTint(.attention)) : AnyShapeStyle(.secondary)
    }
}

extension AccountSession {
    /// Whether `server` opens only after a new sign-in. The open server's gate can know more than
    /// the stored status: an encryption to confirm again leaves that as it is (issue #81).
    func needsSignIn(to server: StoredAccount) -> Bool {
        server.status != .active || (server.id == account?.id && gate.signInAgainReason != nil)
    }
}

extension AppAccounts {
    /// Whether the sign-in of any signed-in server stopped working.
    /// - Parameter account: Left out, for a place that says it of the open server itself.
    func needsSignIn(besides account: AccountID? = nil) -> Bool {
        session?.enrolledAccounts.contains { $0.id != account && $0.status != .active } == true
    }
}
