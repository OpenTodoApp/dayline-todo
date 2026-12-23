import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// The warning about shared projects that a server restore took from the account (issue #81):
/// it appears with their removal, once, and never for an ordinary revocation. No later page of
/// the pull brings anything of them back. Synthetic data only.
@Suite("Shared projects lost in a server restore (issue #81)")
struct RestoreAccessLossTests {
    private struct Setup {
        var server: FakeSyncServer
        var device: Device
        /// What a restore brings back: from before the server had anything, unless a test
        /// says otherwise.
        var backup: FakeSyncServer.State

        /// The server comes back with ``backup`` under `generation`, with these memberships.
        func restore(_ generation: String = "generation-2", memberships: [String]?) {
            server.restore(backup, generation: generation)
            server.update { $0.memberships = memberships }
        }

        /// A whole run of a new engine, as after a relaunch.
        func sync() async {
            await device.engine(server).sync()
        }

        /// One exchange of a new engine: after a restore, the first one only learns of it.
        func exchangeOnce() async {
            var configuration = SyncEngineConfiguration.tests
            configuration.maximumExchangesPerRun = 1
            await device.engine(server, configuration: configuration).sync()
        }

        func notice() async throws -> RestoreAccessNotice? {
            try await device.store.read { tx in try RestoreAccessLoss.notice(tx) }
        }

        func dismiss(_ notice: RestoreAccessNotice) async throws {
            try await device.store.write { tx in try RestoreAccessLoss.dismiss(notice.id, in: tx) }
        }

        func stored() async throws -> Data? {
            try await device.store.read { tx in try tx.syncMetadata(RestoreAccessLoss.key) }
        }

        func has(_ project: String) async throws -> Bool {
            try await device.project(project) != nil
        }

        func guarded() async throws -> Data? {
            try await device.store.read { tx in try tx.syncMetadata(RestoreAccessGuard.key) }
        }

        /// IDs that contain `text`, of anything in a register or the outbox.
        func traces(of text: String) async throws -> Set<String> {
            let ids = try await device.store.read { tx in
                try tx.fieldRegisters().map(\.entity.id) + tx.pendingOps(.all, limit: nil).map(\.entity.id)
            }
            return Set(ids.filter { $0.contains(text) })
        }

        /// The rest of the pull, a relaunch per page, with `check` after each.
        /// - Returns: how many pages there were.
        func pullRest(_ check: () async throws -> Void) async throws -> Int {
            var pages = 0
            while try await device.store.syncCheckpoint().cursor < server.latestSeq, pages < 50 {
                await exchangeOnce()
                pages += 1
                try await check()
            }
            return pages
        }
    }

    /// A device that has the personal project `home` and `shared`, each shared one with a task.
    private func makeSetup(shared: [String] = ["reno"], sqlite: Bool = false) async throws -> Setup {
        let server = FakeSyncServer()
        let backup = server.backup()
        server.update { $0.memberships = shared }
        server.write("project", "home", "name", .string("Home"), ts: 2)
        for project in shared {
            server.write("project", project, "name", .string("Secret plan"), ts: 2)
            server.write("task", "\(project)-task", "title", .string("Secret step"), ts: 3)
            server.write("task", "\(project)-task", "project_id", .string(project), ts: 3)
        }
        let device = try sqlite ? Device(sqlite: "opentodo-apple:device-a") : Device("opentodo-apple:device-a")
        let setup = Setup(server: server, device: device, backup: backup)
        await setup.sync()
        for project in ["home"] + shared { #expect(try await setup.has(project)) }
        #expect(try await setup.notice() == nil)
        return setup
    }

    // MARK: - After a restore

    @Test("A shared project the restored server no longer lists goes, with one warning", arguments: [false, true])
    func restoreEndsAccess(sqlite: Bool) async throws {
        let setup = try await makeSetup(sqlite: sqlite)
        setup.restore(memberships: [])

        await setup.sync()

        #expect(try await setup.has("reno") == false)
        #expect(try await setup.device.store.task("reno-task") == nil)
        #expect(try await setup.has("home"))
        let notice = try #require(try await setup.notice())

        // Neither more syncs nor another restore that takes nothing repeat it.
        await setup.sync()
        #expect(try await setup.notice() == notice)
        setup.restore("generation-3", memberships: [])
        await setup.sync()
        #expect(try await setup.notice() == notice)
    }

    /// The first answer after the restore takes the moves, then this device sends back every
    /// stored field with its old clock. The old `project_id` is accepted too, but it wins nothing.
    @Test("A task moved right before the restore goes with the project it is in now", arguments: [false, true])
    func movedBeforeRestore(sqlite: Bool) async throws {
        let setup = try await makeSetup(sqlite: sqlite)
        setup.server.write("task", "chore", "title", .string("Water the plants"), ts: 3)
        setup.server.write("task", "chore", "project_id", .string("home"), ts: 3)
        await setup.sync()
        try await setup.device.edit("reno-task", .projectID, JSONCoding.encode("home"))
        try await setup.device.edit("chore", .projectID, JSONCoding.encode("reno"))
        setup.restore(memberships: [])

        await setup.sync()

        #expect(try await setup.has("reno") == false)
        #expect(try await setup.notice() != nil)
        #expect(try await setup.device.store.task("reno-task")?.projectID == "home")
        #expect(try await setup.device.store.task("chore") == nil)
        #expect(try await setup.traces(of: "chore").isEmpty)
        let guarded = String(decoding: try #require(try await setup.guarded()), as: UTF8.self)
        #expect(guarded.contains("chore"))
        #expect(!guarded.contains("reno-task"))

        // So later changes of the kept task still arrive.
        setup.server.write("task", "reno-task", "title", .string("Revised step"), ts: 60)
        await setup.sync()
        #expect(try await setup.device.store.task("reno-task")?.title == "Revised step")
    }

    @Test("The warning waits for the pull that removes the project, also over a relaunch", arguments: [false, true])
    func delayedPull(sqlite: Bool) async throws {
        let setup = try await makeSetup(sqlite: sqlite)
        setup.restore(memberships: [])

        await setup.exchangeOnce()
        #expect(try await setup.device.store.syncCheckpoint().generation == "generation-2")
        #expect(try await setup.has("reno"))
        #expect(try await setup.notice() == nil)

        setup.server.update { $0.faults = [.offline] }
        await setup.exchangeOnce()
        #expect(try await setup.has("reno"))
        #expect(try await setup.notice() == nil)

        await setup.exchangeOnce()
        #expect(try await setup.has("reno") == false)
        #expect(try await setup.notice() != nil)
    }

    @Test("While the restored server lists no memberships, nothing is removed and nothing is said")
    func membershipsLater() async throws {
        let setup = try await makeSetup()
        setup.restore(memberships: nil)

        await setup.sync()
        #expect(try await setup.has("reno"))
        #expect(try await setup.notice() == nil)

        setup.server.update { $0.memberships = [] }
        await setup.sync()
        #expect(try await setup.has("reno") == false)
        #expect(try await setup.notice() != nil)
    }

    @Test("The removal and its warning are stored together or not at all", arguments: [false, true])
    func crash(sqlite: Bool) async throws {
        let setup = try await makeSetup(sqlite: sqlite)
        setup.restore(memberships: [])
        await setup.exchangeOnce()

        setup.device.crash(at: .serverPurgesApplied)
        await setup.exchangeOnce()
        #expect(try await setup.has("reno"))
        #expect(try await setup.notice() == nil)

        await setup.sync()
        #expect(try await setup.has("reno") == false)
        #expect(try await setup.notice() != nil)
    }

    // MARK: - Ordinary revocation

    @Test("Access that ends without a restore gives no warning, at once and as before")
    func revocation() async throws {
        let setup = try await makeSetup()
        setup.server.update { $0.memberships = [] }

        await setup.exchangeOnce()

        #expect(try await setup.has("reno") == false)
        #expect(try await setup.notice() == nil)
        #expect(try await setup.stored() == nil)
        #expect(try await setup.guarded() == nil)
    }

    @Test("Access that ends takes what the same answer still holds of the project", arguments: [false, true])
    func revocationWithContent(sqlite: Bool) async throws {
        let setup = try await makeSetup(sqlite: sqlite)
        setup.server.write("project", "reno", "name", .string("Secret plan B"), ts: 50)
        setup.server.write("task", "late", "title", .string("Secret step B"), ts: 50)
        setup.server.write("task", "late", "project_id", .string("reno"), ts: 50)
        setup.server.update { $0.memberships = [] }

        await setup.exchangeOnce()
        for _ in 0..<2 {
            #expect(try await setup.has("reno") == false)
            #expect(try await setup.has("home"))
            let known = try await setup.device.registerValues().keys
            #expect(!known.contains { $0.contains("reno") || $0.contains("late") })
            #expect(try await setup.notice() == nil)
            #expect(try await setup.stored() == nil)
            // The next sync brings nothing of it back.
            await setup.sync()
        }
    }

    @Test("What a restore takes from one account changes nothing in another", arguments: [false, true])
    func otherAccount(sqlite: Bool) async throws {
        let restored = try await makeSetup(sqlite: sqlite)
        let other = try await makeSetup(sqlite: sqlite)
        restored.restore(memberships: [])
        await restored.sync()
        await other.sync()

        let notice = try #require(try await restored.notice())
        #expect(try await restored.has("reno") == false)
        #expect(try await other.has("reno"))
        #expect(try await other.device.store.task("reno-task") != nil)
        #expect(try await other.stored() == nil)

        // The other account's access to a project of the same ID ends without a restore.
        other.server.update { $0.memberships = [] }
        await other.sync()
        #expect(try await other.has("reno") == false)
        #expect(try await other.notice() == nil)
        #expect(try await restored.notice() == notice)
    }

    @Test("Access that ends after a restore kept it gives no warning", arguments: [false, true])
    func revocationAfterRestore(duringPull: Bool) async throws {
        let setup = try await makeSetup()
        setup.restore(memberships: ["reno"])
        if duringPull { await setup.exchangeOnce() } else { await setup.sync() }
        #expect(try await setup.has("reno"))

        setup.server.update { $0.memberships = [] }
        await setup.exchangeOnce()

        #expect(try await setup.has("reno") == false)
        #expect(try await setup.notice() == nil)
        #expect(try await setup.stored() == nil)
    }

    @Test("Of several projects, only the one the restore took counts")
    func restoreAndRevocation() async throws {
        let setup = try await makeSetup(shared: ["club", "reno"])
        setup.restore(memberships: ["club"])
        await setup.exchangeOnce()
        setup.server.update { $0.memberships = [] }

        await setup.sync()

        #expect(try await setup.has("club") == false)
        #expect(try await setup.has("reno") == false)
        let data = try #require(try await setup.stored())
        let record = try JSONDecoder().decode(RestoreAccessLoss.Record.self, from: data)
        #expect(record.removed == ["reno"])
        #expect(record.awaited.isEmpty)
    }

    @Test("A project the server deleted gives no warning", arguments: [false, true])
    func deletedProject(membershipsLater: Bool) async throws {
        let setup = try await makeSetup()
        setup.restore(memberships: membershipsLater ? nil : [])
        setup.server.purge("project", "reno")

        await setup.sync()
        #expect(try await setup.has("reno") == false)
        #expect(try await setup.notice() == nil)

        setup.server.update { $0.memberships = [] }
        await setup.sync()
        #expect(try await setup.notice() == nil)
    }

    @Test("A shared project that never reached this device gives no warning")
    func nothingToRemove() async throws {
        let setup = try await makeSetup()
        setup.server.update { $0.memberships = ["reno", "unseen"] }
        await setup.sync()
        setup.restore(memberships: ["reno"])

        await setup.sync()

        #expect(try await setup.has("reno"))
        #expect(try await setup.notice() == nil)
    }

    // MARK: - Dismissal and access that comes back

    @Test("A dismissed warning stays away; only a later loss brings a new one", arguments: [false, true])
    func dismissal(sqlite: Bool) async throws {
        let setup = try await makeSetup(shared: ["club", "reno"], sqlite: sqlite)
        setup.restore(memberships: ["club"])
        await setup.sync()
        let first = try #require(try await setup.notice())
        #expect(try await setup.has("club"))

        try await setup.dismiss(first)
        #expect(try await setup.notice() == nil)
        #expect(try await setup.stored() == nil)
        await setup.sync()
        #expect(try await setup.notice() == nil)

        setup.restore("generation-3", memberships: [])
        await setup.sync()
        let second = try #require(try await setup.notice())
        #expect(second != first)
        // Another window still shows the first one: dismissing it hides nothing new.
        try await setup.dismiss(first)
        #expect(try await setup.notice() == second)
    }

    @Test("Dismissing between a restore and its pull does not swallow the next warning")
    func dismissalBeforePull() async throws {
        let setup = try await makeSetup(shared: ["club", "reno"])
        setup.restore(memberships: ["club"])
        await setup.sync()
        let first = try #require(try await setup.notice())

        setup.restore("generation-3", memberships: [])
        await setup.exchangeOnce()
        #expect(try await setup.notice() == first)
        try await setup.dismiss(first)
        #expect(try await setup.notice() == nil)

        await setup.sync()
        #expect(try await setup.has("club") == false)
        #expect(try await setup.notice() != nil)
    }

    @Test("Only a listed project comes back and ends the warning", arguments: [false, true], [false, true])
    func accessBack(shared: Bool, dismissed: Bool) async throws {
        let setup = try await makeSetup()
        setup.restore(memberships: [])
        await setup.sync()
        let notice = try #require(try await setup.notice())
        if dismissed { try await setup.dismiss(notice) }

        // Long after the pull: with access, or what another device sent back without it.
        if shared { setup.server.update { $0.memberships = ["reno"] } }
        setup.server.write("project", "reno", "name", .string("Secret plan"), ts: 50)
        setup.server.write("task", "reno-new", "title", .string("Secret step"), ts: 50)
        setup.server.write("task", "reno-new", "project_id", .string("reno"), ts: 50)
        await setup.sync()

        #expect(try await setup.has("reno") == shared)
        #expect(try await (setup.device.store.task("reno-new") != nil) == shared)
        #expect(try await setup.traces(of: "reno").isEmpty != shared)
        #expect(try await setup.notice() == (shared || dismissed ? nil : notice))
        #expect(try await (setup.guarded() == nil) == shared)
    }

    // MARK: - Later pages of the pull

    @Test(
        "No later page brings a lost project back, also over a relaunch per page",
        arguments: [1, 2, 3], [false, true])
    func laterPages(pageSize: Int, dismissed: Bool) async throws {
        let setup = try await makeSetup(sqlite: true)
        setup.restore(memberships: [])
        setup.server.update { $0.pageSize = pageSize }

        // The server serves this device's own replay: `home`, `reno`, then the task's
        // `project_id` and its title. The first page decides; the size moves the boundary.
        await setup.exchangeOnce()
        await setup.exchangeOnce()
        #expect(try await setup.has("reno") == false)
        let notice = try #require(try await setup.notice())
        if dismissed { try await setup.dismiss(notice) }

        let pages = try await setup.pullRest { () async throws -> Void in
            #expect(try await setup.has("reno") == false)
            #expect(try await setup.device.store.task("reno-task") == nil)
            #expect(try await setup.traces(of: "reno").isEmpty)
            #expect(try await setup.notice() == (dismissed ? nil : notice))
        }
        #expect(pages > 0)
        #expect(try await setup.has("home"))
    }

    @Test(
        "A boundary inside a task, a section, a note or a comment leaves no part of it",
        arguments: [false, true], [false, true])
    func boundaryInsideEntities(placementFirst: Bool, sqlite: Bool) async throws {
        let setup = try await makeSetup(sqlite: sqlite)
        setup.restore(memberships: [])
        await setup.exchangeOnce()

        // New to this device, one op per page: where it belongs comes before or after the rest.
        let placement: [(entity: String, id: String, field: String, value: JSONValue)] = [
            ("comment", "late-comment", "task_id", .string("late")),
            ("comment", "late-remark", "note_id", .string("late-note")),
            ("note", "late-note", "project_id", .string("reno")),
            ("section", "late-section", "project_id", .string("reno")),
            ("task", "late", "project_id", .string("reno")),
        ]
        let content: [(entity: String, id: String, field: String, value: JSONValue)] = [
            ("task", "late", "title", .string("Secret step B")),
            ("task", "late", "created_at", .number(1_773_000_000_000)),
            ("section", "late-section", "name", .string("Secret phase")),
            ("comment", "late-comment", "author_id", .string("account-b")),
            ("comment", "late-comment", "body", .string("Secret remark")),
            ("comment", "late-remark", "body", .string("Secret remark B")),
            ("note", "late-note", "title", .string("Secret note")),
        ]
        setup.server.write("task", "chore", "title", .string("Water the plants"), ts: 60)
        let ordered = placementFirst ? Array(placement.reversed()) + content : content + placement
        for op in ordered {
            setup.server.write(op.entity, op.id, op.field, op.value, ts: 60, actor: "account-b")
        }
        setup.server.update { $0.pageSize = 1 }
        await setup.exchangeOnce()
        let notice = try #require(try await setup.notice())

        _ = try await setup.pullRest { () async throws -> Void in
            #expect(try await setup.has("reno") == false)
            #expect(try await setup.device.store.task("late") == nil)
            #expect(try await setup.device.store.read { tx in try tx.section("late-section") == nil })
            #expect(try await setup.notice() == notice)
        }

        #expect(try await setup.traces(of: "late").isEmpty)
        #expect(try await setup.traces(of: "reno").isEmpty)
        let rest = try await setup.device.store.read { tx in
            (author: try tx.taskAuthor("late"), hasComment: try tx.comment("late-comment") != nil)
        }
        #expect(rest.author == nil)
        #expect(!rest.hasComment)
        // A personal task that never names a project is shown once the pull is complete.
        #expect(try await setup.device.store.task("chore")?.title == "Water the plants")
    }

    @Test("Access given again counts from the page that lists it, for that project only", arguments: [false, true])
    func listedAgain(duringPull: Bool) async throws {
        let setup = try await makeSetup(shared: ["club", "reno"])
        setup.restore(memberships: [])
        setup.server.update { $0.pageSize = 1 }
        await setup.exchangeOnce()
        await setup.exchangeOnce()
        let notice = try #require(try await setup.notice())
        if !duringPull { await setup.sync() }

        // The server sends a new member what the project holds.
        setup.server.update { $0.memberships = ["reno"] }
        setup.server.write("project", "reno", "name", .string("Secret plan B"), ts: 60)
        setup.server.write("task", "reno-task", "title", .string("Secret step B"), ts: 60)
        setup.server.write("task", "reno-task", "project_id", .string("reno"), ts: 60)
        await setup.sync()

        #expect(try await setup.device.project("reno")?.name == "Secret plan B")
        let task = try #require(try await setup.device.store.task("reno-task"))
        #expect(task.title == "Secret step B")
        #expect(task.projectID == "reno")
        #expect(try await setup.has("club") == false)
        #expect(try await setup.traces(of: "club").isEmpty)
        #expect(try await setup.notice() == notice)

        setup.server.update { $0.memberships = ["club", "reno"] }
        await setup.sync()
        #expect(try await setup.notice() == nil)
        #expect(try await setup.guarded() == nil)

        // From here on, losing access is an ordinary revocation again.
        setup.server.update { $0.memberships = ["club"] }
        await setup.sync()
        #expect(try await setup.has("reno") == false)
        #expect(try await setup.notice() == nil)
        #expect(try await setup.guarded() == nil)
    }

    @Test("A project whose access ends during the pull stays away too, without a warning")
    func revocationBetweenPages() async throws {
        let setup = try await makeSetup(shared: ["club"])
        setup.restore(memberships: ["club"])
        setup.server.update { $0.pageSize = 1 }
        await setup.exchangeOnce()
        await setup.exchangeOnce()
        #expect(try await setup.has("club"))

        setup.server.update { $0.memberships = [] }
        let pages = try await setup.pullRest { () async throws -> Void in
            #expect(try await setup.has("club") == false)
            #expect(try await setup.device.store.task("club-task") == nil)
            #expect(try await setup.traces(of: "club").isEmpty)
        }
        #expect(pages > 1)
        #expect(try await setup.notice() == nil)
        #expect(try await setup.stored() == nil)
    }

    @Test("Another restore does not bring a lost project back either")
    func laterRestore() async throws {
        let setup = try await makeSetup()
        setup.restore(memberships: [])
        await setup.sync()
        let notice = try #require(try await setup.notice())
        try await setup.dismiss(notice)

        setup.restore("generation-3", memberships: [])
        await setup.exchangeOnce()
        setup.server.write("project", "reno", "name", .string("Secret plan"), ts: 60)
        setup.server.write("task", "reno-task", "title", .string("Secret step"), ts: 60)
        await setup.sync()

        #expect(try await setup.has("reno") == false)
        #expect(try await setup.device.store.task("reno-task") == nil)
        #expect(try await setup.traces(of: "reno").isEmpty)
        #expect(try await setup.notice() == nil)
    }

    @Test("Purge markers on later pages still count, and end neither the guard nor the warning")
    func purgeOnLaterPage() async throws {
        let setup = try await makeSetup()
        setup.restore(memberships: [])
        await setup.exchangeOnce()
        setup.server.write("task", "chore", "title", .string("Water the plants"), ts: 60)
        setup.server.update { $0.pageSize = 1 }
        await setup.exchangeOnce()
        let notice = try #require(try await setup.notice())

        setup.server.purge("task", "chore")
        setup.server.purge("project", "home")
        setup.server.purge("project", "reno")
        await setup.sync()

        #expect(try await setup.device.store.task("chore") == nil)
        #expect(try await setup.traces(of: "chore").isEmpty)
        #expect(try await setup.has("home") == false)
        #expect(try await setup.has("reno") == false)
        #expect(try await setup.traces(of: "reno").isEmpty)
        #expect(try await setup.notice() == notice)
    }

    @Test("A later page and its removals are stored together or not at all", arguments: [false, true])
    func crashOnLaterPage(sqlite: Bool) async throws {
        let setup = try await makeSetup(sqlite: sqlite)
        setup.restore(memberships: [])
        setup.server.update { $0.pageSize = 1 }
        await setup.exchangeOnce()
        await setup.exchangeOnce()
        let before = try await setup.device.store.syncCheckpoint().cursor

        // The page's registers are written, its removals are not.
        setup.device.crash(at: .serverRowsWritten)
        await setup.exchangeOnce()
        #expect(try await setup.device.store.syncCheckpoint().cursor == before)
        #expect(try await setup.traces(of: "reno").isEmpty)

        await setup.sync()
        #expect(try await setup.has("reno") == false)
        #expect(try await setup.traces(of: "reno").isEmpty)
        #expect(try await setup.notice() != nil)
    }

    // MARK: - A backup from before the project was shared

    /// When the owner's device trashed `reno-old`, in milliseconds.
    private static let trashedAt: Int64 = 1_773_223_200_000

    /// The owner's device. The backup holds `reno` as a personal project with an open task and
    /// one this device trashed; sharing it and the open task's new title came later.
    private func makeOwnerSetup(sqlite: Bool) async throws -> Setup {
        let server = FakeSyncServer()
        server.write("project", "home", "name", .string("Home"), ts: 2)
        server.write("project", "reno", "name", .string("Secret plan"), ts: 2)
        for task in ["reno-old", "reno-open"] {
            server.write("task", task, "title", .string("Secret step"), ts: 3)
            server.write("task", task, "project_id", .string("reno"), ts: 3)
        }
        let device = try sqlite ? Device(sqlite: "opentodo-apple:device-a") : Device("opentodo-apple:device-a")
        var setup = Setup(server: server, device: device, backup: server.backup())
        await setup.sync()
        try await device.edit("reno-old", .deletedAt, JSONCoding.encode(Self.trashedAt))
        await setup.sync()
        setup.backup = server.backup()

        server.update { $0.memberships = ["reno"] }
        server.write("task", "reno-open", "title", .string("Secret step, revised"), ts: 50)
        await setup.sync()
        #expect(try await setup.has("reno"))
        #expect(try await device.store.task("reno-open")?.title == "Secret step, revised")
        return setup
    }

    @Test("Pinned: the owner's project goes too, with the warning; the server keeps it", arguments: [false, true])
    func ownersProject(sqlite: Bool) async throws {
        let setup = try await makeOwnerSetup(sqlite: sqlite)
        setup.restore(memberships: [])

        await setup.sync()

        #expect(try await setup.has("reno") == false)
        for task in ["reno-old", "reno-open"] {
            #expect(try await setup.device.store.task(TaskID(task)) == nil)
        }
        #expect(try await setup.has("home"))
        #expect(try await setup.notice() != nil)

        // The replay went out before the answer that removed the project, so the server has
        // the change from after the backup too, and a new installation gets everything.
        #expect(setup.server.values("task", "reno-open")["title"] == .string("Secret step, revised"))
        let fresh = Device("opentodo-apple:device-b")
        await fresh.engine(setup.server).sync()
        #expect(try await fresh.project("reno")?.name == "Secret plan")
        #expect(try await fresh.registerValues() == serverRegisterValues(setup.server))
    }

    @Test(
        "Pinned: a second pull from zero lacks what this device wrote, so it brings nothing back",
        arguments: [false, true])
    func pullLeavesOutOwnChanges(sqlite: Bool) async throws {
        let setup = try await makeOwnerSetup(sqlite: sqlite)
        setup.restore(memberships: [])
        await setup.sync()
        #expect(try await setup.has("reno") == false)
        let notice = try #require(try await setup.notice())

        // What a second full pull after the removal would do.
        try await setup.device.store.write { tx in
            var checkpoint = try tx.syncCheckpoint()
            checkpoint.cursor = 0
            try tx.setSyncCheckpoint(checkpoint)
        }
        await setup.sync()

        // The server never sends a device its own ops: the trashed task would be an open one.
        #expect(setup.server.values("task", "reno-old")["deleted_at"] == .number(Double(Self.trashedAt)))
        let deviceID = try await setup.device.store.syncCheckpoint().deviceID
        let served = try await setup.server.exchange(SyncRequest(device: deviceID, cursor: 0, ops: []))
        let fields = Set(served.ops.filter { $0.entityId == "reno-old" }.map(\.field))
        #expect(fields.contains("title"))
        #expect(!fields.contains("deleted_at"))

        // Nothing lists the project, so it stays away, and the warning stays.
        #expect(try await setup.has("reno") == false)
        #expect(try await setup.traces(of: "reno").isEmpty)
        #expect(try await setup.notice() == notice)
    }

    @Test("What another device of the account sent back is no proof of access", arguments: [false, true])
    func replayOfAnotherDevice(sqlite: Bool) async throws {
        let first = try await makeSetup()
        let device = try sqlite ? Device(sqlite: "opentodo-apple:device-b") : Device("opentodo-apple:device-b")
        let second = Setup(server: first.server, device: device, backup: first.backup)
        await second.sync()
        #expect(try await second.has("reno"))
        first.restore(memberships: [])

        // The backup has nothing, so the project on the server is the first device's replay.
        await first.sync()
        #expect(try await first.has("reno") == false)
        let served = try #require(
            first.server.registers.first { $0.0.entity == "project" && $0.0.entityId == "reno" }?.1.opID)

        let earlier = first.server.requests.count
        await second.sync()

        // The answer held the project under an op ID this device never sent; it goes all the same.
        let sent = Set(first.server.requests.dropFirst(earlier).flatMap(\.ops).map(\.id))
        #expect(!sent.isEmpty)
        #expect(!sent.contains(served))
        #expect(try await second.has("reno") == false)
        #expect(try await second.device.registerValues().keys.contains { $0.contains("reno") } == false)
        #expect(try await second.notice() != nil)
    }

    // MARK: - What is stored

    @Test("Nothing the project held is stored with the warning")
    func storesNoContent() async throws {
        let setup = try await makeSetup()
        setup.restore(memberships: [])
        await setup.exchangeOnce()
        let awaiting = String(decoding: try #require(try await setup.stored()), as: UTF8.self)
        await setup.sync()
        let warned = String(decoding: try #require(try await setup.stored()), as: UTF8.self)

        for text in [awaiting, warned] {
            #expect(!text.contains("Secret"))
            #expect(!text.contains("reno-task"))
        }

        // What keeps the project away names the task's ID, which a later page can bring alone.
        let guarded = String(decoding: try #require(try await setup.guarded()), as: UTF8.self)
        #expect(guarded.contains("reno-task"))
        #expect(!guarded.contains("Secret"))
    }
}
