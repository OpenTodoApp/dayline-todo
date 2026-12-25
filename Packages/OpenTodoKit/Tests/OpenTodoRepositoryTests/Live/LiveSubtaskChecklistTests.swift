import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// Issue #136: a completed task keeps its open subtasks out of the lists, in whatever project they are.
/// Its detail is the way to them, so there each can be completed, reopened and opened. What is done to
/// the task itself still never leaves its project. Synthetic data only.
@Suite("The detail of a completed task and its subtasks in other projects", .timeLimit(.minutes(3)))
@MainActor
struct LiveSubtaskChecklistTests {
    private typealias Window = LiveRestoreOpenDetailTests.Window
    private nonisolated static let created = Fixtures.referenceDate

    /// Two projects of somebody else: the account may edit `reno` and only view `calendar`.
    private static let memberships = [("reno", "editor"), ("calendar", "viewer")].map { project, role in
        JSONValue.object([
            "projectId": .string(project), "role": .string(role), "ownerId": .string("u-alex"),
            "members": .array([
                .object(["userId": .string("u-alex"), "name": .string("Alex"), "role": .string("owner")]),
                .object(["userId": .string("u-me"), "name": .string("Robin"), "role": .string(role)]),
            ]),
        ])
    }

    /// `trip` in Home with `tickets` below it there, `pack` in Work, `buy` below that in the Inbox,
    /// `hotel` in `reno` and `visa` in `calendar`. All are open.
    private static func makeAccount(_ kind: StoreKind) async throws -> Harness {
        let h = try await Harness(kind, userID: "u-me")
        h.server.update { $0.memberships = memberships }
        for (index, id) in ["home", "work", "garden", "reno", "calendar"].enumerated() {
            h.server.write("project", id, "name", .string("Synthetic \(id)"), ts: 2)
            h.server.write("project", id, "position", .number(Double(index)), ts: 2)
        }
        func add(_ id: TaskID, _ project: ProjectID?, below parent: TaskID? = nil, at position: Double) {
            let task = TaskItem(
                id: id, title: "Synthetic \(id)", projectID: project, parentID: parent, createdAt: created,
                position: position)
            h.server.seed(task, ts: 2)
        }
        add("trip", "home", at: 1)
        add("tickets", "home", below: "trip", at: 1)
        add("pack", "work", below: "trip", at: 2)
        add("buy", nil, below: "pack", at: 1)
        add("hotel", "reno", below: "trip", at: 3)
        add("visa", "calendar", below: "trip", at: 4)
        await h.repository.refresh()
        #expect(try await h.task("visa")?.projectID == "calendar")
        return h
    }

    private static let all: Set<TaskID> = ["trip", "tickets", "pack", "buy", "hotel", "visa"]

    /// What the lists of open tasks have.
    private static func listed(_ h: Harness) async throws -> Set<TaskID> {
        var ids = Set(try await h.store.inboxSnapshot().map(\.id))
        for project: ProjectID in ["home", "work", "garden", "reno", "calendar"] {
            ids.formUnion(try await h.store.projectSnapshot(project).map(\.id))
        }
        return ids
    }

    private static func open(_ h: Harness) async throws -> Set<TaskID> {
        var ids: Set<TaskID> = []
        for id in all {
            if let task = try await h.task(id), !task.isCompleted, !task.isDeleted { ids.insert(id) }
        }
        return ids
    }

    /// The tasks that anything was sent about, by field.
    private static func sent(_ h: Harness) -> [String: Set<TaskID>] {
        h.server.sentOps.reduce(into: [:]) { $0[$1.field, default: []].insert(TaskID($1.entityId)) }
    }

    /// Each row as "depth id", with a `+` for one that is in no list.
    private static func rows(_ detail: TaskDetailModel) -> [String] {
        detail.checklist.map { "\($0.depth) \($0.id)\($0.isKept ? " +" : "")" }
    }

    private func shows(_ expected: [String], in window: Window) async -> Bool {
        await LiveRestoreOpenDetailTests.eventually { Self.rows(window.detail) == expected }
    }

    private static func row(_ id: TaskID, in window: Window) throws -> TaskItem {
        try #require(window.detail.checklist.first { $0.id == id }?.task)
    }

    /// The window with `trip`, completed in it.
    private func completedTrip(_ h: Harness) async throws -> Window {
        let window = try await Window(h.repository, "trip")
        #expect(await shows(["0 tickets"], in: window), "The others are in the lists")
        await window.detail.toggleCompletion()
        #expect(
            await shows(["0 tickets", "0 pack +", "1 buy +", "0 hotel +", "0 visa +"], in: window),
            "\(Self.rows(window.detail))")
        return window
    }

    // MARK: - What is done to the task stays in its project

    @Test("Completing the task completes nothing elsewhere, and undo brings all of them back",
          arguments: StoreKind.allCases)
    func completing(kind: StoreKind) async throws {
        let h = try await Self.makeAccount(kind)
        #expect(try await Self.listed(h) == Self.all)
        let window = try await completedTrip(h)
        defer { window.close() }

        #expect(try await Self.open(h) == ["pack", "buy", "hotel", "visa"])
        #expect(try await Self.listed(h).isEmpty)
        await h.repository.flush()
        #expect(Self.sent(h) == ["completed_at": ["trip", "tickets"], "completed_by": ["trip", "tickets"]])

        await window.undo.undo()
        #expect(try await Self.listed(h) == Self.all)
        #expect(await shows(["0 tickets"], in: window))
    }

    @Test("Moved, the task takes only its own project's subtasks along; deleted, it leaves the others listed",
          arguments: StoreKind.allCases)
    func movingAndDeleting(kind: StoreKind) async throws {
        let h = try await Self.makeAccount(kind)
        let window = try await completedTrip(h)
        defer { window.close() }

        await window.detail.moveToProject("garden")
        #expect(try await h.task("trip")?.projectID == "garden")
        #expect(try await h.task("tickets")?.projectID == "garden")
        #expect(try await Self.listed(h).isEmpty, "Still below a completed task")
        #expect(await shows(["0 tickets", "0 pack +", "1 buy +", "0 hotel +", "0 visa +"], in: window))

        #expect(await window.detail.delete())
        #expect(await LiveRestoreOpenDetailTests.eventually { window.detail.phase == .missing })
        #expect(try await Self.listed(h) == ["pack", "buy", "hotel", "visa"], "On their own now")
        await h.repository.flush()
        let sent = Self.sent(h)
        #expect(sent["project_id"] == ["trip", "tickets"])
        #expect(sent["deleted_at"] == ["trip", "tickets"])
        #expect(Set(sent.values.joined()) == ["trip", "tickets"], "\(sent)")
        for (id, project) in ["pack": "work", "hotel": "reno", "visa": "calendar"] {
            #expect(h.server.task(TaskID(id))?["project_id"] == .string(project))
            #expect(h.server.task(TaskID(id))?["parent_id"] == .string("trip"), "Nothing is repaired")
        }
    }

    // MARK: - Each subtask in the detail

    @Test("Each row is completed and reopened where it is, unless its project can only be viewed",
          arguments: StoreKind.allCases)
    func togglingRows(kind: StoreKind) async throws {
        let h = try await Self.makeAccount(kind)
        let window = try await completedTrip(h)
        defer { window.close() }
        let lists = Task { await window.lists.run() }
        defer { lists.cancel() }
        await h.repository.flush()
        let before = h.server.sentOps.count
        let visa = try Self.row("visa", in: window)
        #expect(await LiveRestoreOpenDetailTests.eventually { !window.detail.canChange(visa) })
        #expect(!window.detail.isReadOnly)

        await window.detail.toggleSubtask(visa)
        #expect(try await h.task("visa")?.isCompleted == false)
        #expect(window.undo.failure == nil)

        for id: TaskID in ["buy", "hotel", "pack"] {
            let row = try Self.row(id, in: window)
            #expect(window.detail.canChange(row), "\(id)")
            await window.detail.toggleSubtask(row)
            #expect(try await h.task(id)?.isCompleted == true, "\(id)")
        }
        #expect(await shows(["0 tickets", "0 pack", "1 buy", "0 hotel", "0 visa +"], in: window))
        await window.detail.toggleSubtask(try Self.row("buy", in: window))
        #expect(try await h.task("buy")?.isCompleted == false)
        #expect(await shows(["0 tickets", "0 pack", "1 buy +", "0 hotel", "0 visa +"], in: window))
        #expect(try await Self.listed(h).isEmpty)

        await h.repository.flush()
        let ops = h.server.sentOps.dropFirst(before)
        #expect(Set(ops.map(\.entityId)) == ["buy", "hotel", "pack"])
        #expect(Set(ops.map(\.field)) == ["completed_at", "completed_by"])
    }

    @Test("A subtask opened from there is edited like any task", arguments: StoreKind.allCases)
    func opening(kind: StoreKind) async throws {
        let h = try await Self.makeAccount(kind)
        let trip = try await completedTrip(h)
        defer { trip.close() }
        await h.repository.flush()
        let before = h.server.sentOps.count

        let window = try await Window(h.repository, "pack")
        defer { window.close() }
        #expect(window.detail.canAddSubtask)
        #expect(await shows(["0 buy +"], in: window))
        window.detail.titleDraft = "Renamed"
        await window.detail.commitTitle()
        await window.detail.setPriority(1)
        #expect(try await h.task("pack")?.title == "Renamed")
        #expect(
            await LiveRestoreOpenDetailTests.eventually {
                (try? Self.row("pack", in: trip))?.title == "Renamed"
            }, "The completed task's detail follows")
        await h.repository.flush()
        #expect(Set(h.server.sentOps.dropFirst(before).map(\.entityId)) == ["pack"])
        #expect(h.server.task("pack")?["project_id"] == .string("work"))
    }

    // MARK: - Access and restores

    @Test("What the account may not see any more leaves the open detail", arguments: StoreKind.allCases)
    func accessLost(kind: StoreKind) async throws {
        let h = try await Self.makeAccount(kind)
        let window = try await completedTrip(h)
        defer { window.close() }
        let hotel = try Self.row("hotel", in: window)
        await h.repository.flush()
        let before = h.server.sentOps.count

        h.server.update { $0.memberships = [Self.memberships[1]] }
        await h.repository.refresh()
        #expect(try await h.task("hotel") == nil)
        #expect(await shows(["0 tickets", "0 pack +", "1 buy +", "0 visa +"], in: window))
        // The row as it was tapped just before.
        await window.detail.toggleSubtask(hotel)
        #expect(try await h.task("hotel") == nil)
        await h.repository.flush()
        #expect(h.server.sentOps.count == before)
    }

    /// `pack` is in `reno`, which `u-first` shares, below the account's own completed `milk`. After a
    /// restore the same IDs are `u-other`'s.
    @Test("A row from before a restore changes nothing of the project's next owner",
          arguments: LiveRestoreOpenDetailTests.Course.allCases, StoreKind.allCases)
    func restored(_ course: LiveRestoreOpenDetailTests.Course, kind: StoreKind) async throws {
        let h = try await LiveRestoreOpenDetailTests.makeAccount(kind, owner: "u-first")
        let pack = TaskItem(
            id: "pack", title: "Pack", projectID: "reno", parentID: "milk", createdAt: Self.created)
        h.server.write("milk", "completed_at", .number(10), ts: 3)
        h.server.seed(pack, ts: 3)
        try await LiveRestoreOpenDetailTests.settle(h)
        let window = try await Window(h.repository, "milk")
        defer { window.close() }
        #expect(await shows(["0 pack +"], in: window))
        #expect(window.detail.subtasks.isEmpty)
        let row = try Self.row("pack", in: window)
        await window.cover()

        try await LiveRestoreOpenDetailTests.takeOver(h, course)
        h.server.seed(pack, ts: 3)
        try await LiveRestoreOpenDetailTests.settle(h)
        try #require(try await h.task("pack")?.projectID == "reno")
        let before = h.server.sentOps.count

        await window.detail.toggleSubtask(row)
        #expect(try await h.task("pack")?.isCompleted == false)
        #expect(window.undo.failure == nil && window.undo.latestUndo == nil)
        await h.repository.flush()
        #expect(h.server.sentOps.count == before)

        // A detail opened now shows the next owner's task as such.
        let next = try await Window(h.repository, "milk")
        defer { next.close() }
        #expect(await shows(["0 pack +"], in: next))
        await next.detail.toggleSubtask(try Self.row("pack", in: next))
        #expect(try await h.task("pack")?.isCompleted == true)
    }

    // MARK: - Workspaces and the prototype

    @Test("A subtask in another workspace is in none of its lists and in the task's detail",
          arguments: StoreKind.allCases)
    func otherWorkspace(kind: StoreKind) async throws {
        let workspaces = [
            Workspace(id: "ws-personal", name: "Personal", isDefault: true), Workspace(id: "ws-work", name: "Work"),
        ]
        var trip = TaskItem(id: "trip", title: "Synthetic", projectID: "home", createdAt: Self.created)
        trip.completedAt = Self.created
        let pack = TaskItem(
            id: "pack", title: "Synthetic", projectID: "work", parentID: "trip", createdAt: Self.created)
        let h = try await Harness(
            kind, tasks: [trip, pack],
            projects: [
                Project(id: "home", name: "Synthetic home"),
                Project(id: "work", name: "Synthetic work", workspaceID: "ws-work"),
            ])
        let directory = try JSONEncoder().encode(workspaces)
        try await h.store.write { try $0.setSyncMetadata(directory, for: "workspaces") }
        for workspace in workspaces {
            let selection = WorkspaceSelection(
                account: "one", store: InMemoryWorkspaceChoiceStore(["one": workspace.id]))
            let scoped = WorkspaceScopedRepository(base: h.repository, selection: selection)
            let found = try #require(await firstValue(from: scoped.search("synthetic")))
            #expect(!found.contains { $0.id == "pack" })
            #expect(try #require(await firstValue(from: scoped.project("work"))).isEmpty)
            #expect(await firstValue(from: scoped.subtaskChecklist(of: "trip"))?.map(\.id) == ["pack"])
            withExtendedLifetime(scoped) {}
        }
    }

    @Test("The prototype's repository lists the same", arguments: StoreKind.allCases)
    func parity(kind: StoreKind) async throws {
        let h = try await Self.makeAccount(kind)
        let projects = try await h.store.projectsSnapshot()
        var tasks: [TaskItem] = []
        for id in Self.all { tasks.append(try #require(try await h.task(id))) }
        let fixture = FixtureRepository(
            projects: projects, tasks: tasks, calendar: Fixtures.referenceCalendar, now: { Self.created })
        for completed: Set<TaskID> in [[], ["trip"], ["pack"], ["trip", "buy"]] {
            for repository: any Repository in [h.repository, fixture] {
                for id in Self.all.sorted() {
                    let task = try #require(try await repository.currentTask(id))
                    guard task.isCompleted != completed.contains(id) else { continue }
                    let command = task.isCompleted ? Command.uncomplete(task) : Command.complete(task, at: Self.created)
                    _ = try await repository.perform(try #require(command))
                }
            }
            for id in Self.all.sorted() {
                func rows(_ repository: any Repository) async -> [String]? {
                    await firstValue(from: repository.subtaskChecklist(of: id))?.map {
                        "\($0.depth) \($0.id) \($0.isKept) \($0.task.isCompleted)"
                    }
                }
                #expect(await rows(h.repository) == rows(fixture), "\(id) with \(completed) completed")
            }
        }
    }
}
