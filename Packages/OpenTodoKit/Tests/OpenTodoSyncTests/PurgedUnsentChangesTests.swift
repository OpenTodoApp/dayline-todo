import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// Tasks deleted with changes that were not sent yet (issue #299): the app deletes them
/// as upstream says, and keeps only a count for a one-time notice.
@Suite("SyncEngine: purged tasks with unsent changes")
struct PurgedUnsentChangesTests {
    private func count(_ device: Device) async throws -> Int {
        try await device.store.write { try PurgedUnsentChanges.count($0) }
    }

    @Test("A purged task with an unsent change counts; a purged task without one does not")
    func purgeMarker() async throws {
        let server = FakeSyncServer()
        server.write("task", "edited", "title", .string("Edited"), ts: 3)
        server.write("task", "clean", "title", .string("Clean"), ts: 3)
        let device = Device("opentodo-apple:device-a")
        await device.engine(server).sync()
        try await device.edit("edited", .priority, JSONCoding.encode(2))
        server.purge("task", "edited")
        server.purge("task", "clean")
        #expect(try await count(device) == 0)

        await device.engine(server).sync()

        // Deleted with its change, as upstream says; only the count is kept.
        #expect(try await device.store.task("edited") == nil)
        #expect(try await device.store.task("clean") == nil)
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
        #expect(try await count(device) == 1)
    }

    @Test("Tasks of a shared project that leaves memberships count when they had unsent changes")
    func membershipRemoved() async throws {
        let server = FakeSyncServer()
        server.update { $0.memberships = ["shared"] }
        server.write("project", "shared", "name", .string("Shared"), ts: 2)
        for id in ["a", "b", "untouched"] {
            server.write("task", id, "title", .string(id), ts: 3)
            server.write("task", id, "project_id", .string("shared"), ts: 3)
        }
        let device = Device("opentodo-apple:device-a")
        await device.engine(server).sync()
        try await device.edit("a", .title, JSONCoding.encode("A, edited"))
        try await device.edit("b", .priority, JSONCoding.encode(1))
        try await device.edit("b", .title, JSONCoding.encode("B, edited"))

        server.update { $0.memberships = [] }
        await device.engine(server).sync()

        #expect(try await device.store.task("a") == nil)
        #expect(try await device.store.task("b") == nil)
        #expect(try await count(device) == 2, "each task once, however many changes it had")
    }

    @Test("A rejected placement does not purge a task in a different project")
    func rejectedPlacement() async throws {
        let server = FakeSyncServer()
        server.update { $0.memberships = ["shared"] }
        server.write("project", "shared", "name", .string("Shared"), ts: 2)
        server.write("project", "private", "name", .string("Private"), ts: 2)
        server.write("task", "t", "title", .string("Keep this"), ts: 3)
        server.write("task", "t", "project_id", .string("private"), ts: 3)
        let device = Device("opentodo-apple:device-a")
        await device.engine(server).sync()
        try await device.edit("t", .projectID, JSONCoding.encode("shared"))
        server.update {
            $0.memberships = []
            $0.refuse = { $0.field == "project_id" ? "scope_change" : nil }
        }
        let report = await device.engine(server).sync()
        #expect(report.opsSent == 1)
        let kept = try #require(try await device.store.task("t"))
        #expect(kept.projectID == "private")
        #expect(kept.title == "Keep this")
        #expect(try await count(device) == 0)
    }

    @Test("An unsent change of one of its reminders counts for the purged task")
    func reminderChange() async throws {
        let server = FakeSyncServer()
        server.write("task", "t", "title", .string("With a reminder"), ts: 3)
        server.write("reminder", "r", "task_id", .string("t"), ts: 3)
        server.write("reminder", "r", "kind", .string("arrive"), ts: 3)
        server.write("reminder", "r", "radius_m", .number(150), ts: 3)
        let device = Device("opentodo-apple:device-a")
        await device.engine(server).sync()
        #expect(try await device.store.write { try $0.reminder("r") } != nil)
        try await device.op(.reminder("r"), "radius_m", JSONCoding.encode(300))
        server.purge("task", "t")

        await device.engine(server).sync()

        #expect(try await device.store.task("t") == nil)
        #expect(try await count(device) == 1)
    }

    @Test("Ops that are not the user's (re-emitted after a restore) do not count")
    func notUserInput() async throws {
        let server = FakeSyncServer()
        server.write("task", "t", "title", .string("Server"), ts: 3)
        let device = Device("opentodo-apple:device-a")
        await device.engine(server).sync()
        _ = try await device.store.write { tx in
            try tx.insertPendingOp(
                PendingOp(
                    id: .generate(), entity: .task("t"), field: "title", value: JSONCoding.encode("Re-emitted"),
                    ts: 4, device: "other-device", createdAt: Fixtures.referenceDate))
        }
        server.purge("task", "t")

        await device.engine(server).sync()

        #expect(try await device.store.task("t") == nil)
        #expect(try await count(device) == 0)
    }

    @Test("The count adds up over exchanges until dismissed, then starts again")
    func addsUpAndDismisses() async throws {
        let server = FakeSyncServer()
        for id in ["one", "two", "three"] { server.write("task", id, "title", .string(id), ts: 3) }
        let device = Device("opentodo-apple:device-a")
        await device.engine(server).sync()

        for id in ["one", "two"] {
            try await device.edit(id, .priority, JSONCoding.encode(1))
            server.purge("task", id)
            await device.engine(server).sync()
        }
        #expect(try await count(device) == 2)

        try await device.store.write { try PurgedUnsentChanges.dismiss(in: $0) }
        #expect(try await count(device) == 0)

        try await device.edit("three", .priority, JSONCoding.encode(1))
        server.purge("task", "three")
        await device.engine(server).sync()
        #expect(try await count(device) == 1)
    }
}
