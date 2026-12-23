import Foundation
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// The notice about a move between two shared projects that Dayline stopped before it deleted the
/// originals (issue #81): kept until it is dismissed, and only by its own ID. Synthetic data only.
@Suite("Stopped moves between shared projects (issue #81)")
struct StoppedMovesTests {
    private struct Crash: Error {}

    private func notice(_ store: any LocalStore) async throws -> StoppedMoveNotice? {
        try await store.read { tx in try StoppedMoves.notice(tx) }
    }

    private func stop(_ store: any LocalStore) async throws {
        try await store.write { tx in try StoppedMoves.record(in: tx) }
    }

    private func dismiss(_ notice: StoppedMoveNotice, _ store: any LocalStore) async throws {
        try await store.write { tx in try StoppedMoves.dismiss(notice.id, in: tx) }
    }

    /// A stopped move in a database that is closed again.
    private func stoppedMove(inFile file: URL) async throws -> StoppedMoveNotice {
        let store = try SQLiteLocalStore(fileURL: file)
        try await stop(store)
        return try #require(try await notice(store))
    }

    @Test("A late dismissal of an old notice keeps the one that came after it", arguments: [false, true])
    func staleDismissal(sqlite: Bool) async throws {
        let store = try (sqlite ? Device(sqlite: "opentodo-apple:device-a") : Device("opentodo-apple:device-a")).store
        #expect(try await notice(store) == nil)

        try await stop(store)
        let first = try #require(try await notice(store))
        try await stop(store)
        let second = try #require(try await notice(store))
        #expect(second != first)

        try await dismiss(first, store)
        #expect(try await notice(store) == second)
        try await dismiss(second, store)
        #expect(try await notice(store) == nil)
        let left = try await store.read { tx in try tx.syncMetadata(StoppedMoves.key) }
        #expect(left == nil)

        // Neither does a second tap on a notice that is gone.
        try await stop(store)
        let third = try #require(try await notice(store))
        try await dismiss(second, store)
        #expect(try await notice(store) == third)
    }

    @Test("It is stored only with the transaction that stops the move", arguments: [false, true])
    func rolledBack(sqlite: Bool) async throws {
        let store = try (sqlite ? Device(sqlite: "opentodo-apple:device-a") : Device("opentodo-apple:device-a")).store
        await #expect(throws: Crash.self) {
            try await store.write { tx in
                try StoppedMoves.record(in: tx)
                throw Crash()
            }
        }
        #expect(try await notice(store) == nil)
    }

    @Test("Syncs, offline runs and a restored server leave it", arguments: [false, true])
    func keptBySyncs(sqlite: Bool) async throws {
        let server = FakeSyncServer()
        let backup = server.backup()
        server.write("project", "home", "name", .string("Home"), ts: 2)
        let device = try sqlite ? Device(sqlite: "opentodo-apple:device-a") : Device("opentodo-apple:device-a")
        await device.engine(server).sync()
        try await stop(device.store)
        let stopped = try #require(try await notice(device.store))

        await device.engine(server).sync()
        #expect(try await notice(device.store) == stopped)
        server.update { $0.faults = [.offline] }
        await device.engine(server).sync()
        #expect(try await notice(device.store) == stopped)
        server.restore(backup, generation: "generation-2")
        await device.engine(server).sync()
        #expect(try await notice(device.store) == stopped)
    }

    @Test("Each account's database keeps its own notice after it is closed")
    func accounts() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appendingPathComponent("a.sqlite")
        let second = directory.appendingPathComponent("b.sqlite")

        let stopped = try await stoppedMove(inFile: first)

        let other = try SQLiteLocalStore(fileURL: second)
        #expect(try await notice(other) == nil)
        // Even with the right ID, the other account can't dismiss it.
        try await dismiss(stopped, other)
        let reopened = try SQLiteLocalStore(fileURL: first)
        #expect(try await notice(reopened) == stopped)
        try await dismiss(stopped, reopened)
        #expect(try await notice(reopened) == nil)
    }

    @Test("Only the notice's ID is stored, and a damaged value counts as none")
    func storedValue() async throws {
        let store = Device("opentodo-apple:device-a").store
        try await stop(store)
        let stopped = try #require(try await notice(store))
        let stored = try await store.read { tx in try tx.syncMetadata(StoppedMoves.key) }
        #expect(stored == JSONCoding.encode(stopped.id))

        try await store.write { tx in try tx.setSyncMetadata(Data("{}".utf8), for: StoppedMoves.key) }
        #expect(try await notice(store) == nil)
        try await stop(store)
        #expect(try await notice(store) != nil)
    }
}
