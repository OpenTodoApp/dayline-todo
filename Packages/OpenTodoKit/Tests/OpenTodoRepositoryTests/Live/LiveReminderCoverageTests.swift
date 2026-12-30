import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoRepository

/// What the server may ring for, as the store has it (``LiveRepository/reminderCoverageBasis()``).
@Suite("LiveRepository: reminder coverage")
struct LiveReminderCoverageTests {
    private static let fireAt: Int64 = 1_773_309_600_000

    private func write(
        _ server: FakeServer, _ id: String, on task: String, kind: String? = "absolute", at fireAt: Int64 = Self.fireAt,
        _ more: [String: JSONValue] = [:]
    ) {
        var fields: [String: JSONValue] = [
            "task_id": .string(task), "fire_at": .number(Double(fireAt)), "created_at": .number(1),
            "deleted_at": .null,
        ]
        if let kind { fields["kind"] = .string(kind) }
        for (field, value) in fields.merging(more, uniquingKeysWith: { $1 }).sorted(by: { $0.key < $1.key }) {
            server.write("reminder", id, field, value, ts: 1)
        }
    }

    private func pulled(_ kind: StoreKind, _ fill: (FakeServer) -> Void) async throws -> Harness {
        let h = try await Harness(kind)
        for id: TaskID in ["open", "done", "gone"] {
            h.server.seed(TaskItem(id: id, title: "Task", createdAt: Fixtures.referenceDate))
        }
        h.server.write("done", "completed_at", .number(1_773_223_100_000), ts: 2)
        h.server.write("gone", "deleted_at", .number(1_773_223_100_000), ts: 2)
        fill(h.server)
        await h.repository.refresh()
        #expect(try await h.repository.statusSnapshot().lastError == nil)
        return h
    }

    private func entries(_ h: Harness) async throws -> [String: ReminderCoverageBasis.Entry] {
        let basis = try #require(try await h.repository.reminderCoverageBasis())
        return Dictionary(uniqueKeysWithValues: basis.entries.map { ($0.firing.reminderID.rawValue, $0) })
    }

    @Test("Nothing is said before the first copy is complete", arguments: StoreKind.allCases)
    func firstCopy(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        #expect(try await h.repository.reminderCoverageBasis() == nil)
        await h.repository.refresh()
        #expect(try await h.repository.reminderCoverageBasis()?.entries == [])
    }

    @Test("Every reminder the server may fire counts, and none that it does not", arguments: StoreKind.allCases)
    func rules(kind: StoreKind) async throws {
        let h = try await pulled(kind) { server in
            write(server, "plain", on: "open")
            write(server, "future-kind", on: "open", kind: "solstice")
            write(server, "no-task", on: "never-seen", kind: "relative")
            write(server, "delivered", on: "open", ["delivered_at": .number(Double(Self.fireAt + 5))])
            write(server, "completed", on: "done")
            write(server, "trashed", on: "gone")
            write(server, "removed", on: "open", ["deleted_at": .number(1_773_223_100_000)])
            write(server, "arrive", on: "open", kind: "arrive", ["fire_at": .null, "radius_m": .number(150)])
            write(server, "undated", on: "open", kind: "relative", ["fire_at": .null])
        }
        let found = try await entries(h)
        #expect(Set(found.keys) == ["plain", "future-kind", "no-task", "delivered"])
        #expect(found["plain"] == .init(.init("plain", at: Self.fireAt)))
        #expect(found["delivered"]?.answeredAt == Self.fireAt + 5)
        #expect(found["no-task"]?.repetition == ReminderCoverageBasis.Repetition.none)
    }

    @Test("Repeats that only the server works out", arguments: StoreKind.allCases)
    func repeats(kind: StoreKind) async throws {
        let h = try await pulled(kind) { server in
            server.seedSeries(TaskItem(id: "series", title: "Series", createdAt: Fixtures.referenceDate), next: [])
            write(server, "interval", on: "open", ["repeat_minutes": .number(30)])
            write(server, "once", on: "open", ["repeat_minutes": .null])
            write(server, "odd", on: "open", ["repeat_minutes": .number(7)])
            write(server, "missed", on: "series", kind: "relative", ["offset_minutes": .number(0)])
            write(server, "kindless", on: "series", kind: nil)
            write(server, "fixed", on: "series")
        }
        let found = try await entries(h).mapValues(\.repetition)
        #expect(
            found == [
                "interval": .every(minutes: 30), "once": .none, "odd": .unknown, "missed": .unknown,
                "kindless": .unknown, "fixed": .none,
            ])
    }

    @Test("A project that is archived or in the Trash is quiet, with what is below it", arguments: StoreKind.allCases)
    func projects(kind: StoreKind) async throws {
        let h = try await pulled(kind) { server in
            for (project, field, value) in [
                ("archived", "archived", JSONValue.bool(true)), ("trashed", "deleted_at", .number(1_773_223_100_000)),
                ("child", "parent_id", .string("archived")), ("live", "archived", .bool(false)),
            ] {
                server.write("project", project, "name", .string("Project"), ts: 1)
                server.write("project", project, field, value, ts: 1)
            }
            for project in ["archived", "trashed", "child", "live", "unknown"] {
                server.seed(
                    TaskItem(
                        id: TaskID("in-\(project)"), title: "Task", projectID: ProjectID(project),
                        createdAt: Fixtures.referenceDate))
                write(server, project, on: "in-\(project)")
            }
        }
        #expect(try await Set(entries(h).keys) == ["live", "unknown"])
    }

    @Test(
        "The cursor belongs to the entries, and can move without a change of any reminder",
        arguments: StoreKind.allCases)
    func cursor(kind: StoreKind) async throws {
        let h = try await pulled(kind) { write($0, "r", on: "open") }
        let first = try #require(try await h.repository.reminderCoverageBasis())
        #expect(first.cursor == (try await h.store.syncCheckpoint().cursor))
        #expect(first.cursor > 0)

        let revision = h.repository.reminderRevision
        h.server.write("label", "l", "name", .string("Label"), ts: 3)
        await h.repository.refresh()
        let second = try #require(try await h.repository.reminderCoverageBasis())
        #expect(second.cursor > first.cursor)
        #expect(second.entries == first.entries)
        #expect(h.repository.reminderRevision == revision, "So nobody plans again: the app has to ask")
    }
}
