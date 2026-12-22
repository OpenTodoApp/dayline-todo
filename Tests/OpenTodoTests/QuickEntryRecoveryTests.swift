#if os(macOS)
import Foundation
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodo

/// The Mac's Quick Entry panel when the app starts again after it ended in the middle of a save
/// (issue #59): the task is stored, and its draft is still on disk. Each test has its own
/// controller and panel. Invented data only.
///
/// MacQuickEntryRecoveryUITests end the running app; QuickAddDestinationRetryTests cover the
/// model on its own.
@MainActor
@Suite("Quick Entry after an interrupted save", .serialized)
struct QuickEntryRecoveryTests {
    /// What the user does with the stored task before the panel is opened.
    enum Change: CaseIterable {
        case renamed
        case moved
        case deleted
    }

    private let bridge = QuickAddIntentBridge()
    private let drafts = QuickAddDraftSlot()
    private let draft = InMemoryQuickAddDraftStore()
    private let repository = FixtureRepository(projects: [Project(id: "errands", name: "Errands")])
    private let controller: QuickEntryController

    init() {
        let drafts = drafts
        controller = QuickEntryController(
            bridge: bridge, draftStore: { drafts.store },
            shortcut: QuickEntryShortcutModel(store: InMemoryQuickEntryShortcutStore(), registrar: NoRegistrar()))
    }

    /// The panel used to ask about the draft only when it opened. The task was another one by
    /// then, so its old text was offered as an unsaved task.
    @Test("A stored task changed before the panel opens is not offered again", arguments: Change.allCases)
    func changedBeforeOpening(change: Change) async throws {
        defer { controller.close() }
        let interrupted = try await interruptSave(of: "Buy milk")
        start()
        #expect(await eventually { draft.draft == nil }, "The stored task's draft is dropped")
        #expect(controller.panel == nil, "Without showing the panel")

        try await make(change, to: interrupted.taskID)
        let model = try await presentForm()
        await model.waitUntilReady()
        #expect(model.title.isEmpty && !model.isEdited)

        model.title = "Collect the parcel"
        #expect(await model.save())
        let titles = await repository.allTasks().map(\.title).sorted()
        switch change {
        case .renamed: #expect(titles == ["Buy oat milk", "Collect the parcel"])
        case .moved: #expect(titles == ["Buy milk", "Collect the parcel"])
        case .deleted: #expect(titles == ["Collect the parcel"], "A deleted task stays deleted")
        }
    }

    @Test("Text that was never stored waits for the panel")
    func unsavedText() async throws {
        defer { controller.close() }
        let unsaved = QuickAddDraft(context: .inbox, title: "Half a thought", projectID: "errands")
        draft.save(unsaved)
        start()
        #expect(await eventually { controller.session != nil })
        await controller.session?.model.waitUntilReady()
        #expect(draft.draft?.title == "Half a thought" && draft.draft?.projectID == "errands")
        #expect(controller.panel == nil, "Nothing opens by itself")

        let model = try await presentForm()
        #expect(model.title == "Half a thought" && model.projectID == "errands")
        #expect(await repository.allTasks().isEmpty)
    }

    @Test("A title shortened during the save goes to another project after the restart, once")
    func shortenedThenMoved() async throws {
        defer { controller.close() }
        // Offline, the queue keeps every change, so a second write of a task would show.
        await repository.setOffline(true)
        var left = try await interruptSave(of: "Call the plumber about the leak")
        let stored = left.taskID
        left.title = "Call the plumber"
        draft.save(left)
        start()

        let model = try await presentForm()
        await model.waitUntilReady()
        #expect(model.title == "Call the plumber" && model.projectID == nil)
        model.projectID = "errands"
        #expect(await model.save())

        let tasks = await repository.allTasks()
        #expect(tasks.count == 2)
        let original = try #require(tasks.first { $0.id == stored })
        #expect(original.title == "Call the plumber about the leak" && original.projectID == nil)
        let added = try #require(tasks.first { $0.id != stored })
        #expect(added.title == "Call the plumber" && added.projectID == "errands")
        #expect(await repository.pendingCommands().count == 2, "One change for each task")
        #expect(draft.draft == nil)
    }

    @Test("A project chosen during the save is still chosen after the restart")
    func movedDuringSave() async throws {
        defer { controller.close() }
        var left = try await interruptSave(of: "Buy stamps")
        left.projectID = "errands"
        draft.save(left)
        start()

        let model = try await presentForm()
        await model.waitUntilReady()
        #expect(model.title == "Buy stamps" && model.projectID == "errands")
        #expect(await model.save())
        let tasks = await repository.allTasks()
        #expect(tasks.map(\.title) == ["Buy stamps", "Buy stamps"])
        #expect(Set(tasks.map(\.projectID)) == [nil, "errands"], "The stored task stays in the Inbox")
    }

    @Test("A locked account's draft is not read (issue #81)")
    func lockedAccount() async throws {
        let interrupted = try await interruptSave(of: "Buy milk")
        // The default .fixtures owner always allows disclosure, even with a locked policy.
        let owner = RouteOwner.account(.init(rawValue: "home"))
        bridge.applyPrivacy(.locked("home"))
        bridge.follow(repository, owner: owner)
        drafts.use(draft)
        let target = try #require(bridge.intentTarget)
        try #require(!QuickEntryController.showsForm(for: target, in: bridge))
        // The check runs in a task of its own.
        for _ in 0..<20 { await Task.yield() }
        #expect(controller.session == nil)
        #expect(draft.draft == interrupted)

        // The same store is checked once the session permits it.
        bridge.applyPrivacy(.unencrypted("home"))
        bridge.follow(repository, owner: owner)
        #expect(await eventually { draft.draft == nil })
    }

    // MARK: - Helpers

    /// What an app that ended in the middle of a save leaves: the stored task and its draft.
    private func interruptSave(of title: String) async throws -> QuickAddDraft {
        let saving = QuickAddDraft(context: .inbox, title: title)
        try await repository.perform(.create(id: saving.commandID, task: saving.task(createdAt: Date())))
        draft.save(saving)
        return saving
    }

    /// What `AppAccounts` does at launch.
    private func start() {
        bridge.follow(repository)
        drafts.use(draft)
    }

    private func make(_ change: Change, to id: TaskID) async throws {
        let task = try #require(await repository.task(id))
        switch change {
        case .renamed:
            let title = FieldChange(old: task.title, new: "Buy oat milk")
            try await repository.perform(.update(id: .generate(), taskID: id, changes: TaskChanges(title: title)))
        case .moved:
            let errands = TaskPlacement(projectID: "errands")
            try await repository.perform(.move(id: .generate(), taskID: id, from: task.placement, to: errands))
        case .deleted:
            try await repository.perform(.delete(id: .generate(), task: task))
        }
    }

    private func presentForm() async throws -> QuickAddModel {
        await controller.present(from: .menu)
        #expect(controller.shownContent == .form)
        return try #require(controller.session?.model)
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }
}
#endif
