import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// Issue #136: what happens to a project that is archived, deleted, purged or out of reach by now, on
/// a device that already had it and on one that signs in afresh. The two must agree whenever the
/// server says so, and it says so in one of three ways: the project's own fields, a purge marker, or
/// a shared project that is no longer in `memberships`. That it doesn't mention a project says
/// nothing (`docs/server-contract.md`, "Projects that are gone").
///
/// The answers follow OpenTodo 1.25.1. Synthetic data only.
@Suite("SyncEngine: projects that are gone from the server (issue #136)")
struct RemovedProjectSyncTests {
    enum Change: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case archived, unarchived, deleted, restored, purged, deletedThenPurged, left
        var testDescription: String { rawValue }

        /// Whether the project is still listed, and as archived.
        var listed: (Bool, isArchived: Bool) {
            switch self {
            case .archived: (true, true)
            case .unarchived, .restored: (true, false)
            case .deleted, .purged, .deletedThenPurged, .left: (false, false)
            }
        }
    }

    private static let gone = "example-b"

    /// The project in question between two others, each with one task.
    private func server(pageSize: Int = 1_000, isShared: Bool = false) -> FakeSyncServer {
        let server = FakeSyncServer()
        server.update { state in
            state.pageSize = pageSize
            state.memberships = isShared ? [Self.gone] : []
        }
        for (index, id) in ["example-a", Self.gone, "example-c"].enumerated() {
            server.write("project", id, "name", .string("Name of \(id)"), ts: 1)
            server.write("project", id, "position", .number(Double(index + 1)), ts: 1)
            server.write("project", id, "archived", .bool(false), ts: 1)
            server.write("task", "in-\(id)", "title", .string("Task in \(id)"), ts: 1)
            server.write("task", "in-\(id)", "project_id", .string(id), ts: 1)
        }
        return server
    }

    private func apply(_ change: Change, to server: FakeSyncServer) {
        switch change {
        case .archived: server.write("project", Self.gone, "archived", .bool(true), ts: 2)
        case .unarchived:
            server.write("project", Self.gone, "archived", .bool(true), ts: 2)
            server.write("project", Self.gone, "archived", .bool(false), ts: 3)
        case .deleted: server.write("project", Self.gone, "deleted_at", .number(1_773_223_100_000), ts: 2)
        case .restored:
            server.write("project", Self.gone, "deleted_at", .number(1_773_223_100_000), ts: 2)
            server.write("project", Self.gone, "deleted_at", .null, ts: 3)
        case .purged: server.purge("project", Self.gone)
        case .deletedThenPurged:
            server.write("project", Self.gone, "deleted_at", .number(1_773_223_100_000), ts: 2)
            server.purge("project", Self.gone, withTaskMarkers: true)
        case .left:
            server.update { $0.memberships = [] }
            server.withdraw(project: Self.gone)
        }
    }

    private func device(_ name: String, sqlite: Bool) throws -> Device {
        try sqlite ? Device(sqlite: name) : Device(name)
    }

    /// The projects the lists show, with their names, and the open tasks per project.
    private func shown(_ device: Device) async throws -> (projects: [Project], open: [ProjectID: Int]) {
        let counts = try await device.store.openTaskCountsSnapshot(
            now: device.clock.now, calendar: Fixtures.referenceCalendar)
        return (try await device.store.projectsSnapshot(), counts.projects)
    }

    @Test(
        "A device that had the project shows what a fresh one does, page by page too",
        arguments: Change.allCases, [1, 1_000])
    func cachedAndFresh(change: Change, pageSize: Int) async throws {
        for sqlite in [false, true] {
            let server = server(pageSize: pageSize, isShared: change == .left)
            let cached = try device("opentodo-apple:cached", sqlite: sqlite)
            #expect(await cached.engine(server).sync().outcome == .completed)
            #expect(try await shown(cached).projects.count == 3)

            apply(change, to: server)
            #expect(await cached.engine(server).sync().outcome == .completed)
            let fresh = try device("opentodo-apple:fresh", sqlite: sqlite)
            #expect(await fresh.engine(server).sync().outcome == .completed)

            let (projects, open) = try await shown(cached)
            #expect(try await shown(fresh).projects == projects)
            #expect(try await shown(fresh).open == open)
            let (isListed, isArchived) = change.listed
            #expect(projects.map(\.id.rawValue) == ["example-a"] + (isListed ? [Self.gone] : []) + ["example-c"])
            #expect(projects.first { $0.id.rawValue == Self.gone }?.isArchived == (isListed ? isArchived : nil))
            #expect(open["example-a"] == 1 && open["example-c"] == 1, "The others keep their tasks")
        }
    }

    /// The pull ends between the pages: the device goes on where it was, so the marker is not missed.
    @Test("A pull that ends before the page with the marker removes the project with the next one")
    func interruptedPull() async throws {
        let server = server(pageSize: 1)
        let device = Device("opentodo-apple:cached")
        await device.engine(server).sync()
        server.write("project", "example-a", "color", .string("#22c55e"), ts: 2)
        server.write("project", "example-c", "color", .string("#22c55e"), ts: 2)
        server.purge("project", Self.gone)
        server.update { $0.faults = [.none, .offline] }

        #expect(await device.engine(server).sync().outcome != .completed)
        #expect(try await device.project("example-a")?.color == "#22c55e")
        #expect(try await device.project(Self.gone) != nil)

        #expect(await device.engine(server).sync().outcome == .completed)
        #expect(try await device.project(Self.gone) == nil)
        #expect(try await device.store.task(TaskID("in-\(Self.gone)")) == nil)
    }

    /// The change reaches the server after the purge, which drops it as a duplicate and says nothing
    /// else. Kept, it would show the project on this device only.
    @Test("Unsent changes don't keep a purged project, nor bring it back", arguments: [false, true])
    func unsentChanges(sqlite: Bool) async throws {
        let server = server()
        let device = try device("opentodo-apple:cached", sqlite: sqlite)
        await device.engine(server).sync()
        try await device.op(.project(ProjectID(Self.gone)), "name", JSONCoding.encode("Renamed offline"))
        try await device.op(.project("example-a"), "color", JSONCoding.encode("#22c55e"))
        server.purge("project", Self.gone)

        #expect(await device.engine(server).sync().outcome == .completed)
        #expect(await device.engine(server).sync().outcome == .completed)

        #expect(try await shown(device).projects.map(\.id) == ["example-a", "example-c"])
        #expect(try await device.registerValues().keys.contains { $0.contains(Self.gone) } == false)
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
        #expect(server.values("project", "example-a")["color"] == .string("#22c55e"), "Other changes are sent")
    }

    /// Two runs on one store: the answer to the older request has the project, the newer one its purge
    /// marker. Stored after it, the older answer would bring the project back for good, with its name
    /// and its tasks. Dayline 1.0 stored such an answer.
    @Test("An answer from before the purge doesn't bring the project back", arguments: [false, true])
    func answerFromBefore(sqlite: Bool) async throws {
        let server = server()
        let device = try device("opentodo-apple:cached", sqlite: sqlite)
        let late = OvertakenTransport(server, answers: .before) {
            server.purge("project", Self.gone)
            #expect(await device.engine(server).sync().outcome == .completed)
            // Not a throwing closure: a read that fails is no proof.
            let left = try? await device.store.projectsSnapshot().map(\.id)
            #expect(left == ["example-a", "example-c"])
        }

        #expect(await device.engine(late).sync().outcome == .completed)
        #expect(await device.engine(server).sync().outcome == .completed)

        #expect(try await shown(device).projects.map(\.id) == ["example-a", "example-c"])
        #expect(try await device.store.task(TaskID("in-\(Self.gone)")) == nil)
        #expect(try await device.registerValues().keys.contains { $0.contains(Self.gone) } == false)
    }

    /// OpenTodo 1.25.1 says nothing at all when a project that this device knows as the account's own
    /// was shared, given to somebody else and left between two syncs. A fresh device doesn't get it.
    /// This one can't tell that from a server that only has nothing new, so it keeps the project, the
    /// tasks and what waits to be sent. Only what the server says removes them.
    @Test(
        "A project the server just doesn't mention stays, with its tasks and unsent changes",
        arguments: [false, true])
    func notMentioned(sqlite: Bool) async throws {
        let server = server()
        let cached = try device("opentodo-apple:cached", sqlite: sqlite)
        await cached.engine(server).sync()
        try await cached.edit("in-\(Self.gone)", .title, JSONCoding.encode("Edited offline"))
        server.withdraw(project: Self.gone)
        server.update { $0.faults = [.offline] }

        for _ in 0..<3 { await cached.engine(server).sync() }
        #expect(try await shown(cached).projects.map(\.id.rawValue) == ["example-a", Self.gone, "example-c"])
        #expect(try await cached.store.task(TaskID("in-\(Self.gone)"))?.title == "Edited offline")
        let fresh = try device("opentodo-apple:fresh", sqlite: sqlite)
        await fresh.engine(server).sync()
        #expect(try await shown(fresh).projects.map(\.id) == ["example-a", "example-c"])

        server.purge("project", Self.gone)
        await cached.engine(server).sync()
        #expect(try await shown(cached).projects.map(\.id) == ["example-a", "example-c"])
    }
}

extension FakeSyncServer {
    /// Takes the project and its tasks out of the account's log without a word, as OpenTodo does when
    /// the account's access ends.
    fileprivate func withdraw(project: String) {
        update { state in
            var gone: Set<String> = ["project/\(project)"]
            for (key, register) in state.registers
            where key.entity == "task" && key.field == "project_id" && register.value == .string(project) {
                gone.insert("task/\(key.entityId)")
            }
            state.registers = state.registers.filter { !gone.contains("\($0.key.entity)/\($0.key.entityId)") }
            state.log.removeAll { entry in
                guard case let .op(op) = entry else { return false }
                return gone.contains("\(op.entity)/\(op.entityId)")
            }
        }
    }
}
