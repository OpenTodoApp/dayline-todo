import Foundation
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoAPI
@testable import OpenTodoFeatures

/// Keeps back what came of one request, an answer or an error, until the test delivers it.
///
/// It sits behind the account's own transport (``RenewedCredentialTransport``), so the answer
/// was judged by the credentials of the moment it arrived: sync has yet to hear of it, and no
/// later comparison of credentials can take it back.
final class LateOutcomes: Sendable {
    private struct State {
        var path: String?
        var waiting: CheckedContinuation<Void, Never>?
    }

    private struct Transport: HTTPTransport {
        let wrapped: any HTTPTransport
        let outcomes: LateOutcomes

        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            let outcome: Result<HTTPResponse, any Error>
            do {
                outcome = .success(try await wrapped.send(request))
            } catch {
                outcome = .failure(error)
            }
            await outcomes.pass(request.url.path)
            return try outcome.get()
        }
    }

    private let state = Mutex(State())

    var isKeeping: Bool { state.withLock { $0.waiting != nil } }

    /// Keeps the outcome of the next request to `path`, and only that one.
    func keep(_ path: String) { state.withLock { $0.path = path } }

    func deliver() {
        let waiting = state.withLock { state -> CheckedContinuation<Void, Never>? in
            defer { state.waiting = nil }
            return state.waiting
        }
        waiting?.resume()
    }

    /// `client` with its outcomes passing through here.
    func client(_ client: OpenTodoClient) -> OpenTodoClient {
        OpenTodoClient(
            server: client.server, transport: Transport(wrapped: client.transport, outcomes: self),
            auth: client.auth, environment: client.environment)
    }

    private func pass(_ path: String) async {
        let isKept = state.withLock { state -> Bool in
            guard state.path == path else { return false }
            state.path = nil
            return true
        }
        guard isKept else { return }
        await withCheckedContinuation { continuation in state.withLock { $0.waiting = continuation } }
    }
}

/// A rejection that belongs to the credentials from before a sign-in and reaches the app only
/// afterwards (issue #56). The renewed account goes on, on its own SQLite store and through its
/// own sync engine, until the server turns down the new credentials: that counts at once, also
/// when it is the very same error.
@MainActor
@Suite("Account lifecycle: a rejection that is reported after the new sign-in (issue #56)")
struct RenewedAccountRejectionTests {
    typealias Servers = AccountSessionServersTests
    typealias Setup = AccountLifecycleSetup

    static let sync = "/api/v1/sync"
    static let me = "/api/v1/me"
    nonisolated static let rejected = Answer.openTodoError(401, "unauthorized")
    nonisolated static let noAnswer: ScriptedTransport.Handler = { _ in throw AppError.offline }
    static let newAccess = accessJWT(exp: 1_765_200_000)

    let setup = AccountLifecycleSetup()
    let outcomes = LateOutcomes()

    init() {
        setup.fixture.transport.on("/api/v1/health", Answer.health())
        setup.fixture.transport.on(Self.me, Setup.ordinaryProfile)
        setup.fixture.transport.on(Self.sync, Setup.syncAnswer)
    }

    /// Also ends what a failed test left waiting.
    func cleanUp() {
        outcomes.deliver()
        setup.network.release(with: Self.rejected)
        setup.cleanUp()
    }

    func launch(presenter: (any AccessLoginPresenter)? = nil) -> AccountSession {
        setup.launch(presenter: presenter, client: outcomes.client)
    }

    /// Starts a sync whose rejection has been judged and is kept back.
    func startRejectedSync(_ live: LiveRepository) async throws -> Task<Void, Never> {
        setup.fixture.transport.on(Self.sync, Self.rejected)
        outcomes.keep(Self.sync)
        let run = Task { _ = await live.syncEngine.sync() }
        try #require(await eventually { outcomes.isKeeping })
        return run
    }

    func expectActive(
        _ account: AccountID, in session: AccountSession, sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        #expect(
            await staysTrue { session.gate.signInAgainReason == nil }, "Asked for another sign-in",
            sourceLocation: sourceLocation)
        #expect(session.account?.id == account, sourceLocation: sourceLocation)
        #expect(session.account?.status == .active, sourceLocation: sourceLocation)
        #expect(session.enrolledAccounts.map(\.status) == [.active], sourceLocation: sourceLocation)
        #expect(setup.registry.stored[account]?.status == .active, sourceLocation: sourceLocation)
    }

    /// The sync with the new credentials waits at the server (`HoldingTransport`). Whether they
    /// work is up to its answer alone.
    func finishRetry(
        with answer: @escaping ScriptedTransport.Handler, expecting reason: AccountStatus?, of account: AccountID,
        in session: AccountSession
    ) async throws {
        let live = try setup.live(session)
        try #require(await eventually { setup.network.isHolding || session.gate.signInAgainReason != nil })
        await expectActive(account, in: session)
        try #require(setup.network.isHolding, "The new credentials were not used")
        #expect(try await live.unsentChangeCount() == 1)

        setup.network.release(with: answer)
        if let reason {
            #expect(await eventually { session.gate.signInAgainReason?.rawValue == reason.rawValue })
            #expect(session.account?.id == account)
            #expect(session.account?.status == reason)
            #expect(setup.registry.stored[account]?.status == reason)
            await live.waitUntilIdle()
            #expect(try await live.unsentChangeCount() == 1, "Kept for the next sign-in")
        } else {
            await live.waitUntilIdle()
            #expect(try await live.unsentChangeCount() == 0, "Sent with the new credentials")
            await expectActive(account, in: session)
        }
        #expect(Servers.same(session.repository, live))
        #expect(try await live.currentTask(Setup.task)?.title == "Unsent")
    }

    // MARK: - A new token

    enum Late: String, CaseIterable, Sendable {
        /// The answer has arrived, sync still has to record it.
        case arrived
        /// Sync has recorded it, the session has not heard of it.
        case recorded
    }

    @Test(
        "The old token's rejection leaves the renewed account active; the new token's own still counts",
        arguments: Late.allCases, [true, false])
    func newToken(late: Late, newTokenWorks: Bool) async throws {
        defer { cleanUp() }
        let a = setup.manager().store(Servers.resultA()).account.id
        let session = launch()
        try await setup.createTask("Unsent", in: session)
        let live = try setup.live(session)
        let run: Task<Void, Never>
        switch late {
        case .arrived:
            run = try await startRejectedSync(live)
        case .recorded:
            setup.fixture.transport.on(Self.sync, Self.rejected)
            run = Task.detached { _ = await live.syncEngine.sync() }
            try #require(keepMainActorBusy { live.syncEngine.currentActivity.lastError != nil })
        }
        // Nothing has let the session hear of the rejection yet.
        try #require(session.gate.signInAgainReason == nil)
        setup.network.hold(Self.sync)
        try await session.addServer(Servers.resultA(token: "ot_new-a"))
        if late == .arrived {
            await expectActive(a, in: session)
            outcomes.deliver()
        }
        await run.value

        try await finishRetry(
            with: newTokenWorks ? Setup.syncAnswer : Self.rejected, expecting: newTokenWorks ? nil : .tokenRejected,
            of: a, in: session)
        #expect(setup.bearers(to: Self.sync) == ["Bearer ot_token-a", "Bearer ot_new-a"])
        #expect(try setup.token(of: a) == "ot_new-a")
    }

    /// Blocks the main actor until `condition` holds and what follows from it is on its way to
    /// the main actor. Must not suspend in between: the session would hear of it.
    private func keepMainActorBusy(until condition: () -> Bool) -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            Thread.sleep(forTimeInterval: 0.001)
        }
        Thread.sleep(forTimeInterval: 0.05)
        return true
    }

    // MARK: - A sync that was already queued

    enum RetryAnswer: String, CaseIterable, Sendable {
        case rejected
        /// The connection is lost between two requests.
        case missing
    }

    /// The queued sync starts after the sign-in, so its rejection is the new token's. The session
    /// still waits for it and lets the retry decide, which asks with the same token.
    @Test(
        "The new token's rejection of a queued sync counts with the retry's, or with the next one without an answer",
        arguments: RetryAnswer.allCases)
    func rejectedWhileWaiting(retry: RetryAnswer) async throws {
        defer { cleanUp() }
        let a = setup.manager().store(Servers.resultA()).account.id
        let session = launch()
        try await setup.createTask("Unsent", in: session)
        let live = try setup.live(session)
        let run = try await startRejectedSync(live)
        await live.syncEngine.trigger(.manual)
        if retry == .missing { setup.fixture.transport.on(Self.sync, Self.rejected, Self.noAnswer, Self.rejected) }
        try await session.addServer(Servers.resultA(token: "ot_new-a"))
        await expectActive(a, in: session)
        outcomes.deliver()
        await run.value

        try await expectNewTokenRejected(after: retry, asking: Self.sync, for: a, in: session)
        await live.waitUntilIdle()
        #expect(try await live.unsentChangeCount() == 1)
    }

    /// The queued sync and the retry ask with the new token. Without an answer to the retry the
    /// account stays as it is until the next sync, and that one's rejection counts.
    private func expectNewTokenRejected(
        after retry: RetryAnswer, asking path: String, for account: AccountID, in session: AccountSession
    ) async throws {
        let live = try setup.live(session)
        if retry == .missing {
            try #require(await eventually { setup.bearers(to: path).count == 3 })
            await live.syncEngine.waitForCurrentRuns()
            await expectActive(account, in: session)
            _ = await live.syncEngine.sync()
        }
        #expect(await eventually { session.gate.signInAgainReason == .tokenRejected })
        #expect(session.account?.status == .tokenRejected)
        #expect(setup.registry.stored[account]?.status == .tokenRejected)
        let new = Array(repeating: "Bearer ot_new-a", count: retry == .missing ? 3 : 2)
        #expect(setup.bearers(to: path) == ["Bearer ot_token-a"] + new)
    }

    // MARK: - A second sign-in

    enum FirstRetry: String, CaseIterable, Sendable {
        /// The first sign-in still waits for the sync from before it.
        case waiting
        /// The first sign-in's token has just been turned down.
        case rejected
    }

    @Test(
        "A second sign-in during the first one's retry decides alone", arguments: FirstRetry.allCases, [true, false])
    func signedInTwice(firstRetry: FirstRetry, newTokenWorks: Bool) async throws {
        defer { cleanUp() }
        let a = setup.manager().store(Servers.resultA()).account.id
        let session = launch()
        try await setup.createTask("Unsent", in: session)
        let live = try setup.live(session)
        switch firstRetry {
        case .waiting:
            _ = try await startRejectedSync(live)
            try await session.addServer(Servers.resultA(token: "ot_second"))
        case .rejected:
            setup.fixture.transport.on(Self.sync, Self.rejected)
            _ = await live.syncEngine.sync()
            try #require(await eventually { session.gate.signInAgainReason == .tokenRejected })
            outcomes.keep(Self.sync)
            try await session.addServer(Servers.resultA(token: "ot_second"))
            try #require(await eventually { outcomes.isKeeping })
        }
        await expectActive(a, in: session)

        setup.network.hold(Self.sync)
        try await session.addServer(Servers.resultA(token: "ot_third"))
        await expectActive(a, in: session)
        outcomes.deliver()

        try await finishRetry(
            with: newTokenWorks ? Setup.syncAnswer : Self.rejected, expecting: newTokenWorks ? nil : .tokenRejected,
            of: a, in: session)
        let tokens = firstRetry == .waiting ? ["ot_token-a", "ot_third"] : ["ot_token-a", "ot_second", "ot_third"]
        #expect(setup.bearers(to: Self.sync) == tokens.map { "Bearer \($0)" })
        #expect(try setup.token(of: a) == "ot_third")
    }

    // MARK: - Refused by the pause

    @Test(
        "What the pause refused before the new Access login does not end that login; Access itself does",
        arguments: [true, false])
    func newAccessLogin(newLoginWorks: Bool) async throws {
        defer { cleanUp() }
        setup.fixture.transport.on(Self.sync, Answer.accessGate)
        let id = setup.manager().store(signInResult()).account.id
        let session = launch(presenter: ScriptedPresenter(.token(Secret(Self.newAccess))))
        try await setup.createTask("Unsent", in: session)
        let live = try setup.live(session)
        _ = await live.syncEngine.sync()
        try #require(await eventually { session.gate.signInAgainReason == .accessExpired })
        // Pull to refresh while the account waits for the login: refused without a request.
        outcomes.keep(Self.me)
        let refused = Task { _ = await live.syncEngine.sync() }
        try #require(await eventually { outcomes.isKeeping })
        try #require(setup.network.requests(to: Self.me).count == 1)

        setup.network.hold(Self.sync)
        await session.gate.signInAgain()
        await expectActive(id, in: session)
        outcomes.deliver()
        await refused.value

        try await finishRetry(
            with: newLoginWorks ? Setup.syncAnswer : Answer.accessGate,
            expecting: newLoginWorks ? nil : .accessExpired, of: id, in: session)
        let logins = setup.network.requests(to: Self.sync).map { $0.headers["cf-access-token"] }
        #expect(logins == [accessJWT(exp: 1_765_086_400), Self.newAccess])
        #expect(try setup.access(of: id) == Self.newAccess)
    }

    @Test(
        "What the pause refused before the launch check accepted the token does not reject it; the server does",
        arguments: [true, false])
    func acceptedAtLaunch(tokenWorks: Bool) async throws {
        defer { cleanUp() }
        let manager = setup.manager()
        let a = manager.store(Servers.resultA()).account.id
        manager.markNeedsSignIn(a, because: .expired)
        setup.network.hold(Self.me)
        let session = launch()
        try #require(session.gate.signInAgainReason == .tokenRejected)
        try await setup.createTask("Unsent", in: session)
        let live = try setup.live(session)
        try #require(await eventually { setup.network.isHolding })
        outcomes.keep(Self.me)
        let refused = Task { _ = await live.syncEngine.sync() }
        try #require(await eventually { outcomes.isKeeping })
        try #require(setup.network.requests(to: Self.sync).isEmpty)

        setup.network.hold(Self.sync)
        setup.network.release(with: Setup.ordinaryProfile)
        try #require(await eventually { session.gate.signInAgainReason == nil })
        await expectActive(a, in: session)
        outcomes.deliver()
        await refused.value

        try await finishRetry(
            with: tokenWorks ? Setup.syncAnswer : Self.rejected, expecting: tokenWorks ? nil : .tokenRejected,
            of: a, in: session)
        #expect(setup.bearers(to: Self.sync) == ["Bearer ot_token-a"])
    }

    // MARK: - Closed meanwhile

    @Test("Another server opened before the old rejection arrives stays active, and the change waits for its account")
    func switchedMeanwhile() async throws {
        defer { cleanUp() }
        _ = setup.manager().store(Servers.resultB())
        let session = launch()
        try await session.addServer(Servers.resultA())
        await session.waitUntilOpened()
        let a = try #require(session.account?.id)
        let b = try #require(session.enrolledAccounts.first { $0.id != a }?.id)
        try await setup.createTask("Unsent", in: session)
        let live = try setup.live(session)
        let run = try await startRejectedSync(live)
        try await session.addServer(Servers.resultA(token: "ot_new-a"))
        try await session.switchServer(to: b)
        await session.waitUntilOpened()
        try #require(session.account?.id == b)
        setup.fixture.transport.on(Self.sync, Setup.syncAnswer)

        outcomes.deliver()
        await run.value
        await live.waitUntilIdle()
        #expect(await staysTrue { session.gate.signInAgainReason == nil })
        #expect(session.account?.id == b)
        #expect(session.enrolledAccounts.map(\.status) == [.active, .active])
        #expect(setup.registry.stored.accounts.map(\.status) == [.active, .active])
        #expect(setup.bearers(to: Self.sync) == ["Bearer ot_token-a"], "Nothing is sent for a closed account")

        try await session.switchServer(to: a)
        await session.waitUntilOpened()
        let reopened = try setup.live(session)
        #expect(!Servers.same(reopened, live))
        #expect(try await reopened.unsentChangeCount() == 1)
        _ = await reopened.syncEngine.sync()
        #expect(try await reopened.unsentChangeCount() == 0)
        #expect(await staysTrue { session.gate.signInAgainReason == nil })
        #expect(setup.bearers(to: Self.sync) == ["Bearer ot_token-a", "Bearer ot_new-a"])
    }

    @Test("Signed out before the old rejection arrives, the account stays gone")
    func signedOutMeanwhile() async throws {
        defer { cleanUp() }
        let a = setup.manager().store(Servers.resultA()).account.id
        let session = launch()
        try await setup.createTask("Unsent", in: session)
        let live = try setup.live(session)
        let run = try await startRejectedSync(live)
        try await session.addServer(Servers.resultA(token: "ot_new-a"))
        try await setup.signOut(session, unsent: 1)
        try #require(!setup.folderExists(a))

        outcomes.deliver()
        await run.value
        await live.waitUntilIdle()
        #expect(await staysTrue { session.account == nil })
        #expect(session.enrolledAccounts.isEmpty)
        #expect(setup.registry.stored == AccountList())
        #expect(setup.fixture.credentials.itemCount == 0)
        #expect(!setup.folderExists(a))
        #expect(setup.bearers(to: Self.sync) == ["Bearer ot_token-a"])
    }

    // MARK: - Everything else

    @Test("What else a sync finds out about the account is recorded while the sync after a sign-in still runs")
    func otherReports() async throws {
        defer { cleanUp() }
        let a = setup.manager().store(Servers.resultA()).account.id
        let session = launch()
        try await setup.createTask("Unsent", in: session)
        let live = try setup.live(session)
        setup.network.hold(Self.me)
        try await session.addServer(Servers.resultA(token: "ot_new-a"))
        try #require(await eventually { setup.network.isHolding })
        // Only until the server has answered: a status that comes after that may record it at once.
        try #require(session.account?.account.encryptionEnabled == nil)
        try #require(setup.registry.stored[a]?.account.encryptionEnabled == nil)

        setup.network.hold(Self.sync)
        setup.network.release(with: Setup.ordinaryProfile)
        try #require(await eventually { setup.network.isHolding })
        // The profile check has said that the account is not encrypted. The next status brings it, at the latest.
        try await live.create(TaskDraft(title: "Another"), taskID: "another", commandID: "another", at: testNow)
        #expect(await eventually(timeout: .seconds(5)) { session.account?.account.encryptionEnabled == false })
        #expect(setup.registry.stored[a]?.account.encryptionEnabled == false)
        #expect(setup.network.isHolding)

        setup.network.release(with: Setup.syncAnswer)
        await live.waitUntilIdle()
        await expectActive(a, in: session)
    }

    #if DEBUG && canImport(CryptoKit) && canImport(CommonCrypto)
    // MARK: - An encrypted account

    func encryptedResult(token: String) -> SignInResult {
        var result = Servers.resultA(token: token)
        result.account.encryptionEnabled = true
        return result
    }

    /// A launch whose own first sync reads the profile, all that a locked account's sync asks for.
    /// That request is turned down, and the rejection is kept back.
    func launchRejectedEncryptedAccount() async throws -> (session: AccountSession, account: AccountID) {
        setup.fixture.transport.on(Self.me, Self.rejected)
        let account = setup.manager().store(encryptedResult(token: "ot_token-a")).account.id
        outcomes.keep(Self.me)
        let session = AccountSession(
            manager: setup.manager(),
            signInService: LiveSignInService(
                transport: setup.network, presenter: setup.fixture.presenter, environment: testEnvironment),
            transport: PausableTransport(setup.network)
        ) { account, client, url in
            let url = try #require(url)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            return try OpenedRepository.encrypted(
                databaseAt: url, account: account, client: outcomes.client(client),
                credentials: setup.fixture.credentials, prompt: SharedDisclosurePrompt())
        }
        try #require(session.databaseUnavailable == nil)
        try #require(await eventually { outcomes.isKeeping })
        return (session, account)
    }

    /// Its sync ends without an exchange while the account is locked, so no later answer takes
    /// the old error back. The new token's rejection comes with the profile: at once, too.
    @Test(
        "The old token's rejection leaves a renewed encrypted account active while it is locked",
        arguments: [true, false])
    func encryptedAccount(newTokenWorks: Bool) async throws {
        defer { cleanUp() }
        let (session, a) = try await launchRejectedEncryptedAccount()
        let live = try setup.live(session)
        setup.network.hold(Self.me)
        try await session.addServer(encryptedResult(token: "ot_new-a"))
        await expectActive(a, in: session)
        outcomes.deliver()
        try #require(await eventually { setup.network.isHolding || session.gate.signInAgainReason != nil })
        await expectActive(a, in: session)
        try #require(setup.network.isHolding)

        let profile = Answer.json(200, #"{"user":{"id":"user-1"},"encryption":{"enabled":true,"keyVersion":2}}"#)
        setup.network.release(with: newTokenWorks ? profile : Self.rejected)
        if newTokenWorks {
            #expect(await eventually { session.encryptedSessionStatus == .locked })
            await live.syncEngine.waitForCurrentRuns()
            await expectActive(a, in: session)
        } else {
            #expect(await eventually { session.gate.signInAgainReason == .tokenRejected })
            #expect(session.account?.status == .tokenRejected)
        }
        #expect(setup.bearers(to: Self.me) == ["Bearer ot_token-a", "Bearer ot_new-a"])
        #expect(setup.network.requests(to: Self.sync).isEmpty)
    }

    @Test(
        "A locked encrypted account's new token, turned down for a queued sync, counts as for an ordinary one",
        arguments: RetryAnswer.allCases)
    func encryptedAccountRejectedWhileWaiting(retry: RetryAnswer) async throws {
        defer { cleanUp() }
        let (session, a) = try await launchRejectedEncryptedAccount()
        let live = try setup.live(session)
        await live.syncEngine.trigger(.manual)
        if retry == .missing { setup.fixture.transport.on(Self.me, Self.rejected, Self.noAnswer, Self.rejected) }
        try await session.addServer(encryptedResult(token: "ot_new-a"))
        await expectActive(a, in: session)
        outcomes.deliver()

        try await expectNewTokenRejected(after: retry, asking: Self.me, for: a, in: session)
        #expect(setup.network.requests(to: Self.sync).isEmpty)
    }
    #endif
}
