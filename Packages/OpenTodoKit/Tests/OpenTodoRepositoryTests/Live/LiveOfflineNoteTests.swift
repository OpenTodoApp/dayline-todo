import OpenTodoAPI
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoRepository
import Testing

@Suite("A web document supersedes an offline edit in the task detail")
@MainActor
struct LiveOfflineNoteTests {
    @Test("Discard reaches both windows, leaves newer typing intact and never uploads", arguments: StoreKind.allCases)
    func discard(_ kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let task = TaskItem(id: "note", title: "Garden", notes: "Basil", createdAt: Fixtures.referenceDate)
        h.server.seed(task)
        await h.repository.refresh()
        let original = try #require(try await h.task(task.id))
        var edited = original
        edited.notes = "Basil and mint"
        try await h.repository.perform(try #require(Command.update(original, to: edited)))
        let op = try #require(try await h.outbox().first { $0.field == "description" })
        let first = TaskLists(repository: h.repository).detailModel(task.id)
        let second = TaskLists(repository: h.repository).detailModel(task.id)
        let one = Task { await first.run() }
        let two = Task { await second.run() }
        defer {
            one.cancel()
            two.cancel()
        }
        try #require(await reached { first.task?.notes == edited.notes && second.task?.notes == edited.notes })
        first.notesDraft = "Basil, mint and sage"
        h.server.write(task.id, "description", .string("Basil"), ts: op.ts + 1)
        h.server.write(task.id, "notes_doc", .string("ydoc:v1:AQID"), ts: op.ts + 1)
        await h.repository.refresh()
        try #require(
            await reached { first.offlineNote?.text == edited.notes && second.offlineNote == first.offlineNote })
        let saved = try #require(second.offlineNote)
        #expect(first.unsavedNoteDraft == "Basil, mint and sage")
        #expect(second.unsavedNoteDraft == nil)
        #expect(first.task?.notes == task.notes)
        #expect(first.task?.canEditNotes == false)
        let sent = h.server.sentOps.count
        await second.discardOfflineNote(saved)
        try #require(await reached { first.offlineNote == nil && second.offlineNote == nil })
        #expect(first.unsavedNoteDraft == "Basil, mint and sage")
        #expect(!second.discardOfflineNoteFailed)
        #expect(try await h.outbox().isEmpty)
        await h.repository.refresh()
        #expect(h.server.sentOps.count == sent)
        #expect(try await h.task(task.id)?.notes == task.notes)
    }

    private func reached(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(15)
        while !condition(), ContinuousClock.now < deadline {
            if Task.isCancelled { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}
