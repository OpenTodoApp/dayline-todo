import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// Issue #81: the undo history of a window holds titles and names. After a server restore it must
/// not go on naming, or offering, what is kept aside. Invented data only.
@MainActor
@Suite("Undo history after a server restore", .timeLimit(.minutes(2)))
struct UndoReachTests {
    /// One window's coordinator, following its repository, and what its undo stack was told.
    @MainActor
    private final class Window {
        let undo: UndoCoordinator
        private(set) var registered: [CommandID] = []
        private(set) var withdrawn: [CommandID] = []
        private let following: Task<Void, Never>

        init(_ repository: any Repository) {
            let undo = UndoCoordinator(repository: repository, toastDuration: .seconds(60), coalescingWindow: .zero)
            self.undo = undo
            following = Task { await undo.followReach() }
            undo.onPerform = { [weak self] in self?.registered.append($0.id) }
            undo.onWithdraw = { [weak self] in self?.withdrawn.append($0) }
        }

        deinit { following.cancel() }

        func complete(_ task: TaskItem) async -> Bool {
            await undo.perform(.complete(task, at: Fixtures.referenceDate), action: .completed(title: task.title))
        }
    }

    // MARK: - Undo and Redo

    @Test("A step about a task kept aside leaves Undo and Redo, and others stay", arguments: 0...2)
    func withdrawn(reversals: Int) async throws {
        let repository = makeRepository()
        let window = Window(repository)
        let milk = try #require(await repository.task(T.buyMilk.en))
        let plumber = try #require(await repository.task(T.callPlumber.en))
        #expect(await window.complete(plumber))
        #expect(await window.complete(milk))
        let action = UndoAction.completed(title: milk.title)
        var current = window.registered[1]
        for reversal in 0..<reversals {
            current = try #require(await window.undo.revert(current, action: action, isRedo: reversal == 1))
        }
        #expect(window.undo.latestUndo?.action == (reversals == 1 ? nil : action))
        #expect(window.undo.undone?.action == (reversals == 1 ? action : nil), "Redo names it too")

        await repository.simulateWithheld(["part"], of: milk.id, showing: nil)

        #expect(await eventually { !window.withdrawn.isEmpty })
        #expect(window.withdrawn == [window.registered[1]], "The shell knows the step by its first ID")
        #expect(window.undo.latestUndo == nil)
        #expect(window.undo.toast == nil)
        #expect(window.undo.undone == nil)
        let kept = await window.undo.revert(window.registered[0], action: .completed(title: plumber.title))
        #expect(kept != nil)
        #expect(await repository.task(plumber.id)?.isCompleted == false)
    }

    @Test("A step whose write ends after the restore is withdrawn as soon as it is offered")
    func offeredLate() async throws {
        let repository = makeRepository()
        let milk = try #require(await repository.task(T.buyMilk.en))
        let command = Command.complete(milk, at: Fixtures.referenceDate)
        _ = try await repository.perform(command)
        await repository.simulateWithheld(["part"], of: milk.id, showing: nil)
        // No change follows that a window could hear of.
        let undo = UndoCoordinator(repository: repository, toastDuration: .seconds(60))
        var withdrawn: [CommandID] = []
        undo.onWithdraw = { withdrawn.append($0) }

        // The repository knows the command and only answers.
        #expect(await undo.perform(command, action: .completed(title: milk.title)))

        #expect(await eventually { withdrawn == [command.id] })
        #expect(undo.latestUndo == nil)
        #expect(undo.toast == nil)
    }

    @Test("A step that counts tasks stays while one of them can be undone")
    func countedStep() async throws {
        let repository = makeRepository()
        let window = Window(repository)
        let milk = try #require(await repository.task(T.buyMilk.en))
        let plumber = try #require(await repository.task(T.callPlumber.en))
        let date = Fixtures.referenceDate
        #expect(
            await window.undo.perform(
                [.complete(milk, at: date), .complete(plumber, at: date)], action: .completedTasks(count: 2)))
        // Names one task and holds both.
        let named = UndoAction.tasksAdded(title: plumber.title)
        #expect(await window.undo.perform([.delete(plumber), .delete(milk)], action: named))

        await repository.simulateWithheld(["part"], of: milk.id, showing: nil)
        #expect(await eventually { !window.withdrawn.isEmpty })
        #expect(window.withdrawn == [window.registered[1]])

        await repository.simulateWithheld(["part"], of: plumber.id, showing: nil)
        #expect(await eventually { window.withdrawn.count == 2 })
        #expect(window.withdrawn.last == window.registered[0])
    }

    // MARK: - Windows and accounts

    @Test("Every window of the account drops its steps, and another account's stay with the same IDs")
    func windowsAndAccounts() async throws {
        let home = makeRepository()
        let work = makeRepository()
        func lists(_ repository: FixtureRepository) -> TaskLists {
            TaskLists(
                repository: WorkspaceScopedRepository(
                    base: repository,
                    selection: WorkspaceSelection(account: "account", store: InMemoryWorkspaceChoiceStore())),
                now: { Fixtures.referenceDate }, calendar: Fixtures.referenceCalendar)
        }
        let (shell, taskWindow, other) = (lists(home), lists(home), lists(work))
        let running = [
            Task { await shell.run() }, Task { await taskWindow.runForTaskWindow() }, Task { await other.run() },
        ]
        defer { for task in running { task.cancel() } }
        let milk = try #require(await home.task(T.buyMilk.en))
        #expect(await work.task(milk.id) == milk)
        // The two home windows share a store. Give each a real change to the same task.
        let completion = UndoAction.completed(title: milk.title)
        let deletion = UndoAction.deleted(title: milk.title)
        try #require(await shell.undo.perform(.complete(milk, at: Fixtures.referenceDate), action: completion))
        let completed = try #require(await home.task(milk.id))
        try #require(completed.isCompleted)
        try #require(await taskWindow.undo.perform(.delete(completed), action: deletion))
        try #require(await other.undo.perform(.delete(milk), action: deletion))
        try #require(shell.undo.latestUndo?.action == completion)
        try #require(taskWindow.undo.latestUndo?.action == deletion)
        try #require(other.undo.latestUndo?.action == deletion)

        await home.simulateWithheld(["part"], of: milk.id, showing: nil)

        #expect(await eventually { shell.undo.latestUndo == nil && taskWindow.undo.latestUndo == nil })
        #expect(other.undo.latestUndo?.action == .deleted(title: milk.title))
        await other.undo.undo()
        #expect(await work.task(milk.id)?.isDeleted == false)
    }

    // MARK: - Retry

    /// A window whose write of the deletion of `task` failed, and can be stored now.
    private func failedDeletion(
        of task: TaskItem, in base: FixtureRepository, failsRead: @escaping @Sendable (TaskID) -> Bool = { _ in false }
    ) async throws -> Window {
        let fails = Mutex(true)
        let window = Window(
            FailingWritesRepository(base: base, failsRead: failsRead) { _ in fails.withLock { $0 } })
        #expect(await !window.undo.perform(.delete(task), action: .deleted(title: task.title)))
        #expect(window.undo.failure?.canRetry == true)
        fails.withLock { $0 = false }
        return window
    }

    @Test("A failed write is not offered again for a task kept aside, not even to another one with its ID")
    func failedWrite() async throws {
        let repository = makeRepository()
        let milk = try #require(await repository.task(T.buyMilk.en))
        let window = try await failedDeletion(of: milk, in: repository)
        var theirs = milk
        theirs.title = "Their task"

        await repository.simulateWithheld(["part"], of: milk.id, showing: theirs)

        #expect(await eventually { window.undo.failure == nil })
        #expect(await repository.task(milk.id) == theirs)
    }

    @Test("Retry asks again before it writes")
    func retryAsks() async throws {
        let repository = makeRepository()
        let milk = try #require(await repository.task(T.buyMilk.en))
        var theirs = milk
        theirs.title = "Their task"
        let fails = Mutex(true)
        // Nothing follows the repository here.
        let undo = UndoCoordinator(
            repository: FailingWritesRepository(base: repository) { _ in fails.withLock { $0 } })
        #expect(await !undo.perform(.delete(milk), action: .deleted(title: milk.title)))
        fails.withLock { $0 = false }
        await repository.simulateWithheld(["part"], of: milk.id, showing: theirs)

        await undo.retry()

        #expect(undo.failure == nil)
        #expect(undo.latestUndo == nil)
        #expect(await repository.task(milk.id) == theirs)
    }

    @Test("A restore that comes between Retry's question and its write keeps the write out")
    func restoreBeforeWrite() async throws {
        let repository = makeRepository()
        let milk = try #require(await repository.task(T.buyMilk.en))
        var theirs = milk
        theirs.title = "Their task"
        let isFirst = Mutex(true)
        let undo = UndoCoordinator(
            repository: FailingWritesRepository(
                base: repository,
                beforeWrite: { [theirs] _ in
                    guard !isFirst.withLock({ $0 }) else { return }
                    await repository.simulateWithheld(["part"], of: theirs.id, showing: theirs)
                },
                fails: { _ in isFirst.withLock { $0 } }))
        #expect(await !undo.perform(.delete(milk), action: .deleted(title: milk.title)))
        isFirst.withLock { $0 = false }

        await undo.retry()

        #expect(await repository.task(milk.id) == theirs)
        #expect(undo.failure == nil)
        #expect(undo.latestUndo == nil)
    }

    @Test("A restore in the middle of a Retry ends it, and what was stored before is named only without titles")
    func restoreBetweenWrites() async throws {
        for action in [UndoAction.deletedTasks(count: 3), .deleted(title: "Buy milk")] {
            let repository = makeRepository()
            let milk = try #require(await repository.task(T.buyMilk.en))
            let plumber = try #require(await repository.task(T.callPlumber.en))
            let other = TaskItem(id: "other", title: "Other", createdAt: Fixtures.referenceDate)
            try await repository.perform(.create(id: .generate(), task: other))
            var theirs = milk
            theirs.title = "Their task"
            let isFirst = Mutex(true)
            let undo = UndoCoordinator(
                repository: FailingWritesRepository(
                    base: repository,
                    beforeWrite: { [theirs] command in
                        guard !isFirst.withLock({ $0 }), command.taskID == theirs.id else { return }
                        await repository.simulateWithheld(["part"], of: theirs.id, showing: theirs)
                    },
                    fails: { _ in isFirst.withLock { $0 } }))
            #expect(await !undo.perform([.delete(plumber), .delete(milk), .delete(other)], action: action))
            isFirst.withLock { $0 = false }

            await undo.retry()

            #expect(await repository.task(plumber.id)?.isDeleted == true)
            #expect(await repository.task(milk.id) == theirs)
            #expect(await repository.task(other.id)?.isDeleted == false)
            #expect(undo.failure == nil)
            #expect(undo.latestUndo?.action == (action.namesItem ? nil : action))
        }
    }

    @Test("Retry of a change about another task still works")
    func unrelatedRetry() async throws {
        let repository = makeRepository()
        let plumber = try #require(await repository.task(T.callPlumber.en))
        let window = try await failedDeletion(of: plumber, in: repository)
        await repository.simulateWithheld(["part"], of: T.buyMilk.en, showing: nil)

        #expect(await staysTrue { window.undo.failure != nil })
        await window.undo.retry()

        #expect(window.undo.failure == nil)
        #expect(window.undo.latestUndo?.action == .deleted(title: plumber.title))
    }

    @Test("While the store can't say what is kept aside, Retry writes nothing and stays")
    func unreadable() async throws {
        let repository = makeRepository()
        let milk = try #require(await repository.task(T.buyMilk.en))
        let isUnreadable = Mutex(true)
        let window = try await failedDeletion(of: milk, in: repository) { _ in isUnreadable.withLock { $0 } }
        let failure = window.undo.failure

        await window.undo.retry()
        #expect(window.undo.failure == failure)
        #expect(await repository.task(milk.id) == milk)

        isUnreadable.withLock { $0 = false }
        await window.undo.retry()
        #expect(window.undo.failure == nil)
        #expect(window.undo.latestUndo?.action == .deleted(title: milk.title))
    }

    @Test("That a move stopped halfway is still said after a restore, with nothing to retry")
    func incompleteMove() async throws {
        let repository = makeRepository()
        let milk = try #require(await repository.task(T.buyMilk.en))
        let window = Window(
            FailingWritesRepository(base: repository, error: SharedDisclosureError.incompleteMove) {
                if case .delete = $0 { true } else { false }
            })
        #expect(await window.complete(milk))
        #expect(await !window.undo.perform(.delete(milk), action: .deleted(title: milk.title)))
        #expect(window.undo.failure?.reason == .incompleteMove)

        await repository.simulateWithheld(["part"], of: milk.id, showing: nil)

        #expect(await eventually { !window.withdrawn.isEmpty })
        #expect(await staysTrue { window.undo.failure?.reason == .incompleteMove })
        #expect(window.undo.failure?.canRetry == false)
    }

    @Test("Retry names every task and project it would write to")
    func targets() {
        let task = TaskItem(id: "paint", title: "Paint", projectID: "reno", createdAt: Fixtures.referenceDate)
        let child = TaskItem(
            id: "brush", title: "Brush", projectID: "reno", parentID: "paint", createdAt: Fixtures.referenceDate)
        func targets(_ operation: WriteFailure.Operation) -> (tasks: Set<TaskID>, projects: Set<ProjectID>) {
            WriteFailure(reason: .storage, operation: operation).targets
        }
        let created = targets(.perform(.create(id: "c", task: child), .subtaskAdded(title: "Brush")))
        #expect(created == (["paint", "brush"], ["reno"]))
        let moved = targets(
            .subtrees([.move(task, toProject: "loft")], units: [[.delete(child)]], .moved(projectName: "Loft")))
        #expect(moved == (["paint", "brush"], ["loft"]))
        #expect(targets(.undo("c", .retitled)) == ([], []))
    }
}
