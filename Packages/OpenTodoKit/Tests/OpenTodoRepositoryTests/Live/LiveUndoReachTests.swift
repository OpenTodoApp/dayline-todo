import Foundation
import OpenTodoAPI
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// Issue #81: which steps of the undo history a window must take off its Undo and Redo, with
/// their names, and which failed changes it must not offer again. Synthetic data only.
@Suite("LiveRepository: what the undo history may name after a restore", .serialized, .timeLimit(.minutes(1)))
struct LiveUndoReachTests {
    /// The steps made before anything is restored.
    struct Steps {
        var task: CommandID
        /// Undone, so it is on offer as Redo.
        var undone: CommandID
        var project: CommandID
        var inbox: CommandID

        var shared: Set<CommandID> { [task, undone, project] }
        var all: Set<CommandID> { shared.union([inbox]) }
    }

    /// The shared project `reno` of `owner` with the task `paint`, and the Inbox task `milk`.
    func makeAccount(_ kind: StoreKind, owner: String = "u-me") async throws -> Harness {
        let h = try await Harness(kind, userID: "u-me")
        h.server.update {
            $0.memberships = [Self.membership(owner: owner)]
            $0.projectHistory["reno"] = Self.history(creation: "created-first")
        }
        try await seed(h, name: "Project reno", title: "Paint")
        h.server.seed(TaskItem(id: "milk", title: "Milk", createdAt: Fixtures.referenceDate), ts: 2)
        await h.repository.refresh()
        #expect(try await h.task("paint")?.projectID == "reno")
        return h
    }

    func seed(_ h: Harness, name: String, title: String) async throws {
        h.server.write("project", "reno", "name", .string(name), ts: 2)
        h.server.write("project", "reno", "position", .number(1_000), ts: 2)
        h.server.seed(
            TaskItem(id: "paint", title: title, projectID: "reno", createdAt: Fixtures.referenceDate), ts: 2)
    }

    static func membership(owner: String) -> JSONValue {
        .object([
            "projectId": .string("reno"), "role": .string(owner == "u-me" ? "owner" : "admin"),
            "ownerId": .string(owner), "members": .array([]),
        ])
    }

    private static func history(creation: String) -> String {
        """
        {"entity":"project","id":"reno","more":false,
         "changeSets":[{"ts":2,"changes":[{"opId":"\(creation)","field":"created_at"}]}]}
        """
    }

    func makeSteps(on h: Harness) async throws -> Steps {
        let task = try await rename("paint", from: "Paint", to: "Paint twice", on: h)
        let first = try await rename("paint", from: "Paint twice", to: "Paint again", on: h)
        let undone = try await h.repository.undo(first)
        try await settle(h)
        let project = try await h.repository.perform(
            StructureCommand(.editProject("reno", name: "New name", color: nil)))
        try await settle(h)
        let inbox = try await rename("milk", from: "Milk", to: "Oat milk", on: h)
        return Steps(task: task, undone: undone, project: project, inbox: inbox)
    }

    func rename(_ task: TaskID, from old: String, to new: String, on h: Harness) async throws -> CommandID {
        let id = try await h.repository.perform(
            .update(id: .generate(), taskID: task, changes: TaskChanges(title: .init(old: old, new: new))))
        try await settle(h)
        return id
    }

    /// The server comes back from a backup without the project, and nothing proves whose it was.
    private func restoreServer(_ h: Harness, waiting: Set<String> = []) async throws {
        h.server.restoreEmptyBackup(generation: "generation-2")
        h.server.update {
            $0.memberships = []
            $0.projectMembers["reno"] = """
                {"projectId":"reno","role":"owner","ownerId":"u-me","members":[{"userId":"u-me","role":"owner"}]}
                """
            $0.projectHistory["reno"] = Self.history(creation: "created-again")
        }
        try await settle(h, waiting: waiting)
        #expect(try await h.task("paint") == nil)
        #expect(try await h.task("milk") != nil)
    }

    /// Somebody else shares a project with the same IDs.
    /// - Parameter isAnother: `false` when `owner` had it before: what the device has stays then.
    func shareTheirs(_ h: Harness, owner: String = "u-other", isAnother: Bool = true) async throws {
        h.server.update { $0.memberships = [Self.membership(owner: owner)] }
        try await seed(h, name: "Their reno", title: "Their paint")
        try await settle(h)
        guard isAnother else { return }
        #expect(try await h.task("paint")?.title == "Their paint")
    }

    /// - Parameter waiting: the items whose changes stay here.
    func settle(_ h: Harness, waiting: Set<String> = []) async throws {
        await h.repository.refresh()
        await h.repository.flush()
        await h.repository.refresh()
        #expect(Set(try await h.outbox().map(\.entity.id)) == waiting)
        h.clock.advance(by: 5)
    }

    // MARK: - Steps

    @Test(
        "Steps about a project kept aside are out of reach until it is back, dismissed notice or not",
        arguments: StoreKind.allCases)
    func keptAside(kind: StoreKind) async throws {
        let h = try await makeAccount(kind)
        let steps = try await makeSteps(on: h)
        #expect(try await h.repository.undosOutOfReach(among: steps.all) == [])
        #expect(try await !h.repository.isKeptAway(tasks: ["paint"], projects: ["reno"], since: RestoreMark()))

        try await restoreServer(h)
        #expect(try await h.repository.undosOutOfReach(among: steps.all) == steps.shared)

        let shown = await firstValue(from: h.repository.restoreAccessNotice()) { $0 != nil }
        let notice = try #require(shown ?? nil)
        await h.repository.dismissRestoreAccessNotice(notice.id)
        #expect(try await h.repository.undosOutOfReach(among: steps.all) == steps.shared)
        #expect(try await h.repository.isKeptAway(tasks: ["paint"], projects: [], since: RestoreMark()))
        #expect(try await h.repository.isKeptAway(tasks: [], projects: ["reno"], since: RestoreMark()))
        #expect(try await !h.repository.isKeptAway(tasks: ["milk"], projects: [], since: RestoreMark()))
        #expect(try await !h.repository.isKeptAway(tasks: [], projects: [], since: RestoreMark()))

        h.server.update { $0.memberships = [Self.membership(owner: "u-me")] }
        try await settle(h)
        #expect(try await h.task("paint") != nil)
        #expect(try await h.repository.undosOutOfReach(among: steps.all) == [])
        #expect(try await !h.repository.isKeptAway(tasks: ["paint"], projects: ["reno"], since: RestoreMark()))
    }

    @Test(
        "Under another owner's project with the same ID, only the steps made there are in reach",
        arguments: StoreKind.allCases)
    func foreignProject(kind: StoreKind) async throws {
        let h = try await makeAccount(kind)
        let steps = try await makeSteps(on: h)
        try await restoreServer(h)
        try await shareTheirs(h)

        let new = try await rename("paint", from: "Their paint", to: "Our paint", on: h)

        #expect(try await h.repository.undosOutOfReach(among: steps.all.union([new])) == steps.shared)
        // A change that was never stored doesn't say which of the two it was for.
        #expect(try await h.repository.isKeptAway(tasks: ["paint"], projects: [], since: RestoreMark()))
    }

    /// A pull that ends after the page with the title of `late`. The next one says that the task is
    /// in `reno`, but never arrives.
    private func receiveOnlyTitle(_ h: Harness) async throws {
        h.server.update { $0.pageSize = 1 }
        h.server.write("task", "late", "title", .string("Late"), ts: 3)
        h.server.write("task", "late", "project_id", .string("reno"), ts: 3)
        let transport = HeldOccurrences(server: h.server)
        let device = h.repository(transport: transport)
        await transport.syncHold.arm(skipping: 1)
        let pull = Task { await device.refresh() }
        try await transport.syncHold.reached()
        h.server.update { $0.network = .offline }
        await transport.syncHold.release()
        await pull.value
        h.server.update {
            $0.network = .up
            $0.pageSize = 1_000
        }
        #expect(try await h.task("late")?.title == "Late")
        #expect(try await h.task("late")?.projectID == nil)
    }

    @Test(
        "Steps about an item whose place a restore left unknown are out of reach, and those about what is put below it",
        arguments: StoreKind.allCases)
    func unplaced(kind: StoreKind) async throws {
        let h = try await makeAccount(kind)
        let steps = try await makeSteps(on: h)
        try await receiveOnlyTitle(h)
        func renameLate() -> Command {
            .update(id: .generate(), taskID: "late", changes: TaskChanges(title: .init(old: "Late", new: "Later")))
        }
        let late = try await h.repository.perform(renameLate())
        let all = steps.all.union([late])
        #expect(try await h.repository.undosOutOfReach(among: all) == [])

        try await restoreServer(h, waiting: ["late"])

        #expect(try await h.task("late") == nil)
        #expect(try await h.repository.undosOutOfReach(among: all) == steps.shared.union([late]))
        #expect(try await h.repository.isKeptAway(tasks: ["late"], projects: [], since: RestoreMark()))
        #expect(try await !h.repository.isKeptAway(tasks: ["milk"], projects: [], since: RestoreMark()))
        #expect(try await h.repository.performUnlessKeptAway(renameLate(), since: RestoreMark()) == nil)
        await #expect(throws: CommandError.alreadyUndone(late)) { try await h.repository.undo(late) }

        // As a window does it: ask after every change.
        let repository = h.repository
        let window = Task {
            for await _ in repository.undoReachChanges() {
                if try await repository.undosOutOfReach(among: all) == all { return true }
            }
            return false
        }
        // Without a change nothing would end the wait.
        let limit = Task {
            try await Task.sleep(for: .seconds(20))
            window.cancel()
        }
        defer { limit.cancel() }
        #expect(await firstValue(from: repository.undoReachChanges()) != nil)
        // Another device puts the account's own task below it.
        h.server.write("task", "milk", "parent_id", .string("late"), ts: 3)
        try await settle(h, waiting: ["late"])

        #expect(try await window.value)
        #expect(try await h.task("milk") == nil)
        #expect(try await h.repository.isKeptAway(tasks: ["milk"], projects: [], since: RestoreMark()))
        #expect(h.server.entity("task", "late") == nil)
    }

    @Test("Steps about a project whose access ended without a restore are out of reach", arguments: StoreKind.allCases)
    func revoked(kind: StoreKind) async throws {
        let h = try await makeAccount(kind, owner: "u-other")
        let steps = try await makeSteps(on: h)
        h.server.update { $0.memberships = [] }
        try await settle(h)
        #expect(try await h.task("paint") == nil)

        #expect(try await h.repository.undosOutOfReach(among: steps.all) == steps.shared)
    }

    @Test("Another account with the same IDs keeps its steps, and unknown ones are no step of it")
    func otherAccount() async throws {
        let (h, other) = (try await makeAccount(.inMemory), try await makeAccount(.inMemory))
        let steps = try await makeSteps(on: h)
        let others = try await makeSteps(on: other)
        try await restoreServer(h)

        #expect(try await other.repository.undosOutOfReach(among: others.all) == [])
        #expect(try await other.repository.undosOutOfReach(among: steps.all) == [])
        #expect(try await !other.repository.isKeptAway(tasks: ["paint"], projects: ["reno"], since: RestoreMark()))
    }

    // MARK: - Retry

    /// A change of the account's own task or project, made before the restore.
    enum Change: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case rename, complete, delete, create, moveIn
        var testDescription: String { rawValue }

        /// The writes of the store that only decide which way the change goes.
        var decisions: Int { self == .complete || self == .moveIn ? 1 : 0 }

        func command(on h: Harness) async throws -> Command {
            let paint = try #require(try await h.task("paint"))
            let inside = TaskPlacement(projectID: "reno")
            switch self {
            case .rename:
                let title = TaskChanges(title: .init(old: paint.title, new: "Own words"))
                return .update(id: .generate(), taskID: paint.id, changes: title)
            case .complete: return .complete(paint, at: h.clock.now)
            case .delete: return .delete(id: .generate(), task: paint)
            case .create:
                let task = TaskItem(id: "tiles", title: "Tiles", projectID: "reno", createdAt: h.clock.now)
                return .create(id: .generate(), task: task)
            case .moveIn: return .move(id: .generate(), taskID: "milk", from: TaskPlacement(), to: inside)
            }
        }
    }

    /// Makes `command` in a window whose first write fails, taps Retry, and runs `meanwhile`
    /// after Retry asked what is kept aside and before its write begins.
    @MainActor
    func retry(
        _ command: Command, decisions: Int, on h: Harness, meanwhile: () async throws -> Void
    ) async throws -> UndoCoordinator {
        let store = HeldStore(h.store)
        let undo = UndoCoordinator(repository: h.repository(store: store), toastDuration: .seconds(60))
        await store.hold.arm(skipping: decisions)
        let first = Task { await undo.perform(command, action: .retitled) }
        try await store.hold.reached()
        await store.hold.release(failing: AppError.offline)
        #expect(await !first.value)
        #expect(undo.failure?.canRetry == true)

        await store.hold.arm(skipping: decisions)
        let retry = Task { await undo.retry() }
        try await store.hold.reached()
        try await meanwhile()
        await store.hold.release()
        await retry.value
        return undo
    }

    @MainActor
    @Test(
        "A restore applied between Retry's question and its write keeps the change out of another's project",
        arguments: Change.allCases, StoreKind.allCases)
    func restoreDuringRetry(change: Change, kind: StoreKind) async throws {
        let h = try await makeAccount(kind)
        let command = try await change.command(on: h)
        var theirs: [TaskItem] = []

        let undo = try await retry(command, decisions: change.decisions, on: h) {
            try await restoreServer(h)
            try await shareTheirs(h)
            theirs = try await h.store.projectSnapshot("reno")
        }

        #expect(theirs.map(\.title) == ["Their paint"])
        #expect(try await h.store.projectSnapshot("reno") == theirs)
        #expect(try await h.task("milk")?.isDeleted == false)
        #expect(try await h.outbox().isEmpty, "Nothing is sent to the other project")
        #expect(undo.failure == nil)
        #expect(undo.latestUndo == nil)
    }

    @MainActor
    @Test("Retry of a change about something else is stored in the middle of a restore", arguments: StoreKind.allCases)
    func otherChangeDuringRestore(kind: StoreKind) async throws {
        let h = try await makeAccount(kind)
        let milk = try #require(try await h.task("milk"))
        let title = TaskChanges(title: .init(old: milk.title, new: "Oat milk"))

        let undo = try await retry(
            .update(id: .generate(), taskID: "milk", changes: title), decisions: 0, on: h
        ) {
            try await restoreServer(h)
            try await shareTheirs(h)
        }

        #expect(try await h.task("milk")?.title == "Oat milk")
        #expect(try await h.outbox().count == 1)
        #expect(undo.failure == nil)
        #expect(undo.latestUndo?.action == .retitled)
    }

    @Test("Another owner's task with an ID of its own can be changed again", arguments: StoreKind.allCases)
    func othersOwnTask(kind: StoreKind) async throws {
        let h = try await makeAccount(kind)
        try await restoreServer(h)
        h.server.seed(
            TaskItem(id: "lamp", title: "Lamp", projectID: "reno", createdAt: Fixtures.referenceDate), ts: 2)
        try await shareTheirs(h)
        let title = TaskChanges(title: .init(old: "Lamp", new: "Lamps"))

        let id = try await h.repository.performUnlessKeptAway(
            .update(id: .generate(), taskID: "lamp", changes: title), since: RestoreMark())

        #expect(id != nil)
        #expect(try await h.task("lamp")?.title == "Lamps")
    }

    @Test("An occurrence tried again is not sent for a series kept aside", arguments: StoreKind.allCases)
    func occurrence(kind: StoreKind) async throws {
        let h = try await makeAccount(kind)
        let today = CalendarDay(year: 2026, month: 3, day: 11)
        func seedSeries(_ id: TaskID, in project: ProjectID?) {
            h.server.seedSeries(
                TaskItem(
                    id: id, title: "Series", due: .allDay(today), projectID: project,
                    createdAt: Fixtures.referenceDate),
                next: [today.adding(days: 7), today.adding(days: 14)], ts: 2)
        }
        seedSeries("bins", in: "reno")
        seedSeries("water", in: nil)
        try await settle(h)
        let (shared, own) = (try #require(try await h.task("bins")), try #require(try await h.task("water")))
        let bins = try #require(OccurrenceAction.skip(shared, at: h.clock.now))
        let water = try #require(OccurrenceAction.skip(own, at: h.clock.now))
        try await restoreServer(h)
        seedSeries("bins", in: "reno")
        try await shareTheirs(h)

        #expect(try await h.repository.actOnOccurrenceUnlessKeptAway(bins, since: RestoreMark()) == nil)
        await h.repository.refresh()
        #expect(try await h.task("bins")?.due?.date == today)

        #expect(try await h.repository.actOnOccurrenceUnlessKeptAway(water, since: RestoreMark()) == water.id)
        #expect(try await h.task("water")?.due?.date == today.adding(days: 7))
    }

    // MARK: - Changes

    @Test(
        "Every open window hears of the restore, and of an access that ended",
        arguments: StoreKind.allCases, [true, false])
    func changes(kind: StoreKind, isRestored: Bool) async throws {
        let h = try await makeAccount(kind, owner: isRestored ? "u-me" : "u-other")
        let steps = try await makeSteps(on: h)
        let repository = h.repository
        // As a window does it: ask after every change, until the steps are out of reach.
        let windows = (1...2).map { _ in
            Task {
                var answers: [Set<CommandID>] = []
                for await _ in repository.undoReachChanges() {
                    answers.append(try await repository.undosOutOfReach(among: steps.all))
                    if answers.last?.isEmpty == false { break }
                }
                return answers
            }
        }
        // Without a change nothing would end the wait.
        let limit = Task {
            try await Task.sleep(for: .seconds(20))
            for window in windows { window.cancel() }
        }
        defer { limit.cancel() }

        if isRestored {
            try await restoreServer(h)
        } else {
            h.server.update { $0.memberships = [] }
            try await settle(h)
        }

        for window in windows { #expect(try await window.value.last == steps.shared) }
    }

    @Test("The first answer comes without a change", arguments: StoreKind.allCases)
    func firstAnswer(kind: StoreKind) async throws {
        let h = try await makeAccount(kind)
        #expect(await firstValue(from: h.repository.undoReachChanges()) != nil)
    }
}
