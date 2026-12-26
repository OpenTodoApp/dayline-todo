import Foundation
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodo
@testable import OpenTodoFeatures

/// Check the app's transfer payload, before TaskLists looks up any task in the store, and that every drop
/// passes on when the drag began (issue #81). Invented data only.
@Suite("The data of a dragged task", .timeLimit(.minutes(1)))
@MainActor
struct AccountDragPayloadTests {
    @Test("The same task ID dragged from two accounts retains both owners and no task text")
    func roundTrip() throws {
        let home = RouteOwner.account(AccountID(rawValue: "home"))
        let work = RouteOwner.account(AccountID(rawValue: "work"))
        let task = TaskItem(id: "same", title: "Private title", createdAt: .distantPast)
        let start = TaskLists(repository: FixtureRepository()).dragStart
        let items = [home, work].map { TaskDragItem([task], owner: $0, start: start) }
        let data = try JSONEncoder().encode(items)
        #expect(!String(decoding: data, as: UTF8.self).contains(task.title))
        let decoded = try JSONDecoder().decode([TaskDragItem].self, from: data)
        #expect(decoded == items)
        let refs = decoded.flatMap(\.refs)
        #expect(DropRouting.task(of: refs, droppedInto: home) == .failure(.mixedOwners))
        #expect(DropRouting.tasks(of: refs, droppedInto: work) == .failure(.mixedOwners))
        let first = try #require(decoded.first)
        #expect(DropRouting.task(of: first.refs, droppedInto: work) == .failure(.otherOwner))
        #expect(DropRouting.task(of: first.refs, droppedInto: home) == .success(task.id))
    }

    @Test("Dropped into another account's window, one task or several run no drop and only say so")
    func refusedDrop() async {
        let home = RouteOwner.account(AccountID(rawValue: "home"))
        let work = RouteOwner.account(AccountID(rawValue: "work"))
        // The target window has a task of its own with the dragged ID.
        let task = TaskItem(id: "same", title: "Synthetic task", createdAt: .distantPast)
        let lists = TaskLists(repository: FixtureRepository(tasks: [task]), owner: work)
        let foreign = TaskDragItem([task], owner: home, start: lists.dragStart)

        lists.performDrop([foreign]) { _ in Issue.record("The drop ran") }
        #expect(await isShown(lists.refusedDrop))

        lists.refusedDrop.isShown = false
        lists.performDropOfAll([TaskDragItem([task], from: lists), foreign]) { _ in Issue.record("The drop ran") }
        #expect(await isShown(lists.refusedDrop))
        #expect(lists.undo.toast == nil)
        #expect(lists.undo.failure == nil)
    }

    private func isShown(_ notice: RefusedDropNotice) async -> Bool {
        let end = ContinuousClock.now.advanced(by: .seconds(20))
        while !notice.isShown && ContinuousClock.now < end {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return notice.isShown
    }

    @Test("A drag without a valid owner never inherits the current account, and one without a start is none")
    func noFallback() throws {
        let start = #""start":{"id":"6F1B7C1E-8B1D-4C53-9C1B-2E0B6E0F4A11"}"#
        for text in [
            #"{"taskIDs":["same"],\#(start)}"#, #"{"taskIDs":["same"],"owner":"account:",\#(start)}"#,
            #"{"taskIDs":["same"],"owner":"account:home"}"#,
        ] {
            #expect(throws: DecodingError.self) {
                try JSONDecoder().decode(TaskDragItem.self, from: Data(text.utf8))
            }
        }
        let whole = #"{"taskIDs":["same"],"owner":"account:home",\#(start)}"#
        #expect(try JSONDecoder().decode(TaskDragItem.self, from: Data(whole.utf8)).taskIDs == ["same"])
    }

    // MARK: - Over a server restore (issue #81)

    private static let projects = [Project(id: "reno", name: "Reno"), Project(id: "garden", name: "Garden")]
    private static let tasks = ["milk", "eggs"].map { id in
        TaskItem(id: TaskID(id), title: "Buy \(id)", createdAt: .distantPast)
    }

    /// An account whose server was not restored yet.
    @MainActor
    private final class Account {
        let lists: TaskLists
        private let stored: InterruptedRepository

        init() {
            stored = InterruptedRepository(
                FixtureRepository(projects: AccountDragPayloadTests.projects, tasks: AccountDragPayloadTests.tasks))
            lists = TaskLists(repository: stored)
            lists.projects.apply(AccountDragPayloadTests.projects)
        }

        /// The account's own "Reno" is kept aside, and another owner's has its ID and its name.
        func restore() throws {
            let json = #"{"value": {"generation": "later", "guarded": [], "withheld": {"reno": ["kept"]}}}"#
            let mark = try JSONDecoder().decode(RestoreMark.self, from: Data(json.utf8))
            stored.mark.withLock { $0 = mark }
            lists.projects.apply(AccountDragPayloadTests.projects, at: mark)
        }

        func place(of id: TaskID) async throws -> ProjectID? { try await stored.currentTask(id)?.projectID }
    }

    @Test("What is dragged says nothing of the projects that a restore kept aside")
    func noRestoreInData() throws {
        let account = Account()
        try account.restore()
        let item = TaskDragItem(Self.tasks, from: account.lists)
        let text = String(decoding: try JSONEncoder().encode(item), as: UTF8.self)
        for hidden in ["reno", "Reno", "later", "kept", "Buy"] { #expect(!text.contains(hidden)) }
        #expect(try JSONDecoder().decode(TaskDragItem.self, from: Data(text.utf8)) == item)
    }

    /// Where the lists take a drop: on a project of the sidebar, and on a heading or between rows of its screen.
    enum Target: String, CaseIterable, Sendable {
        case project, heading, rows
    }

    /// Lets go of `item` over the project as the lists show it now.
    private func release(
        _ item: TaskDragItem, over project: ProjectID, _ target: Target, isSeveral: Bool, in lists: TaskLists
    ) async -> Bool {
        let shown = lists.projects.shown(project)
        let heading = TaskListHeading.section(project, nil)
        return await withCheckedContinuation { done in
            if isSeveral {
                lists.performDropOfAll([item]) { tasks in
                    let isMoved =
                        switch target {
                        case .project: await lists.drop(tasks, on: shown)
                        case .heading: await lists.drop(tasks, onHeading: heading, list: [])
                        case .rows: await lists.drop(tasks, at: 0, in: [], heading: heading)
                        }
                    done.resume(returning: isMoved)
                }
            } else {
                lists.performDrop([item]) { task in
                    let isMoved =
                        switch target {
                        case .project: await lists.drop(task, on: shown)
                        case .heading: await lists.drop(task, onHeading: heading, list: [])
                        case .rows: await lists.drop(task, at: 0, in: [], heading: heading)
                        }
                    done.resume(returning: isMoved)
                }
            }
        }
    }

    @Test(
        "A drag held over a restore moves nothing into the next owner's project, and one begun after it does",
        arguments: Target.allCases, [false, true])
    func heldOverRestore(_ target: Target, isSeveral: Bool) async throws {
        let account = Account()
        let lists = account.lists
        let dragged = isSeveral ? Self.tasks : [Self.tasks[0]]
        let item = TaskDragItem(dragged, from: lists)
        try account.restore()

        #expect(await !release(item, over: "reno", target, isSeveral: isSeveral, in: lists))
        for task in dragged { #expect(try await account.place(of: task.id) == nil) }
        #expect(lists.undo.latestUndo == nil)
        #expect(lists.undo.failure == nil)

        let again = TaskDragItem(dragged, from: lists)
        #expect(await release(again, over: "reno", target, isSeveral: isSeveral, in: lists))
        for task in dragged { #expect(try await account.place(of: task.id) == "reno") }
        #expect(lists.undo.failure == nil)
    }

    @Test("A drag moves the tasks without a restore, and into another project over one", arguments: [false, true])
    func stillMoves(isSeveral: Bool) async throws {
        for (project, isRestored) in [("reno", false), ("garden", true)] as [(ProjectID, Bool)] {
            let account = Account()
            let dragged = isSeveral ? Self.tasks : [Self.tasks[0]]
            let item = TaskDragItem(dragged, from: account.lists)
            if isRestored { try account.restore() }
            #expect(await release(item, over: project, .project, isSeveral: isSeveral, in: account.lists))
            for task in dragged { #expect(try await account.place(of: task.id) == project) }
        }
    }
}
