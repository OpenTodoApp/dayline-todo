import Foundation
import GRDB
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoPersistence
@testable import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// Issue #61: a removal, an opening or a sync that is interrupted while two ordinary accounts
/// each hold two unsent edits, followed by launches with several accounts disabled and enabled
/// again. The session, the manager, the account list's file, the SQLite stores and the sync
/// engines are the app's. User, task and command IDs are the same on both servers.
///
/// The servers are invented and answer from a script, the credentials are in memory and the
/// files are in a temporary folder.
///
/// `AccountSessionServerWorkTests` covers the same rollback without an interruption,
/// `MultiAccountStorageTests` the manager's part of an interrupted removal, and
/// `AccountSessionServersTests` an opening that another one replaces, on fixtures.
@MainActor
@Suite("Account recovery: interruptions with two offline queues (issue #61)", .timeLimit(.minutes(3)))
struct AccountRecoveryTests {
    private typealias Sample = AccountSessionServersTests

    private static let task: TaskID = "same-task"
    private static let edits: [CommandID] = ["first-edit", "second-edit"]

    /// What has to survive for an account, as its reopened store and the credential store have it.
    private struct Kept: Equatable {
        var title: String?
        var notes: String?
        /// Every column of the outbox: IDs, values, clocks, status and how often it was sent.
        var queue: [PendingOp]
        var device: String
        var cursor: Int64
        var token: String?
    }

    /// What a server can tell about a sent change.
    private struct Sent: Equatable {
        var id: String
        var ts: Int64
        var device: String

        init(_ op: SyncOp) { (id, ts, device) = (op.id, op.ts, op.device) }
        init(_ op: PendingOp) { (id, ts, device) = (op.id.rawValue, op.ts, op.device) }
    }

    private struct Enrolled {
        var id: AccountID
        var host: String
        var kept: Kept
    }

    /// Two servers that know the same user and the same task, each with its own token and title.
    private final class Servers: Sendable {
        private struct Server {
            var word: String
            var token: String
            var isOnline = true
            /// What each exchange that carried changes brought, in order.
            var batches: [[SyncOp]] = []
            /// The user's own projects that answers list as shared; `nil` when they list none at all.
            var shared: [String]?
        }

        private struct Exchange: Decodable {
            var cursor: Int64
            var ops: [SyncOp]
        }

        private let state = Mutex([
            liveHost: Server(word: "Alpha", token: "ot_token-a"),
            "b.example.test": Server(word: "Beta", token: "ot_token-b"),
        ])

        func setOnline(_ isOnline: Bool, _ host: String) { state.withLock { $0[host]?.isOnline = isOnline } }

        /// Revokes the token in use: only `token` works from now on.
        func replaceToken(with token: String, at host: String) { state.withLock { $0[host]?.token = token } }

        func share(_ projects: [String], at host: String) { state.withLock { $0[host]?.shared = projects } }

        func batches(at host: String) -> [[Sent]] {
            state.withLock { $0[host]?.batches ?? [] }.map { $0.map(Sent.init) }
        }

        func answer(_ request: HTTPRequest) throws -> HTTPResponse {
            let host = request.url.host() ?? ""
            guard let server = state.withLock({ $0[host] }), server.isOnline else {
                throw URLError(.notConnectedToInternet)
            }
            if request.url.path == "/api/v1/health" { return try Answer.health()(request) }
            guard request.headers["Authorization"] == "Bearer \(server.token)" else {
                return try Answer.openTodoError(401, "unauthorized")(request)
            }
            if request.url.path == "/api/v1/me" { return try AccountLifecycleSetup.ordinaryProfile(request) }

            let exchange = try JSONDecoder().decode(Exchange.self, from: request.body ?? Data())
            let (new, total) = state.withLock { state in
                let known = Set(server.batches.joined().map(\.id))
                if !exchange.ops.isEmpty { state[host]?.batches.append(exchange.ops) }
                let all = known.union(exchange.ops.map(\.id))
                return (all.count - known.count, all.count)
            }
            let seed =
                #"{"id":"seed","entity":"task","entityId":"same-task","field":"title","value":"\#(server.word)","#
                + #""ts":1764999000000,"device":"web","seq":1}"#
            let shared = server.shared.map { projects in
                let entries = projects.map { #"{"projectId":"\#($0)","role":"owner","ownerId":"user-1"}"# }
                return #""memberships":[\#(entries.joined(separator: ","))],"#
            }
            return try Answer.json(
                200,
                #"{\#(shared ?? "")"applied":\#(new),"duplicates":\#(exchange.ops.count - new),"cursor":\#(total + 1),"#
                    + #""ops":[\#(exchange.cursor == 0 ? seed : "")],"hasMore":false,"serverTime":1765000000000,"#
                    + #""generation":"generation-1","rejected":[],"purged":[]}"#)(request)
        }
    }

    /// Every database a launch opened, also one that the session no longer wanted.
    private final class Databases: Sendable {
        private struct State {
            var opened: [(account: AccountID, repository: LiveRepository)] = []
            var held: AccountID?
            var waiting: CheckedContinuation<Void, Never>?
        }

        private let state = Mutex(State())

        var accounts: [AccountID] { state.withLock { $0.opened.map(\.account) } }
        var isHolding: Bool { state.withLock { $0.waiting != nil } }

        /// Keeps the next database of `account`, once it is open, from reaching the session.
        func hold(_ account: AccountID) { state.withLock { $0.held = account } }

        func release() {
            let waiting = state.withLock { state in
                defer { state.waiting = nil }
                return state.waiting
            }
            waiting?.resume()
        }

        func opened(_ repository: LiveRepository, of account: AccountID) async {
            await withCheckedContinuation { continuation in
                let goesOn = state.withLock { state in
                    state.opened.append((account, repository))
                    guard state.held == account else { return true }
                    state.held = nil
                    state.waiting = continuation
                    return false
                }
                if goesOn { continuation.resume() }
            }
        }

        /// Closes them all, as when the app quits, so the next launch finds only the files.
        func close() async throws {
            let opened = state.withLock { state in
                defer { state.opened = [] }
                return state.opened
            }
            for (_, repository) in opened {
                await repository.waitUntilIdle()
                try await repository.closeForUpgrade()
            }
        }
    }

    /// Another connection in the middle of a write. To the connection that opens next, a closed
    /// account's last write looks the same.
    private struct UnfinishedWrite {
        private let connection: DatabaseQueue

        init(at database: URL) throws {
            var configuration = Configuration()
            configuration.allowsUnsafeTransactions = true
            configuration.busyMode = .timeout(10)
            connection = try DatabaseQueue(path: database.path, configuration: configuration)
            try run("BEGIN IMMEDIATE")
        }

        func end() throws {
            try run("ROLLBACK")
            try connection.close()
        }

        private func run(_ sql: String) throws {
            try connection.writeWithoutTransaction { try $0.execute(sql: sql) }
        }
    }

    private struct Interrupted: Error {}

    private let fixture = AccountFixture()
    private let servers = Servers()
    private let databases = Databases()
    private let network: HoldingTransport

    private let directory: URL

    init() { self.init(directoryKey: UUID()) }

    private init(directoryKey: UUID) {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            directoryKey.uuidString, isDirectory: true)
        network = HoldingTransport(fixture.transport)
        for path in ["/api/v1/health", "/api/v1/me", "/api/v1/sync"] {
            fixture.transport.on(path) { [servers] in try servers.answer($0) }
        }
    }

    // MARK: - Launches

    private func cleanUp() { try? FileManager.default.removeItem(at: directory) }

    private var accountList: FileAccountRegistry { LiveAccounts.registry(in: directory) }

    private var dataDirectory: URL { directory.appendingPathComponent("Accounts", isDirectory: true) }

    /// Not through a manager: making one is a launch, which finishes an interrupted removal.
    private func folder(of account: AccountID) -> AccountDataFolder {
        AccountDataFolder(url: dataDirectory.appendingPathComponent(account.rawValue, isDirectory: true))
    }

    private func hasFolder(_ account: AccountID) -> Bool {
        FileManager.default.fileExists(atPath: folder(of: account).url.path)
    }

    private func token(of account: AccountID) throws -> String? {
        try fixture.credentials.credential(.openTodoToken, for: account)?.value
    }

    private func manager(
        multiple: Bool = true, removeFolder: @escaping AccountManager.RemoveFolder = AccountManager.removeFolderFromDisk
    ) -> AccountManager {
        AccountManager(
            registry: accountList, credentials: fixture.credentials, presenter: nil, transport: network,
            environment: testEnvironment, dataDirectory: dataDirectory, removeFolder: removeFolder,
            allowsMultipleAccounts: multiple)
    }

    /// The app's session: databases open away from the main actor, and an account that opens
    /// syncs. A local change alone starts no sync, so no test depends on its delay.
    private func launch(using manager: AccountManager) -> AccountSession {
        let databases = databases
        return AccountSession.openingInBackground(
            manager: manager,
            signInService: LiveSignInService(
                transport: network, presenter: fixture.presenter, environment: testEnvironment),
            transport: PausableTransport(network), sync: SyncScheduler(clock: ManualSleeper().clock)
        ) { account, client, database in
            let user = account.account.userID
            let check = OrdinaryAccountCheck()
            let repository = try LiveRepository.open(
                databaseAt: try #require(database),
                client: client.requiringOrdinaryAccount(userID: user, reportingTo: check),
                clock: LiveRepositoryClock(
                    now: { testNow }, sleep: { _ in try await Task.sleep(for: .seconds(3_600)) }),
                options: LiveRepository.Options(autoSync: false), userID: user.map { UserID($0) })
            await databases.opened(repository, of: account.id)
            var opened = OpenedRepository(repository: repository, sync: .live(repository))
            opened.ordinaryCheck = check
            return opened
        }
    }

    private func live(_ session: AccountSession) throws -> LiveRepository {
        try #require(
            session.repository as? LiveRepository, "Open failed: \(String(describing: session.databaseUnavailable))")
    }

    /// Until the open account's database is open and the sync that this started has ended.
    private func settle(_ session: AccountSession) async throws {
        await session.waitUntilOpened()
        await session.sync.waitUntilTriggersSent()
        try await live(session).waitUntilIdle()
    }

    private func open(_ account: AccountID, in session: AccountSession) async throws {
        try await session.switchServer(to: account)
        try await settle(session)
        try #require(session.account?.id == account)
    }

    // MARK: - Accounts

    private static func signIn(_ result: SignInResult) -> SignInResult {
        var result = result
        result.account.encryptionEnabled = false
        return result
    }

    /// What the open account has now.
    private func kept(_ session: AccountSession) async throws -> Kept {
        let repository = try live(session)
        let account = try #require(session.account?.id)
        let task = try await repository.currentTask(Self.task)
        let checkpoint = try await repository.store.syncCheckpoint()
        return Kept(
            title: task?.title, notes: task?.notes, queue: try await repository.store.pendingOps(.all, limit: nil),
            device: checkpoint.deviceID, cursor: checkpoint.cursor, token: try token(of: account))
    }

    /// Takes the open account's server away and makes two edits to the task it has.
    private func editOffline(_ word: String, at host: String, in session: AccountSession) async throws -> Enrolled {
        try await settle(session)
        servers.setOnline(false, host)
        let repository = try live(session)
        func edit(_ id: CommandID, _ change: (inout TaskItem) -> Void) async throws {
            let current = try #require(try await repository.currentTask(Self.task))
            var edited = current
            change(&edited)
            try await repository.perform(try #require(Command.update(current, to: edited, id: id)))
        }
        try #require(try await repository.currentTask(Self.task)?.title == word)
        try await edit(Self.edits[0]) { $0.title = "\(word) edited" }
        try await edit(Self.edits[1]) { $0.notes = "\(word) notes" }
        let kept = try await kept(session)
        try #require(kept.title == "\(word) edited" && kept.notes == "\(word) notes")
        try #require(kept.queue.compactMap(\.commandID) == Self.edits)
        try #require(kept.queue.allSatisfy { $0.device == kept.device && $0.attempts == 0 && $0.status == .pending })
        return Enrolled(id: try #require(session.account?.id), host: host, kept: kept)
    }

    /// Both accounts with their two edits, both servers out of reach, and the databases still open. B is
    /// the open one.
    private func queueTwo() async throws -> (a: Enrolled, b: Enrolled) {
        let setup = manager()
        setup.store(Self.signIn(Sample.resultA()))
        let session = launch(using: setup)
        let a = try await editOffline("Alpha", at: liveHost, in: session)
        try await session.addServer(Self.signIn(Sample.resultB()))
        let b = try await editOffline("Beta", at: "b.example.test", in: session)
        try #require(a.id != b.id && a.kept.device != b.kept.device && a.kept.token != b.kept.token)
        try #require(Set(a.kept.queue.map(\.id)).isDisjoint(with: b.kept.queue.map(\.id)))
        return (a, b)
    }

    private func enrolTwo() async throws -> (a: Enrolled, b: Enrolled) {
        let accounts = try await queueTwo()
        try await databases.close()
        return accounts
    }

    #if os(macOS) || os(Linux)
    /// Only the random directory key and synthetic IDs cross the process boundary.
    /// The new process gets its own test credentials, just as a launch reads the Keychain.
    private struct Receipt: Codable {
        let account: AccountID
        let device: String
        let operations: [String]

        init(_ value: Enrolled) {
            account = value.id
            device = value.kept.device
            operations = value.kept.queue.map { $0.id.rawValue }
        }
    }

    private static func writeAndExit() async throws {
        ExitTestTurn.endProcess(after: 180)
        let child = AccountRecoveryTests()
        let (a, b) = try await child.queueTwo()
        let data = try JSONEncoder().encode([Receipt(a), Receipt(b)])
        try data.write(to: child.directory.appendingPathComponent("receipt.json"))
        let marker = "\nrecovery-test-\(child.directory.lastPathComponent)\n"
        withExtendedLifetime(child) {
            FileHandle.standardOutput.write(Data(marker.utf8))
            // Do not run shutdown hooks, close the databases or checkpoint their WALs.
            _exit(42)
        }
    }

    @Test("An abrupt process exit with two open stores preserves both offline queues")
    func processExit() async throws {
        let result = try await ExitTestTurn.take {
            try await #require(processExitsWith: .exitCode(42), observing: [\.standardOutputContent]) {
                try await AccountRecoveryTests.writeAndExit()
            }
        }
        let prefix = "recovery-test-"
        let lines = String(decoding: result.standardOutputContent, as: UTF8.self).split(separator: "\n")
        let marker = try #require(lines.first { $0.hasPrefix(prefix) })
        let key = try #require(UUID(uuidString: String(marker.dropFirst(prefix.count))))
        let restored = AccountRecoveryTests(directoryKey: key)
        defer { restored.cleanUp() }
        try await restored.checkAfterExit()
    }

    private func checkAfterExit() async throws {
        let data = try Data(contentsOf: directory.appendingPathComponent("receipt.json"))
        let receipts = try JSONDecoder().decode([Receipt].self, from: data)
        try #require(receipts.count == 2)
        try #require(try accountList.load().currentID == receipts[1].account)
        let names = ["Alpha", "Beta"]
        let hosts = [liveHost, "b.example.test"]
        let tokens = ["ot_token-a", "ot_token-b"]
        for (index, receipt) in receipts.enumerated() {
            servers.setOnline(false, hosts[index])
            try fixture.credentials.setCredential(
                StoredCredential(value: tokens[index]), .openTodoToken, for: receipt.account)
        }
        let session = launch(using: manager())
        try await settle(session)
        var accounts: [Enrolled] = []
        for (index, receipt) in receipts.enumerated() {
            try await open(receipt.account, in: session)
            let current = try await kept(session)
            #expect(current.title == "\(names[index]) edited")
            #expect(current.notes == "\(names[index]) notes")
            #expect(current.device == receipt.device)
            #expect(current.queue.map { $0.id.rawValue } == receipt.operations)
            #expect(current.queue.compactMap(\.commandID) == Self.edits)
            #expect(current.queue.allSatisfy { $0.status == .pending && $0.device == receipt.device })
            accounts.append(Enrolled(id: receipt.account, host: hosts[index], kept: current))
        }
        for account in accounts { try await deliver(account, in: session) }
        checkTraffic()
        try await databases.close()
    }
    #endif

    /// Quits, launches with one account per device, which must leave everything alone, and
    /// launches with several again. Returns that launch, with the last of `accounts` open.
    private func rollBackAndForward(selected: AccountID, _ accounts: [Enrolled]) async throws -> AccountSession {
        try await databases.close()
        let list = try Data(contentsOf: accountList.fileURL)
        let requests = network.requests.count
        let single = launch(using: manager(multiple: false))
        #expect(single.storageNotice == .storeUnavailable)
        await single.retryStorage()
        await single.recoverSignIn()
        #expect(single.storageNotice == .storeUnavailable)
        #expect(single.account == nil && single.repository == nil && !single.canAddServer)
        #expect(databases.accounts.isEmpty, "No database was opened")
        #expect(network.requests.count == requests)
        #expect(try Data(contentsOf: accountList.fileURL) == list)
        for account in accounts { #expect(try token(of: account.id) == account.kept.token) }

        let restored = launch(using: manager())
        try await settle(restored)
        try #require(restored.account?.id == selected)
        #expect(Set(restored.enrolledAccounts.map(\.id)) == Set(accounts.map(\.id)))
        for account in accounts {
            if restored.account?.id != account.id { try await open(account.id, in: restored) }
            #expect(try await kept(restored) == account.kept)
        }
        return restored
    }

    /// Brings the account's server back: it gets the two edits, once and as they were queued.
    private func deliver(_ account: Enrolled, in session: AccountSession) async throws {
        servers.setOnline(true, account.host)
        if session.account?.id == account.id {
            await session.sync.refresh()
        } else {
            try await open(account.id, in: session)
        }
        try await settle(session)
        let now = try await kept(session)
        #expect(now.queue.isEmpty)
        #expect(now.device == account.kept.device)
        #expect(now.title == account.kept.title && now.notes == account.kept.notes)
        #expect(servers.batches(at: account.host) == [account.kept.queue.map(Sent.init)])
    }

    /// No server was sent the other one's token or text.
    private func checkTraffic() {
        let own = [
            liveHost: (tokens: ["ot_token-a", "ot_new-a"], other: "Beta"),
            "b.example.test": (tokens: ["ot_token-b"], other: "Alpha"),
        ]
        for request in network.requests {
            guard let server = own[request.url.host() ?? ""] else {
                Issue.record("A request to an unknown server: \(request.url)")
                continue
            }
            if let bearer = request.headers["Authorization"] {
                #expect(server.tokens.contains { bearer == "Bearer \($0)" })
            }
            #expect(!String(decoding: request.body ?? Data(), as: UTF8.self).contains(server.other))
        }
    }

    // MARK: - Removal

    enum RemovalStop: String, CaseIterable, Sendable {
        /// The app quits once the removal is on record, before anything is deleted.
        case beforeDeletion
        /// The credentials go, the folder with the queue cannot be deleted.
        case folderRefused
    }

    @Test(
        "A launch with one account per device finishes an interrupted removal and keeps the other account's queue",
        arguments: RemovalStop.allCases, [true, false])
    func interruptedRemoval(stop: RemovalStop, removesFirst: Bool) async throws {
        defer { cleanUp() }
        let (a, b) = try await enrolTwo()
        let (removed, survivor) = removesFirst ? (a, b) : (b, a)

        switch stop {
        case .beforeDeletion:
            #expect(manager().beginRemoval(removed.id))
            #expect(try token(of: removed.id) == removed.kept.token)
        case .folderRefused:
            let session = launch(using: manager(removeFolder: { _ in throw Interrupted() }))
            try await settle(session)
            if session.account?.id != removed.id { try await open(removed.id, in: session) }
            #expect(try await kept(session) == removed.kept)
            session.gate.requestSignOut(unsentChangeCount: 2)
            session.gate.confirmSignOut()
            try #require(await eventually { !session.isInTransition })
            #expect(session.storageNotice == .signOutUnfinished)
            #expect(try token(of: removed.id) == nil)
            // The other account can be used meanwhile.
            try await open(survivor.id, in: session)
            #expect(try await kept(session) == survivor.kept)
        }
        try #require(hasFolder(removed.id))
        try #require(try accountList.load().pendingSignOuts.map(\.id) == [removed.id])
        try await databases.close()

        // One account is left, so this launch can read the list.
        let single = launch(using: manager(multiple: false))
        try await settle(single)
        #expect(single.account?.id == survivor.id)
        #expect(single.storageNotice == nil)
        #expect(try await kept(single) == survivor.kept)
        #expect(!hasFolder(removed.id))
        #expect(try fixture.credentials.accountsWithCredentials() == [survivor.id])
        #expect(try accountList.load().pendingSignOuts.isEmpty)
        try await databases.close()

        let restored = launch(using: manager())
        try await settle(restored)
        #expect(restored.enrolledAccounts.map(\.id) == [survivor.id])
        #expect(try await kept(restored) == survivor.kept)

        // The removed server's next sign-in starts over: nothing that was discarded is sent.
        servers.setOnline(true, removed.host)
        try await restored.addServer(Self.signIn(removesFirst ? Sample.resultA() : Sample.resultB()))
        try await settle(restored)
        #expect(restored.account?.id != removed.id)
        let again = try await kept(restored)
        #expect(again.title == (removesFirst ? "Alpha" : "Beta") && again.notes == nil)
        #expect(again.queue.isEmpty)
        #expect(again.device != removed.kept.device && again.device != survivor.kept.device)
        try await deliver(survivor, in: restored)
        #expect(servers.batches(at: removed.host).isEmpty)
        checkTraffic()
    }

    // MARK: - Opening

    @Test("Switching back and forth while a database opens ends in one open account, with both queues as they were")
    func interruptedOpening() async throws {
        defer { cleanUp() }
        let (a, b) = try await enrolTwo()
        let session = launch(using: manager())
        try await settle(session)
        var shown: [AccountID?] = []
        session.onRepositoryChange = { [weak session] repository in
            if repository != nil { shown.append(session?.account?.id) }
        }

        databases.hold(a.id)
        try await session.switchServer(to: a.id)
        try #require(await eventually { databases.isHolding })
        for account in [b, a] {
            try await session.switchServer(to: account.id)
            #expect(session.account?.id == account.id)
            #expect(session.isOpeningDatabase && session.repository == nil)
        }
        #expect(databases.accounts == [b.id, a.id], "The next one waits for the one that is opening")
        databases.release()
        try await settle(session)
        #expect(session.account?.id == a.id)
        #expect(databases.accounts == [b.id, a.id, a.id], "B was left again before its turn")
        #expect(shown == [a.id], "The late result was dropped")
        #expect(try await kept(session) == a.kept)

        let restored = try await rollBackAndForward(selected: a.id, [a, b])
        try await deliver(b, in: restored)
        try await deliver(a, in: restored)
        checkTraffic()
    }

    @Test("Returning at once to a database that is still being written says so, and keeps both queues for the retry")
    func busyDatabase() async throws {
        defer { cleanUp() }
        let (a, b) = try await enrolTwo()
        let session = launch(using: manager())
        try await settle(session)
        try await open(a.id, in: session)
        try await open(b.id, in: session)

        // Longer than the store waits for a writer.
        let write = try UnfinishedWrite(at: folder(of: a.id).database)
        try await session.switchServer(to: a.id)
        await session.waitUntilOpened()
        #expect(session.account?.id == a.id)
        #expect(session.repository == nil)
        #expect(session.databaseUnavailable == DatabaseUnavailable(.openFailed))
        #expect(session.gate.signInAgainReason == nil)

        // The other account does not wait for it.
        try await open(b.id, in: session)
        #expect(session.databaseUnavailable == nil)
        #expect(try await kept(session) == b.kept)
        try await session.switchServer(to: a.id)
        await session.waitUntilOpened()
        try #require(session.databaseUnavailable != nil)

        try write.end()
        session.retryDatabase()
        try await settle(session)
        #expect(session.databaseUnavailable == nil)
        #expect(try await kept(session) == a.kept)

        let restored = try await rollBackAndForward(selected: a.id, [a, b])
        try await deliver(b, in: restored)
        try await deliver(a, in: restored)
        checkTraffic()
    }

    // MARK: - Sync

    enum Reply: String, CaseIterable, Sendable {
        /// The server stored the changes, but its answer never arrived.
        case lost
        /// It arrives while the other account is open.
        case whileAway
        /// It arrives when the account is open again and has sent its changes once more.
        case afterReturn
    }

    @Test(
        "A switch during an upload and straight back sends the same two edits, and nothing of the other queue",
        arguments: Reply.allCases)
    func interruptedSync(reply: Reply) async throws {
        defer { cleanUp() }
        let (a, b) = try await enrolTwo()
        let session = launch(using: manager())
        try await settle(session)

        // Opening A uploads its queue. The answer is still on its way when B opens.
        servers.setOnline(true, a.host)
        network.hold("/api/v1/sync")
        try await session.switchServer(to: a.id)
        try #require(await eventually { network.isHolding })
        let interrupted = try live(session)
        try await open(b.id, in: session)
        #expect(try await kept(session) == b.kept)

        let servers = servers
        switch reply {
        case .lost:
            network.release { request in
                _ = try servers.answer(request)
                throw URLError(.cancelled)
            }
            await interrupted.waitUntilIdle()
        case .whileAway:
            network.release { try servers.answer($0) }
            await interrupted.waitUntilIdle()
        case .afterReturn:
            break
        }
        #expect(session.account?.id == b.id && session.gate.signInAgainReason == nil)
        try await open(a.id, in: session)
        if reply == .afterReturn {
            #expect(try await kept(session).queue.isEmpty)
            network.release { try servers.answer($0) }
            await interrupted.waitUntilIdle()
        }

        var sent = a
        sent.kept = try await kept(session)
        #expect(sent.kept.queue.isEmpty)
        #expect(sent.kept.device == a.kept.device && sent.kept.token == a.kept.token)
        #expect(sent.kept.title == a.kept.title && sent.kept.notes == a.kept.notes)
        // Repeated with the same IDs, clocks and device, so the server knows them again.
        let queued = a.kept.queue.map(Sent.init)
        #expect(servers.batches(at: a.host) == Array(repeating: queued, count: reply == .whileAway ? 1 : 2))
        #expect(servers.batches(at: b.host).isEmpty)

        let restored = try await rollBackAndForward(selected: a.id, [sent, b])
        try await deliver(b, in: restored)
        checkTraffic()
    }

    /// The server lists shared projects beside its log. So nothing else tells that the late answer is
    /// from before the sharing.
    @Test("A switch while an answer is out keeps a project that is shared meanwhile, with an unsent edit")
    func sharedDuringSwitch() async throws {
        defer { cleanUp() }
        let (a, b) = try await enrolTwo()
        let session = launch(using: manager())
        try await settle(session)
        servers.setOnline(true, a.host)
        servers.share([], at: a.host)
        try await open(a.id, in: session)
        let plan: ProjectID = "plan"
        let task = try #require(try await live(session).currentTask(Self.task))
        try await live(session).perform(
            StructureCommand(.createProject(plan, name: "Plan", color: "#22c55e", parentID: nil, workspaceID: nil)))
        try await live(session).perform(try #require(Command.move(task, toProject: plan)))
        try await live(session).refresh()
        try #require(try await kept(session).queue.isEmpty)
        try await open(b.id, in: session)

        // The server answers the first opening of A before the sharing, the second one after it.
        network.hold("/api/v1/sync")
        try await session.switchServer(to: a.id)
        try #require(await eventually { network.isHolding })
        let interrupted = try live(session)
        let late = try servers.answer(try #require(network.requests(to: "/api/v1/sync").last))
        try await open(b.id, in: session)
        servers.share([plan.rawValue], at: a.host)
        try await open(a.id, in: session)
        let edited = try await editOffline("Alpha edited", at: a.host, in: session)
        network.release { _ in late }
        await interrupted.waitUntilIdle()

        #expect(try await kept(session) == edited.kept)
        #expect(try await live(session).currentProjects().map(\.id) == [plan])
        servers.setOnline(true, a.host)
        try await live(session).refresh()
        let sent = try await kept(session)
        #expect(sent.title == edited.kept.title && sent.notes == edited.kept.notes && sent.queue.isEmpty)
        #expect(try await live(session).currentTask(Self.task)?.projectID == plan)
        #expect(servers.batches(at: a.host).last == edited.kept.queue.map(Sent.init))
        #expect(servers.batches(at: b.host).isEmpty)
        try await open(b.id, in: session)
        #expect(try await kept(session) == b.kept)
        checkTraffic()
    }

    // MARK: - Credentials

    @Test("A revoked token still asks for its own sign-in after a rollback; the new one sends the edits that waited")
    func revokedAcrossRollback() async throws {
        defer { cleanUp() }
        var (a, b) = try await enrolTwo()
        servers.replaceToken(with: "ot_new-a", at: a.host)
        servers.setOnline(true, a.host)
        let session = launch(using: manager())
        try await settle(session)
        try await session.switchServer(to: a.id)
        try await settle(session)
        try #require(await eventually { session.gate.signInAgainReason == .tokenRejected })

        // The edits wait for the sign-in. Only their status changed.
        let queued = a.kept.queue.map(Sent.init)
        a.kept = try await kept(session)
        #expect(a.kept.queue.map(Sent.init) == queued)
        #expect(a.kept.queue.allSatisfy { $0.status.isFailed })
        #expect(a.kept.token == "ot_token-a")
        try await open(b.id, in: session)
        #expect(session.gate.signInAgainReason == nil)
        #expect(try await kept(session) == b.kept)

        let restored = try await rollBackAndForward(selected: b.id, [a, b])
        #expect(restored.account?.id == b.id)
        #expect(restored.enrolledAccounts.map(\.status) == [.tokenRejected, .active])
        #expect(servers.batches(at: a.host).isEmpty)

        try await restored.addServer(Self.signIn(Sample.resultA(token: "ot_new-a")))
        try await settle(restored)
        try #require(await eventually { servers.batches(at: a.host).count == 1 })
        try await settle(restored)
        #expect(restored.account?.id == a.id)
        #expect(restored.gate.signInAgainReason == nil)
        let renewed = try await kept(restored)
        #expect(renewed.queue.isEmpty)
        #expect(renewed.device == a.kept.device && renewed.token == "ot_new-a")
        #expect(renewed.title == a.kept.title && renewed.notes == a.kept.notes)
        #expect(servers.batches(at: a.host) == [queued])
        try await open(b.id, in: restored)
        #expect(try await kept(restored) == b.kept)
        try await deliver(b, in: restored)
        checkTraffic()
    }
}
