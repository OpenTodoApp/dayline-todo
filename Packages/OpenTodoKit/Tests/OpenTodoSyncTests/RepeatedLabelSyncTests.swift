import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// A task's `labels` can name a label twice: the server keeps the list as any client sent it
/// (docs/server-contract.md, "Labels"). No such list may stop the sync. Invented data only.
@Suite("SyncEngine: a task that names a label twice")
struct RepeatedLabelSyncTests {
    enum Store: String, CaseIterable, Sendable {
        case inMemory
        case sqlite

        func device() throws -> Device {
            switch self {
            case .inMemory: Device("opentodo-apple:device-a")
            case .sqlite: try Device(sqlite: "opentodo-apple:device-a")
            }
        }
    }

    @Test("Saved, changed, deleted, restored and purged by others: every pull goes on", arguments: Store.allCases)
    func pulled(store: Store) async throws {
        let server = Self.server()
        let device = try store.device()
        let engine = device.engine(server)

        server.write("task", "t", "labels", Self.labels("a"), ts: 2)
        try await pull(device, engine, server)
        try await expect(device, labels: ["a"], counts: ["a": 1, "b": 0])

        // Another change behind it in the same answer must arrive as well.
        server.write("task", "t", "labels", Self.labels("a", "b", "a"), ts: 3)
        server.write("task", "u", "title", .string("Behind it"), ts: 3)
        try await pull(device, engine, server)
        try await expect(device, labels: ["a", "b", "a"], counts: ["a": 1, "b": 1])
        #expect(try await device.store.task("u")?.title == "Behind it")

        server.write("task", "t", "labels", Self.labels("b", "b"), ts: 4)
        server.write("task", "t", "title", .string("Renamed with it"), ts: 4)
        try await pull(device, engine, server)
        try await expect(device, labels: ["b", "b"], counts: ["a": 0, "b": 1])
        #expect(try await device.store.task("t")?.title == "Renamed with it")

        // Nothing new: nothing is pulled or changed.
        let idle = await engine.sync()
        #expect(idle.outcome == .completed && idle.opsPulled == 0)
        try await expect(device, labels: ["b", "b"], counts: ["a": 0, "b": 1])

        server.write("task", "t", "deleted_at", .number(1_000), ts: 5)
        server.write("task", "t", "labels", Self.labels("a", "a", "b"), ts: 5)
        try await pull(device, engine, server)
        try await expect(device, labels: ["a", "a", "b"], counts: ["a": 0, "b": 0])
        server.write("task", "t", "deleted_at", .null, ts: 6)
        try await pull(device, engine, server)
        try await expect(device, labels: ["a", "a", "b"], counts: ["a": 1, "b": 1])

        server.write("task", "t", "labels", Self.labels("b"), ts: 7)
        try await pull(device, engine, server)
        try await expect(device, labels: ["b"], counts: ["a": 0, "b": 1])

        server.purge("task", "t")
        try await pull(device, engine, server)
        try await expect(device, labels: nil, counts: ["a": 0, "b": 0])
        #expect(server.applied == 0, "The device wrote something back")
    }

    @Test("A first copy goes on when a later page repeats a label of a task it has", arguments: Store.allCases)
    func firstCopy(store: Store) async throws {
        let server = Self.server()
        server.write("task", "t", "labels", Self.labels("a", "a"), ts: 2)
        server.update { $0.pageSize = Int($0.seq) }
        server.write("task", "t", "labels", Self.labels("b", "a", "b"), ts: 3)
        server.write("task", "u", "title", .string("Behind it"), ts: 3)
        let device = try store.device()

        try await pull(device, device.engine(server), server)

        #expect(server.requests.count == 2)
        try await expect(device, labels: ["b", "a", "b"], counts: ["a": 1, "b": 1])
        #expect(try await device.store.task("u")?.title == "Behind it")
    }

    @Test("Such a task can be edited here, and what waits is still sent", arguments: Store.allCases)
    func edited(store: Store) async throws {
        let server = Self.server()
        server.write("task", "t", "labels", Self.labels("a", "a"), ts: 2)
        let device = try store.device()
        let engine = device.engine(server)
        try await pull(device, engine, server)
        try await expect(device, labels: ["a", "a"], counts: ["a": 1, "b": 0])

        // As the task's details add a label: behind those the task has.
        try await device.edit("t", .labels, JSONCoding.encode(["a", "a", "b"]))
        try await expect(device, labels: ["a", "a", "b"], counts: ["a": 1, "b": 1])
        _ = await engine.sync()
        #expect(server.values("task", "t")["labels"] == Self.labels("a", "a", "b"))

        // Another device repeats a label while a change made here waits.
        device.clock.advance(by: 60)
        try await device.edit("t", .title, JSONCoding.encode("Renamed here"))
        server.write(
            "task", "t", "labels", Self.labels("b", "b"), ts: JSONCoding.milliseconds(device.clock.now) + 1)
        try await pull(device, engine, server)
        try await expect(device, labels: ["b", "b"], counts: ["a": 0, "b": 1])
        #expect(server.values("task", "t")["title"] == .string("Renamed here"))
        #expect(try await device.store.write { try $0.pendingOps(.all, limit: nil) }.isEmpty)
    }

    // MARK: Support

    /// Two labels and a task without one.
    private static func server() -> FakeSyncServer {
        let server = FakeSyncServer()
        server.write("label", "a", "name", .string("Errands"), ts: 1)
        server.write("label", "b", "name", .string("Home"), ts: 1)
        server.write("task", "t", "title", .string("Synthetic"), ts: 1)
        return server
    }

    private static func labels(_ ids: String...) -> JSONValue { .array(ids.map { .string($0) }) }

    /// One run: it takes everything the server has, and stores it as sent.
    private func pull(
        _ device: Device, _ engine: SyncEngine, _ server: FakeSyncServer,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let report = await engine.sync()
        #expect(report.outcome == .completed, sourceLocation: sourceLocation)
        #expect(report.diagnostics.isEmpty, sourceLocation: sourceLocation)
        let cursor = try await device.store.write { try $0.syncCheckpoint().cursor }
        #expect(cursor == server.latestSeq, sourceLocation: sourceLocation)
        let registers = try await device.registerValues()
        #expect(registers == serverRegisterValues(server), sourceLocation: sourceLocation)
    }

    /// The labels stored for task `t`, and every label's count, which is the length of its list.
    private func expect(
        _ device: Device, labels: [LabelID]?, counts: [LabelID: Int],
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        #expect(try await device.store.task("t")?.labelIDs == labels, sourceLocation: sourceLocation)
        let shown = await device.store.observeLabelCounts().first { _ in true }
        #expect(shown == counts, sourceLocation: sourceLocation)
        for (label, count) in counts {
            let listed = try await device.store.labelTasksSnapshot(label).count
            #expect(listed == count, "The list of \(label)", sourceLocation: sourceLocation)
        }
    }
}
