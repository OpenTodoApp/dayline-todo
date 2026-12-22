import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoRepository

/// Quick Add on the live repository across a relaunch (issue #59): the app ended after a task
/// was stored, offline or already sent, and before its draft was removed.
@Suite("Quick Add on the live repository after a relaunch", .timeLimit(.minutes(2)))
@MainActor
struct LiveQuickAddRelaunchTests {
    /// Where the first save got before the app ended.
    enum Sent: CaseIterable, Sendable { case waitingOffline, confirmed }

    private func relaunched(_ h: Harness) -> LiveRepository {
        LiveRepository(
            store: h.store, client: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }), dayChanges: .never)
    }

    private func makeModel(_ repository: LiveRepository, draft: QuickAddDraft?) -> QuickAddModel {
        QuickAddModel(
            repository: repository,
            projects: ProjectsModel(repository: repository, status: StatusModel(repository: repository)),
            store: InMemoryQuickAddDraftStore(draft: draft), calendar: Fixtures.referenceCalendar,
            now: { Fixtures.referenceDate })
    }

    /// Saves "Buy milk" through Quick Add and returns the draft it was saved from.
    private func saveFirst(_ h: Harness, _ sent: Sent) async throws -> QuickAddDraft {
        h.server.update { $0.network = .offline }
        let model = makeModel(h.repository, draft: nil)
        model.present(in: .inbox)
        model.title = "Buy milk"
        let draft = model.draft
        #expect(await model.save())
        if sent == .confirmed {
            h.server.update { $0.network = .up }
            await h.repository.flush()
            #expect(try await h.outbox().isEmpty)
        }
        return draft
    }

    private func titles(_ h: Harness, _ ids: [TaskID]) async throws -> [String?] {
        var titles: [String?] = []
        for id in ids { titles.append(try await h.task(id)?.title) }
        return titles
    }

    @Test("Text added to the stored draft is saved as well", arguments: StoreKind.allCases, Sent.allCases)
    func editedDraft(kind: StoreKind, sent: Sent) async throws {
        let h = try await Harness(kind)
        let draft = try await saveFirst(h, sent)
        let model = makeModel(relaunched(h), draft: draft)
        model.title = "Buy milk and bread"
        #expect(await model.save())
        let added = try #require(model.lastSaved?.task.id)
        #expect(added != draft.taskID)
        #expect(try await titles(h, [draft.taskID, added]) == ["Buy milk", "Buy milk and bread"])
    }

    @Test("The stored draft itself is neither offered nor written again", arguments: StoreKind.allCases, Sent.allCases)
    func sameDraft(kind: StoreKind, sent: Sent) async throws {
        let h = try await Harness(kind)
        let draft = try await saveFirst(h, sent)
        let before = try await h.outbox().count

        let pressed = makeModel(relaunched(h), draft: draft)
        #expect(await pressed.save(), "Add is faster than the check")
        #expect(pressed.failure == nil && pressed.title.isEmpty)

        let opened = makeModel(relaunched(h), draft: draft)
        opened.present(in: .inbox)
        #expect(await opened.settled())
        #expect(opened.title.isEmpty && opened.isPresented)
        #expect(try await h.outbox().count == before)
        #expect(try await titles(h, [draft.taskID]) == ["Buy milk"])
    }

    @Test("A task deleted since is not brought back by its draft", arguments: StoreKind.allCases)
    func deletedSince(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let draft = try await saveFirst(h, .confirmed)
        let task = try #require(try await h.task(draft.taskID))
        try await h.repository.perform(.delete(id: .generate(), task: task))

        let model = makeModel(relaunched(h), draft: draft)
        model.title = "Buy milk and bread"
        #expect(await model.save())
        let added = try #require(model.lastSaved?.task.id)
        #expect(added != draft.taskID)
        #expect(try await h.task(draft.taskID)?.isDeleted != false)
        #expect(try await titles(h, [added]) == ["Buy milk and bread"])
    }
}

extension QuickAddModel {
    /// Waits for the check of the stored draft.
    fileprivate func settled() async -> Bool {
        await waitUntilReady()
        return !isSaving
    }
}
