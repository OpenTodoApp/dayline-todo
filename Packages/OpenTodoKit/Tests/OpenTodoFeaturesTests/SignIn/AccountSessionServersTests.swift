import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoExtensionBridge
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// Issue #54: several servers' accounts in the ordinary session, one of them open at a time.
/// Accounts, servers and files are invented.
@MainActor
@Suite("Account session: several servers (issue #54)")
struct AccountSessionServersTests {
    static let serverB = try! ServerAddress(parsing: "b.example.test")

    /// Who opened, in which order, and what they closed.
    @MainActor
    final class Log {
        var opened: [AccountID] = []
        var repositories: [AccountID: FixtureRepository] = [:]
        var events: [String] = []
    }

    let fixture = AccountFixture()
    let registry = FlakyRegistry()
    let log = Log()

    func manager() -> AccountManager {
        AccountManager(
            registry: registry, credentials: fixture.credentials, presenter: fixture.presenter,
            transport: fixture.transport, environment: testEnvironment, dataDirectory: fixture.directory,
            allowsMultipleAccounts: true)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: fixture.directory) }

    func service() -> LiveSignInService {
        LiveSignInService(transport: fixture.transport, presenter: fixture.presenter, environment: testEnvironment)
    }

    /// A launch whose repositories are fixtures.
    func launch(exposure: AccountContentExposure = .allowed) -> AccountSession {
        let log = log
        return AccountSession(
            manager: manager(), signInService: service(), transport: PausableTransport(fixture.transport),
            contentExposure: exposure
        ) { account, _, _ in
            let repository = FixtureRepository(projects: [], tasks: [])
            log.opened.append(account.id)
            log.repositories[account.id] = repository
            log.events.append("open \(account.account.server.signInText)")
            return OpenedRepository(
                repository: repository,
                close: { await MainActor.run { log.events.append("closed \(account.account.server.signInText)") } })
        }
    }

    /// A launch on the accounts' own SQLite stores, which sync only when a test asks.
    func launchOnDisk(using storage: AccountManager? = nil) -> AccountSession {
        AccountSession(
            manager: storage ?? manager(), signInService: service(), transport: PausableTransport(fixture.transport)
        ) { account, client, url in
            let user = account.account.userID
            return OpenedRepository(
                repository: try LiveRepository.open(
                    databaseAt: try #require(url), client: client.requiringOrdinaryAccount(userID: user),
                    options: LiveRepository.Options(autoSync: false), userID: user.map { UserID($0) }))
        }
    }

    static func resultA(token: String = "ot_token-a", userID: String? = "user-1") -> SignInResult {
        signInResult(token: token, access: nil, userID: userID)
    }

    /// The same user ID as on A: only the server tells the two apart.
    static func resultB(token: String = "ot_token-b", userID: String? = "user-1") -> SignInResult {
        signInResult(token: token, access: nil, userID: userID, server: serverB)
    }

    func token(of account: AccountID) throws -> String? {
        try fixture.credentials.credential(.openTodoToken, for: account)?.value
    }

    /// A session with A and B stored, and B open.
    func two(exposure: AccountContentExposure = .allowed) async throws -> (
        session: AccountSession, a: AccountID, b: AccountID
    ) {
        _ = manager().store(Self.resultA())
        let session = launch(exposure: exposure)
        let a = try #require(session.account?.id)
        try await session.addServer(Self.resultB())
        await session.waitUntilOpened()
        let b = try #require(session.account?.id)
        try #require(a != b)
        return (session, a, b)
    }

    static func same(_ first: (any Repository)?, _ second: (any Repository)?) -> Bool {
        first.map { ObjectIdentifier($0 as AnyObject) } == second.map { ObjectIdentifier($0 as AnyObject) }
    }

    func unsent(_ session: AccountSession) async throws -> Int {
        try await #require(session.repository as? LiveRepository).unsentChangeCount()
    }

    // MARK: - One account

    @Test("A single account launches as before: open at once, the old file format, nothing written")
    func singleAccount() throws {
        defer { cleanUp() }
        let stored = manager().store(Self.resultA()).account
        let saves = registry.saveCount
        let session = launch()
        #expect(session.account == stored)
        #expect(session.enrolledAccounts == [stored])
        #expect(session.repository != nil)
        #expect(!session.isOpeningDatabase)
        #expect(session.canAddServer)
        #expect(registry.stored.format == .single)
        #expect(registry.saveCount == saves)
    }

    @Test("A session that keeps one account per device offers no server and refuses both changes")
    func disabled() async throws {
        defer { cleanUp() }
        let session = AccountSession(
            manager: fixture.manager(), signInService: service(), transport: PausableTransport(fixture.transport)
        ) { _, _, _ in OpenedRepository(repository: FixtureRepository(projects: [], tasks: [])) }
        session.gate.onSignedIn?(Self.resultA())
        let a = try #require(session.account?.id)
        #expect(!session.canAddServer)
        await #expect(throws: ServerChangeError.unavailable) { try await session.addServer(Self.resultB()) }
        await #expect(throws: ServerChangeError.unavailable) { try await session.switchServer(to: .generate()) }
        #expect(session.account?.id == a)
        #expect(session.enrolledAccounts.map(\.id) == [a])
    }

    // MARK: - Adding and switching

    @Test("Adding a server closes the open account without signing it out, and opens the new one, also next launch")
    func add() async throws {
        defer { cleanUp() }
        let a = manager().store(Self.resultA()).account
        let session = launch()
        let first = session.repository
        let draft = try #require(session.quickAddDraftStore)
        draft.save(QuickAddDraft(context: .inbox, title: "Draft on A"))
        var named: [AccountID?] = []
        var reported: [Bool] = []
        session.onRepositoryChange = { [weak session] repository in
            reported.append(repository != nil)
            named.append(session?.account?.id)
            // Without an account here, what follows it would take this for a sign-out.
            #expect(session?.gate.account != nil)
        }

        try await session.addServer(Self.resultB())
        await session.waitUntilOpened()
        let b = try #require(session.account)
        #expect(b.id != a.id)
        #expect(session.gate.account == b.account)
        #expect(session.enrolledAccounts.map(\.id) == [a.id, b.id])
        #expect(reported == [false, true])
        #expect(named == [a.id, b.id])
        #expect(!Self.same(first, session.repository))
        #expect(draft.isClosed)
        #expect(session.quickAddDraftStore?.load() == nil)
        #expect(try token(of: a.id) == "ot_token-a")
        #expect(try token(of: b.id) == "ot_token-b")
        #expect(registry.stored.format == .multiple)
        #expect(log.events == ["open \(liveHost)", "closed \(liveHost)", "open b.example.test"])

        try await session.switchServer(to: a.id)
        await session.waitUntilOpened()
        #expect(session.quickAddDraftStore?.load()?.title == "Draft on A")
        try await session.switchServer(to: b.id)

        let next = launch()
        #expect(next.account?.id == b.id)
        #expect(next.enrolledAccounts.map(\.id) == [a.id, b.id])
        #expect(fixture.presenter.calls.isEmpty, "Nobody's login data was discarded")
    }

    @Test("Switching to the open account or to one that is not stored changes nothing")
    func pointlessSwitch() async throws {
        defer { cleanUp() }
        let (session, _, b) = try await two()
        let repository = session.repository
        try await session.switchServer(to: b)
        await #expect(throws: ServerChangeError.unknownServer) { try await session.switchServer(to: .generate()) }
        #expect(Self.same(session.repository, repository))
        #expect(!session.isChangingServer)
        #expect(session.canAddServer)
    }

    @Test("Identical user, task and command IDs stay apart, with their unsent changes, across switches and a relaunch")
    func collidingIDs() async throws {
        defer { cleanUp() }
        let task: TaskID = "same-task"
        let command: CommandID = "same-command"
        func create(_ title: String, in session: AccountSession) async throws {
            try await #require(session.repository as? LiveRepository).create(
                TaskDraft(title: title), taskID: task, commandID: command, at: testNow)
        }
        func title(in session: AccountSession) async throws -> String? {
            try await #require(session.repository).currentTask(task)?.title
        }
        let a = manager().store(Self.resultA()).account.id
        let session = launchOnDisk()
        try await create("Alpha", in: session)
        let stale = try #require(session.repository as? LiveRepository)

        try await session.addServer(Self.resultB())
        await session.waitUntilOpened()
        let b = try #require(session.account?.id)
        #expect(try await title(in: session) == nil)
        try await create("Beta", in: session)

        // A window that still holds A's repository writes into A, and sends nothing.
        try await stale.create(TaskDraft(title: "Late"), taskID: "late", commandID: "late", at: testNow)
        _ = await stale.syncEngine.sync()
        #expect(fixture.transport.requests.isEmpty)
        #expect(try await unsent(session) == 1)

        try await session.switchServer(to: a)
        await session.waitUntilOpened()
        #expect(try await title(in: session) == "Alpha")
        #expect(try await unsent(session) == 2)

        let next = launchOnDisk()
        #expect(next.account?.id == a)
        #expect(try await title(in: next) == "Alpha")
        #expect(try await unsent(next) == 2)
        try await next.switchServer(to: b)
        await next.waitUntilOpened()
        #expect(try await title(in: next) == "Beta")
        #expect(try await unsent(next) == 1)
    }

    @Test("A database that is still opening when another account is picked never becomes that account's")
    func staleOpen() async throws {
        defer { cleanUp() }
        let setup = manager()
        let a = setup.store(Self.resultA()).account.id
        let b = setup.store(Self.resultB()).account.id
        _ = try setup.select(a)
        let databases = OpeningInBackgroundTests.Databases()
        let session = AccountSession.openingInBackground(
            manager: manager(), signInService: service(), transport: PausableTransport(fixture.transport)
        ) { _, _, url in try await databases.open(url) }
        #expect(await eventually { databases.attempts.count == 1 })

        try await session.switchServer(to: b)
        #expect(session.account?.id == b)
        #expect(session.isOpeningDatabase, "Neither empty nor signed out")
        #expect(session.isAccountDataPending)
        #expect(await staysTrue { databases.attempts.count == 1 }, "One database at a time")

        let late = FixtureRepository(projects: [], tasks: [])
        try databases.finish(0, with: .success(OpenedRepository(repository: late)))
        #expect(await eventually { databases.attempts.count == 2 })
        #expect(session.repository == nil)
        #expect(databases.attempts.last == manager().databaseURL(for: b))
        let own = FixtureRepository(projects: [], tasks: [])
        try databases.finish(1, with: .success(OpenedRepository(repository: own)))
        await session.waitUntilOpened()
        #expect(Self.same(session.repository, own))
    }

    // MARK: - Credentials

    @Test("A server that needs a sign-in asks for its own; the next one works, and a new token connects it again")
    func expired() async throws {
        defer { cleanUp() }
        let (session, a, b) = try await two()
        try await session.switchServer(to: a)
        await session.waitUntilOpened()
        let repository = try #require(log.repositories[a])
        await repository.setFailure(.failingSync(.expired))
        try await repository.create(TaskDraft(title: "Unsent on A"))
        #expect(await eventually { session.gate.signInAgainReason == .tokenRejected })
        #expect(session.enrolledAccounts.first { $0.id == a }?.status == .tokenRejected)

        try await session.switchServer(to: b)
        #expect(session.gate.signInAgainReason == nil)
        #expect(session.account?.status == .active)
        try await session.switchServer(to: a)
        #expect(session.gate.signInAgainReason == .tokenRejected)
        try await session.switchServer(to: b)

        try await session.addServer(Self.resultA(token: "ot_new-a"))
        await session.waitUntilOpened()
        #expect(session.account?.id == a, "The same account, with its data")
        #expect(session.account?.status == .active)
        #expect(session.gate.signInAgainReason == nil)
        #expect(session.enrolledAccounts.map(\.id) == [a, b])
        #expect(try token(of: a) == "ot_new-a")
        #expect(try token(of: b) == "ot_token-b")
    }

    @Test("A new token for the open account keeps its repository")
    func renewOpen() async throws {
        defer { cleanUp() }
        let (session, _, b) = try await two()
        let repository = session.repository
        try await session.addServer(Self.resultB(token: "ot_new-b"))
        #expect(session.account?.id == b)
        #expect(Self.same(session.repository, repository))
        #expect(try token(of: b) == "ot_new-b")
    }

    @Test("A second user of a stored server, or a sign-in that names nobody, is refused before anything closes")
    func identity() async throws {
        defer { cleanUp() }
        let (session, a, b) = try await two()
        let repository = session.repository
        let items = fixture.credentials.itemCount
        await #expect(throws: ServerChangeError.serverInUse(a)) {
            try await session.addServer(Self.resultA(userID: "user-2"))
        }
        await #expect(throws: ServerChangeError.unconfirmedIdentity) {
            try await session.addServer(Self.resultA(userID: nil))
        }
        let elsewhere = try ServerAddress(parsing: "c.example.test")
        await #expect(throws: ServerChangeError.unconfirmedIdentity) {
            try await session.addServer(signInResult(access: nil, userID: nil, server: elsewhere))
        }
        #expect(session.account?.id == b)
        #expect(Self.same(session.repository, repository))
        #expect(session.enrolledAccounts.map(\.id) == [a, b])
        #expect(fixture.credentials.itemCount == items)
    }

    // MARK: - Failures

    @Test("An account list that cannot be written keeps the open account, and nothing of the new one")
    func registryFails() async throws {
        defer { cleanUp() }
        let (session, a, b) = try await two()
        let repository = session.repository
        let items = fixture.credentials.itemCount
        registry.failSave(true)
        let elsewhere = signInResult(
            access: nil, userID: "user-9", server: try ServerAddress(parsing: "c.example.test"))
        await #expect(throws: ServerChangeError.notStored(.registry)) { try await session.addServer(elsewhere) }
        await #expect(throws: ServerChangeError.notStored(.registry)) { try await session.switchServer(to: a) }
        await #expect(throws: ServerChangeError.notStored(.registry)) {
            try await session.addServer(Self.resultA(token: "ot_new-a"))
        }
        #expect(session.account?.id == b)
        #expect(Self.same(session.repository, repository))
        #expect(session.storageProblem == nil)
        #expect(session.enrolledAccounts.map(\.id) == [a, b])
        #expect(fixture.credentials.itemCount == items)
        #expect(try token(of: a) == "ot_token-a", "The old token is back")

        registry.failSave(false)
        #expect(launch().account?.id == b)
        try await session.switchServer(to: a)
        #expect(session.account?.id == a)
    }

    @Test("A Keychain that refuses keeps the open account")
    func keychainFails() async throws {
        defer { cleanUp() }
        let a = manager().store(Self.resultA()).account
        let session = launch()
        fixture.credentials.setFailure(.keychain(status: -25308))
        await #expect(throws: ServerChangeError.notStored(.credentials(.keychain(status: -25308)))) {
            try await session.addServer(Self.resultB())
        }
        fixture.credentials.setFailure(nil)
        #expect(session.account == a)
        #expect(session.repository != nil)
        #expect(session.enrolledAccounts == [a])
        #expect(try fixture.credentials.accountsWithCredentials() == [a.id])
    }

    @Test("Text that would be lost keeps the account open")
    func unsavedText() async throws {
        defer { cleanUp() }
        // A restricted session's drafts are in memory only.
        let (session, a, b) = try await two(exposure: .restricted)
        let draft = try #require(session.quickAddDraftStore)
        draft.save(QuickAddDraft(context: .inbox, title: "Only in memory"))
        await #expect(throws: ServerChangeError.unsavedEdits) { try await session.switchServer(to: a) }
        #expect(session.account?.id == b)
        #expect(draft.load()?.title == "Only in memory")
        draft.save(nil)

        session.prepareForServerChange = { false }
        await #expect(throws: ServerChangeError.unsavedEdits) { try await session.switchServer(to: a) }
        #expect(session.account?.id == b)
        // The app writes what only it holds while the account's stores are still open.
        session.prepareForServerChange = { !draft.isClosed }
        try await session.switchServer(to: a)
        #expect(session.account?.id == a)
    }

    @Test("What the extensions saved for the open account is taken in before another one opens")
    func extensionSaves() async throws {
        defer { cleanUp() }
        let (session, a, b) = try await two()
        let container = SharedContainer(url: fixture.directory.appendingPathComponent("Shared", isDirectory: true))
        session.extensionContainer = container
        let command = ExtensionCommand(
            accountID: b.rawValue, action: .complete("t1"), issuedAt: testNow, source: .widget)
        try container.enqueue(command)
        await #expect(throws: ServerChangeError.extensionSavesWaiting) { try await session.switchServer(to: a) }
        #expect(session.account?.id == b)
        #expect(container.queuedCommandIDs(for: b.rawValue) == [command.id])

        container.removeCommand(ifMatching: command)
        try await session.switchServer(to: a)
        #expect(session.account?.id == a)
        #expect(!container.isRetired(b.rawValue), "Not signed out")
    }

    // MARK: - Sign-out

    @Test("Sign-out removes the open account only and opens no other; the user picks one, also after a relaunch")
    func signOut() async throws {
        defer { cleanUp() }
        let (session, a, b) = try await two()
        session.gate.requestSignOut(unsentChangeCount: 0)
        session.gate.confirmSignOut()
        #expect(session.account == nil)
        #expect(session.gate.signIn != nil)
        #expect(session.enrolledAccounts.map(\.id) == [a])
        #expect(await eventually { !session.isInTransition })
        #expect(session.account == nil)
        #expect(try token(of: b) == nil)
        #expect(try token(of: a) == "ot_token-a")
        #expect(fixture.presenter.calls == [.discard(Self.serverB)])

        let next = launch()
        #expect(next.account == nil)
        #expect(next.enrolledAccounts.map(\.id) == [a])
        try await next.switchServer(to: a)
        await next.waitUntilOpened()
        #expect(next.gate.account?.server == liveServer)
        #expect(next.gate.signIn == nil)
        #expect(next.repository != nil)
        #expect(launch().account?.id == a)
    }

    @Test("A switch right after a sign-out waits for the deletion and keeps the account it opens")
    func switchDuringSignOut() async throws {
        defer { cleanUp() }
        let (session, a, b) = try await two()
        session.gate.requestSignOut(unsentChangeCount: 0)
        session.gate.confirmSignOut()
        #expect(session.isInTransition)
        try await session.switchServer(to: a)
        await session.waitUntilOpened()
        #expect(session.account?.id == a)
        #expect(session.repository != nil)
        #expect(try fixture.credentials.accountsWithCredentials() == [a])
        #expect(registry.stored.pendingSignOuts.isEmpty)
        #expect(!registry.stored.accounts.contains { $0.id == b })
    }

    @Test("A sign-out question asked before a switch never signs the next account out")
    func staleQuestion() async throws {
        defer { cleanUp() }
        let (session, a, b) = try await two()
        session.gate.requestSignOut(unsentChangeCount: 0)
        try await session.switchServer(to: a)
        session.gate.confirmSignOut()
        #expect(session.account?.id == a)
        #expect(session.enrolledAccounts.map(\.id) == [a, b])
    }

    @Test("A switch while a confirmed sign-out counts again keeps both accounts signed in")
    func switchDuringRecount() async throws {
        defer { cleanUp() }
        let (session, a, b) = try await two()
        let held = SignOutRecountTests.HeldCount()
        session.gate.requestSignOut(unsentChangeCount: 0)
        let asked = try #require(session.gate.signOutRequest)
        session.gate.unsentChangeCount = { await held.count() }
        let confirming = Task { await session.gate.recountAndConfirmSignOut(asked) }
        try #require(await eventually { held.isWaiting })
        try await session.switchServer(to: a)
        await session.waitUntilOpened()
        held.resume()
        await confirming.value
        // A Settings window that still shows the question can't sign the next account out either.
        #expect(await session.gate.recountAndSignOut(confirming: asked) == nil)
        #expect(session.account?.id == a)
        #expect(session.enrolledAccounts.map(\.id) == [a, b])
        #expect(try token(of: a) == "ot_token-a")
        #expect(try token(of: b) == "ot_token-b")
    }

    @Test("A Settings confirmation without extension saves still belongs to the account that was counted")
    func staleRestrictedQuestion() async throws {
        defer { cleanUp() }
        let (session, a, b) = try await two(exposure: .restricted)
        let old = session.gate.signOutQuestion(unsentChangeCount: 0)
        #expect(old.extensionSaves == nil)
        try await session.switchServer(to: a)
        await session.waitUntilOpened()
        session.gate.signOut(confirming: old)
        #expect(session.account?.id == a)
        #expect(session.enrolledAccounts.map(\.id) == [a, b])
        #expect(try token(of: a) == "ot_token-a")
    }

    @Test("A cancelled renewal cannot complete after another server opens")
    func staleRenewal() async throws {
        defer { cleanUp() }
        let (session, a, b) = try await two()
        session.gate.markNeedsSignIn(.tokenRejected)
        await session.gate.signInAgain()
        let old = try #require(session.gate.signIn)
        session.gate.cancelSignInAgain()
        try await session.switchServer(to: a)
        await session.waitUntilOpened()
        old.onFinish?(Self.resultA(token: "ot_late"))
        #expect(session.account?.id == a)
        #expect(session.enrolledAccounts.map(\.id) == [a, b])
        #expect(try token(of: a) == "ot_token-a")
    }

    @Test("Renewal on another enrolled server cannot discard this account’s offline work",
        arguments: ["user-2", "user-1", nil] as [String?])
    func refusedReplacement(user: String?) async throws {
        defer { cleanUp() }
        let a = manager().store(Self.resultA()).account.id
        let session = launchOnDisk()
        try await session.addServer(Self.resultB())
        await session.waitUntilOpened()
        let b = try #require(session.account?.id)
        try await session.switchServer(to: a)
        await session.waitUntilOpened()
        let live = try #require(session.repository as? LiveRepository)
        try await live.create(TaskDraft(title: "Only on A"), taskID: "one", commandID: "first", at: testNow)
        session.gate.markNeedsSignIn(.tokenRejected)
        await session.gate.signInAgain()
        let flow = try #require(session.gate.signIn)
        flow.onFinish?(Self.resultB(token: "ot_rejected", userID: user))
        #expect(session.gate.replacementRefused)
        #expect(session.gate.accountSwitchRequest == nil)
        #expect(session.gate.signIn == nil)
        #expect(session.gate.signInAgainReason == .tokenRejected)
        #expect(session.serverChangeFailure == (user == nil ? .unconfirmedIdentity : .serverInUse(b)))
        #expect(session.account?.id == a)
        #expect(session.enrolledAccounts.map(\.id) == [a, b])
        #expect(try token(of: a) == "ot_token-a")
        #expect(try token(of: b) == "ot_token-b")
        #expect(try await unsent(session) == 1)
        #expect(try await live.currentTask("one")?.title == "Only on A")
    }

    @Test("A replacement that becomes invalid while the question is open stops before retirement")
    func recheckReplacement() async throws {
        defer { cleanUp() }
        let (session, a, b) = try await two()
        session.gate.markNeedsSignIn(.tokenRejected)
        await session.gate.signInAgain()
        let flow = try #require(session.gate.signIn)
        flow.onFinish?(Self.resultB(userID: "someone-else"))
        try #require(await eventually { session.gate.accountSwitchRequest != nil })
        session.gate.canReplaceAccount = { _ in false }
        session.gate.confirmAccountSwitch()
        #expect(session.gate.replacementRefused)
        #expect(session.gate.accountSwitchRequest == nil)
        #expect(session.account?.id == b)
        #expect(session.enrolledAccounts.map(\.id) == [a, b])
        #expect(try token(of: b) == "ot_token-b")
    }

    @Test("Signed out, the sign-in flow renews a stored server but never adds a second user to it")
    func signInFlowWhileSignedOut() async throws {
        defer { cleanUp() }
        let (session, a, _) = try await two()
        session.gate.requestSignOut(unsentChangeCount: 0)
        session.gate.confirmSignOut()
        #expect(await eventually { !session.isInTransition })

        /// Finishes the gate's flow as `user` of server A.
        func finishFlow(as user: String) async throws {
            fixture.transport.on("/api/v1/health", Answer.health())
            fixture.transport.on("/api/v1/me", Answer.me(id: user))
            let flow = try #require(session.gate.signIn)
            flow.serverText = liveHost
            await flow.submitServer()
            flow.apiToken = "ot_again"
            await flow.submitAPIToken()
            flow.finish()
        }
        try await finishFlow(as: "user-2")
        #expect(session.serverChangeFailure == .serverInUse(a))
        #expect(session.account == nil)
        #expect(session.gate.account == nil)
        #expect(session.gate.signIn != nil, "Ready for another try")
        #expect(session.enrolledAccounts.map(\.id) == [a])
        #expect(try token(of: a) == "ot_token-a")

        try await finishFlow(as: "user-1")
        #expect(session.serverChangeFailure == nil)
        #expect(session.account?.id == a)
        #expect(session.repository != nil)
        #expect(try token(of: a) == "ot_again")
    }

    // MARK: - Encrypted and ordinary

    @Test("An encrypted account is closed before an ordinary one opens, and exposure follows the open account")
    func encryptedToOrdinary() async throws {
        defer { cleanUp() }
        var secret = Self.resultA()
        secret.account.encryptionEnabled = true
        let a = manager().store(secret).account.id
        let session = launch()
        #expect(session.contentExposure == .restricted)
        var exposures: [AccountContentExposure] = []
        session.onRepositoryChange = { [weak session] _ in
            if let session { exposures.append(session.contentExposure) }
        }
        try await session.addServer(Self.resultB())
        await session.waitUntilOpened()
        #expect(session.contentExposure == .allowed)
        try await session.switchServer(to: a)
        #expect(session.contentExposure == .restricted, "Before its database is open")
        await session.waitUntilOpened()
        #expect(exposures == [.restricted, .allowed, .allowed, .restricted])
        let (first, second) = (liveHost, "b.example.test")
        #expect(
            log.events
                == ["open \(first)", "closed \(first)", "open \(second)", "closed \(second)", "open \(first)"])
    }

    // MARK: - The sign-in for another server

    @Test("The extension handoff distinguishes switching from removing the current account")
    func enrolledAtClose() async throws {
        defer { cleanUp() }
        let (session, a, b) = try await two()
        var atClose: [[AccountID]] = []
        var selected: [String?] = []
        session.onRepositoryChange = { [weak session] repository in
            guard repository == nil, let session else { return }
            atClose.append(session.enrolledAccounts.map(\.id))
            selected.append(session.integrationAccounts?.selected)
        }
        try await session.switchServer(to: a)
        await session.waitUntilOpened()
        session.gate.requestSignOut(unsentChangeCount: 0)
        session.gate.confirmSignOut()
        #expect(atClose == [[a, b], [b]])
        #expect(selected == [a.rawValue, nil])
        #expect(await eventually { !session.isInTransition })
    }

    @Test("A sign-in completed after switching cannot replace the selected server")
    func staleAdd() async throws {
        defer { cleanUp() }
        let (session, a, b) = try await two()
        var refusal: ServerChangeError?
        let model = session.makeServerSignInModel { result in
            if case let .failure(error) = result { refusal = error }
        }
        fixture.transport.on("/api/v1/health", Answer.health())
        fixture.transport.on("/api/v1/me", Answer.me(id: "user-1"))
        model.serverText = "c.example.test"
        await model.submitServer()
        model.apiToken = "ot_token-c"
        await model.submitAPIToken()
        try await session.switchServer(to: a)
        await session.waitUntilOpened()
        model.finish()
        #expect(await eventually { refusal == .busy })
        #expect(session.account?.id == a)
        #expect(session.enrolledAccounts.map(\.id) == [a, b])
    }

    @Test("The sign-in model stores and opens the server itself, and reports a refusal without changing anything")
    func signInModel() async throws {
        defer { cleanUp() }
        let a = manager().store(Self.resultA()).account.id
        let session = launch()
        fixture.transport.on("/api/v1/health", Answer.health())
        var outcomes: [ServerChangeError?] = []
        func signIn(at server: String, as user: String) async {
            fixture.transport.on("/api/v1/me", Answer.me(id: user))
            let model = session.makeServerSignInModel { result in
                switch result {
                case .success: outcomes.append(nil)
                case let .failure(error): outcomes.append(error)
                }
            }
            #expect(model.serverText.isEmpty)
            model.serverText = server
            await model.submitServer()
            model.apiToken = "ot_token-b"
            await model.submitAPIToken()
            let count = outcomes.count
            model.finish()
            #expect(await eventually { outcomes.count == count + 1 })
        }
        await signIn(at: liveHost, as: "user-2")
        #expect(outcomes == [.serverInUse(a)])
        #expect(session.serverChangeFailure == .serverInUse(a))
        #expect(session.account?.id == a)

        await signIn(at: "b.example.test", as: "user-1")
        #expect(outcomes == [.serverInUse(a), nil])
        #expect(session.serverChangeFailure == nil)
        #expect(session.account?.account.server == Self.serverB)
        #expect(session.enrolledAccounts.count == 2)
    }
}
