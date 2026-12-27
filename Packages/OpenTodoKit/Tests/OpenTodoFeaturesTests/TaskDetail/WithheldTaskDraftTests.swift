import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// Text typed into a task whose project is kept aside, because a restored server doesn't confirm
/// that it is still the account's own (issue #81). What was already on the device stays there for
/// that project, unseen, and never reaches another project's task with the same ID. A "launch" is
/// a new store on the same file with new models on the same repository. Invented data only.
@Suite("Drafts of a project that is kept aside after a restore (issue #81)")
@MainActor
struct WithheldTaskDraftTests {
    nonisolated static let now = Fixtures.referenceDate
    nonisolated static let own = TaskItem(id: "a", title: "Plan the garden", notes: "Tomatoes", createdAt: now)
    /// A task of another project with the same ID, and even the same values.
    nonisolated static let twin = own
    nonisolated static let theirs = TaskItem(id: "a", title: "Order paint", notes: "Primer first", createdAt: now)
    nonisolated static let aside: Set<String> = ["withheld_project.first"]

    private let file = FileManager.default.temporaryDirectory
        .appendingPathComponent("withheld-edits-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent("TaskEdits/drafts.json")

    init() async { await rushIsOver() }

    private func cleanUp() {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent().deletingLastPathComponent())
    }

    private func makeRepository() -> FixtureRepository {
        FixtureRepository(
            projects: [], tasks: [Self.own, TaskItem(id: "b", title: "Order seeds", createdAt: Self.now, position: 2)],
            calendar: Fixtures.referenceCalendar, now: { Self.now })
    }

    /// One launch of the app with the detail and the comments of the task on screen.
    @MainActor
    private final class Launch {
        let store: TaskEditDraftStore
        let lists: TaskLists
        let detail: TaskDetailModel
        let comments: TaskCommentsModel
        private var runs: [Task<Void, Never>] = []

        init(_ repository: any Repository, store: TaskEditDraftStore) {
            self.store = store
            lists = TaskLists(
                repository: repository, editDrafts: store, toastDuration: .seconds(60),
                now: { WithheldTaskDraftTests.now }, calendar: Fixtures.referenceCalendar)
            detail = lists.detailModel("a")
            comments = lists.commentsModel("a", accountID: "account-me")
            runs = [Task { [detail] in await detail.run() }, Task { [comments] in await comments.run() }]
        }

        /// Both models found `task`, or that there is none, while `keys` are kept aside.
        func shows(_ task: TaskItem?, beside keys: Set<String>) async -> Bool {
            await eventually {
                guard self.detail.withheldKeys == keys else { return false }
                guard let task else { return self.detail.phase == .missing && !self.comments.canCompose }
                return self.detail.phase == .loaded && self.detail.task?.title == task.title
                    && self.comments.canCompose && self.comments.withheldKeys == keys
            }
        }

        /// Text in every field that is not of the task on screen.
        var hasForeignText: Bool {
            detail.titleDraft != (detail.task?.title ?? "") || detail.notesDraft != (detail.task?.notes ?? "")
                || detail.noteConflict != nil || detail.unsavedNoteDraft != nil || !detail.subtaskDraft.isEmpty
                || !comments.draft.isEmpty
        }

        /// What `TaskLists.run()` does: the window hears when a step or a Retry has to go.
        func followReach() { runs.append(Task { [undo = lists.undo] in await undo.followReach() }) }

        func kill() {
            store.close()
            for run in runs { run.cancel() }
        }

        func closeScreen() async {
            for run in runs { run.cancel() }
            for run in runs { await run.value }
        }
    }

    private func launch(_ repository: any Repository) -> Launch {
        Launch(repository, store: TaskEditDraftStore(file: file))
    }

    /// The task is open with an edited title, edited notes and a comment, all of them on the device.
    private func launchWithDrafts(_ repository: FixtureRepository) async throws -> Launch {
        let launch = launch(repository)
        try #require(await launch.shows(Self.own, beside: []))
        launch.detail.titleDraft = "Plan the herb garden"
        launch.detail.notesDraft = "Basil"
        launch.comments.draft = "Who has the key"
        try #require(launch.store.recordAll())
        try #require(launch.store.unsavedEditCount == 3)
        return launch
    }

    private func isOnDevice(_ texts: [String] = ["Plan the herb garden", "Basil", "Who has the key"]) throws -> Bool {
        let stored = try String(contentsOf: file, encoding: .utf8)
        return texts.allSatisfy { stored.contains($0) }
    }

    /// The project is back: title and notes are saved as edits of what is still stored, the comment
    /// is in its field.
    private func expectDraftsBack(in launch: Launch, _ repository: FixtureRepository) async {
        #expect(await eventually { launch.detail.task?.title == "Plan the herb garden" })
        #expect(await eventually { launch.detail.task?.notes == "Basil" })
        #expect(await eventually { launch.comments.draft == "Who has the key" })
        #expect(launch.detail.noteConflict == nil)
        #expect(launch.store.unsavedEditCount == 1)
    }

    // MARK: Kept

    @Test("The open task goes: its fields are empty, its stored text stays, and the project brings it back")
    func openTask() async throws {
        defer { cleanUp() }
        let repository = makeRepository()
        let first = try await launchWithDrafts(repository)
        defer { first.kill() }

        await repository.simulateWithheld(Self.aside, of: "a", showing: nil)
        #expect(await first.shows(nil, beside: Self.aside))
        #expect(!first.hasForeignText)
        #expect(try isOnDevice())
        #expect(first.store.drafts(of: "a", for: first.detail).isEmpty)
        #expect(first.store.unsavedEditCount == 3)
        // Leaving the app writes the file again and keeps them.
        #expect(await first.store.saveAll(addsSubtasks: true))
        #expect(try isOnDevice())

        await repository.simulateWithheld([], of: "a", showing: Self.own)
        await expectDraftsBack(in: first, repository)
    }

    @Test("The project goes and comes back while the app is not running")
    func relaunches() async throws {
        defer { cleanUp() }
        let repository = makeRepository()
        try await launchWithDrafts(repository).kill()
        await repository.simulateWithheld(Self.aside, of: "a", showing: nil)

        for _ in 0..<2 {
            // What `TaskLists.run()` does at every launch.
            let store = TaskEditDraftStore(file: file)
            await store.removeDrafts(ofTasksMissingIn: repository)
            #expect(store.unsavedEditCount == 3, "Counted for the sign-out question")
            #expect(try isOnDevice())
        }
        // Opened from a link, for example.
        let second = launch(repository)
        #expect(await second.shows(nil, beside: Self.aside))
        #expect(!second.hasForeignText)
        await second.closeScreen()
        second.kill()
        #expect(try isOnDevice())

        await repository.simulateWithheld([], of: "a", showing: Self.own)
        let third = launch(repository)
        defer { third.kill() }
        await expectDraftsBack(in: third, repository)
    }

    @Test("The project is back without the task: its text goes with it, as for every deleted task")
    func deletedMeanwhile() async throws {
        defer { cleanUp() }
        let repository = makeRepository()
        try await launchWithDrafts(repository).kill()
        await repository.simulateWithheld(Self.aside, of: "a", showing: nil)
        let store = TaskEditDraftStore(file: file)
        await store.removeDrafts(ofTasksMissingIn: repository)
        #expect(store.unsavedEditCount == 3)

        await repository.simulateWithheld([], of: "a", showing: nil)
        await store.removeDrafts(ofTasksMissingIn: repository)
        #expect(store.unsavedEditCount == 0)
        for text in ["Plan the herb garden", "Basil", "Who has the key"] { #expect(try !isOnDevice([text])) }
    }

    @Test("A note draft that waits for a choice leaves the window with the task and stays on the device")
    func heldNote() async throws {
        defer { cleanUp() }
        let repository = makeRepository()
        let first = try await launchWithDrafts(repository)
        defer { first.kill() }
        var revised = Self.own
        revised.notes = "Chives"
        await repository.receiveRevision(revised)
        try #require(await eventually { first.lists.noteDrafts.draft(of: "a")?.draft == "Basil" })
        await first.closeScreen()

        await repository.simulateWithheld(Self.aside, of: "a", showing: nil)
        #expect(await eventually { first.lists.noteDrafts.draft(of: "a") == nil })
        #expect(first.store.unsavedEditCount == 3)
        #expect(try isOnDevice())
    }

    @Test("What was only in a field is not added to the device")
    func notStoredBefore() async throws {
        defer { cleanUp() }
        let repository = makeRepository()
        let first = launch(repository)
        defer { first.kill() }
        try #require(await first.shows(Self.own, beside: []))
        first.detail.notesDraft = "Basil"
        await repository.simulateWithheld(Self.aside, of: "a", showing: nil)
        #expect(await first.shows(nil, beside: Self.aside))
        #expect(first.store.recordAll())
        #expect(first.store.unsavedEditCount == 0)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    // MARK: Another project's task with the same ID

    @Test("Another project's task with the ID gets nothing, also after a relaunch", arguments: [twin, theirs])
    func sameIDAfterRelaunch(other: TaskItem) async throws {
        defer { cleanUp() }
        let repository = makeRepository()
        try await launchWithDrafts(repository).kill()
        await repository.setOffline(true)
        await repository.simulateWithheld(Self.aside, of: "a", showing: other)

        let second = launch(repository)
        try #require(await second.shows(other, beside: Self.aside))
        #expect(await staysTrue { !second.hasForeignText })
        #expect(await second.store.saveAll(addsSubtasks: true))
        #expect(await repository.pendingCommands().isEmpty)
        // Text typed here is this task's.
        second.comments.draft = "Which colour"
        #expect(second.store.recordAll())
        second.kill()

        let third = launch(repository)
        try #require(await third.shows(other, beside: Self.aside))
        #expect(await eventually { third.comments.draft == "Which colour" })
        #expect(third.detail.titleDraft == other.title)
        #expect(third.store.unsavedEditCount == 4)
        #expect(try isOnDevice())

        // The account leaves the other project: only that text goes.
        await repository.simulateWithheld(Self.aside, of: "a", showing: nil)
        #expect(await third.shows(nil, beside: Self.aside))
        #expect(await eventually { third.store.unsavedEditCount == 3 })
        #expect(try !isOnDevice(["Which colour"]))
        #expect(try isOnDevice())
        third.kill()

        await repository.simulateWithheld([], of: "a", showing: Self.own)
        let fourth = launch(repository)
        defer { fourth.kill() }
        await expectDraftsBack(in: fourth, repository)
    }

    @Test("The other task takes the place of the open one: the fields start over")
    func sameIDWhileOpen() async throws {
        defer { cleanUp() }
        let repository = makeRepository()
        let first = try await launchWithDrafts(repository)
        defer { first.kill() }
        first.detail.subtaskDraft = "Buy a hose"
        await repository.setOffline(true)

        await repository.simulateWithheld(Self.aside, of: "a", showing: Self.theirs)
        #expect(await first.shows(Self.theirs, beside: Self.aside))
        #expect(await staysTrue { !first.hasForeignText })
        #expect(first.lists.noteDrafts.draft(of: "a") == nil)
        #expect(await first.store.saveAll(addsSubtasks: true))
        await first.detail.commitTitle()
        #expect(await repository.pendingCommands().isEmpty)
        #expect(try isOnDevice())

        // It goes again, and then the first one is back in the detail that is still open.
        await repository.simulateWithheld(Self.aside, of: "a", showing: nil)
        #expect(await first.shows(nil, beside: Self.aside))
        #expect(try isOnDevice())
        await repository.simulateWithheld([], of: "a", showing: Self.own)
        await expectDraftsBack(in: first, repository)
    }

    // MARK: A subtask whose write failed

    /// The task is open, and the subtask "Buy a hose" could not be stored. Only Retry holds it, and
    /// the file with the drafts.
    private func launchWithFailedSubtask(_ repository: FailingWritesRepository) async throws -> Launch {
        let launch = launch(repository)
        try #require(await launch.shows(Self.own, beside: []))
        launch.detail.subtaskDraft = "Buy a hose"
        #expect(await !launch.detail.commitSubtask())
        try #require(launch.lists.undo.failure?.canRetry == true)
        try #require(launch.store.recordAll())
        try #require(launch.store.unsavedEditCount == 1)
        #expect(try isOnDevice(["Buy a hose"]))
        return launch
    }

    @Test("A subtask that was not stored stays on the device when its Retry goes before the detail hears why")
    func failedSubtask() async throws {
        defer { cleanUp() }
        let base = makeRepository()
        let gate = WriteGate()
        let isHeld = Mutex(false)
        let repository = FailingWritesRepository(
            base: base, beforeWithheldKeys: { _ in if isHeld.withLock({ $0 }) { await gate.pass() } },
            fails: { _ in true })
        let first = try await launchWithFailedSubtask(repository)
        defer { first.kill() }
        first.followReach()

        isHeld.withLock { $0 = true }
        await base.simulateWithheld(Self.aside, of: "a", showing: nil)
        #expect(await eventually { first.lists.undo.failure == nil })
        await gate.reached()
        #expect(first.store.recordAll())
        #expect(try isOnDevice(["Buy a hose"]))

        isHeld.withLock { $0 = false }
        await gate.open()
        #expect(await first.shows(nil, beside: Self.aside))
        #expect(!first.hasForeignText)
        #expect(first.store.recordAll())
        #expect(first.store.unsavedEditCount == 1)
        #expect(try isOnDevice(["Buy a hose"]))

        await base.simulateWithheld([], of: "a", showing: Self.own)
        #expect(await eventually { first.detail.subtaskDraft == "Buy a hose" })
        #expect(first.lists.undo.failure == nil)
        #expect(first.store.recordAll())
        #expect(first.store.unsavedEditCount == 1)
    }

    @Test("While Retry writes a subtask, and when it fails again, the text still counts as unsaved")
    func retryingSubtask() async throws {
        defer { cleanUp() }
        let base = makeRepository()
        let gate = WriteGate()
        let isHeld = Mutex(false)
        let fails = Mutex(true)
        let first = try await launchWithFailedSubtask(
            FailingWritesRepository(
                base: base, beforeWrite: { _ in if isHeld.withLock({ $0 }) { await gate.pass() } },
                fails: { _ in fails.withLock { $0 } }))
        defer { first.kill() }
        isHeld.withLock { $0 = true }
        let retry = Task { await first.lists.undo.retry() }
        await gate.reached()
        #expect(first.lists.undo.failure == nil)
        #expect(first.store.recordAll())
        #expect(try isOnDevice(["Buy a hose"]))

        await gate.open()
        await retry.value
        #expect(first.lists.undo.failure?.canRetry == true)
        #expect(first.store.recordAll())
        #expect(first.store.unsavedEditCount == 1)

        fails.withLock { $0 = false }
        await first.lists.undo.retry()
        #expect(first.lists.undo.failure == nil)
        #expect(try await base.currentSubtasks(of: "a").map(\.title) == ["Buy a hose"])
        #expect(first.store.recordAll())
        #expect(first.store.unsavedEditCount == 0)
    }

    @Test("Another project's task with the ID gets nothing of a subtask that was not stored")
    func failedSubtaskBesideTheirs() async throws {
        defer { cleanUp() }
        let base = makeRepository()
        // Nothing follows the repository here, so Retry stays until it is tapped.
        let first = try await launchWithFailedSubtask(FailingWritesRepository(base: base) { _ in true })
        defer { first.kill() }

        await base.simulateWithheld(Self.aside, of: "a", showing: Self.theirs)
        #expect(await first.shows(Self.theirs, beside: Self.aside))
        #expect(!first.hasForeignText)
        #expect(first.lists.undo.failure != nil)
        #expect(first.detail.unfinishedEdit == nil)
        #expect(first.store.recordAll())
        #expect(first.store.unsavedEditCount == 1)

        // Retry writes nothing about an ID that is kept aside, so it can't hold this one.
        first.detail.subtaskDraft = "Buy a brush"
        #expect(await !first.detail.commitSubtask())
        #expect(first.detail.subtaskDraft == "Buy a brush")
        await first.lists.undo.retry()
        #expect(first.lists.undo.failure == nil)
        #expect(first.detail.subtaskDraft == "Buy a brush")
        #expect(await base.pendingCommands().isEmpty)

        await base.simulateWithheld([], of: "a", showing: Self.own)
        #expect(await eventually { first.detail.subtaskDraft == "Buy a hose" })
        #expect(first.detail.unfinishedEdit?.subtasks == ["Buy a hose"])
        #expect(first.store.recordAll())
        // Each of the two gets its own text back, whichever has the ID.
        await base.simulateWithheld(Self.aside, of: "a", showing: Self.theirs)
        #expect(await eventually { first.detail.subtaskDraft == "Buy a brush" })
        #expect(first.detail.unfinishedEdit?.subtasks == ["Buy a brush"])
    }

    @Test("A write that ends under another project's task puts no subtask into that task's field")
    func lateRefusal() async throws {
        defer { cleanUp() }
        let base = makeRepository()
        let gate = WriteGate()
        let first = launch(
            FailingWritesRepository(
                base: base, error: CommandError.unsupported("a", .readOnlyProject),
                beforeWrite: { _ in await gate.pass() },
                fails: { _ in true }))
        defer { first.kill() }
        try #require(await first.shows(Self.own, beside: []))
        first.detail.subtaskDraft = "Buy a hose"
        let write = Task { await first.detail.commitSubtask() }
        await gate.reached()

        await base.simulateWithheld(Self.aside, of: "a", showing: Self.theirs)
        #expect(await first.shows(Self.theirs, beside: Self.aside))
        #expect(first.detail.unfinishedEdit == nil)
        await gate.open()
        #expect(await !write.value)
        #expect(!first.hasForeignText)
        #expect(first.detail.unfinishedEdit == nil)
    }

    // MARK: Still deleted

    @Test("A task that is gone without its project being kept aside takes its text along")
    func formerMember() async throws {
        defer { cleanUp() }
        let repository = makeRepository()
        let first = try await launchWithDrafts(repository)
        defer { first.kill() }
        await repository.simulateWithheld([], of: "a", showing: nil)
        #expect(await eventually { first.detail.phase == .missing && !first.comments.canCompose })
        #expect(first.store.unsavedEditCount == 0)
        for text in ["Plan the herb garden", "Basil", "Who has the key"] { #expect(try !isOnDevice([text])) }
    }

    // MARK: The store

    @Test("Nobody could look: nothing is deleted, and nothing of a task that is gone is given out")
    func unknown() {
        let store = TaskEditDraftStore()
        let editor = Editor(comment: "Who has the key")
        store.register(editor)
        store.recordAll()
        editor.isEditorOpen = false
        let next = Editor(comment: nil)

        store.settle("a", withheldKeys: nil, isGone: false)
        #expect(store.drafts(of: "a", for: next).map(\.comment) == ["Who has the key"])
        store.settle("a", withheldKeys: nil, isGone: true)
        #expect(store.drafts(of: "a", for: next).isEmpty)
        #expect(store.unsavedEditCount == 1)
        store.settle("b", withheldKeys: [], isGone: true)
        #expect(store.unsavedEditCount == 1)
        store.settle("a", withheldKeys: [], isGone: false)
        #expect(store.drafts(of: "a", for: next).map(\.comment) == ["Who has the key"])
    }

    /// The detail and the comments of a task each hear of the other one that has the ID now.
    @Test("Another editor of the task settled first: the text is kept once", arguments: [false, true])
    func settledByAnother(isRecordedAgain: Bool) {
        let store = TaskEditDraftStore()
        let editor = Editor(comment: "Who has the key")
        store.register(editor)
        store.recordAll()

        store.settle("a", withheldKeys: Self.aside, isGone: false)
        if isRecordedAgain { store.recordAll() }
        store.keep(store.recorded(of: editor), of: editor)
        store.settle("a", withheldKeys: Self.aside, isGone: false)
        editor.isEditorOpen = false
        #expect(store.unsavedEditCount == 1)
        #expect(store.drafts(of: "a", for: Editor(comment: nil)).isEmpty)

        store.settle("a", withheldKeys: [], isGone: false)
        #expect(store.drafts(of: "a", for: Editor(comment: nil)).map(\.comment) == ["Who has the key"])
        // Back, it is not put aside any more: nothing about the other task touches it.
        store.keep(nil, of: editor)
        #expect(store.unsavedEditCount == 1)
    }

    @Test("A snapshot without the task is outdated once the task is there again")
    func outdatedSnapshot() async {
        let repository = makeRepository()
        #expect(await repository.readWithheldKeys(of: "a", isGone: true) == .outdated)
        #expect(await repository.readWithheldKeys(of: "a", isGone: false) == .known(OpenedTask("a")))
        await repository.simulateWithheld(Self.aside, of: "a", showing: nil)
        let aside = OpenedTask("a", withheldKeys: Self.aside)
        #expect(await repository.readWithheldKeys(of: "a", isGone: true) == .known(aside))
        // Also for a window that shows one workspace.
        let scoped = WorkspaceScopedRepository(
            base: repository, selection: WorkspaceSelection(account: "one", store: InMemoryWorkspaceChoiceStore()))
        #expect(await scoped.readWithheldKeys(of: "a", isGone: true) == .known(aside))
    }

    @Test("A restricted session keeps the text in memory only, and says that it is lost at the end")
    func sessionOnly() {
        let store = TaskEditDraftStore.sessionOnly()
        let editor = Editor(comment: "Who has the key")
        store.register(editor)
        #expect(!store.recordAll())
        store.settle("a", withheldKeys: Self.aside, isGone: true)
        editor.isEditorOpen = false
        #expect(store.drafts(of: "a", for: Editor(comment: nil)).isEmpty)
        #expect(store.unsavedEditCount == 1)
        #expect(!store.recordAll())
        store.close()
        #expect(store.unsavedEditCount == 0)
    }

    /// An editor of the task "a" that knows of nothing kept aside.
    @MainActor
    private final class Editor: TaskEditor {
        let editorID = UUID()
        var isEditorOpen = true
        let isSavingEdits = false
        private(set) var unfinishedEdit: TaskEditDraft?

        init(comment: String?) {
            unfinishedEdit = comment.map { TaskEditDraft(id: editorID, taskID: "a", comment: $0) }
        }

        func finishEdits(addsSubtask: Bool) async {}
    }
}
