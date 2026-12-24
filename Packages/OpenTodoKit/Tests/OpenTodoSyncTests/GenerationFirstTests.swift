import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// The empty first request of a run (issue #81): an account with shared projects learns the
/// server's generation before any change leaves the device. Synthetic data only.
@Suite("SyncEngine: the server's generation comes before the changes (issue #81)")
struct GenerationFirstTests {
    /// A device with the task `t`, in the shared project `reno` or in none.
    private func synced(isShared: Bool) async throws -> (server: FakeSyncServer, device: Device) {
        let server = FakeSyncServer()
        server.update { $0.memberships = isShared ? ["reno"] : [] }
        server.write("project", "reno", "name", .string("Plan"), ts: 2)
        server.write("task", "t", "title", .string("Step"), ts: 2)
        server.write("task", "t", "project_id", .string("reno"), ts: 2)
        let device = Device("opentodo-apple:device-a")
        #expect(await device.engine(server).sync().outcome == .completed)
        return (server, device)
    }

    private func opCounts(_ server: FakeSyncServer, after requests: Int) -> [Int] {
        server.requests.dropFirst(requests).map(\.ops.count)
    }

    @Test("Only with shared projects, and only the first request of a run is empty", arguments: [true, false])
    func emptyFirst(isShared: Bool) async throws {
        let (server, device) = try await synced(isShared: isShared)
        try await device.edit("t", .title, JSONCoding.encode("Edited"))
        var requests = server.requests.count

        #expect(await device.engine(server).sync().outcome == .completed)
        #expect(opCounts(server, after: requests) == (isShared ? [0, 1] : [1]))

        // Without changes there is one request, as before.
        requests = server.requests.count
        #expect(await device.engine(server).sync().outcome == .completed)
        #expect(opCounts(server, after: requests) == [0])
    }

    @Test("An account that encrypts sends its changes at once, as before")
    func encrypted() async throws {
        let (server, device) = try await synced(isShared: true)
        try await device.store.write { tx in
            try tx.setSyncMetadata(Data([1]), for: EncryptedRestoreReplay.encryptionMarkerKey)
        }
        try await device.edit("t", .title, JSONCoding.encode("Edited"))
        let requests = server.requests.count
        await device.engine(server).sync()
        #expect(opCounts(server, after: requests) == [1])
    }

    @Test("What the first answer takes away is stored with the outcome of the waiting changes")
    func removalWaitsForChanges() async throws {
        let (server, device) = try await synced(isShared: true)
        try await device.edit("t", .title, JSONCoding.encode("Edited"))
        server.update { $0.memberships = [] }
        server.write("task", "other", "title", .string("New elsewhere"), ts: 60)
        let cursor = try await device.store.syncCheckpoint().cursor
        server.update { $0.faults = [.none, .offline] }
        let requests = server.requests.count

        await device.engine(server).sync()
        #expect(try await device.project("reno") != nil)
        #expect(try await device.store.syncCheckpoint().cursor == cursor)
        #expect(opCounts(server, after: requests) == [0])

        #expect(await device.engine(server).sync().outcome == .completed)
        #expect(try await device.project("reno") == nil)
        #expect(try await device.store.task("t") == nil)
        #expect(try await device.store.task("other")?.title == "New elsewhere")
    }

    @Test("Without waiting changes access ends with the first answer")
    func removalAtOnce() async throws {
        let (server, device) = try await synced(isShared: true)
        server.update { $0.memberships = [] }
        let requests = server.requests.count
        #expect(await device.engine(server).sync().outcome == .completed)
        #expect(try await device.project("reno") == nil)
        #expect(opCounts(server, after: requests) == [0])
    }

    @Test("A restore between the empty request and the next one is noticed with the next answer")
    func restoreInBetween() async throws {
        let (server, device) = try await synced(isShared: true)
        try await device.edit("t", .title, JSONCoding.encode("Edited"))
        let requests = server.requests.count
        let transport = HookedTransport(server) { index in
            // Between the answer to the empty request and the one with the change.
            guard index == 1 else { return }
            server.restore(FakeSyncServer.State(), generation: "generation-2")
            server.update { $0.memberships = [] }
        }

        await device.engine(transport).sync()

        // The change that was on its way still reaches the restored server: a request cannot name
        // the generation it is meant for (docs/shared-project-restore-warning.md). Nothing else does.
        let sent = server.requests.dropFirst(requests).flatMap(\.ops)
        #expect(sent.map(\.entityId) == ["t"])
        #expect(try await device.project("reno") == nil)
        #expect(try await device.store.task("t") == nil)
        #expect(try await device.store.syncCheckpoint().generation == "generation-2")
    }

    @Test("A server restored after a failed upload gets nothing of it: the new run learns the generation first")
    func restoreAfterFailedUpload() async throws {
        let (server, device) = try await synced(isShared: true)
        try await device.edit("t", .title, JSONCoding.encode("Edited"))
        let requests = server.requests.count
        let transport = HookedTransport(server) { index in
            guard index == 1 else { return }
            server.restore(FakeSyncServer.State(), generation: "generation-2")
            server.update { $0.memberships = [] }
            throw AppError.timeout()
        }

        #expect(try await device.engine(transport).syncForOccurrence() == .completed)

        #expect(opCounts(server, after: requests).allSatisfy { $0 == 0 })
        #expect(try await device.project("reno") == nil)
        #expect(try await device.store.task("t") == nil)
        #expect(try await device.store.syncCheckpoint().generation == "generation-2")
    }
}
