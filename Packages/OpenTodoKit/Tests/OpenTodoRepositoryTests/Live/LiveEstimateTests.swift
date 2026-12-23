import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// Issue #68: a task's estimate on the live repository, on both stores: what a change sends,
/// offline edits, undo, the deadline and other fields kept, and the changes refused.
@Suite("LiveRepository: estimates")
struct LiveEstimateTests {
    private static let day = CalendarDay(year: 2026, month: 3, day: 11)

    private static func task(
        _ id: TaskID, _ minutes: Int?, due: Due? = .floating(day, hour: 9), deletedAt: Date? = nil
    ) -> TaskItem {
        TaskItem(
            id: id, title: id.rawValue, due: due, deadline: day.adding(days: 2), estimateMinutes: minutes,
            deletedAt: deletedAt, createdAt: Fixtures.referenceDate)
    }

    /// A harness whose store holds what the server holds after one pull.
    private func pulled(
        _ kind: StoreKind, _ tasks: [TaskItem], extra: (FakeServer) -> Void = { _ in }
    ) async throws -> Harness {
        let h = try await Harness(kind)
        for task in tasks { h.server.seed(task) }
        extra(h.server)
        await h.repository.refresh()
        #expect(try await h.repository.statusSnapshot().lastError == nil)
        return h
    }

    private func stored(_ id: TaskID, in h: Harness) async throws -> TaskItem {
        let task = try await h.task(id)
        return try #require(task)
    }

    /// The `field=value` pairs of the ops a command enqueued, sorted.
    private func ops(of id: CommandID, in h: Harness) async throws -> [String] {
        try await h.store.pendingOps(.command(id), limit: nil)
            .map { "\($0.field)=\(String(decoding: $0.value, as: UTF8.self))" }.sorted()
    }

    @Test(
        "An estimate set offline is on the device at once, survives a reload and is sent later",
        arguments: StoreKind.allCases)
    func offline(kind: StoreKind) async throws {
        let h = try await pulled(kind, [Self.task("t", nil)])
        h.server.update { $0.network = .offline }
        let stored = try #require(try await h.task("t"))
        let command = try #require(Command.setEstimate(stored, to: 45))
        try await h.repository.perform(command)
        await h.repository.flush()

        let waiting = try #require(try await h.task("t"))
        #expect(waiting.estimateMinutes == 45 && waiting.syncState == .notSynced)
        #expect(try await ops(of: command.id, in: h) == ["estimate_minutes=45"])
        #expect(h.server.task("t")?["estimate_minutes"] == .null)
        // Meanwhile another device renames the task.
        h.server.write("t", "title", .string("Renamed"), ts: 2)

        h.server.update { $0.network = .up }
        await h.repository.flush()
        await h.repository.refresh()
        #expect(h.server.task("t")?["estimate_minutes"] == .number(45))
        let synced = try #require(try await h.task("t"))
        #expect(synced.estimateMinutes == 45 && synced.title == "Renamed" && synced.syncState == .synced)
        #expect(synced.due == stored.due && synced.deadline == stored.deadline)
        #expect(try await h.outbox().isEmpty)
    }

    @Test(
        "A new time and a new length are one batch without the deadline; undo restores both",
        arguments: StoreKind.allCases)
    func dueAndEstimate(kind: StoreKind) async throws {
        let h = try await pulled(kind, [Self.task("t", 45)])
        let stored = try #require(try await h.task("t"))
        var edited = stored
        edited.due = .floating(Self.day, hour: 14)
        edited.estimateMinutes = 90
        let command = try #require(Command.update(stored, to: edited))
        try await h.repository.perform(command)
        let sent = try await h.store.pendingOps(.command(command.id), limit: nil)
        #expect(Set(sent.map(\.field)) == ["due", "estimate_minutes"])
        #expect(Set(sent.map(\.ts)).count == 1)
        await h.repository.flush()
        #expect(h.server.task("t")?["estimate_minutes"] == .number(90))
        #expect(h.server.task("t")?["deadline"] == .string("2026-03-13"))
        #expect(h.server.register("task", "t", "deadline")?.ts == 1, "The deadline is not written")

        let undo = try await h.repository.undo(command.id)
        #expect(try await ops(of: undo, in: h).contains("estimate_minutes=45"))
        await h.repository.flush()
        #expect(h.server.task("t")?["estimate_minutes"] == .number(45))
        let restored = try #require(try await h.task("t"))
        #expect(restored.due == stored.due && restored.estimateMinutes == 45 && restored.deadline == stored.deadline)
    }

    @Test("Removing an estimate sends null", arguments: StoreKind.allCases)
    func clear(kind: StoreKind) async throws {
        let h = try await pulled(kind, [Self.task("t", 45)])
        let stored = try #require(try await h.task("t"))
        let command = try #require(Command.setEstimate(stored, to: nil))
        try await h.repository.perform(command)
        #expect(try await ops(of: command.id, in: h) == ["estimate_minutes=null"])
        await h.repository.flush()
        #expect(h.server.task("t")?["estimate_minutes"] == .null)
        #expect(try await h.task("t")?.estimateMinutes == nil)
    }

    @Test(
        "Changing, moving and completing a task keep its estimate and send nothing about it",
        arguments: StoreKind.allCases)
    func otherChanges(kind: StoreKind) async throws {
        let h = try await pulled(kind, [Self.task("t", 45)]) { server in
            server.write("project", "home", "name", .string("Home"), ts: 1)
        }
        var task = try await stored("t", in: h)
        var edited = task
        edited.title = "Renamed"
        edited.due = .allDay(Self.day.adding(days: 1))
        edited.deadline = nil
        edited.priority = 1
        try await h.repository.perform(try #require(Command.update(task, to: edited)))
        task = try await stored("t", in: h)
        try await h.repository.perform(try #require(Command.move(task, toProject: "home")))
        task = try await stored("t", in: h)
        try await h.repository.perform(.complete(task, at: h.clock.now))
        let queued = try await h.outbox().map(\.field)
        #expect(!queued.contains("estimate_minutes"))
        await h.repository.flush()
        await h.repository.refresh()
        #expect(h.server.task("t")?["estimate_minutes"] == .number(45))
        #expect(h.server.register("task", "t", "estimate_minutes")?.ts == 1)
        task = try await stored("t", in: h)
        #expect(task.isCompleted && task.projectID == "home" && task.estimateMinutes == 45)
    }

    @Test("An estimate the server would refuse produces no op", arguments: StoreKind.allCases)
    func outOfRange(kind: StoreKind) async throws {
        let h = try await pulled(kind, [Self.task("t", 45)])
        let stored = try #require(try await h.task("t"))
        for minutes in [0, 10_081] {
            let command = try #require(Command.setEstimate(stored, to: minutes))
            await #expect(throws: CommandError.unsupported("t", .invalidEstimate)) {
                try await h.repository.perform(command)
            }
            await #expect(throws: CommandError.unsupported("new", .invalidEstimate)) {
                try await h.repository.perform(.create(id: .generate(), task: Self.task("new", minutes)))
            }
        }
        #expect(try await h.outbox().isEmpty)
        #expect(try await h.task("t")?.estimateMinutes == 45)
        #expect(try await h.task("new") == nil)
    }

    @Test("A new task sends its estimate; one without sends nothing about it", arguments: StoreKind.allCases)
    func create(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        try await h.repository.perform(.create(id: .generate(), task: Self.task("timed", 45)))
        try await h.repository.perform(.create(id: .generate(), task: Self.task("plain", nil)))
        #expect(
            try await h.outbox().filter { $0.field == "estimate_minutes" }.map(\.entity) == [.task("timed")])
        await h.repository.flush()
        #expect(h.server.task("timed")?["estimate_minutes"] == .number(45))
        #expect(h.server.task("plain")?["title"] == .string("plain"))
    }

    @Test(
        "A repeating series takes an estimate, unless it has open occurrence records",
        arguments: StoreKind.allCases)
    func series(kind: StoreKind) async throws {
        // Upstream carries an estimate to the open records of a series; this client does not.
        let h = try await pulled(kind, [Self.task("series", nil), Self.task("record", nil)]) { server in
            server.write("series", "recurrence", .string("every monday"), ts: 2)
            server.write("record", "series_id", .string("series"), ts: 2)
            server.write("record", "occurrence_date", .string("2026-03-09"), ts: 2)
        }
        var series = try await stored("series", in: h)
        let command = try #require(Command.setEstimate(series, to: 45))
        await #expect(throws: CommandError.unsupported("series", .recurringSeriesWithOpenOccurrences)) {
            try await h.repository.perform(command)
        }
        #expect(try await h.outbox().isEmpty)

        h.server.write("record", "completed_at", .number(1_773_223_200_000), ts: 3)
        await h.repository.refresh()
        series = try await stored("series", in: h)
        let retried = try #require(Command.setEstimate(series, to: 45))
        try await h.repository.perform(retried)
        #expect(try await ops(of: retried.id, in: h) == ["estimate_minutes=45"])
    }

    @Test("A personal copy of a deleted shared task keeps the estimate, written once", arguments: StoreKind.allCases)
    func trashCopy(kind: StoreKind) async throws {
        let deletedAt = Fixtures.referenceDate.addingTimeInterval(-86_400)
        let h = try await Harness(kind, userID: "u-me")
        h.server.write("project", "home", "name", .string("Home"), ts: 1)
        h.server.write(
            "project", "home", "deleted_at", .number(deletedAt.timeIntervalSince1970 * 1_000), ts: 1)
        h.server.seed(Self.task("t", 45, deletedAt: deletedAt))
        h.server.write("t", "project_id", .string("home"), ts: 2)
        h.server.update { $0.memberships = [.object(["projectId": .string("home"), "role": .string("editor")])] }
        await h.repository.refresh()

        try await h.repository.restore(.task("t"))
        let estimates = try await h.outbox().filter { $0.field == "estimate_minutes" }
        #expect(estimates.map { String(decoding: $0.value, as: UTF8.self) } == ["45"])
        let copy = try #require(estimates.first?.entity.id)
        #expect(copy != "t")
        #expect(try await h.task(TaskID(copy))?.estimateMinutes == 45)
        await h.repository.flush()
        #expect(h.server.entity("task", copy)?["estimate_minutes"] == .number(45))
    }
}
