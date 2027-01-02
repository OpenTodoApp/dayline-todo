import Foundation
import Observation
import OpenTodoModel

/// The first-launch sign-in flow (docs/design.md, flow 1; docs/cloudflare.md):
///
///     server address → probe → [Access login (B) | service token (C) | –  (A)] → API token → done
///
/// A pure state machine over a ``SignInService``: views bind to the text fields, call
/// the `submit…` methods and ``recover(_:)``, and show ``step``, ``activity``,
/// ``error`` and ``inputProblem``. No SwiftUI, so every transition is tested on Linux.
///
/// Secrets: the typed API token and service token live in the text properties only
/// until they are accepted; then those properties are cleared and the values exist
/// only inside ``result`` as ``Secret``s, which never print their value.
@Observable
@MainActor
public final class SignInModel {
    /// The screen of the flow.
    public enum Step: Hashable, Sendable {
        /// Enter the server address.
        case server
        /// Cloudflare Access allows both login and service token: pick one.
        case accessChoice
        /// Mode B: explanation, "Continue in Browser" (when offered) and the login in the app.
        case accessLogin
        /// Mode C: Client ID and Client Secret.
        case serviceToken
        /// Paste the OpenTodo API token.
        case apiToken
        /// Signed in.
        case done
    }

    /// Work in progress; the screen shows progress and blocks the submit button.
    public enum Activity: Hashable, Sendable {
        case probing
        case accessLogin
        case checkingServiceToken
        case checkingToken
    }

    /// Input the app rejects before (or after) asking the server. Not an ``AppError``:
    /// nothing went wrong on the network.
    public enum InputProblem: Hashable, Sendable {
        case server(ServerAddress.Problem)
        /// Client ID or Client Secret is empty.
        case incompleteServiceToken
        case emptyToken
        /// The token works but cannot sync (`read` or `agent` scope); a Full token is needed.
        case tokenCannotSync(TokenScope)
        /// The server uses HTTP and the user has not allowed ``allowsUnencryptedConnection``
        /// for it: the token was not sent.
        case unencryptedConnectionNotAllowed
    }

    /// A text field the screen should focus.
    public enum Field: Hashable, Sendable {
        case server
        case serviceTokenClientID
        case serviceTokenClientSecret
        case apiToken
    }

    /// What the user can do about an ``error``. Mirrors the design system's
    /// `ErrorAction`, which the views map one to one.
    public enum Recovery: Hashable, Sendable {
        case retry
        case signIn
        case useServiceToken
        case signInWithAnotherAccount
        case pasteTokenAgain
    }

    // MARK: Input

    /// The server address as typed.
    public var serverText: String
    /// Mode C, Client ID as typed.
    public var serviceTokenClientID = ""
    /// Mode C, Client Secret as typed. Shown only in a secure field.
    public var serviceTokenClientSecret = ""
    /// The OpenTodo API token as typed. Shown only in a secure field.
    public var apiToken = ""

    // MARK: State

    public private(set) var step: Step = .server
    /// Earlier steps, for ``goBack()``.
    public private(set) var history: [Step] = []
    public private(set) var activity: Activity?
    /// The last failure, shown on the current step with its actions.
    public private(set) var error: AppError?
    public private(set) var inputProblem: InputProblem?
    /// The field to focus, set on every step change and after recovery.
    public private(set) var fieldToFocus: Field?
    /// The normalised address, once the probe has started.
    public private(set) var server: ServerAddress?
    public private(set) var probe: ServerProbe?
    /// The mode the flow is heading for, once the probe (or the user's choice) has
    /// decided it.
    public private(set) var connectionMode: ConnectionMode?
    /// Set when the flow is ``Step/done``.
    public private(set) var result: SignInResult?
    /// Whether the done step explains what end-to-end encryption means in Dayline (local
    /// unlock, shared workspaces, Apple integrations) before the gate stores credentials or
    /// begins the first sync: the verified `GET /api/v1/me` said the account is encrypted
    /// (``SignedInAccount/encryptionEnabled`` is `true`).
    public private(set) var showsEncryptionNotice = false
    /// The gate can still be counting unsent changes for an account switch.
    private var handedOff = false
    /// Where the latest Access login ran or runs (mode B): the web view or the system
    /// browser. The screen shows progress on that button; "Sign in", "Sign in with another
    /// account" and Retry use it again, and the account remembers it for "Sign in again".
    public private(set) var accessLoginRoute: AccessLoginRoute?

    /// Called by ``finish()`` with the result. The gate stores the account; WP-21 puts
    /// the credentials in the Keychain.
    public var onFinish: (@MainActor (SignInResult) -> Void)?
    /// Called as soon as the server said that the account is encrypted, also when the user then
    /// leaves the flow without finishing it: a stored account's lists must leave the widgets.
    var onEncryptionReport: (@MainActor (SignInResult) -> Void)?

    private let service: any SignInService
    private var accessCredential: AccessCredential?
    private var lastAttempt: Attempt?
    /// The HTTP server the user allowed the token to go to unencrypted
    /// (``allowsUnencryptedConnection``); `nil` until then and after a return to the server step.
    private var unencryptedConsent: ServerAddress?

    private enum Attempt: Hashable {
        case probe
        case accessLogin(freshSession: Bool, route: AccessLoginRoute)
        case serviceToken
        case apiToken
    }

    /// - Parameters:
    ///   - service: Probe, Access login and token checks.
    ///   - defaultServer: Pre-filled address, for example from the Info.plist key
    ///     `OpenTodoDefaultServerURL`. Empty when there is none.
    public init(service: any SignInService, defaultServer: String = "") {
        self.service = service
        serverText = defaultServer.trimmingCharacters(in: .whitespacesAndNewlines)
        fieldToFocus = .server
    }

    // MARK: Derived

    /// The Access methods the server allows, most preferred first; empty in mode A.
    public var accessMethods: [AccessMethod] {
        guard case let .cloudflareAccess(methods) = probe?.protection else { return [] }
        return methods
    }

    /// Whether the Access login step can offer the service token as an alternative.
    public var offersServiceTokenAlternative: Bool { accessMethods.contains(.serviceToken) }

    /// Whether the service token step can offer the Access login as an alternative.
    public var offersLoginAlternative: Bool { accessMethods.contains(.login) }

    /// Whether the Access login step offers the system browser ("Continue in Browser",
    /// issue #115) next to the login inside the app.
    public var offersBrowserLogin: Bool { service.offersBrowserAccessLogin }

    public var isWorking: Bool { activity != nil }

    /// Whether the user allowed the API token to go to this HTTP server unencrypted (audit R5).
    /// A server on the local network may use HTTP, which neither proves who answers nor
    /// encrypts the token, so the token step sends nothing to it until the user turns this on.
    /// It holds for the current ``server`` only: another address, or the same one entered
    /// again on the server step, asks again. Always `false` for HTTPS, where it is not asked.
    public var allowsUnencryptedConnection: Bool {
        get {
            guard let server, server.usesHTTP else { return false }
            return unencryptedConsent == server
        }
        set {
            unencryptedConsent = newValue && server?.usesHTTP == true ? server : nil
            if newValue, inputProblem == .unencryptedConnectionNotAllowed { inputProblem = nil }
        }
    }

    public var canGoBack: Bool {
        !history.isEmpty && !isWorking && !handedOff && (step != .done || showsEncryptionNotice)
    }

    /// Whether the flow has not reached the token step yet. An error shown here is never about
    /// the API token, and there is no field to paste one into: the screen passes this on as the
    /// design system's `ErrorContext`, so the banner and ``recoveries`` offer the same actions.
    public var precedesTokenEntry: Bool { step.flowOrder < Step.apiToken.flowOrder }

    /// What the user can do about the current ``error``, most important first, in the
    /// design system's order (`ErrorPresentation`). Empty when only going back helps.
    public var recoveries: [Recovery] {
        guard let error else { return [] }
        if precedesTokenEntry, error.concernsAPIToken { return [.retry] }
        return Self.recoveries(for: error)
    }

    /// The recoveries for `error` once there is a token, matching the design system's
    /// `ErrorPresentation`.
    public static func recoveries(for error: AppError) -> [Recovery] {
        switch error {
        case .offline, .certificate, .tunnelUnavailable, .timeout, .challenge, .rateLimited, .server: [.retry]
        case .accessGate: [.signIn, .useServiceToken]
        case .accessExpired, .expired: [.signIn]
        case .accessDenied: [.signInWithAnotherAccount]
        case .unauthorized, .insufficientScope: [.pasteTokenAgain]
        case .contract: []
        }
    }

    // MARK: Actions

    /// Normalises the typed address and probes it.
    public func submitServer() async {
        guard !isWorking, step == .server else { return }
        let address: ServerAddress
        do {
            address = try ServerAddress(parsing: serverText)
        } catch {
            inputProblem = .server(error)
            self.error = nil
            fieldToFocus = .server
            return
        }
        // Keep drafts for retries on the same server. Clear them before a
        // different server is probed, even if that probe fails.
        if let server, server != address {
            apiToken = ""
            serviceTokenClientID = ""
            serviceTokenClientSecret = ""
        }
        serverText = address.signInText
        server = address
        await runProbe()
    }

    /// Picks login or service token when the server allows both.
    public func choose(_ method: AccessMethod) {
        guard !isWorking, step == .accessChoice || step == .accessLogin || step == .serviceToken else { return }
        accessCredential = nil
        connectionMode = method.connectionMode
        move(to: method == .login ? .accessLogin : .serviceToken)
    }

    /// Starts the Cloudflare Access login (mode B) in the app's web view or, with
    /// `.systemBrowser`, in the system browser (when ``offersBrowserLogin``).
    public func signInWithCloudflare(route: AccessLoginRoute = .webView) async {
        guard !isWorking, step == .accessLogin else { return }
        guard route == .webView || offersBrowserLogin else { return }
        await runAccessLogin(freshSession: false, route: route)
    }

    /// Checks the entered service token (mode C).
    public func submitServiceToken() async {
        guard !isWorking, step == .serviceToken else { return }
        await runServiceTokenCheck()
    }

    /// Checks the pasted OpenTodo API token.
    public func submitAPIToken() async {
        guard !isWorking, step == .apiToken else { return }
        await runTokenCheck()
    }

    /// Carries out what the user picked on the error banner. Only the current
    /// ``recoveries`` are accepted.
    public func recover(_ recovery: Recovery) async {
        guard !isWorking, recoveries.contains(recovery) else { return }
        // A login offered by the previous server only applies to that address.
        // An edited address needs its own check before we can choose a login method.
        if step == .server, recovery != .retry {
            guard let visible = try? ServerAddress(parsing: serverText), visible == server else {
                await submitServer()
                return
            }
        }
        switch recovery {
        case .retry:
            await retry()
        case .signIn:
            if error == .unauthorized || error == .expired {
                recoverTokenEntry()
            } else {
                accessCredential = nil
                connectionMode = .accessLogin
                go(to: .accessLogin)
                await runAccessLogin(freshSession: false, route: accessLoginRoute ?? .webView)
            }
        case .useServiceToken:
            accessCredential = nil
            connectionMode = .accessServiceToken
            go(to: .serviceToken)
            error = nil
            fieldToFocus = .serviceTokenClientID
        case .signInWithAnotherAccount:
            accessCredential = nil
            connectionMode = .accessLogin
            go(to: .accessLogin)
            await runAccessLogin(freshSession: true, route: accessLoginRoute ?? .webView)
        case .pasteTokenAgain:
            recoverTokenEntry()
        }
    }

    /// Returns to the previous step. Credentials obtained on or after that step are
    /// dropped, so they are entered again.
    public func goBack() {
        guard canGoBack, let previous = history.popLast() else { return }
        if step == .done {
            result = nil
            showsEncryptionNotice = false
        }
        show(previous)
    }

    /// Hides the error banner.
    public func dismissError() {
        error = nil
    }

    /// Hands the result to ``onFinish``. Called by the done screen's button.
    public func finish() {
        guard step == .done, !handedOff, let result, let onFinish else { return }
        handedOff = true
        onFinish(result)
    }

    // MARK: Steps

    private func runProbe() async {
        guard let server else { return }
        begin(.probing, attempt: .probe)
        defer { activity = nil }
        let found: ServerProbe
        do {
            found = try await service.probe(server)
        } catch {
            fail(error)
            return
        }
        probe = found
        accessCredential = nil
        switch found.protection {
        case .tunnelOnly:
            connectionMode = .tunnelOnly
            move(to: .apiToken)
        case let .cloudflareAccess(methods) where methods.count > 1:
            connectionMode = nil
            move(to: .accessChoice)
        case let .cloudflareAccess(methods):
            let method = methods.first ?? .login
            connectionMode = method.connectionMode
            move(to: method == .login ? .accessLogin : .serviceToken)
        }
    }

    private func runAccessLogin(freshSession: Bool, route: AccessLoginRoute) async {
        guard let server else { return }
        accessLoginRoute = route
        begin(.accessLogin, attempt: .accessLogin(freshSession: freshSession, route: route))
        defer { activity = nil }
        let outcome: AccessLoginOutcome
        do {
            outcome = try await service.signInWithAccess(at: server, freshSession: freshSession, route: route)
        } catch {
            fail(error)
            return
        }
        switch outcome {
        case let .signedIn(credential):
            accessCredential = credential
            connectionMode = credential.connectionMode
            move(to: .apiToken)
        case .cancelled:
            break
        case .continueInBrowser:
            // The web view's notice: the login goes on in the browser, which the account
            // then remembers for "Sign in again".
            guard route == .webView, offersBrowserLogin else { break }
            await runAccessLogin(freshSession: freshSession, route: .systemBrowser)
        }
    }

    private func runServiceTokenCheck() async {
        guard let server else { return }
        let clientID = serviceTokenClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let clientSecret = serviceTokenClientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientID.isEmpty, !clientSecret.isEmpty else {
            inputProblem = .incompleteServiceToken
            error = nil
            fieldToFocus = clientID.isEmpty ? .serviceTokenClientID : .serviceTokenClientSecret
            return
        }
        let token = ServiceToken(clientID: Secret(clientID), clientSecret: Secret(clientSecret))
        begin(.checkingServiceToken, attempt: .serviceToken)
        defer { activity = nil }
        do {
            try await service.verifyServiceToken(token, at: server)
        } catch {
            fail(error)
            return
        }
        accessCredential = .serviceToken(token)
        connectionMode = .accessServiceToken
        serviceTokenClientID = ""
        serviceTokenClientSecret = ""
        move(to: .apiToken)
    }

    private func runTokenCheck() async {
        guard let server, let connectionMode else {
            apiToken = ""
            go(to: .server)
            fail(.contract())
            return
        }
        let typed = apiToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else {
            inputProblem = .emptyToken
            error = nil
            fieldToFocus = .apiToken
            return
        }
        // The token's first trip over HTTP needs the user's explicit yes for this server; the
        // warning alone is no consent (audit R5). The typed token stays in its field.
        guard !server.usesHTTP || unencryptedConsent == server else {
            inputProblem = .unencryptedConnectionNotAllowed
            error = nil
            fieldToFocus = nil
            return
        }
        let token = Secret(typed)
        begin(.checkingToken, attempt: .apiToken)
        defer { activity = nil }
        let askedAt = ContinuousClock.now
        let info: TokenInfo
        do {
            info = try await service.validateToken(token, at: server, access: accessCredential)
        } catch {
            fail(error)
            return
        }
        guard info.scope.canSync else {
            inputProblem = .tokenCannotSync(info.scope)
            apiToken = ""
            fieldToFocus = .apiToken
            return
        }
        apiToken = ""
        showsEncryptionNotice = info.encryptionEnabled == true
        var result = SignInResult(
            account: SignedInAccount(
                server: server,
                connectionMode: connectionMode,
                accountName: info.accountName,
                tokenName: info.tokenName,
                serverVersion: info.serverVersion ?? probe?.serverVersion,
                userID: info.userID,
                accessLoginRoute: connectionMode == .accessLogin ? accessLoginRoute ?? .webView : nil,
                encryptionEnabled: info.encryptionEnabled
            ),
            credentials: SignInCredentials(apiToken: token, access: accessCredential)
        )
        result.askedAt = askedAt
        self.result = result
        if showsEncryptionNotice { onEncryptionReport?(result) }
        move(to: .done)
    }

    private func retry() async {
        switch lastAttempt {
        case .probe:
            // The address stays editable after a failed check. Validate the visible
            // field again before choosing the server for any subsequent token check.
            await submitServer()
        case let .accessLogin(freshSession, route):
            if step == .accessLogin { await runAccessLogin(freshSession: freshSession, route: route) }
        case .serviceToken:
            if step == .serviceToken { await runServiceTokenCheck() }
        case .apiToken:
            if step == .apiToken { await runTokenCheck() }
        case nil:
            break
        }
    }

    /// Offered on the token step only: an authentication error can arrive earlier, before the
    /// connection mode is known, and then repeats that step (``recoveries``).
    private func recoverTokenEntry() {
        guard step == .apiToken else { return }
        apiToken = ""
        error = nil
        inputProblem = nil
        fieldToFocus = .apiToken
    }

    // MARK: Transitions

    private func begin(_ activity: Activity, attempt: Attempt) {
        self.activity = activity
        lastAttempt = attempt
        error = nil
        inputProblem = nil
    }

    private func fail(_ error: AppError) {
        self.error = error
        fieldToFocus = nil
    }

    /// Goes forward to `step`.
    private func move(to next: Step) {
        guard next != step else { return }
        history.append(step)
        show(next)
    }

    /// Goes to `target`: back to it if it is an earlier step, forward otherwise.
    ///
    /// A recovery can lead to an Access step the flow had skipped or left for its sibling
    /// (the token check asks for an Access login after a tunnel-only probe, or the user
    /// switches from the login to a service token). The steps from there on are entered
    /// again, so Back never leads to a step whose credential was dropped (issue #40).
    private func go(to target: Step) {
        if target == step { return }
        if let index = history.lastIndex(of: target) {
            history.removeSubrange(index...)
            show(target)
        } else if target.flowOrder < step.flowOrder {
            history.removeAll { $0.flowOrder >= target.flowOrder }
            show(target)
        } else {
            move(to: target)
        }
    }

    private func show(_ next: Step) {
        step = next
        error = nil
        inputProblem = nil
        switch next {
        case .server:
            probe = nil
            connectionMode = nil
            accessCredential = nil
            accessLoginRoute = nil
            unencryptedConsent = nil
            fieldToFocus = .server
        case .accessChoice:
            accessCredential = nil
            connectionMode = nil
            fieldToFocus = nil
        case .accessLogin:
            accessCredential = nil
            fieldToFocus = nil
        case .serviceToken:
            accessCredential = nil
            fieldToFocus = .serviceTokenClientID
        case .apiToken:
            fieldToFocus = .apiToken
        case .done:
            serviceTokenClientSecret = ""
            fieldToFocus = nil
        }
    }
}

extension SignInModel.Step {
    /// Where the step comes in the flow: the server, the Access choice, one of the two
    /// Access steps, the token, done.
    fileprivate var flowOrder: Int {
        switch self {
        case .server: 0
        case .accessChoice: 1
        case .accessLogin, .serviceToken: 2
        case .apiToken: 3
        case .done: 4
        }
    }
}
