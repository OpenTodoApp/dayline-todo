import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// The warning about shared projects that a server restore took from the account (issue #81):
/// it appears with their removal, once, and never for an ordinary revocation. Synthetic data
/// only.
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

    @Test("The warning goes when the project is back, shared again or as a personal one", arguments: [false, true])
    func accessBack(shared: Bool) async throws {
        let setup = try await makeSetup()
        setup.restore(memberships: [])
        await setup.sync()
        #expect(try await setup.notice() != nil)

        if shared { setup.server.update { $0.memberships = ["reno"] } }
        setup.server.write("project", "reno", "name", .string("Secret plan"), ts: 50)
        await setup.sync()

        #expect(try await setup.has("reno"))
        #expect(try await setup.notice() == nil)
        #expect(try await setup.stored() == nil)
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
        "Pinned: pulling from zero again would bring the project back without what this device wrote",
        arguments: [false, true])
    func pullLeavesOutOwnChanges(sqlite: Bool) async throws {
        let setup = try await makeOwnerSetup(sqlite: sqlite)
        setup.restore(memberships: [])
        await setup.sync()
        #expect(try await setup.has("reno") == false)

        // What a second full pull after the removal would do.
        try await setup.device.store.write { tx in
            var checkpoint = try tx.syncCheckpoint()
            checkpoint.cursor = 0
            try tx.setSyncCheckpoint(checkpoint)
        }
        await setup.sync()

        // The server never sends a device its own ops: the trashed task is an open one here,
        // and with the project back nothing says so.
        #expect(try await setup.has("reno"))
        #expect(try await setup.notice() == nil)
        #expect(setup.server.values("task", "reno-old")["deleted_at"] == .number(Double(Self.trashedAt)))
        let trashed = try #require(try await setup.device.store.task("reno-old"))
        #expect(trashed.deletedAt == nil)
        #expect(try await setup.device.registerValues()["task/reno-old/deleted_at"] == nil)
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
    }
}
