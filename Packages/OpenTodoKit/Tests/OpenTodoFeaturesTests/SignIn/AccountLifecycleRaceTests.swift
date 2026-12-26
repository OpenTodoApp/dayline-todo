import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoExtensionBridge
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// Answers like the ``ScriptedTransport`` it wraps, except for one request that waits until
/// the test answers it: an answer that is still on its way while the account changes. Like
/// an answer that arrived just before a cancellation, it is not given up when its task is
/// cancelled.
final class HoldingTransport: HTTPTransport {
    private struct State {
        var path: String?
        var waiting: CheckedContinuation<ScriptedTransport.Handler, Never>?
        var requests: [HTTPRequest] = []
    }

    private let wrapped: ScriptedTransport
    private let state = Mutex(State())

    init(_ wrapped: ScriptedTransport) { self.wrapped = wrapped }

    /// Every request, the held one included, in the order they were sent.
    var requests: [HTTPRequest] { state.withLock { $0.requests } }
    var isHolding: Bool { state.withLock { $0.waiting != nil } }

    func requests(to path: String) -> [HTTPRequest] { requests.filter { $0.url.path == path } }

    /// Holds the next request to `path`, and only that one.
    func hold(_ path: String) { state.withLock { $0.path = path } }

    /// Answers the held request.
    func release(with answer: @escaping ScriptedTransport.Handler) {
        let waiting = state.withLock { state -> CheckedContinuation<ScriptedTransport.Handler, Never>? in
            defer { state.waiting = nil }
            return state.waiting
        }
        waiting?.resume(returning: answer)
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let isHeld = state.withLock { state -> Bool in
            state.requests.append(request)
            guard state.path == request.url.path else { return false }
            state.path = nil
            return true
        }
        guard isHeld else { return try await wrapped.send(request) }
        let answer = await withCheckedContinuation {
            (continuation: CheckedContinuation<ScriptedTransport.Handler, Never>) in
            state.withLock { $0.waiting = continuation }
        }
        return try answer(request)
    }
}

/// Several servers' accounts on this device, on their own SQLite stores, with a request that
/// can be held. Accounts, servers, credentials and files are invented.
@MainActor
struct AccountLifecycleSetup {
    typealias Servers = AccountSessionServersTests

    /// `GET /api/v1/me` of an account without encryption, as the check before a sync needs it.
    nonisolated static let ordinaryProfile = Answer.json(
        200,
        #"{"user":{"id":"user-1"},"auth":{"method":"token","scope":"full"},"encryption":{"enabled":false}}"#)

    /// `POST /api/v1/sync`: every sent op applied, nothing to pull.
    nonisolated static let syncAnswer: ScriptedTransport.Handler = { request in
        struct Sent: Decodable {
            struct Op: Decodable {}
            var ops: [Op]
        }
        let applied = (try? JSONDecoder().decode(Sent.self, from: request.body ?? Data()))?.ops.count ?? 0
        return try Answer.json(
            200,
            #"{"applied":\#(applied),"duplicates":0,"ops":[],"cursor":3,"hasMore":false,"#
                + #""serverTime":1765000000000,"generation":"generation-1","rejected":[],"purged":[]}"#)(request)
    }

    /// The same on every server, so only the account tells the data apart.
    static let task: TaskID = "same-task"
    static let command: CommandID = "same-command"

    let fixture = AccountFixture()
    let registry = FlakyRegistry()
    let network: HoldingTransport
    /// Outside the accounts' folder, where a launch deletes what belongs to no account.
    let container: SharedContainer
    private let shared: URL

    init() {
        network = HoldingTransport(fixture.transport)
        shared = FileManager.default.temporaryDirectory.appendingPathComponent(
            "AccountLifecycleShared-\(UUID().uuidString)", isDirectory: true)
        container = SharedContainer(url: shared)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: fixture.directory)
        try? FileManager.default.removeItem(at: shared)
    }

    /// As in the app, the manager looks up in the shared folder which accounts are retired.
    /// - Parameter credentials: instead of the fixture's, for example of a locked device.
    func manager(
        presenter: (any AccessLoginPresenter)? = nil, credentials: (any CredentialStore)? = nil
    ) -> AccountManager {
        let container = container
        return AccountManager(
            registry: registry, credentials: credentials ?? fixture.credentials,
            presenter: presenter ?? fixture.presenter, transport: network, environment: testEnvironment,
            dataDirectory: fixture.directory, allowsMultipleAccounts: true, launchSteps: .signposts,
            retirement: { container.retirement(of: $0.rawValue) })
    }

    /// A launch whose repositories sync only when a test asks.
    /// - Parameters:
    ///   - learned: the user ID the open repository learned from its server.
    ///   - client: makes the client of an open repository out of the account's own.
    ///   - onOpen: gets what the open account's own client finds out about its profile.
    func launch(
        presenter: (any AccessLoginPresenter)? = nil, credentials: (any CredentialStore)? = nil,
        learned: @escaping @Sendable () -> String? = { nil },
        client changed: @escaping @MainActor (OpenTodoClient) -> OpenTodoClient = { $0 },
        onOpen: @escaping @MainActor (OrdinaryAccountCheck) -> Void = { _ in }
    ) -> AccountSession {
        let session = AccountSession(
            manager: manager(presenter: presenter, credentials: credentials),
            signInService: LiveSignInService(
                transport: network, presenter: presenter ?? fixture.presenter, environment: testEnvironment),
            transport: PausableTransport(network)
        ) { account, client, url in
            let user = account.account.userID
            let check = OrdinaryAccountCheck()
            var opened = OpenedRepository(
                repository: try LiveRepository.open(
                    databaseAt: try #require(url),
                    client: changed(client).requiringOrdinaryAccount(userID: user, reportingTo: check),
                    options: LiveRepository.Options(autoSync: false), userID: user.map { UserID($0) }),
                userID: learned)
            opened.ordinaryCheck = check
            onOpen(check)
            return opened
        }
        session.extensionContainer = container
        return session
    }

    func live(_ session: AccountSession) throws -> LiveRepository {
        try #require(session.repository as? LiveRepository)
    }

    func createTask(_ title: String, in session: AccountSession) async throws {
        try await live(session).create(
            TaskDraft(title: title), taskID: Self.task, commandID: Self.command, at: testNow)
    }

    /// Adds B, with the same user ID as A, and opens it.
    func addB(to session: AccountSession) async throws -> AccountID {
        try await session.addServer(Servers.resultB())
        await session.waitUntilOpened()
        return try #require(session.account?.id)
    }

    /// Leaves text in every place that keeps some for the open account: Quick Add, Quick
    /// Entry and a subtask in an open task. Cancel the returned task when done.
    func leaveDrafts(_ title: String, in session: AccountSession) async throws -> Task<Void, Never> {
        let quickAdd = try #require(session.quickAddDraftStore)
        quickAdd.save(QuickAddDraft(context: .inbox, title: "\(title) add"))
        quickAdd.flush()
        let quickEntry = try #require(session.quickEntryDraftStore)
        quickEntry.save(QuickAddDraft(context: .inbox, title: "\(title) entry"))
        quickEntry.flush()
        let edits = try #require(session.taskEditDrafts)
        let detail = TaskLists(repository: try live(session), editDrafts: edits).detailModel(Self.task)
        let run = Task { await detail.run() }
        try #require(await eventually { detail.phase == .loaded })
        detail.subtaskDraft = "\(title) step"
        try #require(edits.recordAll())
        return run
    }

    /// A completion from a widget that the app has not taken in yet.
    @discardableResult
    func saveFromWidget(_ id: CommandID, for account: AccountID) throws -> ExtensionCommand {
        let command = ExtensionCommand(
            id: id, accountID: account.rawValue, action: .complete(Self.task), issuedAt: testNow, source: .widget)
        try container.enqueue(command)
        return command
    }

    /// Signs the open account out and waits until its data is deleted.
    func signOut(_ session: AccountSession, unsent: Int) async throws {
        session.gate.requestSignOut(unsentChangeCount: unsent)
        session.gate.confirmSignOut()
        try #require(session.account == nil)
        try #require(await eventually { !session.isInTransition })
    }

    func token(of account: AccountID) throws -> String? {
        try fixture.credentials.credential(.openTodoToken, for: account)?.value
    }

    func access(of account: AccountID) throws -> String? {
        try fixture.credentials.credential(.accessToken, for: account)?.value
    }

    func folderExists(_ account: AccountID) -> Bool {
        FileManager.default.fileExists(atPath: fixture.directory.appendingPathComponent(account.rawValue).path)
    }

    /// The bearer tokens sent to `path`, in order.
    func bearers(to path: String) -> [String?] {
        network.requests(to: path).map { $0.headers["Authorization"] }
    }
}

/// What the server says about a credential counts only for the account and the credential it
/// was asked with (issue #56).
@MainActor
@Suite("Account lifecycle: answers about a credential that was replaced (issue #56)")
struct LateAccountAnswerTests {
    typealias Servers = AccountSessionServersTests

    enum LateAnswer: String, CaseIterable, Sendable {
        case rejected
        case wrongScope
        case accessGate
        case accepted

        var handler: ScriptedTransport.Handler {
            switch self {
            case .rejected: Answer.openTodoError(401, "unauthorized")
            case .wrongScope: Answer.openTodoError(403, "insufficient_scope")
            case .accessGate: Answer.accessGate
            case .accepted: Answer.me()
            }
        }
    }

    static let newAccess = accessJWT(exp: 1_765_200_000)

    // MARK: - The manager's own checks

    @Test(
        "An Access re-login checked with a token that was renewed meanwhile changes nothing",
        arguments: LateAnswer.allCases)
    func renewedDuringRelogin(answer: LateAnswer) async throws {
        let setup = AccountLifecycleSetup()
        defer { setup.cleanUp() }
        let manager = setup.manager()
        let id = manager.store(signInResult(token: "ot_old")).account.id
        manager.markNeedsSignIn(id, because: .accessExpired)
        setup.network.hold("/api/v1/me")
        let login = Task { try await manager.reauthenticateAccess(id) }
        try #require(await eventually { setup.network.isHolding })

        try manager.renew(id, with: signInResult(token: "ot_new", access: Self.newAccess))
        setup.network.release(with: answer.handler)
        #expect(try await login.value == false)
        #expect(manager.currentAccount?.status == .active)
        #expect(setup.registry.stored[id]?.status == .active)
        #expect(try setup.token(of: id) == "ot_new")
        #expect(try setup.access(of: id) == Self.newAccess)
        let headers = try await manager.authProvider(for: id).authorization().headers
        #expect(headers["Authorization"] == "Bearer ot_new")
        #expect(headers["cf-access-token"] == Self.newAccess)
    }

    @Test(
        "An Access re-login checked for an account that was removed meanwhile brings nothing back",
        arguments: LateAnswer.allCases)
    func removedDuringCheck(answer: LateAnswer) async throws {
        let setup = AccountLifecycleSetup()
        defer { setup.cleanUp() }
        let manager = setup.manager()
        let id = manager.store(signInResult(token: "ot_old")).account.id
        manager.markNeedsSignIn(id, because: .accessExpired)
        setup.network.hold("/api/v1/me")
        let login = Task { try await manager.reauthenticateAccess(id) }
        try #require(await eventually { setup.network.isHolding })

        #expect(await manager.remove(id))
        setup.network.release(with: answer.handler)
        #expect(try await login.value == false)
        #expect(manager.accounts.isEmpty)
        #expect(setup.registry.stored == AccountList())
        #expect(setup.fixture.credentials.itemCount == 0)
        #expect(setup.network.requests.count == 1)
    }

    @Test("An account removed while its Access login is open sends its token nowhere, also before it is deleted")
    func removedDuringLogin() async throws {
        let setup = AccountLifecycleSetup()
        defer { setup.cleanUp() }
        let presenter = StuckPresenter(endsWith: .token(Secret(Self.newAccess)))
        let manager = setup.manager(presenter: presenter)
        let id = manager.store(signInResult(token: "ot_old")).account.id
        manager.markNeedsSignIn(id, because: .accessExpired)
        let login = Task { try await manager.reauthenticateAccess(id) }
        await presenter.waitUntilWaiting()

        #expect(manager.beginRemoval(id))
        try #require(try setup.token(of: id) == "ot_old", "Still to be deleted")
        presenter.end()
        #expect(try await login.value == false)
        #expect(setup.network.requests.isEmpty)

        #expect(await manager.finishPendingSignOuts())
        #expect(setup.fixture.credentials.itemCount == 0)
        #expect(setup.registry.stored == AccountList())
    }

    @Test("A check that accepted the old token does not clear the rejection of the new one")
    func staleRecheck() async throws {
        let setup = AccountLifecycleSetup()
        defer { setup.cleanUp() }
        let manager = setup.manager()
        let id = manager.store(signInResult(token: "ot_old", access: nil)).account.id
        manager.markNeedsSignIn(id, because: .expired)
        setup.network.hold("/api/v1/me")
        let check = Task { await manager.recheckRejectedToken(id) }
        try #require(await eventually { setup.network.isHolding })

        try manager.renew(id, with: signInResult(token: "ot_new", access: nil))
        manager.markNeedsSignIn(id, because: .expired)
        setup.network.release(with: Answer.me())
        #expect(await check.value == .undecided)
        #expect(manager.currentAccount?.status == .tokenRejected)
        #expect(try setup.token(of: id) == "ot_new")
    }

    // MARK: - The account's client

    @Test(
        "A request turned down for the old token is sent again with the new one",
        arguments: [LateAnswer.rejected, .wrongScope])
    func oldTokenRejected(answer: LateAnswer) async throws {
        let setup = AccountLifecycleSetup()
        defer { setup.cleanUp() }
        setup.fixture.transport.on("/api/v1/tasks", Answer.json(200, #"{"tasks":[]}"#))
        let manager = setup.manager()
        let account = manager.store(signInResult(token: "ot_old", access: nil)).account
        let client = try #require(manager.client(for: account, transport: setup.network))
        setup.network.hold("/api/v1/tasks")
        let tasks = Task { try await client.tasks() }
        try #require(await eventually { setup.network.isHolding })

        try manager.renew(account.id, with: signInResult(token: "ot_new", access: nil))
        setup.network.release(with: answer.handler)
        #expect(try await tasks.value.isEmpty)
        #expect(setup.bearers(to: "/api/v1/tasks") == ["Bearer ot_old", "Bearer ot_new"])
    }

    @Test("A request that Access turned back for the old login is sent again with the new one")
    func oldAccessRejected() async throws {
        let setup = AccountLifecycleSetup()
        defer { setup.cleanUp() }
        setup.fixture.transport.on("/api/v1/tasks", Answer.json(200, #"{"tasks":[]}"#))
        let manager = setup.manager()
        let account = manager.store(signInResult(token: "ot_same")).account
        let client = try #require(manager.client(for: account, transport: setup.network))
        setup.network.hold("/api/v1/tasks")
        let tasks = Task { try await client.tasks() }
        try #require(await eventually { setup.network.isHolding })

        try manager.renew(account.id, with: signInResult(token: "ot_same", access: Self.newAccess))
        setup.network.release(with: Answer.accessGate)
        #expect(try await tasks.value.isEmpty)
        let sent = setup.network.requests(to: "/api/v1/tasks").map { $0.headers["cf-access-token"] }
        #expect(sent == [accessJWT(exp: 1_765_086_400), Self.newAccess])
    }

    /// What was renewed while the request was on its way, and which rejection then arrives.
    enum StillRejected: String, CaseIterable, Sendable {
        /// Nothing was renewed.
        case token
        /// A new Access login says nothing about the token.
        case tokenAfterNewAccess
        /// A new token says nothing about the Access login.
        case accessAfterNewToken
    }

    @Test("A rejection of the credential that was not replaced still counts", arguments: StillRejected.allCases)
    func stillRejected(rejection: StillRejected) async throws {
        let setup = AccountLifecycleSetup()
        defer { setup.cleanUp() }
        let manager = setup.manager()
        let account = manager.store(signInResult(token: "ot_same")).account
        let client = try #require(manager.client(for: account, transport: setup.network))
        setup.network.hold("/api/v1/tasks")
        let tasks = Task { try await client.tasks() }
        try #require(await eventually { setup.network.isHolding })

        switch rejection {
        case .token: break
        case .tokenAfterNewAccess:
            try manager.renew(account.id, with: signInResult(token: "ot_same", access: Self.newAccess))
        case .accessAfterNewToken:
            try manager.renew(account.id, with: signInResult(token: "ot_new"))
        }
        let isAccess = rejection == .accessAfterNewToken
        setup.network.release(with: isAccess ? Answer.accessGate : Answer.openTodoError(401, "unauthorized"))
        let error = await #expect(throws: AppError.self) { try await tasks.value }
        let status = error.flatMap { AccountStatus(signInError: $0) }
        let expected: AccountStatus = isAccess ? .accessExpired : .tokenRejected
        #expect(status == expected)
        #expect(setup.network.requests.count == 1)
    }

    // MARK: - The open account's sync

    @Test("An Access login after a refused sync lets the ordinary client check the profile again")
    func resumeAfterAccessLogin() async throws {
        let setup = AccountLifecycleSetup()
        defer { setup.cleanUp() }
        setup.fixture.transport.on("/api/v1/health", Answer.health())
        setup.fixture.transport.on("/api/v1/me", AccountLifecycleSetup.ordinaryProfile)
        setup.fixture.transport.on("/api/v1/sync", Answer.accessGate, AccountLifecycleSetup.syncAnswer)
        let id = setup.manager().store(signInResult()).account.id
        let session = setup.launch()
        try await setup.createTask("Unsent", in: session)
        let live = try setup.live(session)
        _ = await live.syncEngine.sync()
        try #require(await eventually { session.gate.signInAgainReason == .accessExpired })
        #expect(try await live.unsentChangeCount() == 1)

        await session.gate.signInAgain()
        try #require(session.gate.signInAgainReason == nil)
        #expect(session.account?.id == id)
        #expect(Servers.same(session.repository, live))
        await live.waitUntilIdle()
        try #require(await eventually { setup.network.requests(to: "/api/v1/sync").count == 2 })
        await live.waitUntilIdle()
        #expect(try await live.unsentChangeCount() == 0)
    }

    @Test(
        "A sync turned down for the old token goes on with the new one, and asks for no sign-in",
        arguments: ["/api/v1/sync", "/api/v1/me"])
    func renewedDuringSync(heldPath: String) async throws {
        let setup = AccountLifecycleSetup()
        defer { setup.cleanUp() }
        setup.fixture.transport.on("/api/v1/health", Answer.health())
        setup.fixture.transport.on("/api/v1/me", AccountLifecycleSetup.ordinaryProfile)
        setup.fixture.transport.on("/api/v1/sync", AccountLifecycleSetup.syncAnswer)
        let a = setup.manager().store(Servers.resultA()).account.id
        let session = setup.launch()
        try await setup.createTask("Unsent", in: session)
        let live = try setup.live(session)
        setup.network.hold(heldPath)
        let run = Task { _ = await live.syncEngine.sync() }
        try #require(await eventually { setup.network.isHolding })

        try await session.addServer(Servers.resultA(token: "ot_new-a"))
        setup.network.release(with: Answer.openTodoError(401, "unauthorized"))
        await run.value
        try #require(await eventually { setup.bearers(to: "/api/v1/sync").contains("Bearer ot_new-a") })
        await live.waitUntilIdle()

        #expect(await staysTrue { session.gate.signInAgainReason == nil })
        #expect(session.account?.id == a)
        #expect(session.account?.status == .active)
        #expect(session.enrolledAccounts.map(\.status) == [.active])
        #expect(setup.registry.stored[a]?.status == .active)
        #expect(Servers.same(session.repository, live))
        #expect(try await live.unsentChangeCount() == 0, "Sent with the new token")
        #expect(try await live.currentTask(AccountLifecycleSetup.task)?.title == "Unsent")
        // The profile check and the exchange it is for always use the same token.
        let checked = setup.network.requests.filter { ["/api/v1/me", "/api/v1/sync"].contains($0.url.path) }
        for (index, request) in checked.enumerated() where request.url.path == "/api/v1/sync" {
            let check = try #require(index > 0 ? checked[index - 1] : nil)
            #expect(check.url.path == "/api/v1/me")
            #expect(check.headers["Authorization"] == request.headers["Authorization"])
        }
    }

    @Test("A new token that is turned down as well asks for a sign-in and keeps the change")
    func newTokenRejected() async throws {
        let setup = AccountLifecycleSetup()
        defer { setup.cleanUp() }
        setup.fixture.transport.on("/api/v1/health", Answer.health())
        setup.fixture.transport.on("/api/v1/me", AccountLifecycleSetup.ordinaryProfile)
        setup.fixture.transport.on("/api/v1/sync", Answer.openTodoError(401, "unauthorized"))
        let a = setup.manager().store(Servers.resultA()).account.id
        let session = setup.launch()
        try await setup.createTask("Unsent", in: session)
        let live = try setup.live(session)
        setup.network.hold("/api/v1/sync")
        let run = Task { _ = await live.syncEngine.sync() }
        try #require(await eventually { setup.network.isHolding })

        try await session.addServer(Servers.resultA(token: "ot_new-a"))
        setup.network.release(with: Answer.openTodoError(401, "unauthorized"))
        await run.value
        #expect(await eventually { session.gate.signInAgainReason == .tokenRejected })
        #expect(session.account?.id == a)
        #expect(session.account?.status == .tokenRejected)
        await live.waitUntilIdle()
        #expect(try await live.unsentChangeCount() == 1)
        #expect(try setup.token(of: a) == "ot_new-a")
    }
}

/// A sign-in that is refused or given up, however late, takes nothing from the open account,
/// and nothing from another one with the same IDs (issue #56).
@MainActor
@Suite("Account lifecycle: a refused or cancelled sign-in keeps everything (issue #56)")
struct KeptAccountTests {
    typealias Servers = AccountSessionServersTests

    enum Ending: String, CaseIterable, Sendable {
        /// The sign-in turns out to be B's: refused.
        case serverInUse
        /// The user closed the sign-in while the server was still asked.
        case closedDuringCheck
        /// The sign-in is a third server's, with A's user ID, and the user keeps A.
        case questionCancelled
        /// The user closed the Access login.
        case accessLoginClosed

        var server: String {
            switch self {
            case .serverInUse, .closedDuringCheck: "b.example.test"
            case .questionCancelled: "c.example.test"
            case .accessLoginClosed: liveHost
            }
        }

        var reason: AccountStatus { self == .accessLoginClosed ? .accessExpired : .tokenRejected }
    }

    /// Everything that belongs to A, and what B has on record.
    struct Kept: Equatable {
        var open: AccountID?
        var stored: [AccountID]
        var current: AccountID?
        var format: AccountListFormat
        var pendingSignOuts: Int
        var tokens: [String?]
        var access: [String?]
        var folders: [Bool]
        var unsent: Int
        var titles: [String?]
        var quickAdd: String?
        var quickEntry: String?
        var unsavedEdits: Int?
        var widgetSaves: Set<CommandID>?
        var isRetired: Bool
    }

    private func kept(of a: AccountID, and b: AccountID, in session: AccountSession, _ setup: AccountLifecycleSetup)
        async throws -> Kept
    {
        let live = try setup.live(session)
        let list = setup.registry.stored
        return Kept(
            open: session.account?.id, stored: list.accounts.map(\.id), current: list.currentID, format: list.format,
            pendingSignOuts: list.pendingSignOuts.count, tokens: [try setup.token(of: a), try setup.token(of: b)],
            access: [try setup.access(of: a), try setup.access(of: b)],
            folders: [setup.folderExists(a), setup.folderExists(b)], unsent: try await live.unsentChangeCount(),
            titles: [
                try await live.currentTask(AccountLifecycleSetup.task)?.title,
                try await live.currentTask("typed-meanwhile")?.title,
            ],
            quickAdd: session.quickAddDraftStore?.load()?.title,
            quickEntry: session.quickEntryDraftStore?.load()?.title,
            unsavedEdits: session.taskEditDrafts?.unsavedEditCount,
            widgetSaves: setup.container.queuedCommandIDs(for: a.rawValue),
            isRetired: setup.container.isRetired(a.rawValue))
    }

    @Test(
        "A late refused or cancelled sign-in keeps the account open with its work, although the IDs are the same",
        arguments: Ending.allCases)
    func keepsEverything(ending: Ending) async throws {
        let setup = AccountLifecycleSetup()
        defer { setup.cleanUp() }
        setup.fixture.transport.on("/api/v1/health", Answer.health())
        setup.fixture.transport.on("/api/v1/me", Answer.me(id: "user-1"))
        let stuck = StuckPresenter()
        let a = setup.manager().store(signInResult(token: "ot_token-a")).account.id
        let session = setup.launch(presenter: ending == .accessLoginClosed ? stuck : nil)
        try await setup.createTask("Alpha", in: session)
        let b = try await setup.addB(to: session)
        try await setup.createTask("Beta", in: session)
        try await session.switchServer(to: a)
        await session.waitUntilOpened()
        let live = try setup.live(session)

        // The sign-in is on its way.
        session.gate.markNeedsSignIn(ending.reason)
        var flow: SignInModel?
        let login: Task<Void, Never>
        if ending == .accessLoginClosed {
            login = Task { await session.gate.signInAgain() }
            await stuck.waitUntilWaiting()
        } else {
            await session.gate.signInAgain()
            let model = try #require(session.gate.signIn)
            flow = model
            model.serverText = ending.server
            await model.submitServer()
            model.apiToken = "ot_late"
            setup.network.hold("/api/v1/me")
            login = Task { await model.submitAPIToken() }
            try #require(await eventually { setup.network.isHolding })
        }

        // The user goes on working in A meanwhile.
        try await live.create(
            TaskDraft(title: "Typed meanwhile"), taskID: "typed-meanwhile", commandID: "second", at: testNow)
        let detail = try await setup.leaveDrafts("Alpha", in: session)
        defer { detail.cancel() }
        try setup.saveFromWidget("widget-save", for: a)
        let before = try await kept(of: a, and: b, in: session, setup)
        try #require(
            before
                == Kept(
                    open: a, stored: [a, b], current: a, format: .multiple, pendingSignOuts: 0,
                    tokens: ["ot_token-a", "ot_token-b"], access: [accessJWT(exp: 1_765_086_400), nil],
                    folders: [true, true], unsent: 2, titles: ["Alpha", "Typed meanwhile"], quickAdd: "Alpha add",
                    quickEntry: "Alpha entry", unsavedEdits: 1, widgetSaves: ["widget-save"], isRetired: false))

        switch ending {
        case .serverInUse:
            setup.network.release(with: Answer.me(id: "user-1"))
            await login.value
            flow?.finish()
            #expect(session.gate.replacementRefused)
            #expect(session.serverChangeFailure == .serverInUse(b))
        case .closedDuringCheck:
            session.gate.cancelSignInAgain()
            setup.network.release(with: Answer.me(id: "user-1"))
            await login.value
            flow?.finish()
        case .questionCancelled:
            setup.network.release(with: Answer.me(id: "user-1"))
            await login.value
            flow?.finish()
            try #require(await eventually { session.gate.accountSwitchRequest != nil })
            session.gate.cancelAccountSwitch()
        case .accessLoginClosed:
            stuck.end()
            await login.value
        }
        // An answer to a question that is gone.
        session.gate.confirmAccountSwitch()

        #expect(await staysTrue { !session.isInTransition && session.gate.accountSwitchRequest == nil })
        #expect(session.gate.signIn == nil)
        #expect(session.gate.signInAgainReason == ending.reason.signInAgainReason, "Still asks to sign in again")
        #expect(Servers.same(session.repository, live), "The same repository stayed open")
        #expect(try await kept(of: a, and: b, in: session, setup) == before)
        #expect(setup.fixture.presenter.calls.isEmpty, "Nobody's login data was discarded")
        #expect(!setup.network.requests.contains { $0.headers["Authorization"] == "Bearer ot_token-a" })

        // The next launch finds the same, for both servers.
        let next = setup.launch()
        #expect(try await kept(of: a, and: b, in: next, setup) == before)
        _ = try setup.manager().select(b)
        let second = setup.launch()
        #expect(second.account?.id == b)
        #expect(try await setup.live(second).currentTask(AccountLifecycleSetup.task)?.title == "Beta")
        #expect(try await setup.live(second).unsentChangeCount() == 1)
        #expect(second.quickAddDraftStore?.load() == nil)
        #expect(second.taskEditDrafts?.unsavedEditCount == 0)
    }

    /// A, stored without a user ID, asks whether the sign-in of "user-1" replaces it, with
    /// one unsent change and one widget save.
    private func askWhileUnidentified(
        _ setup: AccountLifecycleSetup, learned: @escaping @Sendable () -> String?
    ) async throws -> (session: AccountSession, account: AccountID) {
        let a = setup.manager().store(Servers.resultA(userID: nil)).account.id
        let session = setup.launch(learned: learned)
        try await setup.createTask("Alpha", in: session)
        try setup.saveFromWidget("widget-save", for: a)
        session.gate.markNeedsSignIn(.tokenRejected)
        await session.gate.signInAgain()
        let flow = try #require(session.gate.signIn)
        flow.onFinish?(Servers.resultA(token: "ot_new-a"))
        try #require(await eventually { session.gate.accountSwitchRequest != nil })
        #expect(session.gate.accountSwitchRequest?.identityIsUnconfirmed == true)
        return (session, a)
    }

    @Test("Confirming a sign-in that turned out to be the account's own renews it, and does not retire it")
    func learnedOwnIdentity() async throws {
        let setup = AccountLifecycleSetup()
        defer { setup.cleanUp() }
        let learned = Mutex<String?>(nil)
        let (session, a) = try await askWhileUnidentified(setup, learned: { learned.withLock { $0 } })
        let live = try setup.live(session)

        learned.withLock { $0 = "user-1" }
        session.gate.confirmAccountSwitch()
        #expect(session.gate.accountSwitchRequest == nil)
        #expect(session.gate.signIn == nil)
        #expect(session.gate.signInAgainReason == nil)
        #expect(await staysTrue { !session.isInTransition })
        #expect(session.account?.id == a)
        #expect(session.account?.account.userID == "user-1")
        #expect(Servers.same(session.repository, live))
        #expect(try setup.token(of: a) == "ot_new-a")
        #expect(try await live.unsentChangeCount() == 1)
        #expect(!setup.container.isRetired(a.rawValue), "The widgets can still save for it")
        #expect(setup.container.queuedCommandIDs(for: a.rawValue) == ["widget-save"])
        try setup.saveFromWidget("next-save", for: a)
    }

    @Test("Confirming a sign-in that turned out to be another user's replaces the account")
    func learnedOtherIdentity() async throws {
        let setup = AccountLifecycleSetup()
        defer { setup.cleanUp() }
        let learned = Mutex<String?>(nil)
        let (session, a) = try await askWhileUnidentified(setup, learned: { learned.withLock { $0 } })

        learned.withLock { $0 = "user-2" }
        session.gate.confirmAccountSwitch()
        try #require(await eventually { !session.isInTransition && session.account != nil })
        let new = try #require(session.account?.id)
        #expect(new != a)
        #expect(setup.registry.stored.accounts.map(\.id) == [new])
        #expect(try setup.fixture.credentials.accountsWithCredentials() == [new])
        #expect(!setup.folderExists(a))
        #expect(setup.container.isRetired(a.rawValue))
        #expect(!setup.container.isRetired(new.rawValue))
        #expect(try await setup.live(session).unsentChangeCount() == 0)
    }
}

/// Removing the last account leaves the device as before the first sign-in, whatever still
/// arrives for it (issue #56).
@MainActor
@Suite("Account lifecycle: the last account is removed (issue #56)")
struct LastAccountRemovalTests {
    typealias Servers = AccountSessionServersTests

    @Test("Signing out of both servers leaves nothing on the device, and the same user's next sign-in starts empty")
    func everythingGoes() async throws {
        let setup = AccountLifecycleSetup()
        defer { setup.cleanUp() }
        let a = setup.manager().store(Servers.resultA()).account.id
        let session = setup.launch()
        try await setup.createTask("Alpha", in: session)
        let onA = try await setup.leaveDrafts("Alpha", in: session)
        defer { onA.cancel() }
        let b = try await setup.addB(to: session)
        try await setup.createTask("Beta", in: session)
        let onB = try await setup.leaveDrafts("Beta", in: session)
        defer { onB.cancel() }
        try setup.saveFromWidget("save-b", for: b)

        try await setup.signOut(session, unsent: 1)
        #expect(session.enrolledAccounts.map(\.id) == [a])
        #expect(!setup.folderExists(b))
        try await session.switchServer(to: a)
        await session.waitUntilOpened()
        #expect(session.quickAddDraftStore?.load()?.title == "Alpha add")
        #expect(try await setup.live(session).currentTask(AccountLifecycleSetup.task)?.title == "Alpha")
        let late = try setup.saveFromWidget("save-a", for: a)

        // The last one.
        let drafts = try #require(session.quickAddDraftStore)
        try await setup.signOut(session, unsent: 1)
        #expect(session.repository == nil)
        #expect(session.dataFolder == nil)
        #expect(session.gate.account == nil)
        #expect(session.gate.signIn != nil, "The first sign-in shows again")
        #expect(session.gate.signInAgainReason == nil)
        #expect(session.enrolledAccounts.isEmpty)
        #expect(!session.canAddServer)
        #expect(session.storageNotice == nil)
        #expect(drafts.isClosed)
        #expect(setup.registry.stored == AccountList(), "In the format every build reads")
        #expect(setup.fixture.credentials.itemCount == 0)
        #expect(!setup.folderExists(a))
        #expect(setup.fixture.presenter.calls == [.discard(Servers.serverB), .discard(liveServer)])
        for account in [a, b] {
            #expect(setup.container.isRetired(account.rawValue))
            #expect(setup.container.queuedCommandIDs(for: account.rawValue) == [])
        }
        #expect(throws: SharedContainerError.accountSignedOut) { try setup.container.enqueue(late) }

        let next = setup.launch()
        #expect(next.account == nil)
        #expect(next.repository == nil)
        #expect(next.enrolledAccounts.isEmpty)
        let flow = try #require(next.gate.signIn)
        flow.onFinish?(Servers.resultA(token: "ot_again"))
        await next.waitUntilOpened()
        let again = try #require(next.account?.id)
        #expect(again != a && again != b)
        #expect(!setup.container.isRetired(again.rawValue))
        #expect(setup.registry.stored.accounts.map(\.id) == [again])
        #expect(try setup.token(of: again) == "ot_again")
        #expect(try await setup.live(next).currentTask(AccountLifecycleSetup.task) == nil)
        #expect(try await setup.live(next).unsentChangeCount() == 0)
        #expect(next.quickAddDraftStore?.load() == nil)
        #expect(next.quickEntryDraftStore?.load() == nil)
        #expect(next.taskEditDrafts?.unsavedEditCount == 0)
        #expect(next.canAddServer)
        #expect(setup.network.requests.isEmpty)
    }

    enum LateSync: String, CaseIterable, Sendable {
        case applied
        case rejected
    }

    @Test(
        "A sync answered after the last account was removed changes nothing for the next sign-in",
        arguments: LateSync.allCases)
    func lateSync(answer: LateSync) async throws {
        let setup = AccountLifecycleSetup()
        defer { setup.cleanUp() }
        setup.fixture.transport.on("/api/v1/health", Answer.health())
        setup.fixture.transport.on("/api/v1/me", AccountLifecycleSetup.ordinaryProfile)
        let a = setup.manager().store(Servers.resultA()).account.id
        let session = setup.launch()
        try await setup.createTask("Alpha", in: session)
        let old = try setup.live(session)
        setup.network.hold("/api/v1/sync")
        let run = Task { _ = await old.syncEngine.sync() }
        try #require(await eventually { setup.network.isHolding })

        try await setup.signOut(session, unsent: 1)
        #expect(setup.fixture.credentials.itemCount == 0)
        #expect(!setup.folderExists(a))
        let flow = try #require(session.gate.signIn)
        flow.onFinish?(Servers.resultA(token: "ot_again"))
        await session.waitUntilOpened()
        let again = try #require(session.account?.id)
        try #require(again != a)
        let sent = setup.network.requests.count

        switch answer {
        case .applied: setup.network.release(with: AccountLifecycleSetup.syncAnswer)
        case .rejected: setup.network.release(with: Answer.openTodoError(401, "unauthorized"))
        }
        await run.value
        #expect(await staysTrue { session.gate.signInAgainReason == nil })
        #expect(session.account?.id == again)
        #expect(session.account?.status == .active)
        #expect(setup.registry.stored.accounts.map(\.id) == [again])
        #expect(setup.registry.stored.pendingSignOuts.isEmpty)
        #expect(try setup.fixture.credentials.accountsWithCredentials() == [again])
        #expect(try setup.token(of: again) == "ot_again")
        #expect(!setup.folderExists(a), "The late answer does not bring the folder back")
        #expect(try await setup.live(session).currentTask(AccountLifecycleSetup.task) == nil)
        #expect(try await setup.live(session).unsentChangeCount() == 0)
        #expect(setup.network.requests.count == sent, "The removed account sends nothing any more")
    }

    @Test("An Access login that ends after the last account was removed leaves the next sign-in alone")
    func lateAccessLogin() async throws {
        let setup = AccountLifecycleSetup()
        defer { setup.cleanUp() }
        let presenter = StuckPresenter(endsWith: .token(Secret(accessJWT(exp: 1_765_200_000))))
        let a = setup.manager().store(signInResult(token: "ot_token-a")).account.id
        let session = setup.launch(presenter: presenter)
        session.gate.markNeedsSignIn(.accessExpired)
        let login = Task { await session.gate.signInAgain() }
        await presenter.waitUntilWaiting()

        try await setup.signOut(session, unsent: 0)
        let flow = try #require(session.gate.signIn)
        flow.onFinish?(signInResult(token: "ot_again"))
        let again = try #require(session.account?.id)
        try #require(again != a)
        presenter.end()
        await login.value

        #expect(session.account?.id == again)
        #expect(session.account?.status == .active)
        #expect(session.gate.signInAgainReason == nil)
        #expect(session.gate.signInAgainError == nil)
        #expect(!session.gate.isSigningInAgain)
        #expect(try setup.fixture.credentials.accountsWithCredentials() == [again])
        #expect(try setup.token(of: again) == "ot_again")
        #expect(try setup.access(of: again) == accessJWT(exp: 1_765_086_400), "Not the late login's")
        #expect(setup.network.requests.isEmpty)
    }
}
