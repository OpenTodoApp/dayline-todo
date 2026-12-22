#if os(macOS)
import AppKit
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodo

/// Quick Entry opened by Services › New Task in Dayline (audit F-20): the sent text's notes
/// go with the task, never into the draft, and not past closing the panel or the account.
/// Each test has its own controller and panel. Invented data only.
@MainActor
@Suite("Quick Entry with text from Services", .serialized)
struct QuickEntryServiceTextTests {
    private let bridge = QuickAddIntentBridge()
    private let repository = FixtureRepository(projects: [], tasks: [])
    private let draft = InMemoryQuickAddDraftStore()
    private let controller: QuickEntryController

    private static let sent = "about the offer\n\n- price\n- date"

    init() {
        let draft = draft
        controller = QuickEntryController(
            bridge: bridge, draftStore: { draft },
            shortcut: QuickEntryShortcutModel(store: InMemoryQuickEntryShortcutStore(), registrar: NoRegistrar()))
        bridge.follow(repository)
    }

    @Test("The text's notes are attached, kept out of the draft and saved with the task")
    func savedWithTheTask() async throws {
        defer { controller.close() }
        let model = try await openFromServices(title: "Call Anna", notes: Self.sent)
        #expect(model.title == "Call Anna")
        #expect(model.attachedNotes == QuickAddNotes(Self.sent))
        controller.session?.flushDraft()
        #expect(draft.draft?.title == "Call Anna")
        let stored = try JSONEncoder().encode(try #require(draft.draft))
        #expect(String(decoding: stored, as: UTF8.self).contains("about the offer") == false)

        #expect(await model.save())
        let task = try #require(model.lastSaved?.task)
        #expect(await repository.task(task.id)?.notes == Self.sent)
        #expect(model.attachedNotes == nil)
    }

    @Test("Closing Quick Entry drops the notes; the title stays as a draft")
    func closingDropsThem() async throws {
        defer { controller.close() }
        let model = try await openFromServices(title: "Call Anna", notes: Self.sent)
        controller.close()
        #expect(model.attachedNotes == nil)

        await controller.present(from: .menu)
        #expect(controller.session?.model === model)
        #expect(model.title == "Call Anna")
        #expect(model.attachedNotes == nil)
        #expect(await model.save())
        #expect(model.lastSaved?.task.notes == nil)
    }

    @Test("Text sent again adds to the title and to the notes")
    func sentAgain() async throws {
        defer { controller.close() }
        _ = try await openFromServices(title: "Call Anna", notes: "about the offer")
        let model = try await openFromServices(title: "Book a table", notes: "for four\non Friday")
        #expect(model.title == "Call Anna Book a table")
        #expect(model.attachedNotes?.text == "about the offer\n\nfor four\non Friday")
    }

    /// Its task is stored, as when the app ended or the account changed before the draft was
    /// removed (issue #59). The panel finds it only when it opens again.
    @Test("Text sent over a draft that was saved already is a task of its own")
    func overStoredDraft() async throws {
        defer { controller.close() }
        _ = try await presentForm()
        controller.close()
        let stored = QuickAddDraft(context: .inbox, title: "Buy milk")
        try await repository.perform(.create(id: stored.commandID, task: stored.task(createdAt: Date())))
        draft.save(stored)

        let model = try await openFromServices(title: "Call Anna", notes: Self.sent)
        #expect(model.title == "Call Anna")
        #expect(model.attachedNotes == QuickAddNotes(Self.sent))
        #expect(await model.save())
        #expect(await repository.allTasks().map(\.title).sorted() == ["Buy milk", "Call Anna"])
        #expect(draft.draft == nil)
    }

    @Test("Another account drops the notes with the session; signed out nothing takes them")
    func accountChange() async throws {
        defer { controller.close() }
        let old = try await openFromServices(title: "Call Anna", notes: Self.sent)
        let other = FixtureRepository(projects: [], tasks: [])
        bridge.follow(other)
        #expect(old.attachedNotes == nil)
        #expect(controller.session == nil)

        let model = try await presentForm()
        #expect(model !== old)
        #expect(model.attachedNotes == nil)
        controller.close()

        bridge.follow(nil)
        await controller.present(from: .service, title: "Call Anna", notes: QuickAddNotes(Self.sent))
        #expect(controller.shownContent == .signIn)
        #expect(controller.session == nil)
    }

    // MARK: - Helpers

    /// As ``MacServiceProvider`` opens it.
    private func openFromServices(title: String, notes: String) async throws -> QuickAddModel {
        await controller.present(from: .service, title: title, notes: QuickAddNotes(notes))
        #expect(controller.panel?.isVisible == true)
        #expect(controller.shownContent == .form)
        return try #require(controller.session?.model)
    }

    private func presentForm() async throws -> QuickAddModel {
        await controller.present(from: .menu)
        #expect(controller.shownContent == .form)
        return try #require(controller.session?.model)
    }
}
#endif
