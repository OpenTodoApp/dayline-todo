import OpenTodoModel
import Synchronization

/// Who the server said is signed in, on an account it explicitly reported as not encrypted.
package struct OrdinaryProfile: Sendable, Hashable {
    /// The server that answered.
    package let server: ServerConfiguration
    /// `user.id` of the answer; never empty.
    package let userID: String

    package init(server: ServerConfiguration, userID: String) {
        self.server = server
        self.userID = userID
    }
}

/// What the profile checks of an ordinary client found last
/// (``OpenTodoClient/requiringOrdinaryAccount(userID:reportingTo:)``). It asks nothing
/// itself: the checks run before the client's own requests anyway.
///
/// Only an explicit `encryption.enabled: false` for the expected user confirms anything.
/// A later check that fails, or does not say, takes the confirmation back, and one that
/// reports encryption or another user stops private requests until a new sign-in.
///
/// Encryption is also kept apart from the other refusals (``takeReportedEncryption()``): the
/// error of the request is that of an expired token, but the account's names and titles must
/// leave the widgets then (issue #128).
package final class OrdinaryAccountCheck: Sendable {
    private struct State {
        /// Checks are numbered from 1 in the order they start.
        var started = 0
        /// The newest check that counts; what older ones still bring is ignored.
        var settled = 0
        var signIn = 0
        var isRefused = false
        var confirmed: OrdinaryProfile?
        /// Encryption was reported to this sign-in, and nobody took note yet.
        var reportsEncryption = false
        var onEncryptionReport: (@Sendable (OrdinaryAccountCheck) -> Void)?
    }

    private let state = Mutex(State())

    package init() {}

    /// The profile that the latest check confirmed as not encrypted, or `nil`.
    package var confirmed: OrdinaryProfile? { state.withLock { $0.confirmed } }

    /// Forgets what was confirmed, also by checks that still run: a new sign-in, or a
    /// credential that stopped working, needs a check of its own.
    package func reset(signedIn: Bool = true) {
        state.withLock { state in
            state.signIn += 1
            state.isRefused = !signedIn
            state.settled = state.started
            state.confirmed = nil
            state.reportsEncryption = false
        }
    }

    /// Whether the server explicitly said `encryption.enabled: true` for this account since the
    /// last sign-in; `true` only once for each report.
    package func takeReportedEncryption() -> Bool {
        state.withLock { state in
            defer { state.reportsEncryption = false }
            return state.reportsEncryption
        }
    }

    /// Calls `act` when a check reports encryption, whichever request it was for. A sync tells it
    /// with its status too; a place search or Quick Add's parse doesn't.
    package func onEncryptionReport(_ act: @escaping @Sendable (OrdinaryAccountCheck) -> Void) {
        state.withLock { $0.onEncryptionReport = act }
    }

    func begin() -> Int {
        state.withLock { state in
            state.started += 1
            return state.started
        }
    }

    /// Ends the check with this number; `profile` is `nil` when it confirmed nothing.
    func end(_ check: Int, confirming profile: OrdinaryProfile?) {
        state.withLock { state in
            guard check > state.settled else { return }
            state.settled = check
            state.confirmed = state.isRefused ? nil : profile
        }
    }

    /// Capture before asking for credentials, including across redirects.
    var signIn: Int { state.withLock { $0.signIn } }

    /// A refusal wins over a concurrent ordinary answer for this sign-in. An old answer
    /// must neither authorize an upload nor reject a fresh sign-in.
    /// - Parameter reportsEncryption: it doesn't match because this account is encrypted now.
    func authorize(_ signIn: Int, matches: Bool, reportsEncryption: Bool = false) throws {
        let (isRefused, report) = try state.withLock {
            state -> (Bool, (@Sendable (OrdinaryAccountCheck) -> Void)?) in
            guard signIn == state.signIn else { throw CancellationError() }
            if !matches {
                state.isRefused = true
                state.confirmed = nil
                if reportsEncryption { state.reportsEncryption = true }
            }
            return (state.isRefused, matches || !reportsEncryption ? nil : state.onEncryptionReport)
        }
        report?(self)
        if isRefused { throw AppError.expired }
    }
}
