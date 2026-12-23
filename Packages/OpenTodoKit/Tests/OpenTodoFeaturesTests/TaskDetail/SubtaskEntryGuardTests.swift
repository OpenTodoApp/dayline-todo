import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// Adding subtasks in shared projects of an encrypted account (issues #46 and #81): the detail
/// offers entry for an explicit chain in one project. A move during review needs fresh consent.
@Suite("Subtask entry in encrypted accounts")
@MainActor
struct SubtaskEntryGuardTests {
    private nonisolated static let garden = ProjectID("garden")
    private nonisolated static let renovation = ProjectID("renovation")
    private nonisolated static let now = Fixtures.referenceDate
    private nonisolated static let memberships = [
        ProjectMembership(projectID: renovation, role: .editor, ownerID: "alex")
    ]
    private nonisolated static let projects = [
        Project(id: garden, name: "Garden"), Project(id: renovation, name: "Renovation"),
    ]

    private nonisolated static func task(
        _ id: TaskID, project: ProjectID?, parent: TaskID? = nil
    ) -> TaskItem {
        TaskItem(id: id, title: "Task \(id)", projectID: project, parentID: parent, createdAt: now)
    }

    // MARK: Both ways in

    @Test("A shared task needs its own project to offer subtask approval")
    func offered() async throws {
        let repository = FixtureRepository(
            projects: Self.projects,
            tasks: [
                Self.task("private", project: Self.garden), Self.task("inbox", project: nil),
                Self.task("shared", project: Self.renovation),
                Self.task("child", project: nil, parent: "shared"),
                Self.task("explicit", project: Self.renovation, parent: "shared"),
                Self.task("gap", project: Self.renovation, parent: "child"),
                Self.task("grandchild", project: nil, parent: "child"),
                Self.task("private-child", project: nil, parent: "private"),
            ],
            calendar: Fixtures.referenceCalendar, now: { Self.now },
            team: Team(me: "me", memberships: Self.memberships))
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        try #require(await eventually { lists.team.isShared(Self.renovation) })

        for id: TaskID in ["child", "grandchild", "gap"] {
            let detail = lists.detailModel(id)
            let detailRun = Task { await detail.run() }
            defer { detailRun.cancel() }
            #expect(await eventually { detail.phase == .loaded })
            #expect(await eventually { !detail.offersSubtaskEntry(under: .unknown) }, "\(id)")
            #expect(!detail.offersSubtaskEntry(under: .unlocked("me")), "\(id)")
            #expect(detail.offersSubtaskEntry(under: .legacy), "\(id)")
            #expect(detail.offersSubtaskEntry(under: .unencrypted("me")), "\(id)")
        }
        for id: TaskID in ["private", "inbox", "private-child", "shared", "explicit"] {
            let detail = lists.detailModel(id)
            let detailRun = Task { await detail.run() }
            defer { detailRun.cancel() }
            #expect(await eventually { detail.phase == .loaded })
            try #require(await eventually { detail.offersSubtaskEntry(under: .unknown) })
            #expect(await staysTrue { detail.offersSubtaskEntry(under: .unknown) }, "\(id)")
            #expect(detail.offersSubtaskEntry(under: .legacy), "\(id)")
        }
    }

    // MARK: A move during the review

    private struct Offline: HTTPTransport {
        func send(_ request: HTTPRequest) async throws -> HTTPResponse { throw URLError(.notConnectedToInternet) }
    }

    private struct Session {
        let store: InMemoryLocalStore
        let repository: LiveRepository
        let undo: UndoCoordinator
        let model: SubtaskSuggestionsModel
    }

    /// The steps for "parent" under review, on a live repository that never syncs.
    private func review(_ tasks: [TaskItem], isEncrypted: Bool) async throws -> Session {
        let store = InMemoryLocalStore(projects: Self.projects, tasks: tasks)
        let memberships = try JSONEncoder().encode(Self.memberships)
        try await store.write { tx in
            try tx.setSyncMetadata(memberships, for: "memberships")
            if isEncrypted { try tx.setSyncMetadata(Data([1]), for: "requires_encrypted_sync") }
        }
        let url = try #require(URL(string: "https://example.invalid"))
        let server = try #require(ServerConfiguration(baseURL: url))
        let repository = LiveRepository(
            store: store, client: OpenTodoClient(server: server, transport: Offline(), auth: NoAuth()),
            options: .init(autoSync: false))
        try #require(await repository.currentTeam().isShared(Self.renovation))
        let undo = UndoCoordinator(repository: repository, toastDuration: .seconds(60), now: { Self.now })
        let parent = try #require(tasks.first { $0.id == "parent" })
        let model = SubtaskSuggestionsModel(
            task: parent, title: "", notes: "Clear the bed\nOrder gravel",
            generator: .linesOnly, repository: repository, undo: undo, now: { Self.now })
        await model.suggest()?.value
        try #require(model.stage == .review && model.proposals.count == 2)
        return Session(store: store, repository: repository, undo: undo, model: model)
    }

    /// Nothing was written, and the steps are as they were reviewed.
    private func expectRefused(_ session: Session, keeping steps: [SubtaskProposal]) async throws {
        #expect(session.model.problem == .readOnly)
        #expect(session.model.proposals == steps)
        #expect(session.undo.failure == nil, "Said in the sheet")
        #expect(session.undo.latestUndo == nil)
        #expect(try await session.repository.currentSubtasks(of: "parent").isEmpty)
        #expect(await session.store.pendingOps(.all, limit: nil).isEmpty)
    }

    @Test("A refused Add keeps the typed title once, even after the error is dismissed")
    func manualEntryAfterMove() async throws {
        let session = try await review(
            [Self.task("top", project: Self.garden), Self.task("parent", project: nil, parent: "top")],
            isEncrypted: true)
        let lists = TaskLists(
            repository: session.repository, editDrafts: .sessionOnly(), now: { Self.now },
            calendar: Fixtures.referenceCalendar)
        let detail = lists.detailModel("parent")
        let run = Task { await detail.run() }
        defer { run.cancel() }
        try #require(await eventually { detail.phase == .loaded })
        let title = "Order gravel"
        detail.subtaskDraft = title
        try await session.store.write { try $0.upsertTask(Self.task("top", project: Self.renovation)) }
        #expect(await detail.commitSubtask() == false)
        #expect(lists.undo.failure?.canRetry == false)
        #expect(detail.unfinishedEdit?.subtasks == [title])
        lists.undo.dismissFailure()
        #expect(detail.subtaskDraft == title)
        #expect(detail.unfinishedEdit?.subtasks == [title])
        #expect(await session.store.pendingOps(.all, limit: nil).isEmpty)

        try await session.store.write { try $0.upsertTask(Self.task("top", project: Self.garden)) }
        #expect(await detail.commitSubtask())
        #expect(detail.unfinishedEdit == nil)
        #expect(try await session.repository.currentSubtasks(of: "parent").map(\.title) == [title])
    }

    @Test("A task that moved into a shared project during the review queues nothing")
    func movedDuringReview() async throws {
        let session = try await review([Self.task("parent", project: Self.garden)], isEncrypted: true)
        let steps = session.model.proposals
        // Another device's move, as a sync stores it.
        try await session.store.write { try $0.upsertTask(Self.task("parent", project: Self.renovation)) }
        #expect(await session.model.add() == false)
        #expect(session.model.problem == .taskMoved)
        #expect(await session.model.add() == false)
        try await expectRefused(session, keeping: steps)

        // Back in the user's own project the same steps are added.
        try await session.store.write { try $0.upsertTask(Self.task("parent", project: Self.garden)) }
        #expect(await session.model.add() == false)
        #expect(session.model.problem == .taskMoved)
        #expect(await session.model.add())
        #expect(try await session.repository.currentSubtasks(of: "parent").map(\.id) == steps.map(\.id))
    }

    @Test("A task whose parent moved into a shared project during the review queues nothing")
    func parentMovedDuringReview() async throws {
        let session = try await review(
            [Self.task("top", project: Self.garden), Self.task("parent", project: nil, parent: "top")],
            isEncrypted: true)
        let steps = session.model.proposals
        try await session.store.write { try $0.upsertTask(Self.task("top", project: Self.renovation)) }
        #expect(await session.model.add() == false)
        try await expectRefused(session, keeping: steps)
    }

    @Test(
        "Private tasks of an encrypted account and shared ones of an ordinary account take the steps",
        arguments: [(garden, true), (renovation, false)])
    func allowed(project: ProjectID, isEncrypted: Bool) async throws {
        let session = try await review([Self.task("parent", project: project)], isEncrypted: isEncrypted)
        let ids = session.model.proposals.map(\.id)
        #expect(await session.model.add())
        #expect(try await session.repository.currentSubtasks(of: "parent").map(\.id) == ids)
        #expect(await !session.store.pendingOps(.all, limit: nil).isEmpty)
    }
}
