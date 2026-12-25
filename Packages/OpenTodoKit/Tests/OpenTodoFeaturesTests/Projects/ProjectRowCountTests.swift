import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

/// Issue #152 (owner decision 2026-12-08, #135): a project's row count (Projects list on
/// iPhone, project rows in the Mac sidebar) is the number of open tasks the project's
/// screen shows, deferred and Someday tasks included.
@Suite("Project row count matches the project screen")
@MainActor
struct ProjectRowCountTests {
    static let garage: ProjectID = "garage"
    static let shelf: ProjectID = "garage-shelf"
    static let tools: SectionID = "garage-tools"

    static var today: CalendarDay { CalendarDay(Fixtures.referenceDate, in: Fixtures.referenceCalendar) }

    static func task(
        _ id: String,
        project: ProjectID = garage,
        section: SectionID? = nil,
        parent: TaskID? = nil,
        due: Due? = nil,
        start: StartValue? = nil,
        completed: Bool = false,
        deleted: Bool = false,
        position: Double
    ) -> TaskItem {
        TaskItem(
            id: TaskID(id), title: id, due: due, start: start,
            completedAt: completed ? Fixtures.referenceDate : nil, deletedAt: deleted ? Fixtures.referenceDate : nil,
            projectID: project, sectionID: section, parentID: parent, createdAt: Fixtures.referenceDate,
            position: position)
    }

    /// A project with plain, deferred, Someday, started and dated tasks, a section, a
    /// subtask, a completed and a deleted task, and a sub-project with a Someday task.
    static func makeRepository() -> FixtureRepository {
        let tasks = [
            task("plain", position: 1),
            task("deferred", start: .date(today.adding(days: 3)), position: 2),
            task("someday", start: .someday, position: 3),
            task("started", start: .date(today.adding(days: -1)), position: 4),
            task("due-later", due: .allDay(today.adding(days: 5)), position: 5),
            task("deferred-in-section", section: tools, start: .date(today.adding(days: 10)), position: 6),
            task("someday-subtask", parent: "plain", start: .someday, position: 7),
            task("completed", start: .someday, completed: true, position: 8),
            task("deleted", start: .date(today.adding(days: 2)), deleted: true, position: 9),
            task("shelf-someday", project: shelf, start: .someday, position: 1),
        ]
        return FixtureRepository(
            projects: [
                Project(id: garage, name: "Garage", position: 1),
                Project(id: shelf, name: "Shelf", position: 1, parentID: garage),
            ],
            tasks: tasks,
            sections: [ProjectSection(id: tools, name: "Tools", projectID: garage, position: 1)],
            calendar: Fixtures.referenceCalendar,
            now: { Fixtures.referenceDate })
    }

    @Test("The Projects list, the Mac sidebar and the project screen agree, deferred and Someday included")
    func countsMatchScreen() async {
        let repository = Self.makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let overview = lists.projectsOverviewModel()
        // What the Mac sidebar's rows read.
        var sidebar: OpenTaskCounts { lists.counts.counts }
        let garageScreen = lists.projectSectionsModel(Self.garage, calendar: Fixtures.referenceCalendar)
        let shelfScreen = lists.projectSectionsModel(Self.shelf, calendar: Fixtures.referenceCalendar)
        let observers = [
            Task { await overview.run() }, Task { await garageScreen.run() }, Task { await shelfScreen.run() },
        ]
        defer { for observer in observers { observer.cancel() } }

        #expect(await eventually { garageScreen.hasLoaded && shelfScreen.hasLoaded })
        #expect(await eventually { overview.items.first?.openCount == 7 })
        #expect(await eventually { sidebar.count(for: Self.garage) == 7 && sidebar.count(for: Self.shelf) == 1 })

        // The screen: every open task, however it is planned, the subtask included
        // (it is a row of the project's list); not the completed or deleted one, and not
        // the sub-project's task.
        #expect(
            Set(garageScreen.tasks.map(\.id.rawValue)) == [
                "plain", "deferred", "someday", "started", "due-later", "deferred-in-section", "someday-subtask",
            ])
        #expect(shelfScreen.tasks.map(\.id.rawValue) == ["shelf-someday"])

        // The row counts are the screens' task counts.
        let row = overview.items.first { $0.id == Self.garage }
        #expect(row?.openCount == garageScreen.tasks.count)
        #expect(row?.children.map(\.openCount) == [shelfScreen.tasks.count])
        #expect(sidebar.count(for: Self.garage) == garageScreen.tasks.count)
        #expect(sidebar.count(for: Self.shelf) == shelfScreen.tasks.count)
        // The sub-project row on the project's own screen too.
        #expect(garageScreen.subprojects.map(\.openCount) == [shelfScreen.tasks.count])
    }

    @Test("Completing a Someday task lowers the row count and the screen together")
    func countsFollowChanges() async {
        let repository = Self.makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let overview = lists.projectsOverviewModel()
        // What the Mac sidebar's rows read.
        var sidebar: OpenTaskCounts { lists.counts.counts }
        let screen = lists.projectSectionsModel(Self.garage, calendar: Fixtures.referenceCalendar)
        let observers = [Task { await overview.run() }, Task { await screen.run() }]
        defer { for observer in observers { observer.cancel() } }
        #expect(await eventually { screen.tasks.count == 7 && overview.items.first?.openCount == 7 })

        let someday = screen.tasks.first { $0.id == "someday" }!
        await screen.toggleCompletion(of: someday)
        #expect(await eventually { screen.tasks.count == 6 })
        #expect(await eventually { overview.items.first?.openCount == 6 && sidebar.count(for: Self.garage) == 6 })
    }
}
