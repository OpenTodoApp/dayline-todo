import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

/// The Mac's Quick Entry panel hands its saves to a window's undo stack (issue #106).
@Suite("Quick Add undo handoff")
@MainActor
struct QuickAddUndoHandoffTests {
    let repository = makeRepository()
    let store = InMemoryQuickAddDraftStore()

    /// A Quick Add model like the panel's: its own model on the account's repository.
    private func makeModel() -> (QuickAddModel, TaskLists, Task<Void, Never>) {
        let (lists, run) = makeLists(repository)
        let model = QuickAddModel(
            repository: repository, projects: lists.projects, store: store,
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        return (model, lists, run)
    }

    private func save(_ title: String, with model: QuickAddModel) async -> QuickAddSavedTask? {
        model.present(in: .inbox)
        model.title = title
        guard await model.save() else { return nil }
        return model.lastSaved
    }

    // MARK: - onSave

    @Test("onSave gets every saved task once, and nothing for a blank or failed save")
    func onSaveReportsSaves() async {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        let recorder = SaveRecorder()
        model.onSave = { recorder.saves.append($0) }

        model.present(in: .inbox)
        model.title = "   "
        #expect(await !model.save())
        #expect(recorder.saves.isEmpty)

        await repository.setFailure(.throwingOnce(.offline))
        model.title = "Buy milk"
        #expect(await !model.save())
        #expect(recorder.saves.isEmpty)

        #expect(await model.save())
        let saved = model.lastSaved
        #expect(saved != nil)
        #expect(recorder.saves == [saved].compactMap { $0 })
    }

    // MARK: - Handoff

    @Test("Saves wait for a window, oldest first, and only one window takes them")
    func takeOnce() async {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        let handoff = QuickAddUndoHandoff()
        handoff.collectSaves(of: model)
        #expect(handoff.pendingCount == 0)
        #expect(handoff.take().isEmpty)

        let milk = await save("Buy milk", with: model)
        #expect(handoff.pendingCount == 1)
        let bread = await save("Buy bread", with: model)
        #expect(handoff.pendingCount == 2)

        let taken = handoff.take()
        #expect(taken.map(\.saved) == [milk, bread].compactMap { $0 })
        #expect(handoff.pendingCount == 0)
        #expect(handoff.take().isEmpty, "A second window gets nothing")

        let eggs = await save("Buy eggs", with: model)
        #expect(handoff.pendingCount == 1)
        #expect(handoff.take().map(\.saved) == [eggs].compactMap { $0 })
    }

    @Test("Undo of a handed-off save removes the task; undoing the undo brings it back")
    func undoAndRedo() async {
        let (model, lists, run) = makeModel()
        defer { run.cancel() }
        let handoff = QuickAddUndoHandoff()
        handoff.collectSaves(of: model)
        let saved = await save("Buy milk", with: model)
        let entry = handoff.take().first
        #expect(entry?.saved == saved)
        guard let entry, let saved else { return }
        #expect(await eventually { lists.inbox.tasks.contains { $0.id == saved.task.id } })

        // Edit › Undo Add Task in the window.
        let inverse = await entry.undo(saved.id)
        #expect(inverse != nil)
        #expect(await repository.task(saved.task.id)?.isDeleted ?? true)
        #expect(await eventually { !lists.inbox.tasks.contains { $0.id == saved.task.id } })

        // Edit › Redo Add Task: undo the inverse.
        guard let inverse else { return }
        #expect(await entry.undo(inverse) != nil)
        #expect(await eventually { lists.inbox.tasks.contains { $0.id == saved.task.id } })
    }

    @Test("A failed undo of a handed-off save keeps the task")
    func failedUndo() async {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        let handoff = QuickAddUndoHandoff()
        handoff.collectSaves(of: model)
        let saved = await save("Buy milk", with: model)
        guard let entry = handoff.take().first, let saved else {
            Issue.record("Nothing was handed off")
            return
        }
        await repository.setFailure(.throwingOnce(.offline))
        #expect(await entry.undo(saved.id) == nil)
        #expect(model.undoFailure == .error(.offline))
        #expect(await repository.task(saved.task.id)?.isDeleted == false)
    }

    // MARK: - Failures keep what the user has (plan U2)

    /// A long German title, as at AX5 on iPhone.
    private static let longGermanTitle =
        "Urlaubsfotos für Oma ausdrucken, rahmen und zum Geburtstag am Wochenende mitbringen"

    /// `onSave` is where the iPhone shell announces a save and offers its Undo.
    @Test("A failed save keeps the long draft and offers no Undo; the retry offers it once")
    func failedSaveKeepsTheDraft() async {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        let recorder = SaveRecorder()
        model.onSave = { recorder.saves.append($0) }

        model.present(in: .inbox)
        model.title = Self.longGermanTitle
        await repository.setFailure(.throwingOnce(.offline))
        #expect(await !model.save())
        #expect(model.title == Self.longGermanTitle, "The draft stays, every word of it")
        #expect(model.isPresented, "The draft stays in sight")
        #expect(model.failure == .error(.offline))
        #expect(model.lastSaved == nil, "No confirmation, no Undo")
        #expect(recorder.saves.isEmpty, "Nothing is announced as added")

        #expect(await model.save())
        #expect(model.lastSaved?.task.title == Self.longGermanTitle)
        #expect(recorder.saves == [model.lastSaved].compactMap { $0 }, "The save is announced, and offered, once")
    }

    @Test("A failed undo keeps the save and its Undo; undoing again removes the task")
    func failedUndoKeepsUndo() async {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        let recorder = SaveRecorder()
        model.onSave = { recorder.saves.append($0) }
        guard let saved = await save(Self.longGermanTitle, with: model) else {
            Issue.record("The task was not saved")
            return
        }

        await repository.setFailure(.throwingOnce(.offline))
        #expect(await !model.undoLastSave())
        #expect(model.undoFailure == .error(.offline), "The confirmation says Couldn't undo")
        #expect(model.lastSaved == saved, "Undo stays for another try")
        #expect(await repository.task(saved.task.id)?.isDeleted == false)

        #expect(await model.undoLastSave())
        #expect(model.undoFailure == nil)
        #expect(model.lastSaved == nil)
        #expect(await repository.task(saved.task.id)?.isDeleted ?? true)
        #expect(recorder.saves == [saved], "Undoing announces no new save")
    }

    // MARK: - What the undo took back (issue #135)

    @Test("An undone save is offered for redo, and a redone one for undo again")
    func undoneSaveIsOfferedForRedo() async throws {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        let saved = try #require(await save("Buy milk", with: model))
        #expect(model.lastUndone == nil)

        #expect(await model.undoLastSave())
        let undone = try #require(model.lastUndone)
        #expect(undone.task == saved.task)
        #expect(undone.id != saved.id, "It carries the inverse, whose undo is the redo")

        let redone = try #require(await model.undo(undone.id))
        #expect(model.lastUndone == nil, "Redo is not offered twice")
        #expect(await repository.task(saved.task.id)?.isDeleted == false)
        model.confirmRedo(of: QuickAddSavedTask(id: redone, task: saved.task))
        #expect(model.lastSaved?.id == redone)

        #expect(await model.undoLastSave())
        #expect(await repository.task(saved.task.id)?.isDeleted ?? true)
        #expect(model.lastUndone?.task == saved.task)
    }

    @Test("A newer save, a dismissal and the end of the account take the Redo away")
    func redoOfferEnds() async throws {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        func undoneSave() async throws {
            _ = try #require(await save("Buy milk", with: model))
            #expect(await model.undoLastSave())
            #expect(model.lastUndone != nil)
        }
        try await undoneSave()
        let bread = await save("Buy bread", with: model)
        #expect(model.lastUndone == nil)
        #expect(model.lastSaved == bread)

        try await undoneSave()
        model.dismissUndone()
        #expect(model.lastUndone == nil)

        try await undoneSave()
        model.dismissConfirmation()
        #expect(model.lastUndone == nil)

        try await undoneSave()
        let undone = try #require(model.lastUndone)
        model.invalidate()
        #expect(model.lastUndone == nil, "Its title belongs to the account that was open")
        model.confirmRedo(of: undone)
        #expect(model.lastSaved == nil)
    }

    @Test("A failed redo says so and keeps the Redo for another try")
    func failedRedo() async throws {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        let saved = try #require(await save("Buy milk", with: model))
        #expect(await model.undoLastSave())
        let undone = try #require(model.lastUndone)

        await repository.setFailure(.throwingOnce(.offline))
        #expect(await model.undo(undone.id) == nil)
        #expect(model.undoFailure == .error(.offline))
        #expect(model.lastUndone == undone)

        #expect(await model.undo(undone.id) != nil)
        #expect(model.undoFailure == nil)
        #expect(await repository.task(saved.task.id)?.isDeleted == false)
    }

    @Test("Discarded saves are not offered for undo, and the tasks stay")
    func discardPending() async {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        let handoff = QuickAddUndoHandoff()
        handoff.collectSaves(of: model)
        let saved = await save("Buy milk", with: model)
        #expect(handoff.pendingCount == 1)

        handoff.discardPending()
        #expect(handoff.pendingCount == 0)
        #expect(handoff.take().isEmpty)
        if let saved {
            #expect(await repository.task(saved.task.id)?.isDeleted == false)
        }
    }

    @Test("Each model's saves are undone through that model")
    func savesOfSeveralModels() async {
        let (first, _, firstRun) = makeModel()
        let (second, _, secondRun) = makeModel()
        defer {
            firstRun.cancel()
            secondRun.cancel()
        }
        let handoff = QuickAddUndoHandoff()
        handoff.collectSaves(of: first)
        handoff.collectSaves(of: second)
        let milk = await save("Buy milk", with: first)
        let bread = await save("Buy bread", with: second)
        let taken = handoff.take()
        #expect(taken.map(\.saved) == [milk, bread].compactMap { $0 })
        guard taken.count == 2, let milk, let bread else { return }

        #expect(await taken[1].undo(bread.id) != nil)
        #expect(second.lastSaved == nil, "The model that saved it knows it was undone")
        #expect(first.lastSaved == milk)
        #expect(await repository.task(bread.task.id)?.isDeleted ?? true)
        #expect(await repository.task(milk.task.id)?.isDeleted == false)
    }
}

@MainActor
private final class SaveRecorder {
    var saves: [QuickAddSavedTask] = []
}
