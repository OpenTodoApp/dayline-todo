import Foundation
import Synchronization
import Testing
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

@Suite("Declining a shared change")
@MainActor
struct DeclinedSharingTests {
    @Test("Cancel leaves the task and previous undo offer alone")
    func cancel() async throws {
        let base = makeRepository()
        let first = try #require(await base.task(T.buyMilk.en))
        let second = try #require(await base.task(T.callPlumber.en))
        let repository = FailingWritesRepository(base: base, error: SharedDisclosureError.declined) {
            $0.taskID == second.id
        }
        let undo = UndoCoordinator(repository: repository)
        #expect(await undo.perform(.delete(first), action: .deleted(title: first.title)))
        let offer = try #require(undo.latestUndo)
        let stored = await undo.perform(.delete(second), action: .deleted(title: second.title))
        #expect(!stored)
        #expect(undo.failure == nil)
        #expect(undo.latestUndo == offer)
        #expect(await base.task(T.callPlumber.en) == second)
    }

    @Test("An undo that was declined can be tried again", arguments: [false, true])
    func retryUndo(group: Bool) async throws {
        let base = makeRepository()
        let first = try #require(await base.task(T.buyMilk.en))
        let second = try #require(await base.task(T.callPlumber.en))
        let declined = Mutex(true)
        let repository = FailingWritesRepository(
            base: base, error: SharedDisclosureError.declined,
            failsUndo: { _ in declined.withLock { $0 } }, fails: { _ in false })
        let undo = UndoCoordinator(repository: repository)
        if group {
            let stored = await undo.perform([.delete(first), .delete(second)], action: .deletedTasks(count: 2))
            #expect(stored)
        } else {
            #expect(await undo.perform(.delete(first), action: .deleted(title: first.title)))
        }
        let offer = try #require(undo.latestUndo)
        await undo.undo()
        #expect(undo.failure == nil)
        #expect(undo.latestUndo == offer)
        declined.withLock { $0 = false }
        await undo.undo()
        #expect(undo.failure == nil)
        #expect(undo.latestUndo == nil)
        #expect(await base.task(T.buyMilk.en) == first)
        #expect(await base.task(T.callPlumber.en) == second)
    }

    @Test("A changed task still raises a failure")
    func conflict() async throws {
        let base = makeRepository()
        let task = try #require(await base.task(T.buyMilk.en))
        let repository = FailingWritesRepository(base: base, error: SharedDisclosureError.changed) { _ in true }
        let undo = UndoCoordinator(repository: repository)
        let stored = await undo.perform(.delete(task), action: .deleted(title: task.title))
        #expect(!stored)
        #expect(undo.failure != nil)
    }
}
