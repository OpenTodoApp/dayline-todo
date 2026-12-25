#if canImport(CryptoKit)
import CryptoKit
import Foundation
import OpenTodoAPI
import OpenTodoModel
import Synchronization
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// A second engine on the same store moves its place in the log while a request is out (issue #81).
/// The answer to that request says nothing about the new place and is not stored, in ordinary and in
/// encrypted accounts. The same goes for its list of shared projects, which changes without the log.
/// Synthetic data only.
@Suite("Answers another run overtook (issue #81)")
struct OvertakenAnswerTests {
    /// An account that shares `team`, and one device of it with everything the server has.
    private struct Account {
        let server = FakeSyncServer()
        let device: Device
        let isEncrypted: Bool
        private let key = SymmetricKey(size: .bits256)

        init(isEncrypted: Bool, sqlite: Bool = true) async throws {
            self.isEncrypted = isEncrypted
            device = try sqlite ? Device(sqlite: "opentodo-apple:device-a") : Device("opentodo-apple:device-a")
            share(["team"])
            server.write("project", "home", "name", .string("Home"), ts: 1)
            server.write("project", "team", "name", .string("Team"), ts: 1)
            try await device.store.write { tx in
                try tx.setSyncMetadata(
                    Data(EncryptedServer.account.user.utf8), for: StoreScopeEvidence.accountUserIDKey)
                guard isEncrypted else { return }
                try tx.setSyncMetadata(Data([1]), for: EncryptedRestoreReplay.encryptionMarkerKey)
            }
            #expect(try await sync() == .completed)
        }

        func share(_ projects: [String]) {
            server.update { $0.membershipObjects = projects.map { OwnerSetup.membership($0, owner: "user-1") } }
        }

        /// A task as another device logs it. Without a project, as `POST /tasks` with only a title.
        func write(_ id: String, project: String? = nil, ts: Int64 = 5) {
            if let project { server.write("task", id, "project_id", .string(project), ts: ts) }
            server.write("task", id, "created_at", .number(Double(ts)), ts: ts)
            server.write("task", id, "title", .string("Plain \(id)"), ts: ts)
        }

        func rename(_ id: String) async throws {
            try await device.edit(id, .title, JSONCoding.encode("Renamed \(id)"))
        }

        /// A run of a new engine, or one that stops after `exchanges`.
        @discardableResult
        func sync(exchanges: Int = 100, through transport: (any SyncTransport)? = nil) async throws
            -> SyncRunReport.Outcome
        {
            var configuration = SyncEngineConfiguration.tests
            configuration.maximumExchangesPerRun = exchanges
            let transport = transport ?? server
            let account = isEncrypted ? try EncryptedServer(transport, device: device, key: key) : transport
            return await device.engine(account, configuration: configuration).sync().outcome
        }

        /// One page of another run that sends nothing.
        func pull() async throws {
            let now = device.clock.now
            let plan = try await device.store.write { tx in
                try ExchangePlan.prepare(
                    in: tx, opLimit: 1, byteLimit: .max, timeZone: .gmt, now: now, pullOnly: true)
            }
            let answer = try await server.exchange(plan.request)
            _ = try await device.store.write { tx in
                try ExchangeApplier.apply(answer, sent: [], receivedAt: now, in: tx)
            }
        }

        var sent: [String] { server.requests.flatMap(\.ops).map { "\($0.entityId).\($0.field)" } }

        func waiting() async throws -> Set<String> {
            Set(try await device.store.pendingOps(.all, limit: nil).map { "\($0.entity.id).\($0.field)" })
        }

        func position() async throws -> UnfiledTasks.Position {
            try await device.store.read { try .current(in: $0) }
        }

        func shared() async throws -> Set<String>? {
            try await device.store.read { try SyncMetadata.read($0).sharedProjects }
        }

        /// What the server has and this device doesn't.
        func missing() async throws -> Set<String> {
            Set(serverRegisterValues(server).keys).subtracting(try await device.registerValues().keys)
        }
    }

    /// Lists a project as shared and sends its content on pages that keep the cursor, each until it is
    /// acknowledged, as OpenTodo does for a new member. The log of `server` doesn't have them.
    private struct CatchUp: SyncTransport {
        let server: FakeSyncServer
        let pages: [[SyncOp]]

        func exchange(_ request: SyncRequest) async throws -> SyncResponse {
            var answer = try await server.exchange(request)
            let page = Int(request.backfillAck ?? 0)
            guard page < pages.count else { return answer }
            answer.cursor = request.cursor
            answer.ops = pages[page]
            answer.backfillSeq = Int64(page + 1)
            answer.hasMore = true
            return answer
        }

        static func op(_ entity: String, _ id: String, _ field: String, _ value: JSONValue) -> SyncOp {
            SyncOp(
                id: UUID().uuidString.lowercased(), entity: entity, entityId: id, field: field, value: value, ts: 6,
                device: "device-of-b")
        }

        /// The project `late` with one task, whose project is on the last page.
        static let late = [
            [
                op("project", "late", "name", .string("Late")), op("task", "step", "created_at", .number(6)),
                op("task", "step", "title", .string("Shared step")),
            ],
            [op("task", "step", "project_id", .string("late"))],
        ]
    }

    // MARK: - What the store has afterwards

    /// After a restore the other run starts from zero. The answer to a request from further on must not
    /// move the cursor over what is in between: no later pull would bring that.
    @Test("No page is skipped, whether the run goes on or stops there", arguments: [false, true], [1, 100])
    func skippedPages(isEncrypted: Bool, exchanges: Int) async throws {
        let account = try await Account(isEncrypted: isEncrypted)
        let overtaken = OvertakenTransport(account.server, answers: .after) {
            account.server.restore(FakeSyncServer.State(), generation: "generation-2")
            account.write("theirs", project: "team")
            account.write("web")
            try await account.sync(exchanges: 1)
        }
        let outcome = try await account.sync(exchanges: exchanges, through: overtaken)
        #expect(outcome == (exchanges == 1 ? .yielded : .completed))
        if exchanges == 1 {
            #expect(try await account.position() == .start(of: "generation-2"))
            #expect(try await account.sync() == .completed)
        }
        #expect(try await account.missing().isEmpty)
        #expect(try await account.waiting().isEmpty)
    }

    /// The late answer lists the projects from before the sharing. Stored, it would remove the new one
    /// with the page that is acknowledged already.
    @Test("An older answer neither ends a catch-up nor removes what it brought", arguments: [false, true])
    func catchUp(isEncrypted: Bool) async throws {
        let account = try await Account(isEncrypted: isEncrypted)
        let before = account.server.requests.count
        let sharing = CatchUp(server: account.server, pages: CatchUp.late)
        let stale = OvertakenTransport(account.server, answers: .before) {
            account.share(["team", "late"])
            try await account.sync(exchanges: 1, through: sharing)
        }
        #expect(try await account.sync(exchanges: 1, through: stale) == .yielded)
        #expect(try await account.position().backfillAck == 1)
        try await account.rename("step")

        // Nobody approved the edit of a shared task in the encrypted account.
        #expect(try await account.sync(through: sharing) == (isEncrypted ? .transferPaused : .completed))
        let registers = try await account.device.registerValues()
        for op in CatchUp.late.joined() where !(op.field == "title" && !isEncrypted) {
            #expect(registers["\(op.entity)/\(op.entityId)/\(op.field)"] == JSONCoding.encode(op.value))
        }
        #expect(account.sent == (isEncrypted ? [] : ["step.title"]))
        #expect(account.server.requests.dropFirst(before).prefix(4).map(\.backfillAck) == [0, 0, 1, 2])
    }

    @Test("What was deleted for good, or left with its project, stays away", arguments: [false, true])
    func removed(isEncrypted: Bool) async throws {
        let account = try await Account(isEncrypted: isEncrypted)
        account.write("gone")
        account.write("theirs", project: "team")
        let stale = OvertakenTransport(account.server, answers: .before) {
            account.server.purge("task", "gone")
            account.share([])
            try await account.sync()
        }
        #expect(try await account.sync(through: stale) == .completed)
        #expect(try await account.sync() == .completed)
        let tasks = try await account.device.tasks().map(\.id.rawValue)
        #expect(tasks.isEmpty)
        #expect(try await account.device.project("team") == nil)
    }

    // MARK: - Changes of this device

    /// The verdicts on the sent ops are not stored either. The same IDs go again, and the server
    /// counts the ones it took as duplicates.
    @Test("Accepted, refused and unsent changes are each settled once", arguments: [false, true])
    func changes(isEncrypted: Bool) async throws {
        let account = try await Account(isEncrypted: isEncrypted)
        let (server, device) = (account.server, account.device)
        for id in ["yes", "no", "later"] {
            account.write(id)
            server.write("task", id, "project_id", .null, ts: 5)
        }
        #expect(try await account.sync() == .completed)
        let applied = server.applied
        server.update { $0.refuse = { $0.entityId == "no" ? "forbidden" : nil } }
        try await account.rename("yes")
        try await account.rename("no")
        let ids = Set(try await device.store.pendingOps(.all, limit: nil).map(\.id.rawValue))
        let before = server.requests.count

        // The first request of an ordinary account with shared projects carries no changes.
        let first = isEncrypted ? 0 : 1
        let overtaken = OvertakenTransport(server, answers: .before, overtaken: first..<first + 1) {
            account.write("news", ts: 7)
            try await account.sync(exchanges: 1)
            try await account.rename("later")
        }
        #expect(try await account.sync(through: overtaken) == .completed)

        let requests = server.requests.dropFirst(before)
        if !isEncrypted {
            // After the lost answer the run asks for the server's generation first again.
            #expect(requests.map(\.ops.count) == [0, 2, 0, 0, 3])
        }
        #expect(Set(requests.flatMap(\.ops).filter { $0.entityId != "later" }.map(\.id)) == ids)
        #expect(server.applied == applied + 2)
        #expect(server.values("task", "no")["title"] == .string("Plain no"))
        #expect(try await account.missing().isEmpty)
        let left = try await device.store.pendingOps(.all, limit: nil)
        #expect(left.map(\.entity.id) == ["no"])
        #expect(left.first?.status.isRejected == true)
        #expect(try await device.store.task("yes")?.title == "Renamed yes")
        #expect(try await account.sync() == .completed)
        #expect(server.applied == applied + 2)
    }

    /// Refuses changes without a list of the shared projects from this run, as the app's transport does.
    private final class CheckedTransport: MembershipAwareTransport {
        let intentAccount = EncryptedServer.account
        let sessionID = UUID()
        /// The number of changes of each request that left, and whether the engine had such a list.
        let requests = Mutex<[(ops: Int, hasList: Bool)]>([])
        private let server: any SyncTransport

        init(_ server: any SyncTransport) { self.server = server }

        func exchange(_ request: SyncRequest) async throws -> SyncResponse {
            try await exchange(request, observation: nil, session: sessionID)
        }

        func exchange(
            _ request: SyncRequest, observation: MembershipObservation?, session: UUID
        ) async throws -> SyncResponse {
            guard request.ops.isEmpty || observation != nil else { throw SyncPreflightError.refreshMemberships }
            requests.withLock { $0.append((request.ops.count, observation != nil)) }
            return try await server.exchange(request)
        }
    }

    /// The other run can have read a newer list, for example one without a project.
    @Test("After a lost answer the shared projects are read again before changes are sent")
    func membershipsAgain() async throws {
        let account = try await Account(isEncrypted: true)
        account.write("open")
        #expect(try await account.sync() == .completed)
        try await account.rename("open")
        let transport = CheckedTransport(
            OvertakenTransport(account.server, answers: .before, overtaken: 1..<2) {
                account.write("news", ts: 7)
                try await account.pull()
            })
        #expect(await account.device.engine(transport).sync().outcome == .completed)
        #expect(transport.requests.withLock { $0.map(\.ops) } == [0, 1, 0, 1])
        #expect(transport.requests.withLock { $0.map(\.hasList) } == [false, true, false, true])
        #expect(try await account.waiting().isEmpty)
    }

    // MARK: - The next runs

    /// A write that fails, a task that is uploaded as the account's own, and then a project that is
    /// shared later, one after the other on the same store.
    @Test(
        "The next run recovers from a failed write, and a later sharing is still waited for",
        arguments: [false, true], [WriteStep.serverRowsWritten, .serverCursorAdvanced])
    func failedWrite(isEncrypted: Bool, step: WriteStep) async throws {
        let account = try await Account(isEncrypted: isEncrypted)
        let device = account.device
        let overtaken = OvertakenTransport(account.server, answers: .after) {
            account.server.restore(FakeSyncServer.State(), generation: "generation-2")
            account.write("open")
            try await account.sync(exchanges: 1)
            device.crash(at: step)
        }
        // The late answer writes nothing that could fail. The page asked for instead does.
        #expect(try await account.sync(through: overtaken) == .localStoreFailure)
        #expect(try await account.position() == .start(of: "generation-2"))
        #expect(try await account.sync() == .completed)
        #expect(try await account.missing().isEmpty)
        try await account.rename("open")
        #expect(try await account.sync() == .completed)
        #expect(account.sent.contains("open.title"))

        let sharing = CatchUp(server: account.server, pages: CatchUp.late)
        let stale = OvertakenTransport(account.server, answers: .before) {
            account.share(["team", "late"])
            device.crash(at: step)
            #expect(try await account.sync(exchanges: 1, through: sharing) == .localStoreFailure)
            #expect(try await account.position().backfillAck == 0)
            try await account.sync(exchanges: 1, through: sharing)
        }
        #expect(try await account.sync(exchanges: 1, through: stale) == .yielded)
        try await account.rename("step")
        try await device.edit("open", .priority, JSONCoding.encode(2))
        #expect(try await account.sync(through: sharing) == (isEncrypted ? .transferPaused : .completed))
        #expect(account.sent.contains("step.title") == !isEncrypted)
        #expect(try await device.registerValues()["task/step/project_id"] == JSONCoding.encode("late"))
        #expect(try await account.position().backfillAck == 2)
    }

    @Test("A run that is overtaken again and again ends, asking once more each time", arguments: [false, true])
    func overtakenRepeatedly(isEncrypted: Bool) async throws {
        let account = try await Account(isEncrypted: isEncrypted)
        account.write("open")
        #expect(try await account.sync() == .completed)
        try await account.rename("open")
        let before = account.server.requests.count
        let news = Mutex(0)
        let overtaken = OvertakenTransport(account.server, answers: .before, overtaken: 0..<5) {
            let index = news.withLock { news in
                news += 1
                return news
            }
            account.write("news-\(index)", ts: 10 + Int64(index))
            // Only a pull: the change stays for the run that is overtaken.
            try await account.pull()
        }
        #expect(try await account.sync(through: overtaken) == .completed)
        #expect(try await account.waiting().isEmpty)
        #expect(try await account.missing().isEmpty)
        let requests = account.server.requests.dropFirst(before)
        #expect(requests.count <= 5 + 5 + 3)
        #expect(requests.allSatisfy { $0.cursor > 0 })

        // Nothing is left to ask for.
        #expect(try await account.sync() == .completed)
        #expect(account.server.requests.count == before + requests.count + 1)
    }

    /// The restore made the account queue its own task again. An answer of the old server must not make
    /// it forget that the task is in no project: the restored server doesn't have the task, so no pull
    /// would tell, and every upload would wait for good.
    @Test("An answer of the server from before a restore doesn't undo it", arguments: [false, true])
    func olderGeneration(isEncrypted: Bool) async throws {
        let account = try await Account(isEncrypted: isEncrypted)
        let backup = account.server.backup()
        account.write("open")
        #expect(try await account.sync() == .completed)
        let late = OvertakenTransport(account.server, answers: .before) {
            account.server.restore(backup, generation: "generation-2")
            try await account.sync(exchanges: 1)
        }
        #expect(try await account.sync(through: late) == .completed)
        #expect(try await account.position().generation == "generation-2")
        try await account.rename("open")
        #expect(try await account.sync() == .completed)
        #expect(try await account.waiting().isEmpty)
        #expect(Set(account.server.values("task", "open").keys) == ["created_at", "title"])
    }

    /// The other run is done with the restored log, which ends at the same number.
    @Test("The same cursor in another generation is another place", arguments: [false, true])
    func sameCursor(isEncrypted: Bool) async throws {
        let account = try await Account(isEncrypted: isEncrypted)
        let cursor = try await account.position().cursor
        let late = OvertakenTransport(account.server, answers: .before) {
            account.server.restore(account.server.backup(), generation: "generation-2")
            let outcome = try await account.sync()
            #expect(outcome == .completed)
        }
        #expect(try await account.sync(through: late) == .completed)
        #expect(
            try await account.position() == .init(generation: "generation-2", cursor: cursor, backfillAck: 0))
        #expect(try await account.missing().isEmpty)
        #expect(try await account.waiting().isEmpty)
    }

    // MARK: - The shared projects

    /// The list of shared projects changes without the log, so the store is at the same place before and
    /// after. The late answer is from before the account shared its own `home`. Stored, it would delete
    /// the project here with the changes that wait, and no pull would bring it back.
    @Test("A project shared for the first time stays with its changes", arguments: [false, true], [false, true])
    func sharedMeanwhile(isEncrypted: Bool, sqlite: Bool) async throws {
        let account = try await Account(isEncrypted: isEncrypted, sqlite: sqlite)
        let (server, device) = (account.server, account.device)
        account.write("plan", project: "home")
        #expect(try await account.sync() == .completed)
        let start = try await account.position()
        let edit = Mutex<[OpID]>([])
        let stale = OvertakenTransport(server, answers: .before) {
            account.share(["team", "home"])
            #expect(try await account.sync() == .completed)
            #expect(try await account.position() == start)
            try await account.rename("plan")
            let queued = try await device.store.pendingOps(.all, limit: nil).map(\.id)
            edit.withLock { $0 = queued }
        }
        // Nobody approved the edit of a shared task in the encrypted account.
        #expect(try await account.sync(through: stale) == (isEncrypted ? .transferPaused : .completed))

        let ids = edit.withLock { $0 }
        #expect(ids.count == 1)
        // The next run finds nothing to repair.
        for _ in 0..<2 {
            #expect(try await device.project("home") != nil)
            #expect(try await device.store.task("plan")?.title == "Renamed plan")
            #expect(try await account.shared() == ["team", "home"])
            #expect(try await account.missing().isEmpty)
            #expect(try await device.store.read { try PurgedUnsentChanges.count($0) } == 0)
            #expect(try await device.store.pendingOps(.all, limit: nil).map(\.id) == (isEncrypted ? ids : []))
            #expect(server.requests.flatMap(\.ops).map(\.id) == (isEncrypted ? [] : ids.map(\.rawValue)))
            try await account.sync()
        }
    }

    /// The run ends right after the late answer, and the next one is a new engine as after a restart. A
    /// store that only 1.0 wrote doesn't say which answer it had last.
    @Test("Nor does it go when the app stops there, or was on 1.0 before", arguments: [false, true], [false, true])
    func sharedBeforeRestart(isEncrypted: Bool, wasOlder: Bool) async throws {
        let account = try await Account(isEncrypted: isEncrypted)
        account.write("plan", project: "home")
        #expect(try await account.sync() == .completed)
        if wasOlder { try await account.device.store.write { try $0.setSyncMetadata(nil, for: "last_answer") } }
        let stale = OvertakenTransport(account.server, answers: .before) {
            account.share(["team", "home"])
            account.device.crash(at: .serverCursorAdvanced)
            let failed = try await account.sync()
            #expect(failed == .localStoreFailure)
            #expect(try await account.shared() == ["team"])
            #expect(try await account.sync() == .completed)
        }
        #expect(try await account.sync(exchanges: 1, through: stale) == .yielded)
        #expect(try await account.shared() == ["team", "home"])
        #expect(try await account.sync() == .completed)
        #expect(try await account.device.project("home") != nil)
        #expect(try await account.device.store.task("plan") != nil)

        // A later answer without a project still removes it.
        account.share(["home"])
        #expect(try await account.sync() == .completed)
        #expect(try await account.device.project("team") == nil)
        #expect(try await account.device.project("home") != nil)
    }

    /// The other run stores the same list again, so only the late answer shows that there was another one.
    /// Stored, it would list `home` as shared, and the answer after it would delete the project.
    @Test("A sharing that was over again doesn't come back", arguments: [false, true])
    func sharingEnded(isEncrypted: Bool) async throws {
        let account = try await Account(isEncrypted: isEncrypted)
        account.write("plan", project: "home")
        #expect(try await account.sync() == .completed)
        account.share(["team", "home"])
        let stale = OvertakenTransport(account.server, answers: .before) {
            account.share(["team"])
            let outcome = try await account.sync()
            #expect(outcome == .completed)
        }
        #expect(try await account.sync(through: stale) == .completed)
        #expect(try await account.shared() == ["team"])
        #expect(try await account.sync() == .completed)
        #expect(try await account.device.project("home") != nil)
        #expect(try await account.device.store.task("plan") != nil)
    }

    @Test("An older role in a shared project doesn't come back either", arguments: [false, true])
    func olderRole(isEncrypted: Bool) async throws {
        let account = try await Account(isEncrypted: isEncrypted)
        @Sendable func setRole(_ role: String) {
            account.server.update {
                $0.membershipObjects = [OwnerSetup.membership("team", role: role, owner: "user-2")]
            }
        }
        setRole("editor")
        let stale = OvertakenTransport(account.server, answers: .before) {
            setRole("viewer")
            try await account.sync()
        }
        #expect(try await account.sync(through: stale) == .completed)
        #expect(try await account.device.store.read { try TeamDirectory.read($0) }.map(\.role) == [.viewer])
    }

    /// Here the late answer has the newer list. Nothing tells which one is newer, so the run asks again.
    @Test("Access that really ended is noticed in the same run", arguments: [false, true])
    func accessEnded(isEncrypted: Bool) async throws {
        let account = try await Account(isEncrypted: isEncrypted)
        account.write("theirs", project: "team")
        #expect(try await account.sync() == .completed)
        let before = account.server.requests.count
        let late = OvertakenTransport(account.server, answers: .after) {
            let outcome = try await account.sync()
            #expect(outcome == .completed)
            account.share([])
        }
        #expect(try await account.sync(through: late) == .completed)
        #expect(account.server.requests.count <= before + 3)
        #expect(try await account.shared() == [])
        #expect(try await account.device.project("team") == nil)
        #expect(try await account.device.store.task("theirs") == nil)
    }

    /// The server decided about the change with the answer that is dropped. It took it after the other
    /// run's request, or refused it before that: either way the other run's answer moves nothing.
    @Test("A change sent with the dropped answer is settled once", arguments: [false, true], [false, true])
    func changesOfDroppedAnswer(isEncrypted: Bool, isRefused: Bool) async throws {
        let account = try await Account(isEncrypted: isEncrypted)
        let server = account.server
        account.write("open")
        #expect(try await account.sync() == .completed)
        try await account.rename("open")
        let ids = try await account.device.store.pendingOps(.all, limit: nil).map(\.id.rawValue)
        if isRefused { server.update { $0.refuse = { _ in "forbidden" } } }
        let (before, applied) = (server.requests.count, server.applied)
        // The first request of an ordinary account with shared projects carries no changes.
        let first = isEncrypted ? 0 : 1
        let late = OvertakenTransport(
            server, answers: isRefused ? .before : .after, overtaken: first..<first + 1
        ) {
            if isRefused { account.share(["team", "home"]) }
            // Only a pull: the change stays for the run that is overtaken.
            try await account.pull()
            account.share(["team", "home"])
        }
        #expect(try await account.sync(through: late) == .completed)
        #expect(server.requests.dropFirst(before).flatMap(\.ops).map(\.id) == ids + ids)
        #expect(server.applied == applied + (isRefused ? 0 : 1))
        let left = try await account.device.store.pendingOps(.all, limit: nil)
        #expect(left.map(\.id.rawValue) == (isRefused ? ids : []))
        #expect(left.allSatisfy { $0.status.isRejected })
        #expect(try await account.device.store.task("open")?.title == (isRefused ? "Plain open" : "Renamed open"))
        #expect(try await account.shared() == ["team", "home"])
        #expect(try await account.device.project("home") != nil)
    }

    @Test("Overlapping answers with the same list are not asked for again", arguments: [false, true])
    func idle(isEncrypted: Bool) async throws {
        let account = try await Account(isEncrypted: isEncrypted)
        let before = account.server.requests.count
        let late = OvertakenTransport(account.server, answers: .before) {
            let outcome = try await account.sync()
            #expect(outcome == .completed)
        }
        #expect(try await account.sync(through: late) == .completed)
        #expect(account.server.requests.count == before + 2)
    }

    /// Two runs at once on a server that always has more but never moves on, and names other shared
    /// projects each time.
    @Test("Two runs that overtake each other in turn come to an end", arguments: [false, true])
    func crossing(isEncrypted: Bool) async throws {
        let account = try await Account(isEncrypted: isEncrypted)
        let crossing = Crossing(account.server)
        @Sendable func run(_ index: Int) async throws -> SyncRunReport.Outcome {
            defer { crossing.end(index) }
            return try await account.sync(through: crossing.line(index))
        }
        async let one = run(0)
        async let other = run(1)
        #expect(try await [one, other] == [.stalled, .stalled])
        #expect(crossing.answers <= 30)
    }
}
#endif
