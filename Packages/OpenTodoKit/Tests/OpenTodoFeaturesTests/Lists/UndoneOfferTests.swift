import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

/// What the latest undo took back stays on offer for Redo for as long as a status shows
/// (issue #135), and never a moment longer than it is what Redo does. Invented data only.
@Suite("What Undo took back", .timeLimit(.minutes(2)))
@MainActor
struct UndoneOfferTests {
    private let repository = makeRepository()

    private func makeCoordinator(toastDuration: Duration = .seconds(60)) -> UndoCoordinator {
        UndoCoordinator(repository: repository, toastDuration: toastDuration, coalescingWindow: .zero)
    }

    private func complete(_ sample: T, with undo: UndoCoordinator) async throws -> UndoToast {
        let task = try #require(await repository.task(sample.en))
        #expect(await undo.complete(task, at: Fixtures.referenceDate))
        return try #require(undo.latestUndo)
    }

    private func isCompleted(_ sample: T) async -> Bool? { await repository.task(sample.en)?.isCompleted }

    @Test("Undo offers its Redo, and Redo offers Undo again")
    func undoRedoUndo() async throws {
        let undo = makeCoordinator()
        let done = try await complete(.buyMilk, with: undo)
        #expect(undo.undone == nil)

        #expect(await undo.revert(done.id, action: done.action) != nil)
        let undone = try #require(undo.undone)
        #expect(undone.action == done.action)
        #expect(undone.id != done.id, "It carries the inverse, whose revert is the redo")
        #expect(undo.latestUndo == nil)
        #expect(undo.toast == nil)
        #expect(await isCompleted(.buyMilk) == false)

        #expect(await undo.revert(undone.id, action: undone.action, isRedo: true) != nil)
        #expect(await isCompleted(.buyMilk) == true)
        #expect(undo.undone == nil)
        #expect(undo.latestUndo?.action == done.action)

        let redone = try #require(undo.latestUndo)
        #expect(await undo.revert(redone.id, action: redone.action) != nil)
        #expect(await isCompleted(.buyMilk) == false)
        #expect(undo.undone?.action == done.action)
    }

    /// By the tasks' stored state only: which of them the lists show is not Undo's business.
    @Test("Undo and Redo of a completed parent leave its subtasks as they were", arguments: [false, true])
    func parentWithOpenSubtasks(keepsOpenSubtasks: Bool) async throws {
        let created = Fixtures.referenceDate
        let parent = TaskItem(id: "parent", title: "Move house", createdAt: created)
        let open = TaskItem(id: "open", title: "Label the boxes", parentID: "parent", createdAt: created)
        var done = TaskItem(id: "done", title: "Order boxes", parentID: "parent", createdAt: created)
        let doneAt = created.addingTimeInterval(-86_400)
        done.completedAt = doneAt
        let repository = FixtureRepository(
            projects: [], tasks: [parent, open, done], keepsOpenSubtasks: keepsOpenSubtasks)
        let undo = UndoCoordinator(repository: repository, toastDuration: .seconds(60), coalescingWindow: .zero)
        func check(isParentCompleted: Bool, line: SourceLocation = #_sourceLocation) async {
            #expect(await repository.task("parent")?.isCompleted == isParentCompleted, sourceLocation: line)
            let isOpenCompleted = isParentCompleted && !keepsOpenSubtasks
            #expect(await repository.task("open")?.isCompleted == isOpenCompleted, sourceLocation: line)
            #expect(await repository.task("done")?.completedAt == doneAt, sourceLocation: line)
        }

        #expect(await undo.complete(parent, at: created))
        await check(isParentCompleted: true)
        let completed = try #require(undo.latestUndo)
        #expect(await undo.revert(completed.id, action: completed.action) != nil)
        await check(isParentCompleted: false)
        let undone = try #require(undo.undone)
        #expect(await undo.revert(undone.id, action: undone.action, isRedo: true) != nil)
        await check(isParentCompleted: true)
        let redone = try #require(undo.latestUndo)
        #expect(await undo.revert(redone.id, action: redone.action) != nil)
        await check(isParentCompleted: false)
    }

    @Test("A newer change takes the place of what was undone")
    func newerChange() async throws {
        let undo = makeCoordinator()
        let done = try await complete(.buyMilk, with: undo)
        #expect(await undo.revert(done.id, action: done.action) != nil)
        #expect(undo.undone != nil)

        let newer = try await complete(.callPlumber, with: undo)
        #expect(undo.undone == nil)
        #expect(undo.latestUndo == newer)
    }

    @Test("Undoing an older step leaves the newer one on offer")
    func olderStep() async throws {
        let undo = makeCoordinator()
        let older = try await complete(.buyMilk, with: undo)
        let newer = try await complete(.callPlumber, with: undo)

        #expect(await undo.revert(older.id, action: older.action) != nil)
        #expect(undo.latestUndo == newer)
        #expect(undo.undone == nil, "The accessory names one change, the newer one")
    }

    @Test("It times out like a status, and stays while VoiceOver holds statuses")
    func timeout() async throws {
        let undo = makeCoordinator(toastDuration: .milliseconds(30))
        undo.autoDismissesToast = false
        let done = try await complete(.buyMilk, with: undo)
        #expect(await undo.revert(done.id, action: done.action) != nil)
        try await Task.sleep(for: .milliseconds(120))
        #expect(undo.undone != nil)

        undo.autoDismissesToast = true
        #expect(await eventually { undo.undone == nil })
    }

    @Test("A failed undo offers no Redo, and a failed redo ends the offer")
    func failures() async throws {
        let undo = makeCoordinator()
        let done = try await complete(.buyMilk, with: undo)
        await repository.setFailure(.throwingOnce(.offline))
        #expect(await undo.revert(done.id, action: done.action) == nil)
        #expect(undo.undone == nil)
        #expect(undo.failure != nil)

        #expect(await undo.revert(done.id, action: done.action) != nil)
        let undone = try #require(undo.undone)
        await repository.setFailure(.throwingOnce(.offline))
        #expect(await undo.revert(undone.id, action: undone.action, isRedo: true) == nil)
        #expect(undo.undone == nil, "The failure's banner offers Retry")
        #expect(undo.failure != nil)
        #expect(await isCompleted(.buyMilk) == false)
    }

    @Test("Quick Add takes over from it, and leaves a newer Undo alone")
    func dismissal() async throws {
        let undo = makeCoordinator()
        let done = try await complete(.buyMilk, with: undo)
        undo.dismissUndone()
        #expect(undo.latestUndo == done)
        #expect(undo.toast == done)

        #expect(await undo.revert(done.id, action: done.action) != nil)
        undo.dismissUndone()
        #expect(undo.undone == nil)
    }
}
