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
    @Test("A paused transfer cannot be solved by retrying the move")
    func transferPaused() {
        let reason = WriteFailure.Reason(SharedDisclosureError.transferPaused)
        #expect(reason == .transferPaused)
        #expect(!reason.isRetryable)
    }

    @Test("An unmerged note needs attention before moving its task")
    func unmergedNote() {
        let reason = WriteFailure.Reason(SharedDisclosureError.unmergedNote)
        #expect(reason == .unmergedNote)
        #expect(!reason.isRetryable)
    }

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

    @Test("Declining a section change offers no undo, says nothing went wrong and keeps a refused name")
    func declinedSection() async throws {
        let project = Project(id: "p", name: "Renovation")
        let section = ProjectSection(id: "s", name: "Kitchen", projectID: "p")
        let base = FixtureRepository(
            projects: [project], sections: [section], now: { Fixtures.referenceDate })
        let declined = Mutex(true)
        let repository = FailingWritesRepository(
            base: base, error: SharedDisclosureError.declined,
            failsStructure: { _ in declined.withLock { $0 } }, fails: { _ in false })
        let lists = TaskLists(repository: repository, now: { Fixtures.referenceDate })

        #expect(await lists.structure.createSection(in: "p", name: "Cellar") == .declined)
        #expect(await lists.structure.renameSection(section, to: "Scullery") == .declined)
        #expect(await lists.structure.deleteSection(section) == .declined)
        #expect(await base.sectionsSnapshot("p") == [section])
        #expect(lists.undo.toast == nil && lists.undo.latestUndo == nil && lists.undo.failure == nil)

        // The name the server refused stays until it is really entered again.
        let refused = RefusedStructureChange(
            id: "c", kind: .section, entityID: "s", currentName: "Kitchen", projectID: "p", reason: "invalid",
            name: "Pantry")
        await base.simulateRefusal(refused)
        #expect(await lists.structure.correct(refused, name: "Pantry") == .declined)
        #expect(await current(base.refusedStructureChanges()) == [refused])
        declined.withLock { $0 = false }
        #expect(await lists.structure.correct(refused, name: "Pantry") == nil)
        #expect(await current(base.refusedStructureChanges()) == [])
        #expect(await base.sectionsSnapshot("p").map(\.name) == ["Pantry"])
    }

    @Test("Declining a change of the project itself offers no undo, says nothing went wrong and keeps a refused one")
    func declinedProject() async throws {
        let project = Project(id: "p", name: "Renovation", position: 1, color: "#ef4444")
        let archived = Project(id: "q", name: "Attic", position: 2, isArchived: true)
        let last = Project(id: "r", name: "Garden", position: 3)
        let base = FixtureRepository(projects: [project, archived, last], now: { Fixtures.referenceDate })
        let before = await base.projectsSnapshot()
        let declined = Mutex(true)
        let repository = FailingWritesRepository(
            base: base, error: SharedDisclosureError.declined,
            failsStructure: { _ in declined.withLock { $0 } }, fails: { _ in false })
        let lists = TaskLists(repository: repository, now: { Fixtures.referenceDate })

        #expect(await lists.structure.editProject(project, name: "Conversion", color: "#3b82f6") == .declined)
        #expect(await lists.structure.moveProject(project, .down) == .declined)
        #expect(await lists.structure.archiveProject(project) == .declined)
        #expect(await lists.structure.restoreProject(archived) == .declined)
        #expect(await base.projectsSnapshot() == before)
        #expect(lists.undo.toast == nil && lists.undo.latestUndo == nil && lists.undo.failure == nil)

        // What the server refused stays until it is really entered again.
        let refused = RefusedStructureChange(
            id: "c", kind: .project, entityID: "p", currentName: "Renovation", projectID: "p", reason: "invalid",
            name: "Extension", color: "#22c55e")
        await base.simulateRefusal(refused)
        #expect(await lists.structure.correct(refused, name: "Extension") == .declined)
        #expect(await current(base.refusedStructureChanges()) == [refused])
        #expect(await base.projectsSnapshot() == before)
        declined.withLock { $0 = false }
        #expect(await lists.structure.correct(refused, name: "Extension") == nil)
        #expect(await current(base.refusedStructureChanges()) == [])
        let stored = try #require(await base.projectsSnapshot().first { $0.id == "p" })
        #expect(stored.name == "Extension" && stored.color == "#22c55e")
    }

    @Test("A section that changed meanwhile and one that was declined are told apart")
    func sectionFailures() {
        #expect(StructureFailure(SharedDisclosureError.changed) == .changed)
        #expect(StructureFailure(SharedDisclosureError.inverseUnsupported) == .changed)
        #expect(StructureFailure(SharedDisclosureError.declined) == .declined)
        #expect(StructureFailure(CancellationError()) == .declined)
        #expect(StructureFailure(AppError.offline) == .notSaved)
    }

    @Test("Archiving more than this app can is told apart from a missing role, and offers no undo")
    func unsupportedProject() async throws {
        let project = Project(id: "p", name: "Renovation", position: 1)
        let base = FixtureRepository(
            projects: [project, Project(id: "q", name: "Attic", position: 2, parentID: "p")],
            now: { Fixtures.referenceDate })
        let before = await base.projectsSnapshot()
        let reasons: [(StructureError, StructureFailure)] = [
            (.unsupported, .unsupported), (.notAllowed, .notAllowed),
        ]
        for (error, failure) in reasons {
            let repository = FailingWritesRepository(
                base: base, error: error, failsStructure: { _ in true }, fails: { _ in false })
            let lists = TaskLists(repository: repository, now: { Fixtures.referenceDate })
            #expect(await lists.structure.archiveProject(project) == failure)
            #expect(lists.undo.toast == nil && lists.undo.latestUndo == nil && lists.undo.failure == nil)
        }
        #expect(await base.projectsSnapshot() == before)
    }

    /// The value `stream` starts with.
    private func current<Value: Sendable>(_ stream: AsyncStream<Value>) async -> Value? {
        for await value in stream { return value }
        return nil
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
