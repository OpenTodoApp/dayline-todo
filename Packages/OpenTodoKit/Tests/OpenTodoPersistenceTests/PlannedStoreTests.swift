import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

/// Issue #188: the planned tasks (``LocalStore/plannedSnapshot()``) on every store: open,
/// a time sector and no due date, with or without a project, in list order; the same set
/// as ``SectorPlan/isPlanned(_:)`` minus what no list shows (tasks of a deleted project).
/// An open subtask of a completed parent is under that parent only (issue #136).
@Suite("LocalStore: planned tasks")
struct PlannedStoreTests {
    let now = Fixtures.referenceDate
    let calendar = Fixtures.referenceCalendar

    private var today: CalendarDay { CalendarDay(now, in: calendar) }

    private func task(
        _ id: String, due: Due? = nil, deadline: CalendarDay? = nil, start: StartValue? = nil, sector: String? = nil,
        project: ProjectID? = nil, parent: TaskID? = nil, completed: Bool = false, deleted: Bool = false,
        position: Double = 0
    ) -> TaskItem {
        TaskItem(
            id: TaskID(id), title: id, due: due, deadline: deadline, start: start,
            sector: sector.flatMap(TimeSector.init(wireValue:)), completedAt: completed ? now : nil,
            deletedAt: deleted ? now : nil, projectID: project, parentID: parent, createdAt: now, position: position)
    }

    private var cases: [TaskItem] {
        [
            task("plain", position: 0),
            task("this-week", sector: "2026-W11", position: 5),
            task("carried", sector: "2025-Q4", position: 1),
            task("unreadable", sector: "2027-H1", position: 2),
            task("someday", start: .someday, sector: "2026-03", position: 3),
            task("deadline-later", deadline: today.adding(days: 4), sector: "2026-W11", position: 4),
            task("in-project", sector: "2026-04", project: "p", position: 6),
            task("dated", due: .allDay(today.adding(days: 2)), sector: "2026-W11", position: 7),
            task("done", sector: "2026-W11", completed: true, position: 8),
            task("deleted", sector: "2026-W11", deleted: true, position: 9),
            task("in-deleted-project", sector: "2026-W11", project: "gone", position: 10),
            task("parent", project: "p", completed: true, position: 11),
            task("child-of-done", sector: "2026-W12", project: "p", parent: "parent", position: 12),
            task("same-position-b", sector: "2026-W12", position: 13),
            task("same-position-a", sector: "2026-W13", position: 13),
        ]
    }

    private func seeded(_ kind: StoreKind) async throws -> any LocalStore {
        let store = try kind.make()
        let tasks = cases
        try await store.write { tx in
            try tx.upsertProject(Project(id: "p", name: "Home", position: 1))
            try tx.upsertProject(Project(id: "gone", name: "Gone", position: 2))
            try tx.setProjectDeletedAt("gone", Fixtures.referenceDate)
            for task in tasks { try tx.upsertTask(task) }
        }
        return store
    }

    @Test("Open, a sector, no due date; any project but a deleted one; no subtask of a completed one",
          arguments: StoreKind.allCases)
    func planned(kind: StoreKind) async throws {
        let store = try await seeded(kind)
        let planned = try await store.plannedSnapshot()
        #expect(
            planned.map(\.id.rawValue) == [
                "carried", "unreadable", "someday", "deadline-later", "this-week", "in-project",
                "same-position-a", "same-position-b",
            ])
        let hidden: Set<TaskID> = ["in-deleted-project", "child-of-done"]
        let expected = cases.filter(SectorPlan.isPlanned).map(\.id).filter { !hidden.contains($0) }
        #expect(Set(planned.map(\.id)) == Set(expected))
        #expect(planned.allSatisfy { $0.syncState == .synced })
    }

    @Test("The stream follows a sector set, a date given and a sector cleared", arguments: StoreKind.allCases)
    func observed(kind: StoreKind) async throws {
        let store = try await seeded(kind)
        let stream = store.observePlanned()
        var iterator = stream.makeAsyncIterator()
        let first = await iterator.next()
        #expect(first?.count == 8)

        var plain = try #require(try await store.task("plain"))
        plain.sector = TimeSector(wireValue: "2026-W12")
        let planned = plain
        try await store.write { tx in try tx.upsertTask(planned) }
        #expect(await iterator.next()?.map(\.id.rawValue).first == "plain")

        var dated = try #require(try await store.task("this-week"))
        dated.due = .allDay(today)
        let datedTask = dated
        try await store.write { tx in try tx.upsertTask(datedTask) }
        #expect(await iterator.next()?.contains { $0.id == "this-week" } == false)

        var cleared = try #require(try await store.task("carried"))
        cleared.sector = nil
        let clearedTask = cleared
        try await store.write { tx in try tx.upsertTask(clearedTask) }
        let last = try #require(await iterator.next())
        #expect(!last.contains { $0.id == "carried" })
        #expect(last.count == 7)
    }

    @Test("The fixture sample: its three sectored tasks are planned, on every store", arguments: StoreKind.allCases)
    func fixtures(kind: StoreKind) async throws {
        typealias T = Fixtures.SampleTask
        for language in FixtureLanguage.allCases {
            let store = try kind.make()
            let data = Fixtures.sample(language)
            try await seed(store, data)
            let planned = try await store.plannedSnapshot().map(\.id)
            #expect(planned == [T.clearGarage, .chooseWallpaper, .taxReturn].map { $0.id(language) })
        }
    }
}
