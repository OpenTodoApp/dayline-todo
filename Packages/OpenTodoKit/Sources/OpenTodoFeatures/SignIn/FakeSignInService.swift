// Tests, previews and the Debug launch arguments only: no Release build contains this file's
// code (audit I-14; scripts/release/verify_archive.py fails an app that does).
#if DEBUG
import OpenTodoModel

/// A ``SignInService`` whose answers are scripted, for tests, previews and the
/// `--sign-in-scenario=<name>` launch argument. It makes no network requests.
///
/// Each operation has a list of results. A call takes the first one; the last one
/// stays and answers every later call. So `[.failure(.offline), .success(…)]` fails
/// once and succeeds on Retry.
public actor FakeSignInService: SignInService {
    /// The scripted answers.
    public struct Script: Sendable {
        public var probe: [Result<ServerProbe, AppError>]
        public var accessLogin: [Result<AccessLoginOutcome, AppError>]
        /// The answers to an Access login in a fresh session (`freshSession`: the web
        /// view's data emptied first, so another identity can log in); `nil` answers it
        /// from ``accessLogin`` like any other login.
        public var freshAccessLogin: [Result<AccessLoginOutcome, AppError>]?
        /// Whether the Access step offers the system browser too ("mode T", issue #115).
        public var offersBrowserLogin: Bool
        /// The answers to an Access login in the system browser; `nil` answers it like the
        /// web view's (``accessLogin`` and ``freshAccessLogin``).
        public var browserAccessLogin: [Result<AccessLoginOutcome, AppError>]?
        public var serviceToken: [Result<Void, AppError>]
        public var tokenValidation: [Result<TokenInfo, AppError>]
        /// How long every call takes, so progress indicators can be seen.
        public var delay: Duration

        public init(
            probe: [Result<ServerProbe, AppError>] = [.success(.init(protection: .tunnelOnly, serverVersion: "1.15.0"))],
            accessLogin: [Result<AccessLoginOutcome, AppError>] = [.success(.signedIn(FakeSignInService.loginCredential))],
            freshAccessLogin: [Result<AccessLoginOutcome, AppError>]? = nil,
            offersBrowserLogin: Bool = true,
            browserAccessLogin: [Result<AccessLoginOutcome, AppError>]? = nil,
            serviceToken: [Result<Void, AppError>] = [.success(())],
            tokenValidation: [Result<TokenInfo, AppError>] = [.success(FakeSignInService.fullToken)],
            delay: Duration = .zero
        ) {
            self.probe = probe
            self.accessLogin = accessLogin
            self.freshAccessLogin = freshAccessLogin
            self.offersBrowserLogin = offersBrowserLogin
            self.browserAccessLogin = browserAccessLogin
            self.serviceToken = serviceToken
            self.tokenValidation = tokenValidation
            self.delay = delay
        }
    }

    /// A call the fake received. Contains no secrets.
    public enum Call: Hashable, Sendable {
        case probe(ServerAddress)
        case accessLogin(ServerAddress, freshSession: Bool)
        /// The Access login in the system browser.
        case browserAccessLogin(ServerAddress, freshSession: Bool)
        case verifyServiceToken(ServerAddress)
        /// `accessMode` is the mode of the Access credential sent along, if any.
        case validateToken(ServerAddress, accessMode: ConnectionMode?)
    }

    /// The Access credential the fake login returns. Not a real `CF_Authorization` value.
    public static let loginCredential = AccessCredential.loginToken(Secret("fake-access-login"))
    /// A full-scope token as the fake reports it.
    public static let fullToken = TokenInfo(
        scope: .full, tokenName: "iPhone", accountName: "Alex Example", serverVersion: "1.15.0")

    private var script: Script
    public private(set) var calls: [Call] = []
    public nonisolated let offersBrowserAccessLogin: Bool

    public init(_ script: Script = Script()) {
        self.script = script
        offersBrowserAccessLogin = script.offersBrowserLogin
    }

    public init(scenario: SignInScenario, delay: Duration = .zero) {
        var script = scenario.script
        script.delay = delay
        self.init(script)
    }

    public func probe(_ server: ServerAddress) async throws(AppError) -> ServerProbe {
        calls.append(.probe(server))
        await pause()
        return try Self.next(&script.probe).get()
    }

    public func signInWithAccess(
        at server: ServerAddress,
        freshSession: Bool,
        route: AccessLoginRoute
    ) async throws(AppError) -> AccessLoginOutcome {
        switch route {
        case .webView: calls.append(.accessLogin(server, freshSession: freshSession))
        case .systemBrowser: calls.append(.browserAccessLogin(server, freshSession: freshSession))
        }
        await pause()
        if route == .systemBrowser, var browser = script.browserAccessLogin {
            defer { script.browserAccessLogin = browser }
            return try Self.next(&browser).get()
        }
        if freshSession, var fresh = script.freshAccessLogin {
            defer { script.freshAccessLogin = fresh }
            return try Self.next(&fresh).get()
        }
        return try Self.next(&script.accessLogin).get()
    }

    public func verifyServiceToken(_ token: ServiceToken, at server: ServerAddress) async throws(AppError) {
        calls.append(.verifyServiceToken(server))
        await pause()
        try Self.next(&script.serviceToken).get()
    }

    public func validateToken(
        _ token: Secret,
        at server: ServerAddress,
        access: AccessCredential?
    ) async throws(AppError) -> TokenInfo {
        calls.append(.validateToken(server, accessMode: access?.connectionMode))
        await pause()
        return try Self.next(&script.tokenValidation).get()
    }

    private func pause() async {
        guard script.delay > .zero else { return }
        try? await Task.sleep(for: script.delay)
    }

    private static func next<T>(_ results: inout [Result<T, AppError>]) -> Result<T, AppError> {
        guard let first = results.first else { return .failure(.contract()) }
        if results.count > 1 { results.removeFirst() }
        return first
    }
}

/// Named scripts for previews and UI tests: `--sign-in-scenario=<rawValue>`.
///
/// The happy paths cover the connection modes; every error scenario fails once at the
/// step where that error occurs in practice and succeeds on Retry, except the version
/// scenarios, which keep failing, and the access-denied scenarios: like Cloudflare Access,
/// they keep denying the identity the login remembers and let the login succeed only in a
/// fresh session ("Sign in with another account").
///
/// A scenario with a ``signInAgainReason`` starts signed in, with "Sign in again", instead
/// of with the sign-in flow.
public enum SignInScenario: String, Sendable, CaseIterable {
    /// Mode A.
    case tunnelOnly
    /// Full token for an account that reports end-to-end encryption.
    case encryptedAccount
    /// Mode B, the test server's setup (decision D4).
    case accessLogin
    /// Mode C.
    case serviceToken
    /// Access allows both login and service token: the user chooses.
    case accessChoice

    // Probe failures.
    case refusedProbe
    case offline
    case tunnelUnavailable
    case timeout
    case challenge
    case rateLimited
    case unsupportedVersion
    case unreadableResponse

    // Access login failures (mode B).
    case accessDenied
    /// Signed in; the Access session ended ("Sign in again"). The re-login is denied for
    /// the remembered identity and works in a fresh session (issue #123).
    case signInAgainAccessDenied

    // Token check failures.
    case accessGate
    case accessExpired
    case invalidToken
    case expiredToken
    case readOnlyToken
    case serverError

    /// The value of a `--sign-in-scenario=<name>` argument in `arguments`, if any.
    public static func from(arguments: [String]) -> SignInScenario? {
        let prefix = "--sign-in-scenario="
        guard let argument = arguments.last(where: { $0.hasPrefix(prefix) }) else { return nil }
        return SignInScenario(rawValue: String(argument.dropFirst(prefix.count)))
    }

    /// Why the scenario starts signed in with "Sign in again"; `nil` for the scenarios that
    /// start with the sign-in flow.
    public var signInAgainReason: AccountStatus? {
        self == .signInAgainAccessDenied ? .accessExpired : nil
    }

    /// A Cloudflare Ray ID that is obviously made up.
    static let sampleRay = "0000000000000000-AAA"

    public var script: FakeSignInService.Script {
        let tunnel = ServerProbe(protection: .tunnelOnly, serverVersion: "1.15.0")
        let login = ServerProbe(protection: .cloudflareAccess(methods: [.login]))
        let ray = Self.sampleRay
        switch self {
        case .tunnelOnly:
            return .init(probe: [.success(tunnel)])
        case .encryptedAccount:
            var token = FakeSignInService.fullToken
            token.encryptionEnabled = true
            return .init(tokenValidation: [.success(token)])
        case .accessLogin:
            return .init(probe: [.success(login)])
        case .serviceToken:
            return .init(probe: [.success(.init(protection: .cloudflareAccess(methods: [.serviceToken])))])
        case .accessChoice:
            return .init(probe: [.success(.init(protection: .cloudflareAccess(methods: [.login, .serviceToken])))])
        case .refusedProbe:
            return .init(probe: [.failure(.unauthorized), .success(tunnel)])
        case .offline:
            return .init(probe: [.failure(.offline), .success(tunnel)])
        case .tunnelUnavailable:
            return .init(probe: [.failure(.tunnelUnavailable(cfRay: ray)), .success(tunnel)])
        case .timeout:
            return .init(probe: [.failure(.timeout(cfRay: ray)), .success(tunnel)])
        case .challenge:
            return .init(probe: [.failure(.challenge(cfRay: ray)), .success(tunnel)])
        case .rateLimited:
            return .init(probe: [.failure(.rateLimited(retryAfter: 30)), .success(tunnel)])
        case .unsupportedVersion:
            return .init(probe: [.failure(.contract(serverVersion: "1.5.0", minimumVersion: "1.6.0"))])
        case .unreadableResponse:
            return .init(probe: [.failure(.contract())])
        case .accessDenied, .signInAgainAccessDenied:
            return .init(
                probe: [.success(login)],
                accessLogin: [.failure(.accessDenied(cfRay: ray))],
                freshAccessLogin: [.success(.signedIn(FakeSignInService.loginCredential))])
        case .accessGate:
            return .init(probe: [.success(login)], tokenValidation: [.failure(.accessGate), .success(FakeSignInService.fullToken)])
        case .accessExpired:
            return .init(
                probe: [.success(login)], tokenValidation: [.failure(.accessExpired), .success(FakeSignInService.fullToken)])
        case .invalidToken:
            return .init(probe: [.success(tunnel)], tokenValidation: [.failure(.unauthorized), .success(FakeSignInService.fullToken)])
        case .expiredToken:
            return .init(probe: [.success(tunnel)], tokenValidation: [.failure(.expired), .success(FakeSignInService.fullToken)])
        case .readOnlyToken:
            return .init(
                probe: [.success(tunnel)],
                tokenValidation: [.success(TokenInfo(scope: .read, tokenName: "Read only")), .success(FakeSignInService.fullToken)])
        case .serverError:
            return .init(
                probe: [.success(tunnel)],
                tokenValidation: [.failure(.server(statusCode: 500)), .success(FakeSignInService.fullToken)])
        }
    }
}
#endif
