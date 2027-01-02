import Foundation
import OpenTodoDesignSystem
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

@MainActor
@Suite("SignInModel")
struct SignInModelTests {
    static let host = "opentodo.example.com"
    static let token = "ot_not-a-real-token"

    static func model(
        _ script: FakeSignInService.Script = .init(),
        server: String = host
    ) -> (SignInModel, FakeSignInService) {
        let service = FakeSignInService(script)
        let model = SignInModel(service: service, defaultServer: server)
        return (model, service)
    }

    static func model(_ scenario: SignInScenario) -> (SignInModel, FakeSignInService) {
        model(scenario.script)
    }

    static var address: ServerAddress { try! ServerAddress(parsing: host) }

    // MARK: Server step

    @Test("Starts on the server step with the default address")
    func initialState() {
        let (model, _) = Self.model(server: "  opentodo.example.com \n")
        #expect(model.step == .server)
        #expect(model.serverText == "opentodo.example.com")
        #expect(model.fieldToFocus == .server)
        #expect(!model.canGoBack)
        #expect(model.error == nil)
        #expect(model.result == nil)
    }

    @Test("An empty default leaves the field empty")
    func emptyDefault() {
        let (model, _) = Self.model(server: "")
        #expect(model.serverText.isEmpty)
    }

    @Test(
        "Bad addresses are rejected without asking the server",
        arguments: [
            ("", ServerAddress.Problem.empty),
            ("http://opentodo.example.com", .notHTTPS),
            ("ftp://opentodo.example.com", .invalid),
        ]
    )
    func badAddress(text: String, problem: ServerAddress.Problem) async {
        let (model, service) = Self.model(server: text)
        await model.submitServer()
        #expect(model.inputProblem == .server(problem))
        #expect(model.step == .server)
        #expect(model.fieldToFocus == .server)
        #expect(await service.calls.isEmpty)
    }

    @Test("The probed address is normalised and shown without the scheme")
    func normalisesAddress() async {
        let (model, service) = Self.model(server: "HTTPS://OpenTodo.Example.com/api/v1/")
        await model.submitServer()
        #expect(model.server == Self.address)
        #expect(model.serverText == "opentodo.example.com")
        #expect(await service.calls == [.probe(Self.address)])
    }

    // MARK: Happy paths

    @Test("Mode A: server, token, done")
    func modeA() async throws {
        let (model, service) = Self.model(.tunnelOnly)
        await model.submitServer()
        #expect(model.step == .apiToken)
        #expect(model.connectionMode == .tunnelOnly)
        #expect(model.fieldToFocus == .apiToken)
        #expect(model.accessMethods.isEmpty)

        await model.submitAPIToken()
        #expect(model.inputProblem == .emptyToken)
        #expect(model.step == .apiToken)

        model.apiToken = "  \(Self.token)\n"
        await model.submitAPIToken()
        #expect(model.step == .done)
        #expect(model.apiToken.isEmpty)
        let result = try #require(model.result)
        #expect(result.account.server == Self.address)
        #expect(result.account.connectionMode == .tunnelOnly)
        #expect(result.account.accountName == "Alex Example")
        #expect(result.account.serverVersion == "1.15.0")
        #expect(result.credentials.apiToken.revealedValue == Self.token)
        #expect(result.credentials.access == nil)
        #expect(await service.calls == [.probe(Self.address), .validateToken(Self.address, accessMode: nil)])
        #expect(!model.canGoBack)

        var finished: SignInResult?
        model.onFinish = { finished = $0 }
        model.finish()
        #expect(finished == result)
    }

    @Test("Mode B: server, Access login, token, done")
    func modeB() async throws {
        let (model, service) = Self.model(.accessLogin)
        await model.submitServer()
        #expect(model.step == .accessLogin)
        #expect(model.connectionMode == .accessLogin)
        #expect(model.accessMethods == [.login])
        #expect(!model.offersServiceTokenAlternative)

        await model.signInWithCloudflare()
        #expect(model.step == .apiToken)

        model.apiToken = Self.token
        await model.submitAPIToken()
        let result = try #require(model.result)
        #expect(result.account.connectionMode == .accessLogin)
        #expect(result.credentials.access == FakeSignInService.loginCredential)
        #expect(
            await service.calls == [
                .probe(Self.address), .accessLogin(Self.address, freshSession: false),
                .validateToken(Self.address, accessMode: .accessLogin),
            ])
    }

    @Test("Mode B: closing the login is not an error")
    func modeBCancelled() async {
        let (model, _) = Self.model(.init(probe: [.success(.init(protection: .cloudflareAccess(methods: [.login])))],
                                          accessLogin: [.success(.cancelled)]))
        await model.submitServer()
        await model.signInWithCloudflare()
        #expect(model.step == .accessLogin)
        #expect(model.error == nil)
        #expect(!model.isWorking)
    }

    @Test("Mode C: server, service token, token, done")
    func modeC() async throws {
        let (model, service) = Self.model(.serviceToken)
        await model.submitServer()
        #expect(model.step == .serviceToken)
        #expect(model.connectionMode == .accessServiceToken)
        #expect(model.fieldToFocus == .serviceTokenClientID)

        model.serviceTokenClientID = "client-id.access"
        await model.submitServiceToken()
        #expect(model.inputProblem == .incompleteServiceToken)
        #expect(model.fieldToFocus == .serviceTokenClientSecret)

        model.serviceTokenClientSecret = "not-a-real-secret"
        await model.submitServiceToken()
        #expect(model.step == .apiToken)
        #expect(model.serviceTokenClientID.isEmpty)
        #expect(model.serviceTokenClientSecret.isEmpty)

        model.apiToken = Self.token
        await model.submitAPIToken()
        let result = try #require(model.result)
        #expect(result.account.connectionMode == .accessServiceToken)
        guard case let .serviceToken(token) = result.credentials.access else {
            Issue.record("Expected a service token")
            return
        }
        #expect(token.clientID.revealedValue == "client-id.access")
        #expect(token.clientSecret.revealedValue == "not-a-real-secret")
        #expect(
            await service.calls == [
                .probe(Self.address), .verifyServiceToken(Self.address),
                .validateToken(Self.address, accessMode: .accessServiceToken),
            ])
    }

    @Test("Access allows both: the user chooses, and can switch")
    func accessChoice() async {
        let (model, _) = Self.model(.accessChoice)
        await model.submitServer()
        #expect(model.step == .accessChoice)
        #expect(model.connectionMode == nil)
        #expect(model.offersLoginAlternative)
        #expect(model.offersServiceTokenAlternative)

        model.choose(.serviceToken)
        #expect(model.step == .serviceToken)
        #expect(model.connectionMode == .accessServiceToken)

        model.goBack()
        #expect(model.step == .accessChoice)
        #expect(model.connectionMode == nil)

        model.choose(.login)
        #expect(model.step == .accessLogin)
        model.choose(.serviceToken)
        #expect(model.step == .serviceToken)
        #expect(model.history == [.server, .accessChoice, .accessLogin])
    }

    // MARK: Navigation

    @Test(
        "Typed credentials belong to the normalised server, including after Retry",
        arguments: [SignInScenario.tunnelOnly, .serviceToken],
        [
            ("HTTPS://OpenTodo.Example.com:443/api/v1/", true),
            ("other.example.com", false),
            ("opentodo.example.com:8443", false),
            ("opentodo.example.com/team", false),
        ])
    func credentialsAfterRetry(_ scenario: SignInScenario, destination: (String, Bool)) async throws {
        let (text, sameServer) = destination
        let probe = try #require(scenario.script.probe.first)
        let (model, service) = Self.model(.init(probe: [probe, .failure(.offline), probe]))
        await model.submitServer()
        let entry = model.step
        if entry == .serviceToken {
            model.serviceTokenClientID = "client-id.access"
            model.serviceTokenClientSecret = "not-a-real-secret"
        } else {
            try #require(entry == .apiToken)
            model.apiToken = Self.token
        }

        model.goBack()
        await model.submitServer()
        try #require(model.error == .offline)
        model.serverText = text
        await model.recover(.retry)
        try #require(model.step == entry)
        if entry == .serviceToken {
            #expect(model.serviceTokenClientID == (sameServer ? "client-id.access" : ""))
            #expect(model.serviceTokenClientSecret == (sameServer ? "not-a-real-secret" : ""))
            if !sameServer { await model.submitServiceToken() }
        } else {
            #expect(model.apiToken == (sameServer ? Self.token : ""))
            if !sameServer { await model.submitAPIToken() }
        }
        let address = try ServerAddress(parsing: text)
        #expect(await service.calls == [.probe(Self.address), .probe(Self.address), .probe(address)])
    }

    @Test("A failed probe of another server also discards the previous draft")
    func changedServerProbeFails() async throws {
        let probe = ServerProbe(protection: .tunnelOnly)
        let (model, _) = Self.model(.init(probe: [.success(probe), .failure(.offline)]))
        await model.submitServer()
        try #require(model.step == .apiToken)
        model.apiToken = Self.token
        model.goBack()
        model.serverText = "other.example.com"
        await model.submitServer()
        #expect(model.error == .offline)
        #expect(model.apiToken.isEmpty)
    }

    @Test("Back returns to the server step and forgets the probe")
    func backToServer() async {
        let (model, _) = Self.model(.accessLogin)
        await model.submitServer()
        await model.signInWithCloudflare()
        #expect(model.step == .apiToken)

        model.goBack()
        #expect(model.step == .accessLogin)
        #expect(model.connectionMode == .accessLogin)
        model.goBack()
        #expect(model.step == .server)
        #expect(model.probe == nil)
        #expect(model.connectionMode == nil)
        #expect(model.fieldToFocus == .server)
        #expect(!model.canGoBack)
        model.goBack()
        #expect(model.step == .server)
    }

    @Test("Going back after the Access login asks for it again")
    func backDropsAccessCredential() async throws {
        let (model, service) = Self.model(.accessLogin)
        await model.submitServer()
        await model.signInWithCloudflare()
        model.goBack()
        await model.signInWithCloudflare()
        model.apiToken = Self.token
        await model.submitAPIToken()
        #expect(model.step == .done)
        #expect(await service.calls.filter { if case .accessLogin = $0 { true } else { false } }.count == 2)
    }

    @Test("Submitting while busy is ignored")
    func busy() async {
        let (model, service) = Self.model(.tunnelOnly)
        // Start on MainActor through begin(.probing), up to the service actor hop.
        // Polling can miss the entire probe when the test executor is busy.
        let first = Task.immediate { await model.submitServer() }
        #expect(model.activity == .probing)
        #expect(model.isWorking)
        #expect(!model.canGoBack)
        await model.submitServer()
        await first.value
        #expect(await service.calls.count == 1)
        #expect(model.activity == nil)
        #expect(model.step == .apiToken)
    }

    @Test("Actions for the wrong step are ignored")
    func wrongStep() async {
        let (model, service) = Self.model(.tunnelOnly)
        await model.signInWithCloudflare()
        await model.submitServiceToken()
        await model.submitAPIToken()
        model.choose(.login)
        model.finish()
        #expect(model.step == .server)
        #expect(await service.calls.isEmpty)
    }

    // MARK: Errors

    struct ErrorCase: Sendable, CustomTestStringConvertible {
        var scenario: SignInScenario
        var error: AppError
        var step: SignInModel.Step
        var recoveries: [SignInModel.Recovery]
        var testDescription: String { scenario.rawValue }
    }

    nonisolated static let ray = SignInScenario.sampleRay

    /// Every ``AppError`` case, at the step where it happens during sign-in.
    nonisolated static let errorCases: [ErrorCase] = [
        ErrorCase(scenario: .offline, error: .offline, step: .server, recoveries: [.retry]),
        ErrorCase(scenario: .tunnelUnavailable, error: .tunnelUnavailable(cfRay: ray), step: .server, recoveries: [.retry]),
        ErrorCase(scenario: .timeout, error: .timeout(cfRay: ray), step: .server, recoveries: [.retry]),
        ErrorCase(scenario: .challenge, error: .challenge(cfRay: ray), step: .server, recoveries: [.retry]),
        ErrorCase(scenario: .rateLimited, error: .rateLimited(retryAfter: 30), step: .server, recoveries: [.retry]),
        ErrorCase(
            scenario: .unsupportedVersion, error: .contract(serverVersion: "1.5.0", minimumVersion: "1.6.0"),
            step: .server, recoveries: []),
        ErrorCase(scenario: .unreadableResponse, error: .contract(), step: .server, recoveries: []),
        ErrorCase(
            scenario: .accessDenied, error: .accessDenied(cfRay: ray), step: .accessLogin,
            recoveries: [.signInWithAnotherAccount]),
        ErrorCase(scenario: .accessGate, error: .accessGate, step: .apiToken, recoveries: [.signIn, .useServiceToken]),
        ErrorCase(scenario: .accessExpired, error: .accessExpired, step: .apiToken, recoveries: [.signIn]),
        ErrorCase(scenario: .invalidToken, error: .unauthorized, step: .apiToken, recoveries: [.pasteTokenAgain]),
        ErrorCase(scenario: .expiredToken, error: .expired, step: .apiToken, recoveries: [.signIn]),
        ErrorCase(scenario: .serverError, error: .server(statusCode: 500), step: .apiToken, recoveries: [.retry]),
    ]

    /// Runs the flow of `scenario` until its first failure.
    static func runUntilError(_ scenario: SignInScenario) async -> (SignInModel, FakeSignInService) {
        let (model, service) = model(scenario)
        await model.submitServer()
        if model.step == .accessLogin { await model.signInWithCloudflare() }
        if model.step == .apiToken {
            model.apiToken = token
            await model.submitAPIToken()
        }
        return (model, service)
    }

    @Test("Every error is shown on its step with its recoveries", arguments: errorCases)
    func errorOutcome(_ errorCase: ErrorCase) async {
        let (model, _) = await Self.runUntilError(errorCase.scenario)
        #expect(model.error == errorCase.error)
        #expect(model.step == errorCase.step)
        #expect(model.recoveries == errorCase.recoveries)
        #expect(!model.isWorking)
        #expect(model.result == nil)
        #expect(model.fieldToFocus == nil)
    }

    @Test("Every AppError case is covered by a scenario")
    func everyCaseCovered() {
        let covered = Set(Self.errorCases.map { String(describing: $0.error).prefix { $0 != "(" } })
        let all = [
            AppError.offline, .tunnelUnavailable(), .timeout(), .accessGate, .accessExpired, .accessDenied(), .challenge(),
            .unauthorized, .expired, .rateLimited(), .server(statusCode: 500), .contract(),
        ]
        for error in all {
            #expect(covered.contains(String(describing: error).prefix { $0 != "(" }), "\(error)")
        }
    }

    @Test(
        "Recoveries match the design system's error actions",
        arguments: [
            AppError.offline, .certificate, .tunnelUnavailable(), .timeout(), .accessGate, .accessExpired, .accessDenied(), .challenge(),
            .unauthorized, .expired, .rateLimited(), .server(statusCode: 503), .contract(),
            .contract(serverVersion: "1.0.0", minimumVersion: "1.6.0"),
        ]
    )
    func recoveriesMatchDesignSystem(error: AppError) {
        let actions = ErrorPresentation(error, locale: Locale(identifier: "en_US")).actions
        let expected: [SignInModel.Recovery] = actions.map {
            switch $0 {
            case .retry: .retry
            case .signIn: .signIn
            case .useServiceToken: .useServiceToken
            case .signInWithAnotherAccount: .signInWithAnotherAccount
            case .pasteTokenAgain: .pasteTokenAgain
            }
        }
        #expect(SignInModel.recoveries(for: error) == expected)
    }

    @Test(
        "Retry after a probe failure continues the flow",
        arguments: [SignInScenario.offline, .tunnelUnavailable, .timeout, .challenge, .rateLimited]
    )
    func retryProbe(_ scenario: SignInScenario) async {
        let (model, service) = await Self.runUntilError(scenario)
        await model.recover(.retry)
        #expect(model.error == nil)
        #expect(model.step == .apiToken)
        #expect(await service.calls == [.probe(Self.address), .probe(Self.address)])
    }

    @Test(
        "An authentication error during the probe cannot open an unconfigured token form",
        arguments: [AppError.unauthorized, .expired, .insufficientScope]
    )
    func tokenRecoveryDuringProbe(_ error: AppError) async throws {
        let probe = ServerProbe(protection: .tunnelOnly)
        let (model, service) = Self.model(.init(probe: [.failure(error), .success(probe)]))
        await model.submitServer()
        #expect(model.step == .server)
        #expect(model.connectionMode == nil)
        let recovery = try #require(model.recoveries.first)
        await model.recover(recovery)
        #expect(model.step == .apiToken)
        #expect(model.connectionMode == .tunnelOnly)
        #expect(await service.calls == [.probe(Self.address), .probe(Self.address)])

        model.apiToken = Self.token
        await model.submitAPIToken()
        #expect(model.step == .done)
        #expect(model.apiToken.isEmpty)
    }

    /// The banner as `SignInErrorSection` builds it.
    static func banner(_ model: SignInModel) throws -> ErrorPresentation {
        ErrorPresentation(
            try #require(model.error), context: model.precedesTokenEntry ? .signInBeforeToken : .signIn,
            locale: Locale(identifier: "en_US"))
    }

    nonisolated static let tokenErrors: [AppError] = [.unauthorized, .expired, .insufficientScope]

    @Test("A server that keeps refusing the probe is never answered with 'paste token again'", arguments: tokenErrors)
    func probeKeepsBeingRefused(_ error: AppError) async throws {
        let (model, service) = Self.model(.init(probe: [.failure(error)]))
        await model.submitServer()
        for attempt in 1...3 {
            #expect(model.error == error, "After probe \(attempt)")
            #expect(model.step == .server, "After probe \(attempt)")
            #expect(model.recoveries == [.retry], "After probe \(attempt)")
            let banner = try Self.banner(model)
            #expect(banner.title == "Your server refused the request", "After probe \(attempt)")
            #expect(banner.actions == [.retry], "The banner offers what the model accepts")
            // One probe per user action, and a stale paste action does nothing.
            await model.recover(.pasteTokenAgain)
            #expect(await service.calls == Array(repeating: .probe(Self.address), count: attempt))
            if attempt < 3 { await model.recover(.retry) }
        }
        #expect(model.apiToken.isEmpty)
        #expect(model.result == nil)
    }

    @Test(
        "Retry checks the edited address and validates the token there",
        arguments: [
            SignInScenario.offline, .timeout, .tunnelUnavailable, .challenge, .rateLimited,
        ])
    func retryUsesVisibleAddress(_ scenario: SignInScenario) async throws {
        let (model, service) = await Self.runUntilError(scenario)
        model.serverText = "corrected.example.com"
        await model.recover(.retry)
        let corrected = try ServerAddress(parsing: "corrected.example.com")
        try #require(model.step == .apiToken)
        #expect(model.server == corrected)
        model.apiToken = Self.token
        await model.submitAPIToken()
        #expect(model.step == .done)
        #expect(
            await service.calls == [
                .probe(Self.address), .probe(corrected), .validateToken(corrected, accessMode: nil),
            ])
    }

    @Test(
        "Retry rejects a cleared or invalid address without making another request",
        arguments: [
            "", "ftp://invalid.example.com",
        ])
    func retryRejectsInvalidAddress(_ address: String) async {
        let (model, service) = await Self.runUntilError(.offline)
        model.serverText = address
        await model.recover(.retry)
        #expect(model.step == .server)
        #expect(model.inputProblem != nil)
        #expect(model.fieldToFocus == .server)
        #expect(model.error == nil)
        #expect(await service.calls == [.probe(Self.address)])
    }

    @Test("Retry after an offline check accepts the unchanged IPv6 server and port")
    func retryIPv6Server() async throws {
        let address = try ServerAddress(parsing: "https://[2001:db8::1]:8443")
        let (model, service) = Self.model(
            .init(probe: [.failure(.offline), .success(.init(protection: .tunnelOnly))]),
            server: address.url.absoluteString)
        await model.submitServer()
        await model.recover(.retry)
        #expect(model.step == .apiToken)
        #expect(await service.calls == [.probe(address), .probe(address)])
    }

    @Test("Changing the address after denied access checks the new server before another login")
    func anotherAccountUsesVisibleAddress() async throws {
        let (model, service) = Self.model(
            .init(probe: [.failure(.accessDenied()), .success(.init(protection: .tunnelOnly))]))
        await model.submitServer()
        model.serverText = "corrected.example.com"
        await model.recover(.signInWithAnotherAccount)
        let corrected = try ServerAddress(parsing: "corrected.example.com")
        try #require(model.step == .apiToken)
        model.apiToken = Self.token
        await model.submitAPIToken()
        #expect(model.step == .done)
        #expect(
            await service.calls == [
                .probe(Self.address), .probe(corrected), .validateToken(corrected, accessMode: nil),
            ])
    }

    @Test("Another account still starts a fresh login for the same server")
    func anotherAccountKeepsFreshLogin() async {
        let (model, service) = Self.model(.init(probe: [.failure(.accessDenied())]))
        await model.submitServer()
        await model.recover(.signInWithAnotherAccount)
        #expect(model.step == .apiToken)
        #expect(await service.calls == [.probe(Self.address), .accessLogin(Self.address, freshSession: true)])
    }

    @Test("Another account cannot use the previous address after the field is cleared")
    func anotherAccountRejectsClearedAddress() async {
        let (model, service) = Self.model(.init(probe: [.failure(.accessDenied())]))
        await model.submitServer()
        model.serverText = ""
        await model.recover(.signInWithAnotherAccount)
        #expect(model.step == .server)
        #expect(model.inputProblem != nil)
        #expect(await service.calls == [.probe(Self.address)])
    }

    @Test("Retry after a refused probe checks the address as corrected in the field")
    func refusedProbeRetriesCorrectedAddress() async throws {
        let (model, service) = Self.model(
            .init(probe: [.failure(.unauthorized), .success(.init(protection: .tunnelOnly))]))
        await model.submitServer()
        model.serverText = "corrected.example.com"
        await model.recover(.retry)
        let corrected = try ServerAddress(parsing: "corrected.example.com")
        #expect(model.step == .apiToken)
        #expect(model.server == corrected)
        #expect(model.error == nil)
        #expect(await service.calls == [.probe(Self.address), .probe(corrected)])
    }

    @Test(
        "The check after the Access login can be refused before a token too: Retry logs in again",
        arguments: tokenErrors)
    func refusedAfterAccessLogin(_ error: AppError) async throws {
        let (model, service) = Self.model(
            .init(
                probe: [.success(.init(protection: .cloudflareAccess(methods: [.login])))],
                accessLogin: [.failure(error), .success(.signedIn(FakeSignInService.loginCredential))]))
        await model.submitServer()
        await model.signInWithCloudflare()
        #expect(model.step == .accessLogin)
        #expect(model.error == error)
        #expect(model.recoveries == [.retry])
        #expect(try Self.banner(model).actions == [.retry])
        #expect(try Self.banner(model).title == "Your server refused the request")

        await model.recover(.retry)
        #expect(model.step == .apiToken)
        #expect(model.error == nil)
        #expect(
            await service.calls == [
                .probe(Self.address), .accessLogin(Self.address, freshSession: false),
                .accessLogin(Self.address, freshSession: false),
            ])
    }

    @Test("After a refused probe, a token that is really rejected still reads as an invalid token")
    func refusedProbeThenRejectedToken() async throws {
        let (model, service) = Self.model(
            .init(
                probe: [.failure(.unauthorized), .success(.init(protection: .tunnelOnly))],
                tokenValidation: [.failure(.unauthorized), .success(FakeSignInService.fullToken)]))
        await model.submitServer()
        await model.recover(.retry)
        model.apiToken = Self.token
        await model.submitAPIToken()
        #expect(model.step == .apiToken)
        #expect(model.recoveries == [.pasteTokenAgain])
        let banner = try Self.banner(model)
        #expect(banner.title == "This token isn't valid")
        #expect(banner.actions == [.pasteTokenAgain])

        let before = await service.calls
        await model.recover(.pasteTokenAgain)
        #expect(model.apiToken.isEmpty)
        #expect(model.fieldToFocus == .apiToken)
        #expect(await service.calls == before, "Pasting again asks the server nothing")
        model.apiToken = Self.token
        await model.submitAPIToken()
        #expect(model.step == .done)
    }

    @Test("Retry after a server error during the token check finishes")
    func retryToken() async {
        let (model, _) = await Self.runUntilError(.serverError)
        #expect(model.apiToken == Self.token)
        await model.recover(.retry)
        #expect(model.step == .done)
    }

    @Test("An unsupported version stays until the address changes")
    func unsupportedVersion() async {
        let (model, service) = await Self.runUntilError(.unsupportedVersion)
        await model.recover(.retry)
        #expect(model.error == .contract(serverVersion: "1.5.0", minimumVersion: "1.6.0"))
        model.serverText = "opentodo-new.example.com"
        await model.submitServer()
        #expect(model.error == .contract(serverVersion: "1.5.0", minimumVersion: "1.6.0"))
        #expect(await service.calls.count == 2)
        model.dismissError()
        #expect(model.error == nil)
    }

    @Test("Access denied: sign in with another account starts a fresh login")
    func accessDenied() async {
        let (model, service) = await Self.runUntilError(.accessDenied)
        await model.recover(.signInWithAnotherAccount)
        #expect(model.error == nil)
        #expect(model.step == .apiToken)
        #expect(
            await service.calls == [
                .probe(Self.address), .accessLogin(Self.address, freshSession: false),
                .accessLogin(Self.address, freshSession: true),
            ])
    }

    @Test("Access login required at the token check: Sign in goes back to the login", arguments: [
        SignInScenario.accessGate, .accessExpired,
    ])
    func accessSignInAgain(_ scenario: SignInScenario) async {
        let (model, service) = await Self.runUntilError(scenario)
        await model.recover(.signIn)
        #expect(model.step == .apiToken)
        #expect(model.history == [.server, .accessLogin])
        #expect(model.error == nil)
        model.apiToken = Self.token
        await model.submitAPIToken()
        #expect(model.step == .done)
        #expect(await service.calls.filter { if case .accessLogin = $0 { true } else { false } }.count == 2)
    }

    @Test("Access login required: the user can switch to a service token")
    func accessGateUseServiceToken() async {
        let (model, _) = await Self.runUntilError(.accessGate)
        await model.recover(.useServiceToken)
        #expect(model.step == .serviceToken)
        #expect(model.connectionMode == .accessServiceToken)
        #expect(model.fieldToFocus == .serviceTokenClientID)
        #expect(model.error == nil)
    }

    @Test("Access asked for at the token check after a tunnel-only probe: Back goes through the login, not past it")
    func accessLoginAfterTunnelProbe() async {
        let (model, service) = Self.model(
            .init(tokenValidation: [.failure(.accessGate), .success(FakeSignInService.fullToken)]))
        await model.submitServer()
        model.apiToken = Self.token
        await model.submitAPIToken()
        #expect(model.error == .accessGate)

        await model.recover(.signIn)
        #expect(model.step == .apiToken)
        #expect(model.connectionMode == .accessLogin)
        #expect(model.history == [.server, .accessLogin], "The token step is not an earlier step of the login")
        model.goBack()
        #expect(model.step == .accessLogin)
        model.goBack()
        #expect(model.step == .server)
        #expect(!model.canGoBack)
        #expect(await service.calls.filter { if case .accessLogin = $0 { true } else { false } }.count == 1)
    }

    @Test("Access asked for at the token check after a tunnel-only probe: the token goes with the login")
    func accessLoginAfterTunnelProbeFinishes() async throws {
        let (model, service) = Self.model(
            .init(tokenValidation: [.failure(.accessGate), .success(FakeSignInService.fullToken)]))
        await model.submitServer()
        model.apiToken = Self.token
        await model.submitAPIToken()
        await model.recover(.signIn)
        await model.submitAPIToken()
        #expect(model.step == .done)
        let result = try #require(model.result)
        #expect(result.account.connectionMode == .accessLogin)
        #expect(await service.calls.last == .validateToken(Self.address, accessMode: .accessLogin))
    }

    @Test("Switching from the Access login to a service token at the token check: Back skips the dropped steps")
    func serviceTokenFromTokenStepGoesBackToServer() async {
        let (model, _) = await Self.runUntilError(.accessGate)
        #expect(model.history == [.server, .accessLogin])
        await model.recover(.useServiceToken)
        #expect(model.step == .serviceToken)
        #expect(model.history == [.server], "Neither the left login nor the token step comes back")
        model.goBack()
        #expect(model.step == .server)
        #expect(model.fieldToFocus == .server)
    }

    @Test("Token rejected or expired: paste again clears the field and focuses it", arguments: [
        (SignInScenario.invalidToken, SignInModel.Recovery.pasteTokenAgain), (.expiredToken, .signIn),
    ])
    func pasteAgain(scenario: SignInScenario, recovery: SignInModel.Recovery) async {
        let (model, _) = await Self.runUntilError(scenario)
        await model.recover(recovery)
        #expect(model.step == .apiToken)
        #expect(model.apiToken.isEmpty)
        #expect(model.fieldToFocus == .apiToken)
        #expect(model.error == nil)
        model.apiToken = Self.token
        await model.submitAPIToken()
        #expect(model.step == .done)
    }

    @Test("A read-only token is refused: sync needs a Full token")
    func readOnlyToken() async {
        let (model, _) = await Self.runUntilError(.readOnlyToken)
        #expect(model.inputProblem == .tokenCannotSync(.read))
        #expect(model.error == nil)
        #expect(model.step == .apiToken)
        #expect(model.apiToken.isEmpty)
        #expect(model.fieldToFocus == .apiToken)
        model.apiToken = Self.token
        await model.submitAPIToken()
        #expect(model.step == .done)
    }

    @Test("A service token that Access refuses shows the error on the service token step")
    func serviceTokenRefused() async {
        let (model, _) = Self.model(
            .init(
                probe: [.success(.init(protection: .cloudflareAccess(methods: [.serviceToken])))],
                serviceToken: [.failure(.accessGate), .success(())]))
        await model.submitServer()
        model.serviceTokenClientID = "id"
        model.serviceTokenClientSecret = "secret"
        await model.submitServiceToken()
        #expect(model.step == .serviceToken)
        #expect(model.error == .accessGate)
        #expect(model.serviceTokenClientSecret == "secret")
        await model.recover(.retry)
        #expect(model.error == .accessGate, "Retry is not offered for accessGate")
        await model.recover(.useServiceToken)
        #expect(model.step == .serviceToken)
        #expect(model.error == nil)
        #expect(model.fieldToFocus == .serviceTokenClientID)
        await model.submitServiceToken()
        #expect(model.step == .apiToken)
    }

    @Test("A new attempt hides the previous error")
    func newAttemptClearsError() async {
        let (model, _) = Self.model(.offline)
        await model.submitServer()
        #expect(model.error == .offline)
        let retry = Task.immediate { await model.recover(.retry) }
        #expect(model.activity == .probing)
        #expect(model.error == nil)
        await retry.value
        #expect(model.step == .apiToken)
    }
}
