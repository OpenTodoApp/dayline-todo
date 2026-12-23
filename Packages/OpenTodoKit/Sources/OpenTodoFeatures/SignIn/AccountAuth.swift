import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
import Synchronization

/// The credentials of an account could not be read from the ``CredentialStore`` (a locked
/// Keychain before the first unlock, a Keychain that refuses): nothing is known about
/// them, so no request is sent. Not a rejection: the next request reads them again (issue
/// #387). Never carries a secret.
public struct AccountCredentialsUnavailable: Error, Hashable, Sendable {
    public var error: CredentialStoreError

    public init(_ error: CredentialStoreError) {
        self.error = error
    }
}

/// The ``AuthProvider`` of a stored account: its OpenTodo token and its Access credential,
/// read from the ``CredentialStore`` once and kept in memory, so a request costs no
/// Keychain read.
///
/// **A store that could not be read is not "no token"** (issue #387): the provider then
/// knows nothing about the account's credentials, reads them again before the next
/// request, and throws ``AccountCredentialsUnavailable`` while it still cannot. So a
/// request never leaves without a token only because the Keychain was locked, and the
/// server never answers 401 to it.
///
/// When a response proves a credential works (``AuthEvent``) for the first time, the
/// acceptance is written next to it (``CredentialStore/markAccepted(_:for:at:)``), so after
/// a relaunch a rejection is still `accessExpired` / `expired`, not a first-time
/// `accessGate` / `unauthorized` (lead note on issue #16).
///
/// The credentials are attached by ``OpenTodoClient`` only to requests for the configured
/// origin (docs/cloudflare.md, "No credentials to the wrong host").
public final class AccountAuth: AuthProvider {
    struct State {
        var revoked = false
        var token: String?
        var access: String?
        var tokenAccepted: Bool
        var accessAccepted: Bool
        /// Set while the store could not be read: the error of the last try.
        var readError: CredentialStoreError?
    }

    public let accountID: AccountID
    private let state: Mutex<State>
    private let store: any CredentialStore
    private let now: @Sendable () -> Date

    init(
        accountID: AccountID, token: StoredCredential?, access: StoredCredential?, store: any CredentialStore,
        readError: CredentialStoreError? = nil, now: @escaping @Sendable () -> Date
    ) {
        self.accountID = accountID
        self.store = store
        self.now = now
        state = Mutex(
            State(
                token: token?.value, access: access?.value, tokenAccepted: token?.wasAccepted ?? false,
                accessAccepted: access?.wasAccepted ?? false, readError: readError))
    }

    /// The credentials of `account` as `store` has them now; when it cannot be read, a
    /// provider that reads again before its first request.
    convenience init(
        accountID: AccountID, readingFrom store: any CredentialStore, now: @escaping @Sendable () -> Date
    ) {
        do {
            let token = try store.credential(.openTodoToken, for: accountID)
            let access = try store.credential(.accessToken, for: accountID)
            self.init(accountID: accountID, token: token, access: access, store: store, now: now)
        } catch {
            self.init(accountID: accountID, token: nil, access: nil, store: store, readError: error, now: now)
        }
    }

    /// Whether an OpenTodo token is loaded.
    public var hasToken: Bool { state.withLock { $0.token != nil } }

    /// Why the account's credentials are not known yet: the store's error at the last try
    /// to read them. `nil` once they were read, or set by a sign-in.
    public var readError: CredentialStoreError? { state.withLock { $0.readError } }

    /// Reads the credentials again when the last try could not. What a sign-in or an Access
    /// re-login put in memory meanwhile is kept.
    /// - Returns: whether the credentials are known now.
    @discardableResult
    public func reloadIfNeeded() -> Bool {
        guard state.withLock({ $0.readError != nil }) else { return true }
        let token: StoredCredential?
        let access: StoredCredential?
        do {
            token = try store.credential(.openTodoToken, for: accountID)
            access = try store.credential(.accessToken, for: accountID)
        } catch {
            state.withLock { state in
                if state.readError != nil { state.readError = error }
            }
            return state.withLock { $0.readError == nil }
        }
        state.withLock { state in
            guard state.readError != nil else { return }
            state.readError = nil
            if state.token == nil, let token {
                state.token = token.value
                state.tokenAccepted = token.wasAccepted
            }
            if state.access == nil, let access {
                state.access = access.value
                state.accessAccepted = access.wasAccepted
            }
        }
        return true
    }

    public func authorization() async throws -> Authorization {
        if !reloadIfNeeded(), let error = readError { throw AccountCredentialsUnavailable(error) }
        let current = state.withLock { $0 }
        guard !current.revoked else { throw CancellationError() }
        var headers = HTTPHeaders()
        if let token = current.token { headers["Authorization"] = "Bearer \(token)" }
        if let access = current.access { headers["cf-access-token"] = access }
        return Authorization(
            headers: headers,
            token: current.token == nil ? nil : (current.tokenAccepted ? .previouslyAccepted : .neverAccepted),
            access: current.access == nil ? nil : (current.accessAccepted ? .previouslyAccepted : .neverAccepted))
    }

    public func record(_ event: AuthEvent) async {
        let kind: CredentialKind
        let isNew: Bool
        switch event {
        case .accessCredentialAccepted:
            kind = .accessToken
            isNew = state.withLock { state in
                defer { state.accessAccepted = true }
                return state.access != nil && !state.accessAccepted
            }
        case .tokenAccepted:
            kind = .openTodoToken
            isNew = state.withLock { state in
                defer { state.tokenAccepted = true }
                return state.token != nil && !state.tokenAccepted
            }
        }
        guard isNew else { return }
        // Best effort: if the Keychain is locked, the next acceptance writes it.
        if (try? store.markAccepted(kind, for: accountID, at: now())) == nil {
            state.withLock { state in
                if kind == .accessToken { state.accessAccepted = false } else { state.tokenAccepted = false }
            }
        }
    }

    /// Invalidate clients that still retain this provider after removal.
    func revoke() {
        state.withLock { state in
            state = State(revoked: true, token: nil, access: nil, tokenAccepted: false, accessAccepted: false)
        }
    }

    /// Replaces the credentials in memory (after a sign-in).
    func update(token: StoredCredential?, access: StoredCredential?) {
        state.withLock { state in
            guard !state.revoked else { return }
            state = State(
                token: token?.value, access: access?.value, tokenAccepted: token?.wasAccepted ?? false,
                accessAccepted: access?.wasAccepted ?? false)
        }
    }

    /// The OpenTodo token the account's clients send now, and whether it was accepted
    /// before; `nil` when none is loaded. The Access re-login checks with this one: it is
    /// the token in use, also when the Keychain could not keep it (the account then works
    /// for this launch only) or cannot be read right now.
    var currentToken: (value: String, wasAccepted: Bool)? {
        state.withLock { state in state.token.map { ($0, state.tokenAccepted) } }
    }

    /// The Access credential the account's clients send now, if any.
    var currentAccess: String? { state.withLock { $0.access } }

    /// Replaces the Access credential in memory and keeps the token (after an Access
    /// re-login). With `token`, also loads a token the provider did not have (the Keychain
    /// could not be read when the provider was made).
    func updateAccess(_ access: StoredCredential?, adopting token: (value: String, wasAccepted: Bool)? = nil) {
        state.withLock { state in
            guard !state.revoked else { return }
            if state.token == nil, let token {
                state.token = token.value
                state.tokenAccepted = token.wasAccepted
            }
            state.access = access?.value
            state.accessAccepted = access?.wasAccepted ?? false
            // Both credentials are in memory now, checked by the server just before.
            if state.token != nil { state.readError = nil }
        }
    }
}

/// The transport of a stored account's client (``AccountManager/client(for:transport:)``):
/// it tells a rejection of the account's credential from one of a credential that a sign-in
/// has replaced.
///
/// A request can still be on its way with the old token, or the old Access credential, when
/// the account gets a new one. Its rejection says nothing about the new one, but would mark
/// the account and pause its sync again right after the user signed in. Such an answer counts
/// as none (`AppError.timeout`, which needs no sign-in): a request that is safe to repeat is
/// repeated by the client from the start, with the new credential. Nothing is sent from here,
/// so no request goes out with a credential that its profile check did not use.
///
/// Every other answer passes unchanged, a rejection of the credential that was not replaced
/// included. So does the head of a live-updates stream: a stream marks no account, it waits
/// and connects again.
struct RenewedCredentialTransport: HTTPStreamingTransport {
    private let wrapped: any HTTPTransport
    private let auth: AccountAuth

    init(_ wrapped: any HTTPTransport, auth: AccountAuth) {
        self.wrapped = wrapped
        self.auth = auth
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let response = try await wrapped.send(request)
        if isRejectionOfReplacedCredential(response, to: request) { throw AppError.timeout() }
        return response
    }

    func open(_ request: HTTPRequest) async throws -> HTTPStreamResponse {
        guard let streaming = wrapped as? any HTTPStreamingTransport else { throw AppError.contract() }
        return try await streaming.open(request)
    }

    private func isRejectionOfReplacedCredential(_ response: HTTPResponse, to request: HTTPRequest) -> Bool {
        // A request without the token (the health route) was not turned down for it.
        let token = request.headers["Authorization"]
        let tokenWasReplaced = token != nil && token != auth.currentToken.map { "Bearer \($0.value)" }
        // One without an Access credential was, when the account has one by now.
        let accessWasReplaced = request.headers["cf-access-token"] != auth.currentAccess
        guard tokenWasReplaced || accessWasReplaced, let origin = Origin(request.url) else { return false }
        let context = ClassificationContext(serverOrigin: origin, requestURL: request.url, method: request.method)
        switch ResponseClassifier.classify(response, context: context) {
        case .failure(.accessGate), .failure(.accessExpired):
            return accessWasReplaced
        case .failure(.unauthorized), .failure(.expired):
            return tokenWasReplaced
        case let .refusal(refusal):
            return tokenWasReplaced && refusal.isScopeProblem
        case .success, .followRedirect, .failure:
            return false
        }
    }
}

/// An ``HTTPTransport`` that can be paused: while an account needs a new sign-in, every
/// request fails at once with that error instead of going to the network (docs/design.md,
/// "Background sync pauses instead of failing repeatedly"). Nothing is dropped: the sync
/// engine keeps the changes in the outbox (marked failed) until ``LiveRepository``'s
/// `retryFailed()` after the new sign-in. Streams (``open(_:)``, the live-updates stream)
/// are refused the same way while paused.
package final class PausableTransport: HTTPStreamingTransport {
    private let wrapped: any HTTPTransport
    private let pausedBy = Mutex<AppError?>(nil)

    package init(_ wrapped: any HTTPTransport) {
        self.wrapped = wrapped
    }

    /// One server rejecting its token must not pause the other accounts' reminder refreshes.
    func independentChannel() -> PausableTransport { PausableTransport(wrapped) }

    /// The error requests fail with while paused.
    package var pauseReason: AppError? { pausedBy.withLock { $0 } }

    package func pause(because error: AppError) {
        pausedBy.withLock { $0 = error }
    }

    package func resume() {
        pausedBy.withLock { $0 = nil }
    }

    package func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        if let error = pausedBy.withLock({ $0 }) { throw error }
        return try await wrapped.send(request)
    }

    /// Opens a stream through the wrapped transport; `AppError.contract` when it cannot
    /// stream.
    package func open(_ request: HTTPRequest) async throws -> HTTPStreamResponse {
        if let error = pausedBy.withLock({ $0 }) { throw error }
        guard let streaming = wrapped as? any HTTPStreamingTransport else { throw AppError.contract() }
        return try await streaming.open(request)
    }
}
