#if canImport(CryptoKit)
import CryptoKit
import Foundation
import OpenTodoAPI
import OpenTodoModel
import Synchronization
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// OpenTodo 1.25.1 logs no `project_id` for a task made over REST with only a title, nor for a
/// note turned into a task (issue #81). An encrypted account could never place an edit of one, and
/// that held back every upload. Such a task is in the Inbox only when the whole log was read and
/// names no project. Synthetic data only.
@Suite("Tasks of which the server's log names no project (issue #81)")
struct UnfiledTasksTests {
    /// An encrypted account, which owns `home` and shares `team`, and one device of it.
    private struct Setup {
        let server = FakeSyncServer()
        let device: Device
        let key = SymmetricKey(size: .bits256)

        init(isShared: Bool = true) async throws {
            device = try Device(sqlite: "opentodo-apple:device-a")
            server.update { $0.membershipObjects = isShared ? [OwnerSetup.membership("team", owner: "user-1")] : [] }
            server.write("project", "home", "name", .string("Home"), ts: 1)
            server.write("project", "team", "name", .string("Team"), ts: 1)
            try await device.store.write { tx in
                try tx.setSyncMetadata(
                    Data(EncryptedServer.account.user.utf8), for: StoreScopeEvidence.accountUserIDKey)
            }
            try await setEncrypted(true)
        }

        func setEncrypted(_ isEncrypted: Bool) async throws {
            try await device.store.write { tx in
                try tx.setSyncMetadata(isEncrypted ? Data([1]) : nil, for: EncryptedRestoreReplay.encryptionMarkerKey)
            }
        }

        /// What the server logs for `POST /tasks` with only a title.
        func rest(_ id: String, ts: Int64 = 5) {
            server.write("task", id, "created_at", .number(Double(ts)), ts: ts)
            server.write("task", id, "title", .string("Plain \(id)"), ts: ts)
            server.write("task", id, "created_by", .string("user-1"), ts: ts)
        }

        /// A whole run of a new engine, as after a relaunch, or one that stops after `exchanges`.
        @discardableResult
        func sync(exchanges: Int = 100, through transport: (any SyncTransport)? = nil) async throws
            -> SyncRunReport.Outcome
        {
            var configuration = SyncEngineConfiguration.tests
            configuration.maximumExchangesPerRun = exchanges
            let encrypted = try EncryptedServer(transport ?? server, device: device, key: key)
            return await device.engine(encrypted, configuration: configuration).sync().outcome
        }

        /// A run of 1.0, which knows neither the encryption nor what 1.1 keeps in the store.
        func syncOlderVersion(exchanges: Int = 100) async throws {
            try await setEncrypted(false)
            var configuration = SyncEngineConfiguration.tests
            configuration.maximumExchangesPerRun = exchanges
            await device.engine(server, configuration: configuration).sync()
            try await setEncrypted(true)
        }

        func rename(_ id: String) async throws {
            try await device.edit(id, .title, JSONCoding.encode("Renamed \(id)"))
        }

        /// The fields the server got from this device, as `entity ID.field`.
        var sent: Set<String> { Set(server.requests.flatMap(\.ops).map { "\($0.entityId).\($0.field)" }) }
        var pullsFromZero: Int { server.requests.count { $0.cursor == 0 } }

        func waiting() async throws -> Set<String> {
            Set(try await device.store.pendingOps(.all, limit: nil).map { "\($0.entity.id).\($0.field)" })
        }

        func proven() async throws -> Set<String> { try await device.store.read { try UnfiledTasks.proven(in: $0) } }
    }

    enum Edit: CaseIterable, Sendable {
        case finish, rename, addSubtask
    }

    @Test(
        "Every edit of one is uploaded sealed, with all other changes, also after a restart",
        arguments: Edit.allCases)
    func uploads(edit: Edit) async throws {
        let setup = try await Setup()
        let (device, server) = (setup.device, setup.server)
        setup.rest("open")
        server.write("task", "web", "title", .string("Plain web"), ts: 5)
        server.write("task", "web", "project_id", .null, ts: 5)
        #expect(try await setup.sync() == .completed)

        switch edit {
        case .finish: try await device.edit("open", .completedAt, JSONCoding.encode(1_773_223_200_000))
        case .rename: try await setup.rename("open")
        case .addSubtask:
            try await device.op(.task("step"), "created_at", JSONCoding.encode(1_773_223_200_000))
            try await device.op(.task("step"), "project_id", JSONCoding.encode(JSONValue.null))
            try await device.op(.task("step"), "parent_id", JSONCoding.encode("open"))
            try await device.op(.task("step"), "title", JSONCoding.encode("Step"))
        }
        try await setup.rename("web")
        try await device.createTask("new", title: "New here")
        #expect(try await setup.sync() == .completed)
        #expect(try await setup.waiting().isEmpty)

        // Another one arrives later, and this device is started again.
        setup.rest("later", ts: 6)
        #expect(try await setup.sync() == .completed)
        try await setup.rename("later")
        #expect(try await setup.sync() == .completed)
        #expect(try await setup.waiting().isEmpty)

        let field =
            switch edit {
            case .finish: "open.completed_at"
            case .rename: "open.title"
            case .addSubtask: "step.parent_id"
            }
        #expect(setup.sent.isSuperset(of: [field, "web.title", "new.title", "later.title"]))
        // Dayline tells the server nothing about where such a task belongs, and no text openly.
        #expect(setup.sent.isDisjoint(with: ["open.project_id", "later.project_id"]))
        #expect(server.values("task", "later")["project_id"] == nil)
        for op in server.requests.flatMap(\.ops) where op.field == "title" {
            guard case .string(let text) = op.value else { throw SimulatedCrash() }
            #expect(text.hasPrefix("enc:v1:"))
        }
        #expect(setup.pullsFromZero == 1)
    }

    // MARK: - Pulls that are not complete

    @Test(
        "Nothing is sent while pages are missing: a later one can still name the project",
        arguments: ["home", "team"], [true, false])
    func unfinishedPull(project: String, isFirstCopy: Bool) async throws {
        let setup = try await Setup()
        if !isFirstCopy { #expect(try await setup.sync() == .completed) }
        setup.server.update { $0.pageSize = 1 }
        setup.rest("open")
        setup.server.write("task", "open", "project_id", .string(project), ts: 5)
        // Three runs that are cut off, each after another page.
        for _ in 0..<(isFirstCopy ? 5 : 3) { #expect(try await setup.sync(exchanges: 1) == .yielded) }
        #expect(try await setup.device.registerValues()["task/open/project_id"] == nil)
        try await setup.rename("open")
        for _ in 0..<2 {
            try await setup.sync(exchanges: 1)
            #expect(setup.sent.isEmpty)
        }
        let outcome = try await setup.sync()
        // In the shared project nobody approved the edit.
        #expect(outcome == (project == "home" ? .completed : .transferPaused))
        #expect(setup.sent == (project == "home" ? ["open.title"] : []))
    }

    /// Answers with one page after the other, then with the last one again.
    private final class Pages: SyncTransport {
        private let pages: Mutex<[String]>
        let requests = Mutex<[SyncRequest]>([])

        init(_ pages: [String]) { self.pages = Mutex(pages) }

        func exchange(_ request: SyncRequest) async throws -> SyncResponse {
            requests.withLock { $0.append(request) }
            let page = pages.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] }
            var answer = try JSONDecoder().decode([String: JSONValue].self, from: Data(page.utf8))
            answer["applied"] = .number(Double(request.ops.count))
            answer["serverTime"] = .number(1_773_223_200_000)
            answer["generation"] = .string("generation-1")
            return try JSONDecoder().decode(SyncResponse.self, from: JSONCoding.encode(answer))
        }
    }

    /// Catch-up pages of a new member keep the cursor and only count `backfillSeq` up (measured on
    /// 1.25.1), so the cursor alone doesn't show that something is missing.
    @Test("Catch-up pages with an unchanged cursor leave the project open until the last one")
    func catchUp() async throws {
        let setup = try await Setup()
        #expect(try await setup.sync() == .completed)
        let cursor = try await setup.device.store.syncCheckpoint().cursor
        let op = #"{"entity":"task","entityId":"open","ts":5,"device":"web-device","id":"#
        let pages = Pages([
            #"{"cursor":\#(cursor),"hasMore":true,"backfillSeq":1,"ops":[\#(op)"a","field":"created_at","value":5},\#(op)"b","field":"title","value":"Team step"}]}"#,
            #"{"cursor":\#(cursor),"hasMore":true,"backfillSeq":2,"ops":[]}"#,
            #"{"cursor":\#(cursor),"hasMore":true,"backfillSeq":3,"ops":[\#(op)"c","field":"project_id","value":"team"}]}"#,
            #"{"cursor":\#(cursor),"hasMore":false,"ops":[]}"#,
        ])
        try await setup.sync(exchanges: 1, through: pages)
        try await setup.rename("open")
        for _ in 0..<4 { try await setup.sync(exchanges: 2, through: pages) }
        #expect(try await setup.device.registerValues()["task/open/project_id"] == JSONCoding.encode("team"))
        #expect(pages.requests.withLock { $0.allSatisfy(\.ops.isEmpty) })
        #expect(try await setup.waiting() == ["open.title"])
    }

    // MARK: - Data this version did not pull

    @Test("What 1.0 pulled is read once more from the start, only once", arguments: [true, false])
    func olderData(isRollback: Bool) async throws {
        let setup = try await Setup()
        if isRollback { #expect(try await setup.sync() == .completed) }
        setup.rest("open")
        try await setup.syncOlderVersion()
        let before = setup.pullsFromZero
        try await setup.rename("open")
        #expect(try await setup.sync() == .completed)
        #expect(setup.sent == ["open.title"])
        #expect(setup.pullsFromZero == before + 1)

        try await setup.device.edit("open", .priority, JSONCoding.encode(2))
        #expect(try await setup.sync() == .completed)
        #expect(setup.sent == ["open.title", "open.priority"])
        #expect(setup.pullsFromZero == before + 1)
    }

    @Test("After a page that 1.0 stored nothing is known until the log was read again", arguments: [true, false])
    func pageOfOlderVersion(isKnown: Bool) async throws {
        let setup = try await Setup()
        if isKnown { setup.rest("open") }
        #expect(try await setup.sync() == .completed)
        setup.server.update { $0.pageSize = 2 }
        setup.rest(isKnown ? "other" : "open", ts: 6)
        setup.server.write("task", "open", "project_id", .string("team"), ts: 5)
        try await setup.syncOlderVersion(exchanges: 1)
        #expect(try await setup.device.registerValues()["task/open/title"] != nil)
        try await setup.rename("open")
        for _ in 0..<3 {
            try await setup.sync(exchanges: 1)
            #expect(setup.sent.isEmpty)
        }
        #expect(try await setup.sync() == .transferPaused)
        #expect(setup.sent.isEmpty)
    }

    @Test("A record that cannot be read proves nothing and is made anew")
    func damagedRecord() async throws {
        let setup = try await Setup()
        setup.rest("open")
        #expect(try await setup.sync() == .completed)
        try await setup.device.store.write { try $0.setSyncMetadata(Data("?".utf8), for: "unfiled_tasks") }
        try await setup.rename("open")
        #expect(try await setup.sync() == .completed)
        #expect(setup.sent == ["open.title"])
        #expect(setup.pullsFromZero == 2)
    }

    // MARK: - A restored server

    @Test("After a restore it stays known, whether the backup has the task or not", arguments: [true, false])
    func restore(hasTask: Bool) async throws {
        let setup = try await Setup()
        let empty = setup.server.backup()
        setup.rest("open")
        #expect(try await setup.sync() == .completed)
        setup.server.restore(hasTask ? setup.server.backup() : empty, generation: "generation-2")
        try await setup.rename("open")
        #expect(try await setup.sync() == .completed)
        #expect(try await setup.waiting().isEmpty)
        #expect(setup.sent.contains("open.title"))
        #expect(setup.sent.isDisjoint(with: ["open.project_id"]))
    }

    @Test("A restore during a pull proves nothing about what only the old server had", arguments: [true, false])
    func restoreDuringPull(isShared: Bool) async throws {
        let setup = try await Setup(isShared: isShared)
        let empty = setup.server.backup()
        #expect(try await setup.sync() == .completed)
        setup.server.update { $0.pageSize = 2 }
        setup.rest("open")
        #expect(try await setup.sync(exchanges: 1) == .yielded)
        setup.server.restore(empty, generation: "generation-2")
        try await setup.rename("open")
        for _ in 0..<3 { try await setup.sync() }
        #expect(setup.sent.allSatisfy { !$0.hasPrefix("open.") })
        #expect(try await setup.waiting().contains("open.title"))
        // Nor does it make the account start over again and again.
        #expect(setup.pullsFromZero <= 3)
    }

    /// Another run saw the restore first and went back to the start of the new log. The answer to a
    /// request from before that leaves out everything up to its old place, the task's project too. The
    /// rest of the task can be in that answer or come later, when nothing shows the gap any more.
    @Test(
        "An answer from further on than the store is by now leaves no gap",
        arguments: ["home", "team"], [true, false])
    func overtakenAnswer(project: String, isInAnswer: Bool) async throws {
        let setup = try await Setup()
        #expect(try await setup.sync() == .completed)
        let overtaken = OvertakenTransport(setup.server, answers: .after) {
            setup.server.restore(FakeSyncServer.State(), generation: "generation-2")
            setup.server.write("task", "open", "project_id", .string(project), ts: 5)
            setup.server.write("project", "home", "color", .string("blue"), ts: 5)
            if isInAnswer { setup.rest("open") }
            try await setup.sync(exchanges: 1)
        }
        #expect(try await setup.sync(exchanges: 1, through: overtaken) == .yielded)
        #expect(try await setup.device.store.syncCheckpoint().cursor == 0)
        #expect(try await setup.proven().isEmpty)

        if !isInAnswer { setup.rest("open") }
        #expect(try await setup.sync() == .completed)
        #expect(try await setup.device.registerValues()["task/open/project_id"] == JSONCoding.encode(project))
        try await setup.rename("open")
        for _ in 0..<2 { #expect(try await setup.sync() == (project == "home" ? .completed : .transferPaused)) }
        #expect(setup.sent.contains("open.title") == (project == "home"))
        #expect(setup.pullsFromZero <= 3)
    }

    /// Catch-up pages keep the cursor, so only their number shows that the store went on.
    @Test("An answer from before a catch-up doesn't end it", arguments: ["home", "team"])
    func staleAnswerDuringCatchUp(project: String) async throws {
        let setup = try await Setup()
        #expect(try await setup.sync() == .completed)
        let cursor = try await setup.device.store.syncCheckpoint().cursor
        let op = #"{"entity":"task","entityId":"open","ts":5,"device":"web-device","id":"#
        let end = #"{"cursor":\#(cursor),"hasMore":false,"ops":[]}"#
        let first = Pages([
            #"{"cursor":\#(cursor),"hasMore":true,"backfillSeq":1,"ops":[\#(op)"a","field":"created_at","value":5},\#(op)"b","field":"title","value":"Team step"}]}"#
        ])
        let stale = OvertakenTransport(Pages([end]), answers: .before) {
            try await setup.sync(exchanges: 1, through: first)
        }
        #expect(try await setup.sync(exchanges: 1, through: stale) == .yielded)
        #expect(try await setup.device.registerValues()["task/open/title"] != nil)
        #expect(try await setup.proven().isEmpty)

        try await setup.rename("open")
        let rest = Pages([
            #"{"cursor":\#(cursor),"hasMore":true,"backfillSeq":2,"ops":[\#(op)"c","field":"project_id","value":"\#(project)"}]}"#,
            end,
        ])
        // The upload is refused before it leaves, and a pull goes out instead.
        #expect(try await setup.sync(exchanges: 2, through: rest) == .yielded)
        let request = try #require(rest.requests.withLock { $0.first })
        #expect(request.ops.isEmpty)
        #expect(request.backfillAck == 1)
        #expect(try await setup.sync(through: rest) == (project == "home" ? .completed : .transferPaused))
        let sent = rest.requests.withLock { $0.flatMap(\.ops).map(\.field) }
        #expect(sent == (project == "home" ? ["title"] : []))
    }

    // MARK: - Conflicts

    enum Doubt: CaseIterable, Sendable {
        /// The server says that it is part of a series, or below a task of the shared project.
        case series, sharedParent
        /// The user moved it into the shared project before the account was encrypted.
        case moveIntoSharedProject, moveBelowSharedTask
    }

    @Test("Anything that names another place still decides", arguments: Doubt.allCases)
    func conflicts(doubt: Doubt) async throws {
        let setup = try await Setup()
        setup.rest("open")
        setup.server.write("task", "plan", "project_id", .string("team"), ts: 5)
        switch doubt {
        case .series: setup.server.write("task", "open", "series_id", .string("elsewhere"), ts: 5)
        case .sharedParent: setup.server.write("task", "open", "parent_id", .string("plan"), ts: 5)
        case .moveIntoSharedProject, .moveBelowSharedTask: break
        }
        #expect(try await setup.sync() == .completed)
        switch doubt {
        case .moveIntoSharedProject: try await setup.device.edit("open", .projectID, JSONCoding.encode("team"))
        case .moveBelowSharedTask: try await setup.device.edit("open", .parentID, JSONCoding.encode("plan"))
        case .series, .sharedParent: break
        }
        try await setup.rename("open")
        for _ in 0..<2 { #expect(try await setup.sync() == .transferPaused) }
        #expect(setup.sent.isEmpty)
        #expect(try await setup.waiting().contains("open.title"))
    }

    /// The server doesn't send a device its own changes back, so a pull would not show the move.
    @Test("A move the server may have taken is not forgotten when the device drops it", arguments: [true, false])
    func droppedMove(isRefused: Bool) async throws {
        let setup = try await Setup()
        setup.rest("open")
        setup.rest("other")
        #expect(try await setup.sync() == .completed)
        try await setup.device.edit("open", .projectID, JSONCoding.encode("home"))
        if isRefused {
            setup.server.update { $0.refuse = { $0.field == "project_id" ? "scope_change" : nil } }
            #expect(try await setup.sync() == .completed)
        } else {
            setup.server.update { $0.faults = [.lostResponse] }
            try await setup.sync()
        }
        try await setup.device.store.write { tx in
            try tx.removePendingOps(tx.pendingOps(.all, limit: nil).map(\.id))
        }
        try await setup.rename("open")
        // Not even a new pull from the start tells, as after a page that 1.0 stored.
        try await setup.device.store.write { tx in
            var checkpoint = try tx.syncCheckpoint()
            checkpoint.cursor -= 1
            try tx.setSyncCheckpoint(checkpoint)
        }
        let outcome = try await setup.sync()
        #expect(setup.pullsFromZero == 2)
        #expect(outcome == (isRefused ? .completed : .transferPaused))
        #expect(setup.sent.contains("open.title") == isRefused)
    }
}
#endif
