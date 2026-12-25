#if canImport(CryptoKit)
import Foundation
import OpenTodoAPI
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// Issue #81: an encrypted session asks before it changes a shared project, and its undo goes ways
/// of its own (``StructureStep/isConfirmed``). They stop before the question when the project is
/// kept aside after a server restore: nobody is shown a name or a title of it. So does Retry of a
/// change that was not stored. Synthetic data only.
@Suite("LiveRepository: undo and Retry of confirmed changes after a server restore", .serialized)
struct LiveRestoreConfirmedUndoTests {
    /// Agrees to everything and keeps what it was shown.
    private actor Asked: SharedDisclosureConfirming {
        private(set) var requests: [SharedDisclosureRequest] = []
        private var event: (@Sendable () async throws -> Void)?

        /// Runs `event` while the next question is on screen.
        func duringNext(_ event: @escaping @Sendable () async throws -> Void) { self.event = event }

        func confirm(_ request: SharedDisclosureRequest) async -> Bool {
            requests.append(request)
            if let event {
                self.event = nil
                do { try await event() } catch { Issue.record(error) }
            }
            return true
        }
    }

    private struct Setup {
        let h: Harness
        let repository: LiveRepository
        let asked: Asked
    }

    /// The account shares `reno`, with the section `walls` and the task `paint`, and `loft`.
    /// `milk` is in its Inbox.
    private func setUp() async throws -> Setup {
        let h = try await Harness(userID: "u-me")
        h.server.update {
            $0.memberships = ["reno", "loft"].map { Self.membership($0) }
            $0.projectHistory["reno"] = Self.history(creation: "created-first")
        }
        for (index, project) in ["reno", "loft"].enumerated() {
            h.server.write("project", project, "name", .string("Project \(project)"), ts: 2)
            h.server.write("project", project, "position", .number(Double(index + 1)), ts: 2)
        }
        h.server.write("section", "walls", "name", .string("Walls"), ts: 2)
        h.server.write("section", "walls", "project_id", .string("reno"), ts: 2)
        h.server.write("section", "walls", "position", .number(1), ts: 2)
        h.server.seed(
            TaskItem(
                id: "paint", title: "Paint", notes: "Two coats", projectID: "reno", sectionID: "walls",
                createdAt: Fixtures.referenceDate),
            ts: 2)
        h.server.seed(TaskItem(id: "milk", title: "Milk", createdAt: Fixtures.referenceDate), ts: 2)
        await h.repository.refresh()
        try await h.store.write { tx in
            try tx.setSyncMetadata(Data("u-me".utf8), for: AccountIdentity.key)
            try tx.setSyncMetadata(Data([1]), for: AccountBoundDatabase.encryptionMarker)
        }
        let asked = Asked()
        let repository = Self.repository(h, store: h.store, asked: asked)
        await repository.refresh()
        return Setup(h: h, repository: repository, asked: asked)
    }

    /// An unlocked session of the account on `store`.
    private static func repository(_ h: Harness, store: any LocalStore, asked: Asked) -> LiveRepository {
        let session = UUID()
        return LiveRepository(
            store: store, transport: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }), dayChanges: .never, userID: "u-me",
            disclosureGate: SharedDisclosureGate(
                accountID: "home", server: URL(string: "https://opentodo.example.com")!, user: "u-me",
                presenter: asked, sessionID: { session }))
    }

    private static func membership(_ project: String, owner: String = "u-me") -> JSONValue {
        .object([
            "projectId": .string(project), "role": .string(owner == "u-me" ? "owner" : "editor"),
            "ownerId": .string(owner),
            "members": .array([
                .object(["userId": .string("u-me"), "name": .string("Robin"), "role": .string("owner")]),
                .object(["userId": .string("u-alex"), "name": .string("Alex"), "role": .string("editor")]),
            ]),
        ])
    }

    private static func history(creation: String) -> String {
        """
        {"entity":"project","id":"reno","more":false,
         "changeSets":[{"ts":2,"changes":[{"opId":"\(creation)","field":"created_at"}]}]}
        """
    }

    enum Step: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case renameProject, renameSection, discloseTask, withdrawTask, moveToOtherProject
        case createTask, editTask, deleteTask

        var testDescription: String { rawValue }

        func perform(on repository: LiveRepository, _ h: Harness) async throws -> CommandID {
            switch self {
            case .renameProject:
                return try await repository.perform(StructureCommand(.editProject("reno", name: "New", color: nil)))
            case .renameSection:
                return try await repository.perform(StructureCommand(.renameSection("walls", name: "New")))
            default: return try await repository.perform(try #require(try await command(h)))
            }
        }

        /// The change of a task as it is made now; `nil` for a change of the project itself.
        func command(_ h: Harness) async throws -> Command? {
            let paint = try #require(try await h.task("paint"))
            func move(_ id: TaskID, to project: ProjectID?) async throws -> Command {
                let task = try #require(try await h.task(id))
                return .move(
                    id: .generate(), taskID: id, from: task.placement, to: TaskPlacement(projectID: project))
            }
            switch self {
            case .renameProject, .renameSection: return nil
            case .discloseTask: return try await move("milk", to: "reno")
            case .withdrawTask: return try await move("paint", to: nil)
            case .moveToOtherProject: return try await move("paint", to: "loft")
            case .createTask:
                let task = TaskItem(id: "new", title: "New", projectID: "reno", createdAt: h.clock.now)
                return .create(id: .generate(), task: task)
            case .editTask:
                let changes = TaskChanges(title: .init(old: paint.title, new: "New"))
                return .update(id: .generate(), taskID: "paint", changes: changes)
            case .deleteTask: return .delete(id: .generate(), task: paint)
            }
        }
    }

    private struct Everything: Equatable {
        var registers: Set<FieldRegister>
        var tasks: [TaskItem]
        var outbox: [PendingOp]
        var sent: Int
        var requests: Int
        var questions: Int

        init(_ setup: Setup) async throws {
            (registers, tasks, outbox) = try await setup.h.store.read { tx in
                (
                    Set(try tx.fieldRegisters()),
                    try tx.trashTasks(includingLiveChildren: true).sorted { $0.id.rawValue < $1.id.rawValue },
                    try tx.pendingOps(.all, limit: nil)
                )
            }
            sent = setup.h.server.sentOps.count
            requests = setup.h.server.requests.count
            questions = await setup.asked.requests.count
        }
    }

    private func settle(_ setup: Setup) async throws {
        await setup.repository.flush()
        await setup.repository.refresh()
        #expect(try await setup.h.outbox().isEmpty)
        setup.h.clock.advance(by: 5)
    }

    @Test(
        "A confirmed change of a project kept aside is neither asked about nor taken back",
        arguments: Step.allCases, [false, true])
    func keptAside(_ step: Step, isRedo: Bool) async throws {
        let setup = try await setUp()
        var id = try await step.perform(on: setup.repository, setup.h)
        try await settle(setup)
        if isRedo {
            id = try await setup.repository.undo(id)
            try await settle(setup)
        }
        try await Self.restoreServer(setup.h, setup.repository)

        let before = try await Everything(setup)
        await #expect(throws: CommandError.alreadyUndone(id)) { try await setup.repository.undo(id) }
        #expect(try await Everything(setup) == before)
    }

    /// The same before this device hears of it.
    private static func restoreBackup(_ h: Harness) {
        h.server.restoreEmptyBackup(generation: "generation-2")
        h.server.update {
            $0.memberships = [membership("loft")]
            $0.projectHistory["reno"] = history(creation: "created-again")
        }
    }

    /// The server comes back without `reno`, and nothing proves whose it was.
    private static func restoreServer(_ h: Harness, _ repository: LiveRepository) async throws {
        restoreBackup(h)
        await repository.refresh()
        await repository.refresh()
        #expect(try await h.store.read { try $0.project("reno") } == nil)
        #expect(try await h.task("paint") == nil)
    }

    @Test(
        "A restore while the question is on screen stops the undo too",
        arguments: [Step.renameProject, .renameSection, .withdrawTask, .moveToOtherProject, .editTask, .deleteTask])
    func restoredMeanwhile(_ step: Step) async throws {
        let setup = try await setUp()
        let id = try await step.perform(on: setup.repository, setup.h)
        try await settle(setup)
        let asked = await setup.asked.requests.count
        let (h, repository) = (setup.h, setup.repository)
        await setup.asked.duringNext { try await Self.restoreServer(h, repository) }

        await #expect(throws: CommandError.alreadyUndone(id)) { try await repository.undo(id) }

        #expect(await setup.asked.requests.count == asked + 1)
        #expect(try await h.store.read { try $0.project("reno") } == nil)
        #expect(try await h.task("paint") == nil)
        #expect(try await h.outbox().allSatisfy { !["reno", "walls", "paint"].contains($0.entity.id) })
        #expect(h.server.entity("task", "paint") == nil)
        #expect(h.server.entity("section", "walls") == nil)
        #expect(h.server.entity("project", "reno") == nil)
    }

    @Test("Without a restore they are undone and repeated as ever, with their questions", arguments: Step.allCases)
    func accessible(_ step: Step) async throws {
        let setup = try await setUp()
        let id = try await step.perform(on: setup.repository, setup.h)
        try await settle(setup)
        let undone = try await setup.repository.undo(id)
        try await settle(setup)
        #expect(try await setup.h.task("paint")?.title == "Paint")
        #expect(try await setup.h.task("paint")?.isDeleted == false)
        #expect(try await setup.h.task("milk")?.isDeleted == false)
        _ = try await setup.repository.undo(undone)
        try await settle(setup)
        // A move out of a shared project shows nobody anything new. Only its undo asks.
        #expect(await setup.asked.requests.count >= (step == .withdrawTask ? 1 : 2))
    }

    // MARK: - Retry

    /// What Retry can hold: a change of a task (``Repository/performUnlessKeptAway(_:since:on:)``).
    static let retried = Step.allCases.filter { $0 != .renameProject && $0 != .renameSection }

    /// Somebody else shares a project with the same IDs.
    private static func shareTheirs(_ h: Harness, _ repository: LiveRepository) async throws {
        h.server.update { $0.memberships = [membership("loft"), membership("reno", owner: "u-alex")] }
        h.server.write("project", "reno", "name", .string("Their reno"), ts: 2)
        h.server.write("project", "reno", "position", .number(1), ts: 2)
        h.server.write("section", "walls", "name", .string("Their walls"), ts: 2)
        h.server.write("section", "walls", "project_id", .string("reno"), ts: 2)
        h.server.write("section", "walls", "position", .number(1), ts: 2)
        h.server.seed(
            TaskItem(
                id: "paint", title: "Their paint", projectID: "reno", sectionID: "walls",
                createdAt: Fixtures.referenceDate),
            ts: 2)
        await repository.refresh()
        await repository.refresh()
        #expect(try await h.task("paint")?.title == "Their paint")
    }

    /// Nothing of the change is here, waits or was sent, for either of the two projects.
    private func expectNothingWritten(_ setup: Setup, isTheirs: Bool) async throws {
        let h = setup.h
        await setup.repository.flush()
        await setup.repository.refresh()
        #expect(try await h.outbox().isEmpty)
        #expect(try await h.task("paint")?.title == (isTheirs ? "Their paint" : nil))
        #expect(try await h.task("paint")?.isDeleted != true)
        #expect(try await h.task("milk")?.isDeleted == false)
        #expect(try await h.task("new") == nil)
        #expect(Set(h.server.taskIDs) == (isTheirs ? ["milk", "paint"] : ["milk"]))
        #expect(h.server.task("paint")?["title"] == (isTheirs ? .string("Their paint") : nil))
        #expect(h.server.task("paint")?["deleted_at"] ?? .null == .null)
    }

    @Test(
        "Retry about a project kept aside asks nobody and writes nothing, also under another owner's with its IDs",
        arguments: retried, [false, true])
    func retryKeptAside(_ step: Step, isTheirs: Bool) async throws {
        let setup = try await setUp()
        let command = try #require(try await step.command(setup.h))
        try await Self.restoreServer(setup.h, setup.repository)
        if isTheirs { try await Self.shareTheirs(setup.h, setup.repository) }

        let before = try await Everything(setup)
        #expect(try await setup.repository.performUnlessKeptAway(command, since: RestoreMark()) == nil)
        #expect(try await Everything(setup) == before)
        try await expectNothingWritten(setup, isTheirs: isTheirs)
    }

    @Test(
        "A restore while Retry's question is on screen keeps the change out of both projects",
        arguments: retried.filter { $0 != .withdrawTask }, [false, true])
    func retryRestoredMeanwhile(_ step: Step, isTheirs: Bool) async throws {
        let setup = try await setUp()
        let command = try #require(try await step.command(setup.h))
        let (h, repository) = (setup.h, setup.repository)
        await setup.asked.duringNext {
            try await Self.restoreServer(h, repository)
            if isTheirs { try await Self.shareTheirs(h, repository) }
        }

        #expect(try await repository.performUnlessKeptAway(command, since: RestoreMark()) == nil)

        #expect(await setup.asked.requests.count == 1)
        try await expectNothingWritten(setup, isTheirs: isTheirs)
    }

    @Test("A move between shared projects tried again stops when the sync after the answer brings the restore")
    func retriedMoveBringsRestore() async throws {
        let setup = try await setUp()
        let command = try #require(try await Step.moveToOtherProject.command(setup.h))
        let h = setup.h
        await setup.asked.duringNext { Self.restoreBackup(h) }

        #expect(try await setup.repository.performUnlessKeptAway(command, since: RestoreMark()) == nil)

        #expect(await setup.asked.requests.count == 1)
        try await expectNothingWritten(setup, isTheirs: false)
    }

    @Test(
        "A restore right before Retry's write keeps the change out of another owner's project",
        arguments: retried.filter { $0 != .moveToOtherProject })
    func retryRestoredBeforeWrite(_ step: Step) async throws {
        let setup = try await setUp()
        let command = try #require(try await step.command(setup.h))
        let store = HeldStore(setup.h.store)
        let window = Self.repository(setup.h, store: store, asked: setup.asked)
        await store.hold.arm()
        let retry = Task { try await window.performUnlessKeptAway(command, since: RestoreMark()) }
        try await store.hold.reached()
        try await Self.restoreServer(setup.h, setup.repository)
        try await Self.shareTheirs(setup.h, setup.repository)
        await store.hold.release()

        #expect(try await retry.value == nil)
        try await expectNothingWritten(setup, isTheirs: true)
    }

    @Test("Without a restore Retry asks as the first attempt did, and its change can be undone", arguments: retried)
    func retryAccessible(_ step: Step) async throws {
        let setup = try await setUp()
        let command = try #require(try await step.command(setup.h))
        #expect(try await setup.repository.performUnlessKeptAway(command, since: RestoreMark()) == command.id)
        #expect(await setup.asked.requests.count == (step == .withdrawTask ? 0 : 1))
        try await settle(setup)

        let paint = try await setup.h.task("paint")
        switch step {
        case .renameProject, .renameSection: break
        case .discloseTask, .withdrawTask, .moveToOtherProject:
            let original: TaskID = step == .discloseTask ? "milk" : "paint"
            let copy = try #require(await setup.repository.replacement(of: original))
            let target: ProjectID? =
                switch step {
                case .discloseTask: "reno"
                case .moveToOtherProject: "loft"
                default: nil
                }
            #expect(try await setup.h.task(copy)?.projectID == target)
            #expect(setup.h.server.task(original)?["deleted_at"] ?? .null != .null)
        case .createTask: #expect(try await setup.h.task("new")?.projectID == "reno")
        case .editTask: #expect(paint?.title == "New")
        case .deleteTask: #expect(paint?.isDeleted == true)
        }

        _ = try await setup.repository.undo(command.id)
        try await settle(setup)
        #expect(try await setup.h.task("paint")?.title == "Paint")
        #expect(try await setup.h.task("paint")?.isDeleted == false)
        #expect(try await setup.h.task("milk")?.isDeleted == false)
    }

    @MainActor
    @Test("A move between shared projects that found no server is offered again, but not after a restore")
    func retriedInWindow() async throws {
        for isRestored in [false, true] {
            let setup = try await setUp()
            let undo = UndoCoordinator(repository: setup.repository, toastDuration: .seconds(60))
            let command = try #require(try await Step.moveToOtherProject.command(setup.h))
            let action = UndoAction.moved(projectName: "Project loft")
            setup.h.server.update { $0.network = .offline }
            #expect(await !undo.perform(command, action: action))
            #expect(undo.failure?.canRetry == true)
            #expect(try await setup.h.outbox().isEmpty)
            setup.h.server.update { $0.network = .up }
            if isRestored {
                try await Self.restoreServer(setup.h, setup.repository)
                try await Self.shareTheirs(setup.h, setup.repository)
            }

            await undo.retry()

            #expect(undo.failure == nil)
            #expect(await setup.asked.requests.count == (isRestored ? 1 : 2))
            #expect(undo.latestUndo?.action == (isRestored ? nil : action))
            if isRestored {
                try await expectNothingWritten(setup, isTheirs: true)
            } else {
                try await settle(setup)
                let copy = try #require(await setup.repository.replacement(of: "paint"))
                #expect(setup.h.server.task(copy)?["project_id"] == .string("loft"))
            }
        }
    }
}
#endif
