import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

private let now = Fixtures.referenceDate
private let steps: [ManualOrder.Step] = [.up, .down, .top, .bottom, .index(1)]

private func task(
    _ id: TaskID, project: ProjectID? = "p", section: SectionID? = nil, parent: TaskID? = nil, at position: Double
) -> TaskItem {
    TaskItem(
        id: id, title: id.rawValue, projectID: project, sectionID: section, parentID: parent, createdAt: now,
        position: position)
}

/// The rows of a project's list by their heading, worked out once for all rows
/// (``HeadingOrders``): the Mac used to filter all rows, and to plan a move up and a move down
/// among them, for each row it built. What Move Up and Move Down offer must stay the same.
@Suite("Heading order")
@MainActor
struct HeadingOrderTests {
    /// "p" with the section "s" and "gone", a section that is deleted: its tasks are listed
    /// under No section. "sub" is a subtask in "s" of "a" in No section.
    private static let tasks = [
        task("a", at: 1_000), task("lost-1", section: "gone", at: 1_500), task("b", at: 2_000),
        task("lost-2", section: "gone", at: 2_500), task("c", at: 3_000),
        task("s1", section: "s", at: 1_000), task("sub", section: "s", parent: "a", at: 1_500),
        task("s2", section: "s", at: 2_000), task("w", project: "q", at: 1_000),
    ]

    private let repository = FixtureRepository(
        projects: [Project(id: "p", name: "Home", position: 1), Project(id: "q", name: "Work", position: 2)],
        tasks: Self.tasks, sections: [ProjectSection(id: "s", name: "Kitchen", projectID: "p", position: 1)],
        calendar: Fixtures.referenceCalendar, now: { now })

    private func window() async throws -> (TaskLists, Task<Void, Never>) {
        let (lists, run) = makeLists(repository)
        #expect(await eventually { lists.projects.hasLoaded })
        return (lists, run)
    }

    /// Every row gets the rows it had and the same answers as from a plan of each move.
    private func expectSame(
        _ rows: [TaskItem], asking others: [TaskItem] = [], _ lists: TaskLists,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let orders = HeadingOrders(rows)
        for task in rows + others {
            let (heading, list) = (orders.order(of: task), TaskLists.headingRows(of: task, in: rows))
            #expect(heading.rows == list, "\(task.id)", sourceLocation: sourceLocation)
            #expect(heading.contains(task.id) == list.contains { $0.id == task.id }, sourceLocation: sourceLocation)
            for step in steps {
                let (new, planned) = (
                    lists.canReorder(task, in: heading, step), lists.canReorder(task, in: list, step)
                )
                #expect(new == planned, "\(task.id) \(step)", sourceLocation: sourceLocation)
            }
        }
    }

    @Test("Only the first row cannot go up and only the last one cannot go down")
    func edges() async throws {
        let (lists, run) = try await window()
        defer { run.cancel() }
        let rows = [task("a", at: 1), task("b", at: 2), task("c", at: 3)]
        let orders = HeadingOrders(rows)
        func can(_ step: ManualOrder.Step) -> [Bool] {
            rows.map { lists.canReorder($0, in: orders.order(of: $0), step) }
        }
        #expect(can(.up) == [false, true, true])
        #expect(can(.down) == [true, true, false])
        expectSame(rows, lists)
        expectSame([rows[0]], lists)
        expectSame([], asking: rows, lists)
    }

    @Test("Mixed headings: a row moves among its own, and a row of no heading here has none")
    func mixedHeadings() async throws {
        let (lists, run) = try await window()
        defer { run.cancel() }
        let rows = Self.tasks.filter { $0.projectID == "p" && $0.sectionID != "s" }
        let orders = HeadingOrders(rows)
        #expect(orders.order(of: rows[0]).rows.map(\.id) == ["a", "b", "c"])
        #expect(orders.order(of: rows[1]).rows.map(\.id) == ["lost-1", "lost-2"])
        // A subtask under a parent of another section, and a task of another project.
        let elsewhere = Self.tasks.filter { $0.sectionID == "s" || $0.projectID == "q" }
        #expect(elsewhere.allSatisfy { orders.order(of: $0).rows.isEmpty })
        expectSame(rows, asking: elsewhere, lists)
        // A subtask next to its parent, and all headings of two projects in one list.
        expectSame(Self.tasks, lists)
    }

    @Test("Equal positions, no room between two, and another order than the manual one")
    func positions() async throws {
        let (lists, run) = try await window()
        defer { run.cancel() }
        expectSame([task("a", at: 1), task("b", at: 1), task("c", at: 1)], lists)
        expectSame([task("c", at: 1), task("a", at: 1), task("b", at: 1)], lists)
        expectSame([task("a", at: 1), task("b", at: 1.0.nextUp), task("c", at: 1.0.nextUp.nextUp)], lists)
        // By date or priority the first row shown is not the first by hand.
        expectSame([task("b", at: 2), task("c", at: 3), task("a", at: 1)], lists)
    }

    @Test("A completed or deleted row is never rewritten, so the move is planned")
    func rowsNobodyWrites() async throws {
        let (lists, run) = try await window()
        defer { run.cancel() }
        for closed in 0..<4 {
            for spacing in [0.0, 1.0] {
                var rows = (0..<4).map { task(TaskID(rawValue: "t\($0)"), at: 1 + Double($0) * spacing) }
                rows[closed].completedAt = now
                expectSame(rows, lists)
                rows[closed].completedAt = nil
                rows[closed].deletedAt = now
                expectSame(rows, lists)
            }
        }
        // "b" and "c" are stuck between two completed tasks at the same position.
        var stuck = ["a", "b", "c", "d"].map { task(TaskID(rawValue: $0), at: 1) }
        stuck[0].completedAt = now
        stuck[3].completedAt = now
        let heading = HeadingOrders(stuck).order(of: stuck[1])
        #expect(!heading.isOpen)
        #expect(!lists.canReorder(stuck[2], in: heading, .up), "Not the first row, and still no place above")
        expectSame(stuck, lists)
    }

    @Test("A viewer moves nothing, also when the role changes while the rows stay")
    func rights() async throws {
        let (lists, run) = try await window()
        defer { run.cancel() }
        let rows = Self.tasks.filter { $0.sectionID == nil && $0.projectID == "p" }
        let heading = HeadingOrders(rows).order(of: rows[1])
        #expect(lists.canReorder(rows[1], in: heading, .up) && lists.canReorder(rows[1], in: heading, .down))

        await repository.setTeam(Team(me: nil, memberships: [ProjectMembership(projectID: "p", role: .viewer)]))
        #expect(await eventually { lists.team.isReadOnly("p") })
        for step in steps { #expect(!lists.canReorder(rows[1], in: heading, step)) }
        expectSame(Self.tasks, lists)

        await repository.setTeam(Team(me: nil, memberships: [ProjectMembership(projectID: "p", role: .editor)]))
        #expect(await eventually { !lists.team.isReadOnly("p") })
        #expect(lists.canReorder(rows[1], in: heading, .up) && lists.canReorder(rows[1], in: heading, .down))
    }

    @Test("A project works its headings out once per state, for any number of rows and passes")
    func oncePerState() async throws {
        let (lists, run) = try await window()
        defer { run.cancel() }
        let model = lists.projectSectionsModel("p", calendar: Fixtures.referenceCalendar)
        let observe = Task { await model.run() }
        defer { observe.cancel() }
        #expect(await eventually { model.hasLoaded && model.sections.count == 2 })

        /// A pass of the Mac's list: each row under each heading asks.
        func pass(sourceLocation: SourceLocation = #_sourceLocation) {
            for item in model.sections {
                let orders = model.headingOrders(of: item)
                for task in item.tasks {
                    #expect(
                        orders.order(of: task).rows == TaskLists.headingRows(of: task, in: item.tasks),
                        "\(task.id)", sourceLocation: sourceLocation)
                }
            }
        }
        #expect(model.sections[0].tasks.map(\.id) == ["a", "lost-1", "b", "lost-2", "c"])
        #expect(model.headingOrderBuilds == 0, "Nobody has asked: iPhone and iPad never do")
        for _ in 0..<5 { pass() }
        #expect(model.headingOrderBuilds == 2, "One for each heading")
        model.toggle(model.sections[1])
        pass()
        #expect(model.headingOrderBuilds == 2, "Folding changes no order")

        // The headings of the new order, not the kept ones.
        let a = try #require(await repository.task("a"))
        let list = model.headingOrders(of: model.sections[0]).order(of: a).rows
        #expect(await lists.reorder(a, in: list, .down))
        #expect(await eventually { model.sections[0].tasks.map(\.id) != ["a", "lost-1", "b", "lost-2", "c"] })
        pass()
        let moved = try #require(model.sections[0].tasks.first { $0.id == "a" })
        #expect(model.headingOrders(of: model.sections[0]).order(of: moved).rows.map(\.id) == ["b", "a", "c"])
        #expect(model.headingOrderBuilds == 4)
        model.sort = .priority
        pass()
        #expect(model.headingOrderBuilds == 6)
    }
}
