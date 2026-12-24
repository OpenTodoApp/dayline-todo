import Foundation
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoPersistence
@testable import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// Issue #60: Add Task stores a task in an exact Inbox of an account that is signed in, open
/// or not, on the accounts' own SQLite stores. Two servers with the same user ID; A also has the
/// workspaces "personal" and "side". The accounts are invented and no request leaves the test.
@MainActor
@Suite("Account session: Add Task's Inbox on several servers (issue #60)")
struct AccountSessionIntentCaptureTests {
    private static let personal = Workspace(id: "personal", name: "Personal", isDefault: true)
    private static let side = Workspace(id: "side", name: "Side")

    /// The same launches and sign-ins as the session's other server tests.
    private let accounts = AccountSessionServersTests()

    /// A session with B open and A closed.
    private struct Launch {
        let session: AccountSession
        let a: AccountID
        let b: AccountID
        /// B, as an intent finds it at its start.
        let target: IntentTarget
    }

    private func start(encryptedA: Bool? = false, encryptedB: Bool? = false) async throws -> Launch {
        var first = AccountSessionServersTests.resultA()
        first.account.encryptionEnabled = encryptedA
        var second = AccountSessionServersTests.resultB()
        second.account.encryptionEnabled = encryptedB
        let a = accounts.manager().store(first).account.id
        let session = accounts.launchOnDisk()
        try await store([Self.personal, Self.side], for: a)
        try await session.addServer(second)
        return try await opened(session, a: a)
    }

    private func opened(_ session: AccountSession, a: AccountID) async throws -> Launch {
        await session.waitUntilOpened()
        try #require(await eventually { !session.isInTransition })
        let b = try #require(session.account?.id)
        try #require(a != b)
        return Launch(session: session, a: a, b: b, target: try target(session))
    }

    private func target(_ session: AccountSession) throws -> IntentTarget {
        IntentTarget(
            repository: try #require(session.repository), owner: .account(try #require(session.account?.id)))
    }

    private func ref(_ workspace: WorkspaceID?, _ account: AccountID) -> WorkspaceRef {
        WorkspaceRef(workspace, owner: .account(account))
    }

    private func inbox(_ workspace: WorkspaceID?, _ account: AccountID) -> IntentInbox {
        IntentInbox(id: ref(workspace, account), workspace: nil)
    }

    private func database(_ account: AccountID) throws -> URL {
        try #require(accounts.manager().databaseURL(for: account))
    }

    /// Writes metadata as a sync or another build would have left it.
    private func write(_ value: Data, for key: String, of account: AccountID) async throws {
        let store = try LiveRepository.openStore(at: database(account))
        try await store.write { tx in try tx.setSyncMetadata(value, for: key) }
        try store.closeForUpgrade()
    }

    private func store(_ workspaces: [Workspace], for account: AccountID) async throws {
        try await write(JSONEncoder().encode(workspaces), for: "workspaces", of: account)
    }

    /// The Inbox titles of a closed account by workspace, read from its file.
    private func titles(_ account: AccountID) async throws -> [WorkspaceID?: [String]] {
        let cached = try await CombinedServer.cached(
            .inbox, at: database(account), owner: .account(account), user: "user-1")
        return Dictionary(uniqueKeysWithValues: cached.server.sources.map { ($0.id.value, $0.tasks.map(\.title)) })
    }

    private func ids(_ options: IntentCaptureOptions?) -> [WorkspaceRef?]? {
        options?.destinations.map { destination -> WorkspaceRef? in
            if case let .inbox(inbox) = destination { inbox.id } else { nil }
        }
    }

    // MARK: The exact account and workspace

    @Test("A closed account's chosen workspace gets the task; no account is switched and nothing is sent")
    func closedAccount() async throws {
        defer { accounts.cleanUp() }
        let launch = try await start()
        let (session, a, b) = (launch.session, launch.a, launch.b)
        let options = try #require(try await session.intentDestinations(for: launch.target))
        #expect(ids(options) == [ref(nil, b), ref("personal", a), ref("side", a)])
        #expect(!options.isPartial)
        guard case let .store(.inbox(side)) = options.route(for: .inbox(ref("side", a))) else {
            Issue.record("The default must be found")
            return
        }
        #expect(side.workspace == Self.side)

        let receipt = try await session.store(TaskDraft(title: "Buy milk"), in: side, for: launch.target) { true }
        #expect(!receipt.isWaiting)
        let stored = receipt.target
        #expect(stored.owner == .account(a))
        #expect(!stored.isSame(as: launch.target), "So the open account's sync is not asked to send it")
        #expect(try await titles(a) == ["personal": [], "side": ["Buy milk"]])
        #expect(session.account?.id == b)
        #expect(AccountSessionServersTests.same(session.repository, launch.target.repository))
        #expect(try await accounts.unsent(session) == 0)

        // The default workspace is written as `nil`, as everywhere.
        _ = try await session.store(TaskDraft(title: "Call"), in: inbox("personal", a), for: launch.target) { true }
        #expect(try await titles(a) == ["personal": ["Call"], "side": ["Buy milk"]])

        // Both wait in A's own outbox.
        try await session.switchServer(to: a)
        await session.waitUntilOpened()
        #expect(try await accounts.unsent(session) == 2)
        let reopened = try #require(session.repository)
        let rows = try #require(await currentValue(of: reopened.inboxRows()))
        #expect(Set(rows.map(\.workspaceID)) == ["side", nil])
        #expect(accounts.fixture.transport.requests.isEmpty)
    }

    @Test("In the open account the chosen workspace counts, not the one its windows show")
    func openAccount() async throws {
        defer { accounts.cleanUp() }
        let launch = try await start()
        let (session, b) = (launch.session, launch.b)
        try await store([Self.personal, Self.side], for: b)
        for (shown, chosen, written) in [("side", "personal", nil), ("personal", "side", "side")]
            as [(WorkspaceID, WorkspaceID, WorkspaceID?)]
        {
            let scoped = WorkspaceScopedRepository(
                base: try #require(session.repository),
                selection: WorkspaceSelection(account: "b", store: InMemoryWorkspaceChoiceStore(["b": shown])))
            let target = IntentTarget(repository: scoped, owner: .account(b))
            let title = "For \(chosen)"
            let stored = try await session.store(TaskDraft(title: title), in: inbox(chosen, b), for: target) { true }
            #expect(stored.target.isSame(as: target) && !stored.isWaiting)
            let rows = try #require(await currentValue(of: launch.target.repository.inboxRows()))
            #expect(rows.first { $0.title == title }?.workspaceID == written)
        }
        #expect(try await titles(launch.a) == ["personal": [], "side": []])
    }

    @Test("A single account and the demo have nothing to choose")
    func nothingToChoose() async throws {
        defer { accounts.cleanUp() }
        _ = accounts.manager().store(AccountSessionServersTests.resultA())
        let single = accounts.launchOnDisk()
        #expect(try await single.intentDestinations(for: try target(single)) == nil)

        try await single.addServer(AccountSessionServersTests.resultB())
        await single.waitUntilOpened()
        let demo = IntentTarget(repository: try target(single).repository, owner: .demo)
        #expect(try await single.intentDestinations(for: demo) == nil)
    }

    // MARK: One account left

    @Test("A single account still follows the default to another of its workspaces, and asks when it was lost")
    func singleAccount() async throws {
        defer { accounts.cleanUp() }
        var first = AccountSessionServersTests.resultA()
        first.account.encryptionEnabled = false
        let a = accounts.manager().store(first).account.id
        try await store([Self.personal, Self.side], for: a)
        let session = accounts.launchOnDisk()
        let target = try target(session)
        let chosen = ref("side", a)
        let options = try #require(try await session.intentDestinations(for: target, preference: .inbox(chosen)))
        #expect(options.isSingleAccount)
        #expect(ids(options) == [ref("personal", a), chosen])
        guard case let .store(.inbox(side)) = options.route(for: .inbox(chosen)) else {
            Issue.record("The default must be found")
            return
        }
        let stored = try await session.store(TaskDraft(title: "Buy milk"), in: side, for: target) { true }
        #expect(stored.target.isSame(as: target) && !stored.isWaiting)
        let rows = try #require(await currentValue(of: target.repository.inboxRows()))
        #expect(rows.map(\.title) == ["Buy milk"])
        #expect(rows.first?.workspaceID == "side")

        for preference in [IntentCaptureDefault.lost, .unreadable, .inbox(ref("side", .generate()))] {
            let left = try #require(try await session.intentDestinations(for: target, preference: preference))
            #expect(left.route(for: preference) == .ask(left.destinations))
        }
        #expect(try await session.intentDestinations(for: target, preference: .ask) == nil, "As before")
    }

    @Test("A lost default asks also when the account that is left has a single Inbox, or is encrypted")
    func lostDefault() async throws {
        defer { accounts.cleanUp() }
        for encrypted in [false, true] {
            let launch = try await start(encryptedB: encrypted)
            launch.session.gate.requestSignOut(unsentChangeCount: 0)
            launch.session.gate.confirmSignOut()
            try #require(await eventually { !launch.session.isInTransition && launch.session.account == nil })
            try await launch.session.switchServer(to: launch.a)
            await launch.session.waitUntilOpened()
            let target = try target(launch.session)
            let options = try #require(try await launch.session.intentDestinations(for: target, preference: .lost))
            #expect(options.isSingleAccount && !options.isPartial)
            #expect(options.route(for: .lost) == .ask(options.destinations))
            #expect(try await accounts.unsent(launch.session) == 0)
        }
    }

    // MARK: No account open

    @Test("After the open account signed out, the default in another one still gets its task; else only a choice does")
    func nobodyOpen() async throws {
        defer { accounts.cleanUp() }
        let launch = try await start()
        let (session, a) = (launch.session, launch.a)
        session.gate.requestSignOut(unsentChangeCount: 0)
        session.gate.confirmSignOut()
        try #require(await eventually { !session.isInTransition && session.account == nil })

        let chosen = ref("side", a)
        let options = try #require(try await session.intentDestinations(for: nil, preference: .inbox(chosen)))
        #expect(options.openOwner == nil)
        #expect(ids(options) == [ref("personal", a), chosen])
        #expect(options.route(for: .ask) == .ask(options.destinations))
        #expect(options.route(for: .lost) == .ask(options.destinations))
        guard case let .store(.inbox(side)) = options.route(for: .inbox(chosen)) else {
            Issue.record("The default must be found")
            return
        }
        let stored = try await session.store(TaskDraft(title: "Buy milk"), in: side, for: nil) { true }
        #expect(stored.target.owner == .account(a) && !stored.isWaiting)
        #expect(session.account == nil, "Nothing was opened for it")
        #expect(try await titles(a) == ["personal": [], "side": ["Buy milk"]])

        // The one that signed out gets nothing, and neither does an intent that began in it.
        await #expect(throws: IntentCaptureUnavailable.self) {
            try await session.store(TaskDraft(title: "Late"), in: inbox(nil, launch.b), for: nil) { true }
        }
        await #expect(throws: IntentCaptureUnavailable.self) {
            try await session.store(TaskDraft(title: "Late"), in: side, for: launch.target) { true }
        }
        #expect(try await titles(a) == ["personal": [], "side": ["Buy milk"]])
        #expect(accounts.fixture.transport.requests.isEmpty)
    }

    @Test("Without a target nothing is offered or stored while an account is open, or none is signed in")
    func noTarget() async throws {
        defer { accounts.cleanUp() }
        #expect(try await accounts.launchOnDisk().intentDestinations(for: nil, preference: .lost) == nil)
        let launch = try await start()
        await #expect(throws: IntentCaptureUnavailable.self) {
            try await launch.session.intentDestinations(for: nil, preference: .ask)
        }
        await #expect(throws: IntentCaptureUnavailable.self) {
            try await launch.session.store(TaskDraft(title: "Late"), in: inbox("side", launch.a), for: nil) { true }
        }
        #expect(try await titles(launch.a) == ["personal": [], "side": []])
    }

    // MARK: Protected accounts

    @Test("A closed encrypted account is no destination and leaves the open account's Inbox the only one")
    func closedEncryptedAccount() async throws {
        defer { accounts.cleanUp() }
        let launch = try await start(encryptedA: true)
        let options = try #require(try await launch.session.intentDestinations(for: launch.target))
        #expect(ids(options) == [ref(nil, launch.b)])
        #expect(options.route(for: .ask) == .store(options.destinations[0]))
        await expectRefused(inbox("personal", launch.a), in: launch)
    }

    @Test("While an encrypted account is open, an ordinary one still gets its task")
    func openEncryptedAccount() async throws {
        defer { accounts.cleanUp() }
        let launch = try await start(encryptedB: true)
        let options = try #require(try await launch.session.intentDestinations(for: launch.target))
        #expect(options.destinations.first == .openProtectedAccount)
        #expect(ids(options) == [nil, ref("personal", launch.a), ref("side", launch.a)])
        #expect(options.route(for: .ask) == .ask(options.destinations))

        _ = try await launch.session.store(
            TaskDraft(title: "Buy milk"), in: inbox("side", launch.a), for: launch.target
        ) { true }
        #expect(try await titles(launch.a)["side"] == ["Buy milk"])
        // Its own Inbox is written only through the checks of its session, never here.
        await expectRefused(inbox(nil, launch.b), in: launch)
    }

    @Test("An account of unknown encryption is missing, not absent")
    func unknownEncryption() async throws {
        defer { accounts.cleanUp() }
        let launch = try await start(encryptedA: nil)
        let options = try #require(try await launch.session.intentDestinations(for: launch.target))
        #expect(options.isPartial)
        #expect(options.route(for: .ask) == .ask(options.destinations))
        await expectRefused(inbox("personal", launch.a), in: launch)
    }

    // MARK: Fail closed

    @Test("An account that has to sign in again gets nothing while it is closed")
    func expiredSignIn() async throws {
        defer { accounts.cleanUp() }
        let before = try await start()
        accounts.manager().markNeedsSignIn(before.a, because: .expired)
        let next = try await opened(accounts.launchOnDisk(), a: before.a)
        let options = try #require(try await next.session.intentDestinations(for: next.target))
        #expect(options.isPartial)
        #expect(ids(options) == [ref(nil, next.b)])
        await expectRefused(inbox("side", next.a), in: next)
        #expect(try await titles(next.a) == ["personal": [], "side": []])
    }

    enum Change: CaseIterable {
        case otherUser
        case encrypted
        case workspaceGone
        case signedOut
    }

    @Test("What changed since the Inbox was chosen refuses the task", arguments: Change.allCases)
    func changedAccount(change: Change) async throws {
        defer { accounts.cleanUp() }
        let launch = try await start()
        let folder = try database(launch.a).deletingLastPathComponent()
        switch change {
        case .otherUser: try await write(Data("another".utf8), for: "account_user_id", of: launch.a)
        case .encrypted: try await write(Data("1".utf8), for: "requires_encrypted_sync", of: launch.a)
        case .workspaceGone: try await store([Self.personal], for: launch.a)
        case .signedOut: try FileManager.default.removeItem(at: folder)
        }
        await expectRefused(inbox("side", launch.a), in: launch)
        let options = try #require(try await launch.session.intentDestinations(for: launch.target))
        #expect(ids(options)?.contains(ref("side", launch.a)) == false)
        #expect(options.isPartial == (change != .workspaceGone))
        if change == .workspaceGone { #expect(try await titles(launch.a) == ["personal": []]) }
        if change == .signedOut { #expect(!FileManager.default.fileExists(atPath: folder.path)) }
    }

    @Test("An intent that started in the account closed since stores nothing in either")
    func switchedAccount() async throws {
        defer { accounts.cleanUp() }
        let launch = try await start()
        try await launch.session.switchServer(to: launch.a)
        await launch.session.waitUntilOpened()
        try #require(await eventually { !launch.session.isInTransition })
        await #expect(throws: IntentCaptureUnavailable.self) {
            try await launch.session.intentDestinations(for: launch.target)
        }
        for destination in [inbox("side", launch.a), inbox(nil, launch.b)] {
            await #expect(throws: IntentCaptureUnavailable.self) {
                try await launch.session.store(TaskDraft(title: "Late"), in: destination, for: launch.target) { true }
            }
        }
        #expect(try await accounts.unsent(launch.session) == 0)
        #expect(try await titles(launch.b) == [nil: []])
    }

    @Test("The caller's own check counts until right before the write, in both accounts")
    func lateRefusal() async throws {
        defer { accounts.cleanUp() }
        let launch = try await start()
        for destination in [inbox("side", launch.a), inbox(nil, launch.b)] {
            var asked = 0
            await #expect(throws: IntentCaptureUnavailable.self) {
                try await launch.session.store(TaskDraft(title: "Late"), in: destination, for: launch.target) {
                    asked += 1
                    return asked == 1
                }
            }
            #expect(asked == 2)
        }
        #expect(try await accounts.unsent(launch.session) == 0)
        #expect(try await titles(launch.a) == ["personal": [], "side": []])
    }

    private func expectRefused(
        _ inbox: IntentInbox, in launch: Launch, sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        await #expect(throws: IntentCaptureUnavailable.self, sourceLocation: sourceLocation) {
            try await launch.session.store(TaskDraft(title: "Refused"), in: inbox, for: launch.target) { true }
        }
        let unsent = try? await (launch.session.repository as? LiveRepository)?.unsentChangeCount()
        #expect(unsent == 0, sourceLocation: sourceLocation)
        #expect(accounts.fixture.transport.requests.isEmpty, sourceLocation: sourceLocation)
    }
}
