#if os(macOS)
import AppKit
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI
import Synchronization
import Testing
@testable import OpenTodo

/// The Mac's Quick Entry panel when the app sets another repository: two accounts on
/// repositories in memory, and sign-out. Each test has its own controller and panel.
@MainActor
@Suite("Quick Entry account change", .serialized)
struct QuickEntryAccountChangeTests {
    private let first = Account("First")
    private let second = Account("Second")
    private let bridge = QuickAddIntentBridge()
    private let drafts = QuickAddDraftSlot()
    private let controller: QuickEntryController

    init() {
        let drafts = drafts
        controller = QuickEntryController(
            bridge: bridge, draftStore: { drafts.store },
            shortcut: QuickEntryShortcutModel(store: InMemoryQuickEntryShortcutStore(), registrar: NoRegistrar()))
    }

    @Test("The open panel closes; opened again it lists and writes the new account only")
    func switchWithPanelOpen() async throws {
        open(first)
        let old = try await presentForm()
        #expect(await eventually { old.projectOptions.map(\.project.name) == ["First"] })
        old.title = "Draft of the first account"

        open(second)
        expectClosed()

        let model = try await presentForm()
        #expect(model !== old)
        #expect(model.title.isEmpty)
        #expect(await eventually { model.projectOptions.map(\.project.name) == ["Second"] })
        model.title = "Water the herbs"
        #expect(await model.save())
        #expect(await second.inboxTitles() == ["Water the herbs"])
        #expect(await first.inboxTitles().isEmpty)
        controller.close()
    }

    @Test("Each account keeps its own draft")
    func separateDrafts() async throws {
        open(first)
        try await presentForm().title = "First draft"
        open(second)
        #expect(first.draft.draft?.title == "First draft")
        #expect(second.draft.draft == nil)
        try await presentForm().title = "Second draft"
        open(first)
        #expect(second.draft.draft?.title == "Second draft")
        #expect(try await presentForm().title == "First draft")
        controller.close()
    }

    /// The panel is outside the app's scenes, so the form only has the account's repository
    /// when the panel gives it to it: the When picker read the placeholder's week start.
    @Test("The form's When picker reads the account's repository, after a switch the new one")
    func formReadsTheAccount() async throws {
        let (one, two) = (WeekStartReads(first.repository), WeekStartReads(second.repository))
        bridge.follow(one)
        drafts.use(first.draft)
        _ = try await presentForm()
        #expect(await eventually { one.count > 0 })
        #expect(two.count == 0)

        bridge.follow(two)
        drafts.use(second.draft)
        let before = one.count
        _ = try await presentForm()
        #expect(await eventually { two.count > 0 })
        #expect(one.count == before)
        controller.close()
    }

    @Test("Sign-out closes the form and asks to sign in; signing in closes that too")
    func signOut() async throws {
        open(first)
        let old = try await presentForm()
        old.title = "Draft of the first account"

        open(nil)
        expectClosed()
        await controller.present(from: .menu)
        #expect(controller.panel?.isVisible == true)
        #expect(controller.shownContent == .signIn)
        #expect(controller.session == nil)
        #expect(await !old.save())

        open(second)
        expectClosed()
        #expect(try await presentForm().title.isEmpty)
        controller.close()
    }

    @Test("A save that had not started when the account changed is refused", arguments: [true, false])
    func staleSave(signsOut: Bool) async throws {
        open(first)
        let model = try await presentForm()
        model.title = "Too late"
        // Return was pressed; the save starts only once this test suspends.
        let save = Task { await model.save() }
        open(signsOut ? nil : second)
        #expect(await !save.value)
        #expect(await first.inboxTitles().isEmpty)
        #expect(await second.inboxTitles().isEmpty)
        #expect(first.draft.draft?.title == "Too late", "The text stays in its own account")
    }

    @Test("A save running when the account changes is not offered for undo")
    func saveDuringSwitch() async throws {
        let slow = Account("Slow", latency: .milliseconds(50))
        open(slow)
        let model = try await presentForm()
        model.title = "Just in time"
        let save = Task { await model.save() }
        try #require(await eventually { model.isSaving })
        open(second)
        _ = await save.value
        #expect(controller.undoHandoff.pendingCount == 0)
        #expect(await second.inboxTitles().isEmpty)
    }

    @Test("Undo and Redo of the previous account leave the window, and waiting saves are dropped")
    func undoEndsWithTheAccount() async throws {
        open(first)
        let window = UndoManager()
        try await save("Taken by a window")
        takeSaves(into: window)
        try await save("Undone")
        takeSaves(into: window)
        try await save("Still waiting")
        #expect(controller.undoHandoff.pendingCount == 1)
        // The reversal is queued and starts only once this test suspends.
        window.undo()
        #expect(window.canUndo)
        #expect(window.canRedo)

        open(second)
        #expect(!window.canUndo)
        #expect(!window.canRedo)
        #expect(controller.undoHandoff.pendingCount == 0)
        #expect(controller.undoScope == nil)
        for _ in 0..<20 { await Task.yield() }
        #expect(await first.inboxTitles() == ["Still waiting", "Taken by a window", "Undone"])

        // The new account's saves can be undone.
        try await save("Second account")
        takeSaves(into: window)
        #expect(window.canUndo)
        controller.close()
    }

    // MARK: - Destination, retry and Services (issue #59)

    @Test("Two servers with the same IDs: a draft and its project stay with their own")
    func collidingIDs() async throws {
        let (one, two) = (Account("Plans"), Account("Plans"))
        open(one)
        let old = try await presentForm()
        #expect(await eventually { old.projectOptions.map(\.project.name) == ["Plans"] })
        old.title = "Draft of the first server"
        old.projectID = "Plans"

        open(two)
        let model = try await presentForm()
        #expect(model.title.isEmpty && model.projectID == nil)
        model.title = "Water the herbs"
        model.projectID = "Plans"
        #expect(await model.save())
        #expect(await one.repository.allTasks().isEmpty)
        #expect(await two.repository.allTasks().map(\.title) == ["Water the herbs"])

        open(one)
        let back = try await presentForm()
        #expect(back.title == "Draft of the first server" && back.projectID == "Plans")
        controller.close()
    }

    @Test("A task saved while the account changed is not offered again when it is back")
    func savedDuringSwitch() async throws {
        let slow = Account("Slow", latency: .milliseconds(50))
        open(slow)
        let model = try await presentForm()
        model.title = "Just in time"
        let save = Task { await model.save() }
        try #require(await eventually { model.isSaving })
        // The write is on its way before the account changes.
        try await Task.sleep(for: .milliseconds(20))
        open(second)
        _ = await save.value
        let saved = await slow.inboxTitles()

        open(slow)
        let back = try await presentForm()
        await back.waitUntilReady()
        #expect(back.title == (saved.isEmpty ? "Just in time" : ""), "Kept only when it was not stored")
        if !back.title.isEmpty { #expect(await back.save()) }
        #expect(await slow.inboxTitles() == ["Just in time"])
        controller.close()
    }

    @Test("Text from Services during a save is the next task, with its notes, in the open panel")
    func serviceDuringSave() async throws {
        let slow = Account("Slow", latency: .milliseconds(50))
        open(slow)
        let model = try await presentForm()
        model.title = "Buy milk"
        let save = Task { await model.save() }
        try #require(await eventually { model.isSaving })
        await controller.present(from: .service, title: "Jörg anrufen", notes: QuickAddNotes("Wegen Samstag"))
        #expect(await save.value)
        #expect(model.title == "Jörg anrufen" && model.attachedNotes?.text == "Wegen Samstag")
        // The form of the saved task asks to close a moment later.
        try await Task.sleep(for: .milliseconds(100))
        #expect(controller.panel?.isVisible == true && model.attachedNotes != nil)
        #expect(await model.save())
        let tasks = await slow.repository.allTasks()
        #expect(tasks.map(\.title).sorted() == ["Buy milk", "Jörg anrufen"])
        #expect(tasks.first { $0.title == "Buy milk" }?.notes == nil)
        #expect(tasks.first { $0.title == "Jörg anrufen" }?.notes == "Wegen Samstag")
        controller.close()
    }

    @Test("A refused server leaves the form open, says why and gives the title the keyboard back")
    func refusedSwitch() async throws {
        open(first)
        let model = try await presentForm()
        let refusal = AsyncStream.makeStream(of: Void.self)
        controller.switchDestination {
            for await _ in refusal.stream { break }
            return .shown(ServerSwitchProblem.unavailable.message)
        }
        #expect(controller.destination.isChanging, "No typing for the server that is being left")
        #expect(controller.destination.problem == nil)
        refusal.continuation.yield()
        #expect(await eventually { controller.destination.problem == ServerSwitchProblem.unavailable.message })
        #expect(!controller.destination.isChanging)
        #expect(controller.panel?.isVisible == true && controller.session?.model === model)
        #expect(await eventually { controller.panel?.firstResponder is NSTextView })
        controller.close()
        #expect(controller.destination.problem == nil)
    }

    @Test("A workspace that is gone on the new server: its form opens and says so")
    func refusedWorkspace() async throws {
        open(first)
        let old = try await presentForm()
        let gone = Text("This server or workspace is no longer available.", tableName: "Servers")
        controller.switchDestination {
            open(second)
            return .shown(gone)
        }
        #expect(await eventually { controller.destination.problem == gone })
        #expect(controller.panel?.isVisible == true && controller.shownContent == .form)
        let model = try #require(controller.session?.model)
        #expect(model !== old && model.title.isEmpty)
        #expect(await eventually { model.projectOptions.map(\.project.name) == ["Second"] })

        // Another choice made elsewhere meanwhile is left alone.
        controller.close()
        controller.switchDestination { .superseded }
        #expect(await eventually { !controller.destination.isChanging })
        #expect(controller.panel?.isVisible == false && controller.destination.problem == nil)
    }

    // MARK: - Helpers

    /// What `AppAccounts` does when the account's repository changes; `nil` signs out.
    private func open(_ account: Account?) {
        bridge.follow(account?.repository)
        drafts.use(account?.draft ?? InMemoryQuickAddDraftStore())
    }

    private func presentForm() async throws -> QuickAddModel {
        await controller.present(from: .menu)
        #expect(controller.panel?.isVisible == true)
        #expect(controller.shownContent == .form)
        return try #require(controller.session?.model)
    }

    private func save(_ title: String) async throws {
        let model = try await presentForm()
        model.title = title
        #expect(await model.save())
    }

    /// As the active window does (`quickAddHost(_:)`).
    private func takeSaves(into undoManager: UndoManager) {
        for entry in controller.undoHandoff.take() {
            QuickAddUndoTarget(undo: entry.undo, undoManager: undoManager, scope: controller.undoScope)
                .register(entry.saved.id)
        }
    }

    private func expectClosed(sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(controller.panel?.isVisible == false, sourceLocation: sourceLocation)
        #expect(controller.panel?.contentViewController == nil, sourceLocation: sourceLocation)
        #expect(controller.shownContent == nil, sourceLocation: sourceLocation)
        #expect(controller.session == nil, sourceLocation: sourceLocation)
    }

    /// For the projects, which arrive from the repository's stream.
    private func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }
}

/// An account with one project and an empty Inbox.
@MainActor
private struct Account {
    let repository: FixtureRepository
    let draft = InMemoryQuickAddDraftStore()

    init(_ name: String, latency: Duration = .zero) {
        repository = FixtureRepository(projects: [Project(id: ProjectID(name), name: name)], latency: latency)
    }

    func inboxTitles() async -> [String] {
        var lists = repository.inbox().makeAsyncIterator()
        return (await lists.next() ?? []).map(\.title).sorted()
    }
}

/// `base`, counting who asks for the account's week start: of what Quick Entry holds, only
/// the form's When picker does.
private final class WeekStartReads: Repository {
    private let base: FixtureRepository
    private let reads = Mutex(0)

    init(_ base: FixtureRepository) { self.base = base }

    var count: Int { reads.withLock { $0 } }

    func weekStart() -> AsyncStream<WeekStart> {
        reads.withLock { $0 += 1 }
        return base.weekStart()
    }

    func projects() -> AsyncStream<[Project]> { base.projects() }
    func project(_ id: ProjectID) -> AsyncStream<[TaskItem]> { base.project(id) }
    func perform(_ command: Command) async throws -> CommandID { try await base.perform(command) }
    func undo(_ commandID: CommandID) async throws -> CommandID { try await base.undo(commandID) }
    func retryFailed() async { await base.retryFailed() }
    func today() -> AsyncStream<TodayBuckets> { base.today() }
    func upcoming() -> AsyncStream<[UpcomingDay]> { base.upcoming() }
    func openTaskCounts() -> AsyncStream<OpenTaskCounts> { base.openTaskCounts() }
    func inbox() -> AsyncStream<[TaskItem]> { base.inbox() }
    func planned() -> AsyncStream<[TaskItem]> { base.planned() }
    func sections(_ projectID: ProjectID) -> AsyncStream<[ProjectSection]> { base.sections(projectID) }
    func groupedProject(_ id: ProjectID) -> AsyncStream<[SectionGroup]> { base.groupedProject(id) }
    func labels() -> AsyncStream<[TaskLabel]> { base.labels() }
    func labelTasks(_ id: LabelID) -> AsyncStream<[TaskItem]> { base.labelTasks(id) }
    func places() -> AsyncStream<[Place]> { base.places() }
    func reminders(of taskID: TaskID) -> AsyncStream<[Reminder]> { base.reminders(of: taskID) }
    func subtasks(of taskID: TaskID) -> AsyncStream<[TaskItem]> { base.subtasks(of: taskID) }
    func task(_ id: TaskID) -> AsyncStream<TaskItem?> { base.task(id) }
    func keepsOpenSubtasks() -> AsyncStream<Bool> { base.keepsOpenSubtasks() }
    func setKeepsOpenSubtasks(_ keeps: Bool) async throws { await base.setKeepsOpenSubtasks(keeps) }
    func groupsTodayByDayPart() -> AsyncStream<Bool> { base.groupsTodayByDayPart() }
    func offersTimeSectors() -> AsyncStream<Bool> { base.offersTimeSectors() }
    func completed(_ scope: CompletedScope, limit: Int) -> AsyncStream<CompletedPage> {
        base.completed(scope, limit: limit)
    }
    func search(_ text: String) -> AsyncStream<[TaskItem]> { base.search(text) }
    func status() -> AsyncStream<RepositoryStatus> { base.status() }
    func completedToday() -> AsyncStream<[TaskItem]> { base.completedToday() }
    func commandSyncState(_ id: CommandID) -> AsyncStream<CommandSyncState> { base.commandSyncState(id) }
    func commandSyncStateSnapshot(_ id: CommandID) async throws -> CommandSyncState {
        await base.commandSyncStateSnapshot(id)
    }
}

@MainActor
final class NoRegistrar: GlobalShortcutRegistrar {
    func register(_ shortcut: GlobalShortcut) -> Bool { true }
    func unregister() {}
}
#endif
