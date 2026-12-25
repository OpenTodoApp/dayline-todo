import Foundation
import Observation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// A project with all that shapes its screen: tasks without a section and in two sections, an
/// empty section between them, every kind of due date, and subtasks that are open, completed,
/// nested, under another heading and in another project.
enum ProjectScreenFixture {
    static let calendar = Fixtures.referenceCalendar
    static let now = Fixtures.referenceDate
    static let today = CalendarDay(Fixtures.referenceDate, in: Fixtures.referenceCalendar)
    static let garage: ProjectID = "garage"
    static let shelf: ProjectID = "shelf"
    static let tools: SectionID = "tools"
    static let empty: SectionID = "empty"
    static let paint: SectionID = "paint"
    /// The branches a window has open: one down to a grandchild, one in a section.
    static let expanded: [TaskID] = ["none-0", "none-0-nested", "tools-0"]

    static let projects = [Project(id: garage, name: "Garage", position: 1), Project(id: shelf, name: "Shelf", position: 2)]
    static let sections = [
        ProjectSection(id: tools, name: "Tools", projectID: garage, position: 1),
        ProjectSection(id: empty, name: "Empty", projectID: garage, position: 2),
        ProjectSection(id: paint, name: "Paint", projectID: garage, position: 3),
    ]

    /// `count` tasks under each heading but the empty one, in an order that differs by hand,
    /// by date and by priority, and the subtasks.
    static func tasks(count: Int = 6, title: String = "") -> [TaskItem] {
        var tasks: [TaskItem] = []
        func add(
            _ id: String, due: Due? = nil, priority: Int = 4, project: ProjectID = garage, section: SectionID? = nil,
            parent: TaskID? = nil, completed: Bool = false, position: Int
        ) {
            tasks.append(
                TaskItem(
                    id: TaskID(rawValue: id), title: title + id, due: due, priority: priority,
                    completedAt: completed ? now : nil, projectID: project, sectionID: section, parentID: parent,
                    createdAt: now, position: Double(position) * 1_000))
        }
        let zones = ["Asia/Tokyo", "America/New_York"].compactMap(TimeZone.init(identifier:))
        for (name, section) in [("none", nil), ("tools", tools), ("paint", paint)] {
            for index in 0..<count {
                let day = today.adding(days: (count - index) / 2)
                let due: Due? =
                    switch index % 5 {
                    case 0: .allDay(day)
                    case 1: .floating(day, hour: 9)
                    case 2: .zoned(day, hour: 1, timeZone: zones[index % zones.count])
                    case 3: .zoned(day, hour: 22, timeZone: zones[index % zones.count])
                    default: nil
                    }
                add("\(name)-\(index)", due: due, priority: 1 + (index * 3) % 4, section: section, position: index + 1)
            }
        }
        add("none-0-open", parent: "none-0", position: 1)
        add("none-0-done", parent: "none-0", completed: true, position: 2)
        add("none-0-nested", parent: "none-0", position: 3)
        add("none-0-nested-child", parent: "none-0-nested", position: 1)
        add("none-0-tools", section: tools, parent: "none-0", position: 50)
        add("none-0-shelf", project: shelf, parent: "none-0", position: 1)
        add("tools-0-open", section: tools, parent: "tools-0", position: 1)
        return tasks
    }

    static func repository(count: Int = 6, title: String = "") -> FixtureRepository {
        FixtureRepository(
            projects: projects, tasks: tasks(count: count, title: title), sections: sections, calendar: calendar,
            now: { now })
    }
}

/// One window with the project's screen open, observing.
@MainActor
private struct Window {
    let lists: TaskLists
    let model: ProjectSectionsModel
    private let run: Task<Void, Never>
    private let observe: Task<Void, Never>

    /// Loaded, with ``ProjectScreenFixture/expanded`` open.
    init(_ repository: FixtureRepository) async throws {
        (lists, run) = makeLists(repository)
        let model = lists.projectSectionsModel(ProjectScreenFixture.garage, calendar: ProjectScreenFixture.calendar)
        self.model = model
        observe = Task { await model.run() }
        let tree = lists.tree
        let loaded = await eventually { [lists] in
            lists.projects.hasLoaded && model.hasLoaded
                && model.tasks.first { $0.id == "none-0" }.map { tree.rows([$0]).first?.total } == 4
        }
        guard loaded else { close(); throw NotLoaded() }
        for id in ProjectScreenFixture.expanded { tree.toggle(id) }
    }

    struct NotLoaded: Error {}

    var outline: DayOutline<SectionID?> { model.outline(in: lists.tree) }

    func item(_ section: SectionID?) throws -> ProjectSectionItem {
        try #require(model.sections.first { $0.section?.id == section })
    }

    func close() {
        run.cancel()
        observe.cancel()
    }

    /// Cuts the window off, so that nothing arrives from the repository any more.
    func disconnect() async {
        close()
        await run.value
        await observe.value
    }
}

/// What the screen shows and offers: the headings, the rows under each, and the tasks the
/// selection, the keys and the scroll position take. Whole tasks, so that an old title or
/// date is told from the new one.
private struct ScreenRows: Equatable {
    struct Row: Equatable {
        var task: TaskItem
        var depth: Int
        var done: Int
        var total: Int
        var expanded: Bool

        init(_ row: TaskTree.Row) {
            (task, depth, done, total, expanded) = (row.task, row.depth, row.done, row.total, row.expanded)
        }
    }

    var headings: [ProjectSectionItem]
    var rows: [[Row]]
    var visible: [TaskItem]
    var tasks: [TaskItem]
    var ids: Set<TaskID>

    /// As the screens worked it out on every access, from the repository's groups.
    @MainActor
    static func workedOut(
        _ model: ProjectSectionsModel, _ tree: TaskTree, calendar: Calendar = ProjectScreenFixture.calendar
    ) -> ScreenRows {
        func sections() -> [ProjectSectionItem] {
            ProjectSectionLayout.items(model.groups, sort: model.sort, calendar: calendar)
        }
        func reserved() -> Set<TaskID> { Set(sections().flatMap(\.tasks).map(\.id)) }
        return ScreenRows(
            headings: sections(),
            rows: sections().map { item in
                model.isExpanded(item) ? tree.rows(item.tasks, reserving: reserved()).map(Row.init) : []
            },
            visible: sections().filter { model.isExpanded($0) }.flatMap {
                tree.rows($0.tasks, reserving: reserved()).map(\.task)
            },
            tasks: sections().flatMap(\.tasks), ids: reserved())
    }

    /// As the screens read it now.
    @MainActor
    static func shown(_ model: ProjectSectionsModel, _ tree: TaskTree) -> ScreenRows {
        ScreenRows(
            headings: model.sections,
            rows: model.sections.map { model.outline(in: tree).rows(of: $0.section?.id).map(Row.init) },
            visible: model.visibleTasks(in: tree), tasks: model.tasks, ids: model.taskIDs)
    }
}

/// The project screen's order and rows are worked out once per state
/// (``ProjectSectionsModel/sections``, ``ProjectSectionsModel/outline(in:)``): they are those
/// the screen worked out on every access before, through every change of what they depend on.
@Suite("Project screen: order and rows once per state")
@MainActor
struct ProjectScreenRowsTests {
    private typealias F = ProjectScreenFixture

    private func expectCurrentRows(
        _ window: Window, _ comment: Comment, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let (model, tree) = (window.model, window.lists.tree)
        let shown = ScreenRows.shown(model, tree)
        #expect(shown == ScreenRows.workedOut(model, tree), comment, sourceLocation: sourceLocation)
        // The rows, the selection, the keys and the scroll position in one order, each row once.
        let outline = window.outline
        #expect(outline.tasks == shown.visible, comment, sourceLocation: sourceLocation)
        #expect(outline.rows.map(\.task) == shown.visible, comment, sourceLocation: sourceLocation)
        #expect(outline.taskIDs == shown.visible.map(\.id), comment, sourceLocation: sourceLocation)
        #expect(outline.rowIDs == shown.visible.map(\.id.rawValue), comment, sourceLocation: sourceLocation)
        #expect(Set(outline.taskIDs).count == outline.taskIDs.count, comment, sourceLocation: sourceLocation)
    }

    // MARK: - Once per state

    @Test("Reading again works nothing out; each part of the state works out once what depends on it")
    func buildsOncePerState() async throws {
        let window = try await Window(F.repository())
        await window.disconnect()
        let (model, tree) = (window.model, window.lists.tree)
        func read() {
            for _ in 0..<5 {
                _ = (model.sections, model.tasks, model.taskIDs, model.visibleTasks(in: tree), model.outline(in: tree))
            }
        }
        read()
        func expectBuilds(
            layouts: Int, outlines: Int, _ comment: Comment, sourceLocation: SourceLocation = #_sourceLocation,
            _ change: () throws -> Void
        ) rethrows {
            let before = (model.layoutBuilds, model.outlineBuilds)
            try change()
            read()
            #expect(model.layoutBuilds - before.0 == layouts, comment, sourceLocation: sourceLocation)
            #expect(model.outlineBuilds - before.1 == outlines, comment, sourceLocation: sourceLocation)
        }
        expectBuilds(layouts: 0, outlines: 0, "nothing changed") {}
        expectBuilds(layouts: 1, outlines: 1, "by date") { model.sort = .date }
        expectBuilds(layouts: 0, outlines: 0, "by date again") { model.sort = .date }
        expectBuilds(layouts: 1, outlines: 1, "by priority") { model.sort = .priority }
        expectBuilds(layouts: 1, outlines: 1, "by hand") { model.sort = .manual }
        // Folding and opening a branch change the rows only, never the order.
        try expectBuilds(layouts: 0, outlines: 1, "folded") { model.toggle(try window.item(F.tools)) }
        try expectBuilds(layouts: 0, outlines: 1, "unfolded") { model.toggle(try window.item(F.tools)) }
        expectBuilds(layouts: 0, outlines: 1, "a branch closed") { tree.toggle("none-0") }
        // The subtasks as their observation delivers them, the project's groups unchanged.
        let subtasks = F.tasks().filter { $0.parentID != nil }
        tree.update(subtasks)
        read()
        expectBuilds(layouts: 0, outlines: 0, "the same subtasks") { tree.update(subtasks) }
        expectBuilds(layouts: 0, outlines: 1, "a subtask less") { tree.update(subtasks.dropLast()) }
    }

    @Test("Passes of an unchanged screen: the rows of before, for one projection of each heading")
    func passesOfAnUnchangedScreen() async throws {
        let window = try await Window(F.repository(count: 40))
        await window.disconnect()
        let (model, tree) = (window.model, window.lists.tree)
        let (passes, headings) = (20, 4)
        #expect(model.sort == .manual)
        // Each one another order than before, so that each has to be worked out.
        for sort in [ProjectTaskSort.date, .priority, .manual] {
            model.sort = sort
            // App/iOS/Projects/ProjectScreen.swift until 1.1: the row IDs, the task IDs and Select
            // mode each took the rows of every heading, and the list took them once more.
            var projections = tree.rowsBuilt
            var before: [[TaskID]] = []
            for _ in 0..<passes {
                let sections = ProjectSectionLayout.items(model.groups, sort: sort, calendar: F.calendar)
                let ids = Set(sections.flatMap(\.tasks).map(\.id))
                before = (0..<4).map { _ in
                    sections.filter { model.isExpanded($0) }.flatMap { tree.rows($0.tasks, reserving: ids).map(\.id) }
                }
            }
            #expect(tree.rowsBuilt - projections == passes * 4 * headings)

            projections = tree.rowsBuilt
            let layouts = model.layoutBuilds
            var after: [[TaskID]] = []
            for _ in 0..<passes {
                after = [
                    model.outline(in: tree).rowIDs.map { TaskID(rawValue: $0) }, model.outline(in: tree).taskIDs,
                    model.outline(in: tree).tasks.map(\.id),
                    model.sections.flatMap { model.outline(in: tree).rows(of: $0.section?.id).map(\.id) },
                ]
            }
            #expect(tree.rowsBuilt - projections == headings)
            #expect(model.layoutBuilds - layouts == 1)
            #expect(after == before)
        }
    }

    // MARK: - Every change shows

    /// What can change on the screen, on this device or by a sync.
    enum Change: CaseIterable {
        case renamed, completed, due, priority, position, added, deleted
        case toSection, toNoSection, toOtherProject, fromOtherProject
        case sectionRenamed, sectionMoved, sectionAdded, sectionDeleted
        /// A subtask in another project and a completed one: no group has them.
        case subtaskElsewhere, completedSubtask

        /// Makes the change; the returned condition holds once the screen shows it.
        @MainActor
        fileprivate func perform(
            in window: Window, _ repository: FixtureRepository
        ) async throws -> @MainActor () -> Bool {
            let model = window.model
            let tree = window.lists.tree
            func shown(_ id: TaskID) -> TaskItem? { model.outline(in: tree).tasks.first { $0.id == id } }
            func row(_ id: TaskID) -> TaskTree.Row? { model.outline(in: tree).rows.first { $0.id == id } }
            func under(_ section: SectionID?) -> [TaskID] { model.outline(in: tree).rows(of: section).map(\.id) }
            /// Another device's revision of a task.
            func revise(_ id: TaskID, _ change: (inout TaskItem) -> Void) async throws {
                var task = try #require(await repository.task(id))
                change(&task)
                await repository.receiveRevision(task)
            }
            func structure(_ intent: StructureIntent) async throws {
                _ = try await repository.perform(StructureCommand(intent))
            }
            switch self {
            case .renamed:
                try await revise("tools-1") { $0.title = "Renamed" }
                return { shown("tools-1")?.title == "Renamed" }
            case .completed:
                try await window.model.toggleCompletion(of: #require(shown("none-1")))
                return { shown("none-1") == nil }
            case .due:
                let due = Due.allDay(F.today.adding(days: -30))
                try await revise("paint-4") { $0.due = due }
                return { shown("paint-4")?.due == due }
            case .priority:
                try await revise("paint-1") { $0.priority = 1 }
                return { shown("paint-1")?.priority == 1 }
            case .position:
                try await revise("paint-5") { $0.position = 1 }
                return { shown("paint-5")?.position == 1 }
            case .added:
                let task = TaskItem(
                    id: "added", title: "Added", due: .allDay(F.today), projectID: F.garage, sectionID: F.empty,
                    createdAt: F.now, position: 1)
                _ = try await repository.perform(.create(id: "create-added", task: task))
                return { under(F.empty) == ["added"] }
            case .deleted:
                let task = try #require(await repository.task("none-2"))
                _ = try await repository.perform(.delete(id: "delete", task: task))
                return { shown("none-2") == nil }
            case .toSection:
                try await revise("none-3") { $0.sectionID = F.empty }
                return { under(F.empty) == ["none-3"] && !under(nil).contains("none-3") }
            case .toNoSection:
                try await revise("tools-3") { $0.sectionID = nil }
                return { under(nil).contains("tools-3") && !under(F.tools).contains("tools-3") }
            case .toOtherProject:
                try await revise("paint-2") { $0.projectID = F.shelf; $0.sectionID = nil }
                return { shown("paint-2") == nil }
            case .fromOtherProject:
                try await revise("none-0-shelf") { $0.projectID = F.garage }
                return { row("none-0-shelf")?.depth == 1 }
            case .sectionRenamed:
                try await structure(.renameSection(F.empty, name: "Bin"))
                return { model.sections.contains { $0.section?.name == "Bin" } }
            case .sectionMoved:
                try await structure(.moveSection(F.paint, .up))
                return { model.outline(in: tree).sections.map(\.group) == [nil, F.tools, F.paint, F.empty] }
            case .sectionAdded:
                try await structure(.createSection("new", projectID: F.garage, name: "New"))
                return { model.sections.last?.section?.id == "new" && model.sections.last?.count == 0 }
            case .sectionDeleted:
                try await structure(.deleteSection(F.tools))
                return { !model.sections.contains { $0.section?.id == F.tools } && under(nil).contains("tools-1") }
            case .subtaskElsewhere:
                try await revise("none-0-shelf") { $0.projectID = F.garage; $0.completedAt = F.now }
                // Without the subtask that has its own place under Tools.
                return { row("none-0")?.total == 4 && row("none-0")?.done == 2 }
            case .completedSubtask:
                try await revise("none-0-done") { $0.completedAt = nil }
                return { row("none-0-done")?.depth == 1 && row("none-0")?.done == 0 }
            }
        }
    }

    @Test(
        "A change shows at once in every order, and whoever read a kept outline is told of it",
        arguments: Change.allCases, ProjectTaskSort.allCases)
    func changeShows(_ change: Change, sort: ProjectTaskSort) async throws {
        let repository = F.repository()
        let window = try await Window(repository)
        defer { window.close() }
        window.model.sort = sort
        expectCurrentRows(window, "before")
        let builds = window.model.outlineBuilds
        let told = Mutex(false)
        // Kept: the read works nothing out, and must still follow what the outline shows.
        withObservationTracking {
            _ = window.outline
        } onChange: {
            told.withLock { $0 = true }
        }
        #expect(window.model.outlineBuilds == builds)

        let shows = try await change.perform(in: window, repository)
        #expect(await eventually { shows() && told.withLock { $0 } })
        expectCurrentRows(window, "after")
        // The other orders of the new state, and folded: nothing of the old one is left in them.
        for sort in ProjectTaskSort.allCases {
            window.model.sort = sort
            expectCurrentRows(window, "after, \(sort)")
        }
        for item in window.model.sections { window.model.toggle(item) }
        #expect(window.outline.rows.isEmpty)
        expectCurrentRows(window, "after, folded")
    }

    @Test("The order, a folded heading and an open branch tell whoever they concern, and nobody else")
    func localChangesTell() async throws {
        let window = try await Window(F.repository())
        await window.disconnect()
        let (model, tree) = (window.model, window.lists.tree)
        func told(by change: () -> Void) -> (headings: Bool, rows: Bool) {
            _ = (model.sections, window.outline)
            let told = Mutex((headings: false, rows: false))
            withObservationTracking {
                _ = (model.sections, model.tasks, model.taskIDs)
            } onChange: {
                told.withLock { $0.headings = true }
            }
            withObservationTracking {
                _ = window.outline
            } onChange: {
                told.withLock { $0.rows = true }
            }
            change()
            expectCurrentRows(window, "after a change in the window")
            return told.withLock { $0 }
        }
        let tools = try window.item(F.tools)
        #expect(told { model.sort = .date } == (true, true))
        #expect(told { model.toggle(tools) } == (false, true))
        #expect(model.outline(in: tree).rows(of: F.tools).isEmpty)
        #expect(told { model.toggle(tools) } == (false, true))
        #expect(model.outline(in: tree).rows(of: F.tools).map(\.id).contains("tools-0-open"))
        #expect(told { tree.toggle("none-0") } == (false, true))
        #expect(!model.outline(in: tree).taskIDs.contains("none-0-open"))
        #expect(told {} == (false, false))
    }

    @Test("An empty project, its headings alone, and one that loses its last task")
    func emptyProject() async throws {
        let task = TaskItem(id: "only", title: "Only", projectID: F.garage, createdAt: F.now, position: 1)
        let repository = FixtureRepository(
            projects: F.projects, tasks: [task], sections: F.sections, calendar: F.calendar, now: { F.now })
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let model = lists.projectSectionsModel(F.garage, calendar: F.calendar)
        #expect(model.sections.isEmpty && model.tasks.isEmpty && model.outline(in: lists.tree).sections.isEmpty)
        let observe = Task { await model.run() }
        defer { observe.cancel() }
        #expect(await eventually { model.outline(in: lists.tree).taskIDs == ["only"] })
        #expect(model.sections.map(\.section?.id) == [nil, F.tools, F.empty, F.paint])

        await model.toggleCompletion(of: task)
        // "No section" goes with its last task; the empty headings stay.
        #expect(await eventually { model.sections.map(\.section?.id) == [F.tools, F.empty, F.paint] })
        #expect(model.tasks.isEmpty && model.taskIDs.isEmpty && model.outline(in: lists.tree).rows.isEmpty)
        #expect(model.phase == .content)
        await lists.undo.undo()
        #expect(await eventually { model.outline(in: lists.tree).rows(of: nil).map(\.id) == ["only"] })
    }

    // MARK: - Moves, selection, days

    @Test("A task dropped between the rows on screen lands there, and Undo puts it back")
    func drop() async throws {
        let window = try await Window(F.repository())
        defer { window.close() }
        let (lists, model) = (window.lists, window.model)
        func shown(_ section: SectionID?) -> [TaskID] { window.outline.rows(of: section).map(\.id) }
        let before = shown(nil)
        #expect(before.prefix(5) == ["none-0", "none-0-open", "none-0-nested", "none-0-nested-child", "none-1"])

        // Within the heading, before "none-1", whose row is below the open subtasks.
        let list = try window.item(nil).tasks
        let moved = try #require(list.first { $0.id == "none-4" })
        let index = window.outline.rows(of: nil).insertionIndex(4, in: list)
        #expect(await lists.drop(moved, at: index, in: list, heading: .section(F.garage, nil)))
        #expect(await eventually { shown(nil).dropFirst(4).prefix(2) == ["none-4", "none-1"] })
        expectCurrentRows(window, "reordered")
        await lists.undo.undo()
        #expect(await eventually { shown(nil) == before })
        expectCurrentRows(window, "reordered, undone")

        // Into the empty section, and out of the heading it was under.
        let first = try #require(model.tasks.first { $0.id == "paint-0" })
        let empty = try window.item(F.empty).tasks
        #expect(await lists.drop(first, onHeading: .section(F.garage, F.empty), list: empty))
        #expect(await eventually { shown(F.empty) == ["paint-0"] && !shown(F.paint).contains("paint-0") })
        #expect(TaskMoveChoices.headings(for: first, in: model.sections).map(\.section?.id) == [nil, F.tools, F.paint])
        expectCurrentRows(window, "moved to the empty section")
    }

    @Test("The selection, the Task menu's tasks and the outline's keys take the rows on screen")
    func selection() async throws {
        let window = try await Window(F.repository())
        await window.disconnect()
        let (model, tree) = (window.model, window.lists.tree)
        let ids: Set<TaskID> = ["paint-1", "none-0-nested", "tools-2"]
        func selected() -> [TaskID] { BulkSelection(ids, in: model.visibleTasks(in: tree)).tasks.map(\.id) }
        #expect(selected() == ["none-0-nested", "tools-2", "paint-1"])
        let target = try #require(window.outline.rows.outlineKeyTarget("none-0-nested"))
        #expect(target.parent == "none-0" && target.row.expanded)
        // A folded heading and a closed branch take their rows out of all of them.
        model.toggle(try window.item(F.tools))
        #expect(selected() == ["none-0-nested", "paint-1"])
        tree.toggle("none-0")
        #expect(selected() == ["paint-1"])
        #expect(window.outline.rows.outlineKeyTarget("none-0-nested") == nil)
        // The subtask under the folded heading keeps its place there.
        tree.toggle("none-0")
        #expect(!window.outline.taskIDs.contains("none-0-tools"))
        #expect(model.taskIDs.contains("none-0-tools"))
    }

    @Test("Another day begins: the order by date compares due dates only and stays")
    func anotherDay() async throws {
        let clock = Mutex(F.now)
        let repository = FixtureRepository(
            projects: F.projects, tasks: F.tasks(), sections: F.sections, calendar: F.calendar,
            now: { clock.withLock { $0 } })
        let window = try await Window(repository)
        defer { window.close() }
        window.model.sort = .date
        let order = window.outline.taskIDs
        clock.withLock { $0 += 26 * 60 * 60 }
        await repository.simulateDayChange()
        // The day has reached the screen when a change made after it has.
        var renamed = try #require(await repository.task("paint-1"))
        renamed.title = "Renamed on the next day"
        await repository.receiveRevision(renamed)
        #expect(await eventually { window.outline.tasks.contains { $0.title == renamed.title } })
        #expect(window.outline.taskIDs == order)
        expectCurrentRows(window, "on the next day")
    }

    // MARK: - Windows and accounts

    @Test("Two accounts with the same IDs: each screen keeps its own tasks, order, folds and branches")
    func twoAccounts() async throws {
        let (private1, private2) = (F.repository(title: "A "), F.repository(title: "B "))
        let (first, second) = (try await Window(private1), try await Window(private2))
        defer {
            first.close()
            second.close()
        }
        func expectOwnTasks(sourceLocation: SourceLocation = #_sourceLocation) {
            for (window, name) in [(first, "A "), (second, "B ")] {
                let shown = window.outline.tasks + window.model.tasks
                #expect(!shown.isEmpty && shown.allSatisfy { $0.title.hasPrefix(name) }, sourceLocation: sourceLocation)
                expectCurrentRows(window, "\(name)", sourceLocation: sourceLocation)
            }
        }
        expectOwnTasks()
        first.model.sort = .priority
        first.model.toggle(try first.item(F.tools))
        first.lists.tree.toggle("none-0")
        let builds = (second.model.layoutBuilds, second.model.outlineBuilds)
        expectOwnTasks()
        #expect(second.outline.rows(of: F.tools).count > 0 && second.outline.taskIDs.contains("none-0-open"))
        #expect(second.model.layoutBuilds == builds.0 && second.model.outlineBuilds == builds.1)

        // A change of one account reaches its own screen only.
        var renamed = try #require(await private1.task("paint-1"))
        renamed.title = "A renamed"
        await private1.receiveRevision(renamed)
        #expect(await eventually { first.outline.tasks.contains { $0.title == "A renamed" } })
        #expect(!second.outline.tasks.contains { $0.title == "A renamed" })
        expectOwnTasks()
    }

    @Test("One model read for two windows takes the branches of the window that asks")
    func twoTrees() async throws {
        let repository = F.repository()
        let (first, second) = (try await Window(repository), try await Window(repository))
        await first.disconnect()
        await second.disconnect()
        // As many changes in both trees, so that their counts say nothing.
        first.lists.tree.toggle("none-0")
        second.lists.tree.toggle("tools-0")
        let model = first.model
        for _ in 0..<2 {
            #expect(!model.outline(in: first.lists.tree).taskIDs.contains("none-0-open"))
            #expect(model.outline(in: first.lists.tree).taskIDs.contains("tools-0-open"))
            #expect(model.outline(in: second.lists.tree).taskIDs.contains("none-0-open"))
            #expect(!model.outline(in: second.lists.tree).taskIDs.contains("tools-0-open"))
        }
    }
}
