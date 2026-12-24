import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// Which tasks go with a project that an answer removes (issue #81): those whose winning
/// `project_id` names it once the answer is applied, among this device's accepted ops, the pulled
/// ones and what was confirmed before. And which of them count as deleted with unsent changes.
/// Synthetic data only.
@Suite("SyncEngine: tasks that go with a removed project (issue #81)")
struct PurgedProjectPlacementTests {
    /// How the answer removes project `b`.
    enum Removal: CaseIterable, Sendable {
        /// It left `memberships`.
        case unshared
        /// The server purged it, without a marker for each of its tasks.
        case deleted
    }

    /// A task in `start` with `moves` made offline, of which the server refuses the one to `refused`.
    struct RefusedMove: Sendable {
        var start: String
        var moves: [String]
        var refused: String
        var isKept: Bool
    }

    /// Later than every edit of the device.
    private static let later: Int64 = 1_773_223_260_000

    /// A device that knows the shared projects `a`, `b` and `c`, with the task `t` in `project`.
    private func synced(in project: String) async throws -> (server: FakeSyncServer, device: Device) {
        let server = FakeSyncServer()
        server.update { $0.memberships = ["a", "b", "c"] }
        for id in ["a", "b", "c"] { server.write("project", id, "name", .string("Project"), ts: 2) }
        server.write("task", "t", "title", .string("Pack"), ts: 3)
        server.write("task", "t", "project_id", .string(project), ts: 3)
        let device = Device("opentodo-apple:device-a")
        #expect(await device.engine(server).sync().outcome == .completed)
        #expect(try await device.store.task("t")?.projectID?.rawValue == project)
        return (server, device)
    }

    private func move(_ device: Device, to project: String) async throws {
        try await device.edit("t", .projectID, JSONCoding.encode(project))
    }

    private func remove(_ removal: Removal, on server: FakeSyncServer) {
        switch removal {
        case .unshared:
            server.update { $0.memberships = ["a", "c"] }
        case .deleted:
            server.update { $0.memberships = nil }
            server.purge("project", "b")
        }
    }

    private func count(_ device: Device) async throws -> Int {
        try await device.store.read { try PurgedUnsentChanges.count($0) }
    }

    /// `b` is gone, and `t` is whole in `c`.
    private func expectKept(_ device: Device) async throws {
        #expect(try await device.project("b") == nil)
        let task = try #require(try await device.store.task("t"))
        #expect(task.projectID == "c")
        #expect(task.title == "Pack")
        let registers = try await device.registerValues()
        #expect(registers["task/t/project_id"] == JSONCoding.encode("c"))
        #expect(registers["task/t/title"] == JSONCoding.encode("Pack"))
        #expect(try await count(device) == 0)
    }

    /// `b` is gone with the task `id`, and `lost` tasks count as deleted with unsent changes.
    private func expectGone(_ id: String = "t", lost: Int, _ device: Device) async throws {
        #expect(try await device.project("b") == nil)
        #expect(try await device.store.task(TaskID(id)) == nil)
        #expect(try await !device.registerValues().keys.contains { $0.hasPrefix("task/\(id)/") })
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
        #expect(try await count(device) == lost)
    }

    // MARK: - Where the task is

    @Test("A task that only passed through the removed project stays", arguments: Removal.allCases)
    func passedThrough(removal: Removal) async throws {
        let (server, device) = try await synced(in: "a")
        try await move(device, to: "b")
        try await move(device, to: "c")
        remove(removal, on: server)

        let report = await device.engine(server).sync()

        #expect(report.opsAcknowledged == 2)
        #expect(server.requests.last?.ops.map(\.value) == [.string("b"), .string("c")])
        try await expectKept(device)
        #expect(server.values("task", "t")["project_id"] == .string("c"))
    }

    /// The server had the move before it removed the project, so it kept the task. Only the
    /// answer to the second attempt says so, and it does not echo the move.
    @Test("A task that had left the removed project stays after a lost answer", arguments: Removal.allCases)
    func leftBefore(removal: Removal) async throws {
        let (server, device) = try await synced(in: "b")
        try await move(device, to: "c")
        // The first request only asks for the generation.
        server.update { $0.faults = [.none, .lostResponse] }
        await device.engine(server).sync()
        #expect(try await device.registerValues()["task/t/project_id"] == JSONCoding.encode("b"))
        remove(removal, on: server)

        await device.engine(server).sync()

        try await expectKept(device)
        #expect(server.values("task", "t")["project_id"] == .string("c"))
    }

    @Test(
        "A newer placement by another device takes the task out of the removed project",
        arguments: Removal.allCases, [false, true])
    func newerRemotePlacement(removal: Removal, movedHere: Bool) async throws {
        let (server, device) = try await synced(in: movedHere ? "a" : "b")
        if movedHere { try await move(device, to: "b") }
        server.write("task", "t", "project_id", .string("c"), ts: Self.later)
        remove(removal, on: server)

        await device.engine(server).sync()

        try await expectKept(device)
    }

    @Test("A newer placement by another device into the removed project takes the task along")
    func newerRemoteLoss() async throws {
        let (server, device) = try await synced(in: "a")
        try await move(device, to: "c")
        server.write("task", "t", "project_id", .string("b"), ts: Self.later)
        remove(.unshared, on: server)

        await device.engine(server).sync()

        try await expectGone(lost: 1, device)
    }

    @Test("A task whose last accepted placement is the removed project goes", arguments: Removal.allCases)
    func actualLoss(removal: Removal) async throws {
        let (server, device) = try await synced(in: "a")
        try await move(device, to: "c")
        try await move(device, to: "b")
        remove(removal, on: server)

        await device.engine(server).sync()

        // Not a new task: its changes count as before.
        try await expectGone(lost: 1, device)
    }

    @Test("A task the server purged with its project goes, although its late move was acknowledged")
    func markedTask() async throws {
        let (server, device) = try await synced(in: "b")
        try await move(device, to: "c")
        server.update { $0.memberships = nil }
        server.purge("project", "b", withTaskMarkers: true)

        let report = await device.engine(server).sync()

        #expect(report.opsAcknowledged == 1)
        try await expectGone(lost: 1, device)
    }

    @Test(
        "A refused placement neither saves nor removes a task",
        arguments: [
            RefusedMove(start: "b", moves: ["c"], refused: "c", isKept: false),
            RefusedMove(start: "a", moves: ["b", "c"], refused: "c", isKept: false),
            RefusedMove(start: "a", moves: ["c", "b"], refused: "b", isKept: true),
        ])
    func refusedPlacement(_ example: RefusedMove) async throws {
        let (server, device) = try await synced(in: example.start)
        for project in example.moves { try await move(device, to: project) }
        let refused = JSONValue.string(example.refused)
        server.update { $0.refuse = { $0.field == "project_id" && $0.value == refused ? "scope_change" : nil } }
        remove(.unshared, on: server)

        let report = await device.engine(server).sync()

        #expect(report.refused.map(\.reason) == ["scope_change"])
        if example.isKept {
            try await expectKept(device)
        } else {
            try await expectGone(lost: 1, device)
        }
    }

    // MARK: - What counts as unsent

    /// Creates `copy` and `copy-child` in `b`, as a move between shared projects does.
    private func createCopies(on device: Device) async throws {
        try await device.createTask("copy", title: "Pack", projectID: "b")
        try await device.createTask("copy-child", title: "Tent", projectID: "b")
    }

    @Test(
        "Copies the server accepted are not unsent changes, although the answer removes their project",
        arguments: Removal.allCases, [false, true])
    func acceptedCopies(removal: Removal, answerLost: Bool) async throws {
        let (server, device) = try await synced(in: "a")
        try await createCopies(on: device)
        let reminder = Reminder(id: "r", taskID: "copy", kind: .arrive, radiusMeters: 150)
        let ops = [
            LocalOp(entity: .reminder("r"), field: "task_id", value: JSONCoding.encode("copy")),
            LocalOp(entity: .reminder("r"), field: "kind", value: JSONCoding.encode("arrive")),
            LocalOp(entity: .reminder("r"), field: "radius_m", value: JSONCoding.encode(150)),
        ]
        try await device.store.applyLocalChange(
            LocalChange(commandID: .generate(), reminders: [reminder], ops: ops, now: device.clock.now))
        if answerLost {
            server.update { $0.faults = [.none, .lostResponse] }
            await device.engine(server).sync()
            #expect(try await device.store.task("copy") != nil)
        }
        remove(removal, on: server)

        let report = await device.engine(server).sync()

        #expect(report.opsAcknowledged == report.opsSent && report.opsSent > 0)
        try await expectGone("copy", lost: 0, device)
        try await expectGone("copy-child", lost: 0, device)
        #expect(try await device.store.task("t")?.projectID == "a")
    }

    @Test(
        "A copy of which the server did not take everything counts, the complete one does not",
        arguments: ["rate_limited", "unknown_field", "forbidden"])
    func partlyAcceptedCopy(reason: String) async throws {
        let (server, device) = try await synced(in: "a")
        try await createCopies(on: device)
        server.update { $0.refuse = { $0.entityId == "copy" && $0.field == "title" ? reason : nil } }
        remove(.unshared, on: server)

        await device.engine(server).sync()

        try await expectGone("copy", lost: 1, device)
        try await expectGone("copy-child", lost: 1, device)
    }

    @Test("A change made to a copy while its upload was on the way counts")
    func editDuringUpload() async throws {
        let (server, device) = try await synced(in: "a")
        try await createCopies(on: device)
        remove(.unshared, on: server)
        let transport = HookedTransport(server) { index in
            if index == 1 { try await device.edit("copy", .priority, JSONCoding.encode(1)) }
        }

        await device.engine(transport).sync()

        try await expectGone("copy", lost: 1, device)
        try await expectGone("copy-child", lost: 1, device)
    }

    @Test("A new task the server has not accepted stays here", arguments: Removal.allCases)
    func unconfirmedPlacement(removal: Removal) async throws {
        let (server, device) = try await synced(in: "a")
        try await device.createTask("copy", title: "Pack", projectID: "b")
        server.update { $0.refuse = { $0.entityId == "copy" ? "rate_limited" : nil } }
        remove(removal, on: server)

        await device.engine(server).sync()

        #expect(try await device.project("b") == nil)
        #expect(try await device.store.task("copy")?.title == "Pack")
        #expect(try await !device.store.pendingOps(.entity(.task("copy")), limit: nil).isEmpty)
        #expect(try await count(device) == 0)
    }
}
