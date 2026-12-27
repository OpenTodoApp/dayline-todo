import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// Retry, and a detail that is still open, after a server restore kept the task's project aside
/// (issue #81). The ID can be another project's task by then: nothing made for the first one may
/// be written into it, and the text typed for the first one stays on the device. As for a restore in
/// a list, no failure is left that would name the first one. Invented data only.
@Suite("Retry after a restore kept the task's project aside (issue #81)")
@MainActor
struct WithheldRetryTests {
    nonisolated static let now = Fixtures.referenceDate
    nonisolated static let own = TaskItem(id: "a", title: "Plan the garden", notes: "Tomatoes", createdAt: now)
    /// Another project's task with the same ID, and even the same values.
    nonisolated static let twin = own
    nonisolated static let theirs = TaskItem(id: "a", title: "Order paint", notes: "Primer first", createdAt: now)
    nonisolated static let other = TaskItem(id: "b", title: "Order seeds", createdAt: now, position: 2)
    nonisolated static let aside: Set<String> = ["withheld_project.first"]
    /// Nothing is kept aside: the project was somebody else's and has another owner now.
    nonisolated static let nextOwner: Set<String> = ["former_shares.next"]

    private let file = FileManager.default.temporaryDirectory
        .appendingPathComponent("withheld-retry-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent("TaskEdits/drafts.json")

    init() async { await rushIsOver() }

    private func cleanUp() {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent().deletingLastPathComponent())
    }

    private func makeRepository() -> FixtureRepository {
        FixtureRepository(
            projects: [], tasks: [Self.own, Self.other], calendar: Fixtures.referenceCalendar, now: { Self.now })
    }

    /// One launch of the app with the detail of the task on screen.
    @MainActor
    private final class Launch {
        let store: TaskEditDraftStore
        let lists: TaskLists
        let detail: TaskDetailModel
        let comments: TaskCommentsModel
        private var runs: [Task<Void, Never>] = []

        init(_ repository: any Repository, file: URL) {
            store = TaskEditDraftStore(file: file)
            lists = TaskLists(
                repository: repository, editDrafts: store, toastDuration: .seconds(60),
                now: { WithheldRetryTests.now }, calendar: Fixtures.referenceCalendar)
            detail = lists.detailModel("a")
            comments = lists.commentsModel("a", accountID: "account-me")
            runs = [Task { [detail] in await detail.run() }, Task { [comments] in await comments.run() }]
        }

        var undo: UndoCoordinator { lists.undo }

        /// Both models found `task`, or that there is none, while `keys` are kept aside. The
        /// comments of a task that never was there do not ask for the keys.
        func shows(_ task: TaskItem?, beside keys: Set<String> = []) async -> Bool {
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
                || !detail.subtaskDraft.isEmpty || !comments.draft.isEmpty || detail.unfinishedEdit != nil
        }

        func closeScreen() async {
            for run in runs { run.cancel() }
            for run in runs { await run.value }
        }

        func kill() {
            store.close()
            for run in runs { run.cancel() }
        }
    }

    private func launch(_ repository: any Repository) async throws -> Launch {
        let launch = Launch(repository, file: file)
        try #require(await launch.shows(Self.own))
        return launch
    }

    /// The project goes aside, and `task` has the ID from then on. Writes stay queued, so they show.
    private func restore(_ repository: FixtureRepository, showing task: TaskItem?) async {
        await repository.setOffline(true)
        await repository.simulateWithheld(Self.aside, of: "a", showing: task)
    }

    /// Nothing was written since ``restore(_:showing:)``: the ID still stands for `task`.
    private func isUntouched(_ repository: FixtureRepository, _ task: TaskItem?) async -> Bool {
        let commands = await repository.pendingCommands()
        let stored = await repository.allTasks()
        return commands.isEmpty && Set(stored) == Set([task, Self.other].compactMap { $0 })
    }

    private func isOnDevice(_ text: String) -> Bool {
        (try? String(contentsOf: file, encoding: .utf8))?.contains(text) == true
    }

    // MARK: A subtask that was not stored

    @Test(
        "A failed subtask is not added to what has the ID now, and waits for its own project",
        arguments: [nil, twin, theirs])
    func subtask(shown: TaskItem?) async throws {
        defer { cleanUp() }
        let repository = makeRepository()
        let first = try await launch(repository)
        first.detail.subtaskDraft = "Buy a hose"
        await repository.setFailure(.throwingOnce(.offline))
        #expect(!(await first.detail.commitSubtask()))
        try #require(first.undo.failure?.canRetry == true)
        try #require(isOnDevice("Buy a hose"))

        await restore(repository, showing: shown)
        #expect(await first.shows(shown, beside: Self.aside))
        #expect(!first.hasForeignText)
        await first.undo.retry()
        #expect(first.undo.failure == nil)
        #expect(first.undo.toast == nil)
        #expect(await isUntouched(repository, shown))
        // Nor when the screens and the app go.
        #expect(await first.store.saveAll(addsSubtasks: true))
        await first.closeScreen()
        first.kill()
        #expect(isOnDevice("Buy a hose"))

        let second = Launch(repository, file: file)
        #expect(await second.shows(shown, beside: Self.aside))
        #expect(await staysTrue { !second.hasForeignText })
        #expect(await second.store.saveAll(addsSubtasks: true))
        #expect(second.store.unsavedEditCount == 1, "Counted for the sign-out question")
        #expect(await isUntouched(repository, shown))
        second.kill()

        await repository.simulateWithheld([], of: "a", showing: Self.own)
        let third = try await launch(repository)
        defer { third.kill() }
        #expect(await eventually { third.detail.subtaskDraft == "Buy a hose" })
        #expect(await third.detail.commitSubtask())
        #expect(await repository.allTasks().filter { $0.parentID == "a" }.map(\.title) == ["Buy a hose"])
    }

    @Test("Once the project is back, Retry adds the subtask, once")
    func subtaskAfterRelease() async throws {
        defer { cleanUp() }
        let repository = makeRepository()
        let first = try await launch(repository)
        defer { first.kill() }
        first.detail.subtaskDraft = "Buy a hose"
        await repository.setFailure(.storageFailingOnce)
        #expect(!(await first.detail.commitSubtask()))
        await repository.simulateWithheld(Self.aside, of: "a", showing: Self.theirs)
        #expect(await first.shows(Self.theirs, beside: Self.aside))
        await repository.simulateWithheld([], of: "a", showing: Self.own)
        #expect(await first.shows(Self.own))
        #expect(await staysTrue { first.detail.subtaskDraft.isEmpty }, "The banner has it")

        await first.undo.retry()
        #expect(first.undo.failure == nil)
        #expect(await eventually { first.detail.subtasks.map(\.title) == ["Buy a hose"] })
        #expect(await eventually { first.store.unsavedEditCount == 0 })
        #expect(first.detail.subtaskDraft.isEmpty)
    }

    @Test("A subtask whose parent was deleted meanwhile is not added under it")
    func parentGone() async throws {
        defer { cleanUp() }
        let repository = makeRepository()
        let first = try await launch(repository)
        defer { first.kill() }
        first.detail.subtaskDraft = "Buy a hose"
        await repository.setFailure(.throwingOnce(.offline))
        #expect(!(await first.detail.commitSubtask()))
        await repository.setOffline(true)
        await repository.simulateWithheld([], of: "a", showing: nil)
        await first.undo.retry()
        #expect(first.undo.failure?.reason == .conflict)
        #expect(await isUntouched(repository, nil))
    }

    /// Its title does not come back into the field, which is the other task's by then.
    @Test("The restore arrives while a subtask is being stored and other edits wait", arguments: [true, false])
    func subtaskInFlight(canRetry: Bool) async throws {
        defer { cleanUp() }
        let base = makeRepository()
        let gate = WriteGate()
        let error: any Error & Sendable = canRetry ? AppError.offline : CommandError.taskNotFound("a")
        let isFailing = Mutex(true)
        let repository = FailingWritesRepository(
            base: base, error: error, beforeWrite: { _ in await gate.pass() },
            fails: { _ in isFailing.withLock { $0 } })
        let first = Launch(repository, file: file)
        defer { first.kill() }
        // This double has no comments: the detail alone.
        try #require(await eventually { first.detail.phase == .loaded && first.detail.withheldKeys == [] })
        first.detail.subtaskDraft = "Buy a hose"
        let adding = Task { await first.detail.commitSubtask() }
        await gate.reached()
        // Asked for on the first task, and waiting for the write before them.
        let queued = [
            Task { await first.detail.setPriority(1) }, Task { await first.detail.toggleCompletion() },
            Task { _ = await first.detail.delete() },
        ]
        #expect(await staysTrue { first.detail.isSavingEdits })
        await restore(base, showing: Self.theirs)
        #expect(
            await eventually {
                first.detail.withheldKeys == Self.aside && first.detail.task?.title == Self.theirs.title
            })
        await gate.open()
        #expect(!(await adding.value))
        isFailing.withLock { $0 = false }
        for edit in queued { await edit.value }
        #expect(first.undo.failure?.commands.map(\.kind) == [.create], "The waiting edits were dropped")

        #expect(first.detail.subtaskDraft.isEmpty)
        #expect(first.detail.unfinishedEdit == nil)
        #expect(first.store.recordAll())
        #expect(first.store.unsavedEditCount == 1)
        #expect(isOnDevice("Buy a hose"))
        await first.undo.retry()
        #expect(await isUntouched(base, Self.theirs))
    }

    // MARK: The detail's other edits

    @Test("A failed title, note or comment is not written into the other task", arguments: [twin, theirs])
    func failedText(shown: TaskItem) async throws {
        for field in 0..<3 {
            defer { cleanUp() }
            let repository = makeRepository()
            let first = try await launch(repository)
            defer { first.kill() }
            await repository.setFailure(.throwingOnce(.offline))
            switch field {
            case 0:
                first.detail.titleDraft = "Typed before"
                await first.detail.commitTitle()
            case 1:
                first.detail.notesDraft = "Typed before"
                await first.detail.commitNotes()
            default:
                first.comments.draft = "Typed before"
                #expect(!(await first.comments.send()))
                first.comments.keepDraft()
            }
            try #require(first.undo.failure?.canRetry == true)
            try #require(isOnDevice("Typed before"))

            await restore(repository, showing: shown)
            #expect(await first.shows(shown, beside: Self.aside))
            await first.undo.retry()
            #expect(first.undo.failure == nil)
            #expect(await isUntouched(repository, shown))
            #expect(await repository.commentsSnapshot(of: "a").isEmpty)
            #expect(!first.hasForeignText)
            #expect(isOnDevice("Typed before"))
        }
    }

    /// The fields follow a snapshot before it is known whose task it has: an encrypted title takes
    /// the place of what is typed.
    @Test("Text typed for the first task is not measured against the other one", arguments: [false, true])
    func sealedOther(isWriting: Bool) async throws {
        defer { cleanUp() }
        let sealed = TaskItem(id: "a", title: "enc:v1:c2VhbGVk", notes: "enc:v1:c2VhbGVk", createdAt: Self.now)
        let base = makeRepository()
        let gate = WriteGate()
        let isFailing = Mutex(true)
        let repository = FailingWritesRepository(
            base: base, beforeWrite: { _ in await gate.pass() }, fails: { _ in isFailing.withLock { $0 } })
        let first = Launch(repository, file: file)
        defer { first.kill() }
        try #require(await eventually { first.detail.phase == .loaded && first.detail.withheldKeys == [] })
        first.detail.titleDraft = "Plan the herb garden"
        first.detail.notesDraft = "Basil"
        var writing: Task<Void, Never>?
        if isWriting {
            writing = Task { await first.detail.commitTitle() }
            await gate.reached()
        } else {
            #expect(first.store.recordAll())
        }

        await restore(base, showing: sealed)
        #expect(
            await eventually {
                first.detail.withheldKeys == Self.aside && first.detail.task?.title == sealed.title
            })
        await gate.open()
        await writing?.value
        #expect(await first.store.saveAll(addsSubtasks: true))
        #expect(first.store.unsavedEditCount == 2)
        for text in ["Plan the herb garden", "Basil"] { #expect(isOnDevice(text)) }
        #expect(await isUntouched(base, sealed))

        isFailing.withLock { $0 = false }
        await base.simulateWithheld([], of: "a", showing: Self.own)
        #expect(await eventually { first.detail.task?.title == "Plan the herb garden" })
        #expect(await eventually { first.detail.task?.notes == "Basil" })
        #expect(first.detail.noteConflict == nil)
    }

    @Test("The app is left before it is known whose task the new values belong to")
    func leftInBetween() async throws {
        defer { cleanUp() }
        let sealed = TaskItem(id: "a", title: "enc:v1:c2VhbGVk", notes: "enc:v1:c2VhbGVk", createdAt: Self.now)
        let base = makeRepository()
        let gate = WriteGate()
        let isHeld = Mutex(false)
        let repository = FailingWritesRepository(
            base: base, beforeWithheldKeys: { _ in if isHeld.withLock({ $0 }) { await gate.pass() } },
            fails: { _ in false })
        let first = Launch(repository, file: file)
        defer { first.kill() }
        try #require(await eventually { first.detail.phase == .loaded && first.detail.withheldKeys == [] })
        first.detail.titleDraft = "Plan the herb garden"
        first.detail.notesDraft = "Basil"
        #expect(first.store.recordAll())

        isHeld.withLock { $0 = true }
        await restore(base, showing: sealed)
        #expect(await eventually { first.detail.task?.title == sealed.title })
        await gate.reached()
        #expect(first.store.recordAll())
        isHeld.withLock { $0 = false }
        await gate.open()

        #expect(await eventually { first.detail.withheldKeys == Self.aside && first.detail.phase == .loaded })
        #expect(first.store.unsavedEditCount == 2)
        for text in ["Plan the herb garden", "Basil"] { #expect(isOnDevice(text)) }
        await base.simulateWithheld([], of: "a", showing: Self.own)
        #expect(await eventually { first.detail.task?.title == "Plan the herb garden" })
        #expect(await eventually { first.detail.task?.notes == "Basil" })
        #expect(first.detail.noteConflict == nil)
    }

    /// The detail is closed or covered, so it has not heard of the restore.
    @Test("No edit of a detail that still shows the first task reaches the other one", arguments: [twin, theirs])
    func staleDetail(shown: TaskItem) async throws {
        defer { cleanUp() }
        let repository = makeRepository()
        let first = try await launch(repository)
        defer { first.kill() }
        let subtasks = first.lists.subtaskSuggestionsModel(for: first.detail, task: Self.own, generator: .linesOnly)
        await subtasks.suggest()?.value
        try #require(subtasks.canAdd)
        await first.closeScreen()
        await restore(repository, showing: shown)

        let detail = first.detail
        let calendar = Fixtures.referenceCalendar
        await detail.setPriority(1)
        #expect(first.undo.failure == nil)
        await detail.setDueDay(CalendarDay(year: 2026, month: 12, day: 24), calendar: calendar)
        await detail.applyWhen(.someday, calendar: calendar)
        await detail.toggleCompletion()
        await detail.moveToProject("project-1")
        #expect(!(await detail.delete()))
        #expect(!(await detail.keepServerVersion()))
        #expect(!(await subtasks.add()))
        #expect(subtasks.problem == .taskGone)
        first.comments.draft = "Who has the key"
        #expect(!(await first.comments.send()))
        detail.titleDraft = "Plan the herb garden"
        detail.notesDraft = "Basil"
        detail.subtaskDraft = "Buy a hose"
        await detail.finishEdits(addsSubtask: true)
        #expect(await isUntouched(repository, shown))
        #expect(await repository.commentsSnapshot(of: "a").isEmpty)
        // What was typed is on the device, for the task it was typed for.
        for text in ["Plan the herb garden", "Basil", "Buy a hose"] { #expect(isOnDevice(text)) }

        let second = Launch(repository, file: file)
        defer { second.kill() }
        #expect(await second.shows(shown, beside: Self.aside))
        #expect(await staysTrue { !second.hasForeignText })
        #expect(await isUntouched(repository, shown))
    }

    @Test("The other task can be edited, and Retry works for it")
    func theOtherTask() async throws {
        defer { cleanUp() }
        let repository = makeRepository()
        let first = try await launch(repository)
        defer { first.kill() }
        await repository.simulateWithheld(Self.aside, of: "a", showing: Self.theirs)
        #expect(await first.shows(Self.theirs, beside: Self.aside))
        await first.detail.setPriority(2)
        #expect(await repository.task("a")?.priority == 2)
        first.detail.subtaskDraft = "Ask for samples"
        await repository.setFailure(.throwingOnce(.offline))
        #expect(!(await first.detail.commitSubtask()))
        #expect(first.detail.unfinishedEdit?.subtasks == ["Ask for samples"])
        // Nothing tells what the ID stands for when Retry writes: the title waits in its field instead.
        await first.undo.retry()
        #expect(first.undo.failure == nil)
        #expect(first.detail.subtasks.isEmpty)
        #expect(first.detail.subtaskDraft == "Ask for samples")
        #expect(await first.detail.commitSubtask())
        #expect(await eventually { first.detail.subtasks.map(\.title) == ["Ask for samples"] })
        #expect(first.store.unsavedEditCount == 0)
    }

    /// In somebody else's project that has another owner since a restore. Its key stays for good, so it
    /// must not stop what is made on the task that is there now.
    @Test("The task of a project's next owner can be edited, and Retry stores what failed", arguments: [false, true])
    func theNextOwners(isTwin: Bool) async throws {
        defer { cleanUp() }
        let theirs = isTwin ? Self.twin : Self.theirs
        let repository = makeRepository()
        let first = try await launch(repository)
        defer { first.kill() }
        first.detail.subtaskDraft = "Buy a hose"
        first.comments.draft = "Who has the key"
        #expect(first.store.recordAll())
        // The access is gone first, and the project comes back under its next owner.
        await repository.simulateWithheld([], of: "a", showing: nil)
        #expect(await first.shows(nil))
        await repository.simulateWithheld(Self.nextOwner, of: "a", showing: theirs)
        #expect(await first.shows(theirs, beside: Self.nextOwner))
        #expect(await staysTrue { !first.hasForeignText })
        #expect(await repository.pendingCommands().isEmpty)

        first.detail.subtaskDraft = "Ask for samples"
        await repository.setFailure(.throwingOnce(.offline))
        #expect(!(await first.detail.commitSubtask()))
        #expect(first.detail.unfinishedEdit?.subtasks == ["Ask for samples"], "Until Retry has stored it")
        await first.undo.retry()
        #expect(first.undo.failure == nil)
        #expect(await eventually { first.detail.subtasks.map(\.title) == ["Ask for samples"] })
        #expect(await eventually { first.store.unsavedEditCount == 0 })
        await repository.setFailure(.throwingOnce(.offline))
        await first.detail.setPriority(2)
        try #require(first.undo.failure?.canRetry == true)
        await first.undo.retry()
        #expect(await repository.task("a")?.priority == 2)

        // What failed for this owner's task is not for the one after.
        await repository.setFailure(.throwingOnce(.offline))
        await first.detail.setPriority(1)
        try #require(first.undo.failure?.canRetry == true)
        await repository.setOffline(true)
        await repository.simulateWithheld(["former_shares.third"], of: "a", showing: Self.twin)
        #expect(await first.shows(Self.twin, beside: ["former_shares.third"]))
        await first.undo.retry()
        #expect(first.undo.failure == nil)
        #expect(await repository.task("a") == Self.twin)
    }

    @Test("Text typed for the earlier task is not given to the next owner's, nor deleted for it")
    func draftsOfTheNextOwners() async throws {
        defer { cleanUp() }
        let repository = makeRepository()
        let first = try await launch(repository)
        first.detail.titleDraft = "Plan the herb garden"
        first.comments.draft = "Who has the key"
        #expect(first.store.recordAll())
        await repository.setOffline(true)
        await repository.simulateWithheld(Self.nextOwner, of: "a", showing: Self.twin)
        #expect(await first.shows(Self.twin, beside: Self.nextOwner))
        #expect(!first.hasForeignText)
        first.comments.draft = "Hello"
        #expect(await first.store.saveAll(addsSubtasks: true))
        await first.closeScreen()
        first.kill()

        let second = Launch(repository, file: file)
        defer { second.kill() }
        #expect(await second.shows(Self.twin, beside: Self.nextOwner))
        #expect(await eventually { second.comments.draft == "Hello" })
        #expect(await staysTrue { second.detail.titleDraft == Self.twin.title })
        for text in ["Plan the herb garden", "Who has the key"] { #expect(isOnDevice(text)) }
        #expect(await isUntouched(repository, Self.twin))
    }

    @Test(
        "What failed for the other task is not written into the first one once that is back",
        arguments: [false, true])
    func theFirstTaskIsBack(isTwin: Bool) async throws {
        defer { cleanUp() }
        let theirs = isTwin ? Self.twin : Self.theirs
        let repository = makeRepository()
        await repository.simulateWithheld(Self.aside, of: "a", showing: theirs)
        let first = Launch(repository, file: file)
        defer { first.kill() }
        try #require(await first.shows(theirs, beside: Self.aside))
        await repository.setFailure(.throwing(.offline))
        await first.detail.setPriority(1)
        try #require(first.undo.failure?.canRetry == true)
        first.detail.subtaskDraft = "Ask for samples"
        #expect(!(await first.detail.commitSubtask()))
        await repository.setFailure(nil)

        await repository.setOffline(true)
        await repository.simulateWithheld([], of: "a", showing: Self.own)
        #expect(await first.shows(Self.own))
        #expect(!first.hasForeignText)
        await first.undo.retry()
        #expect(first.undo.failure == nil)
        #expect(await isUntouched(repository, Self.own))
    }

    // MARK: Lists

    @Test("Retry of several tasks goes as a whole when the ID of one is another task's")
    func batch() async throws {
        let repository = makeRepository()
        let undo = UndoCoordinator(repository: repository, toastDuration: .seconds(60), now: { Self.now })
        await repository.setFailure(.throwing(.offline))
        var urgent = [Self.own, Self.other]
        for index in urgent.indices { urgent[index].priority = 1 }
        let commands = zip([Self.own, Self.other], urgent).compactMap { Command.update($0, to: $1) }
        #expect(!(await undo.perform(commands, action: .priorityChanged(priority: 1))))
        try #require(undo.failure?.changeCount == 2)

        await repository.setFailure(nil)
        await restore(repository, showing: Self.theirs)
        await undo.retry()
        #expect(await repository.task("a") == Self.theirs)
        #expect(await repository.pendingCommands().isEmpty)
        #expect(undo.failure == nil)
    }

    @Test("A skip that needs a connection is not sent for the other task")
    func occurrence() async throws {
        let (series, dates) = Fixtures.repeatingSeries(.english)
        let repository = FixtureRepository(
            projects: [], tasks: [series], calendar: Fixtures.referenceCalendar, now: { Self.now })
        await repository.setOccurrenceDates(dates, of: series.id)
        let undo = UndoCoordinator(repository: repository, toastDuration: .seconds(60), now: { Self.now })
        await repository.setOffline(true)
        #expect(!(await undo.skip(series)))
        try #require(undo.failure?.canRetry == true)
        await repository.simulateWithheld(Self.aside, of: series.id, showing: series)
        await repository.setOffline(false)
        await undo.retry()
        #expect(undo.failure == nil)
        #expect(await repository.allTasks() == [series])
        await repository.simulateWithheld([], of: series.id, showing: series)
        #expect(await undo.skip(series), "The user can still skip it")
    }

    @Test("A completion whose subtasks could not be read is not made on the other task")
    func subtree() async throws {
        let base = makeRepository()
        let isUnreadable = Mutex(true)
        let repository = FailingWritesRepository(
            base: base, error: LocalStoreError.corruptValue("synthetic"),
            failsRead: { _ in isUnreadable.withLock { $0 } }, fails: { _ in false })
        let undo = UndoCoordinator(repository: repository, toastDuration: .seconds(60), now: { Self.now })
        await undo.perform(SubtreeChange.complete(Self.own, at: Self.now), action: .completed(title: Self.own.title))
        try #require(undo.failure?.canRetry == true)
        await restore(base, showing: Self.twin)
        // Still unreadable: it can't be told whose task it is.
        await undo.retry()
        #expect(undo.failure?.reason == .storage)
        isUnreadable.withLock { $0 = false }
        await undo.retry()
        #expect(undo.failure == nil)
        #expect(await isUntouched(base, Self.twin))
    }

    @Test("While it can't be read what is kept aside, nothing is written, and Retry works after that")
    func unknown() async throws {
        defer { cleanUp() }
        let base = makeRepository()
        let isUnreadable = Mutex(false)
        let repository = FailingWritesRepository(
            base: base, error: LocalStoreError.corruptValue("synthetic"),
            failsRead: { _ in isUnreadable.withLock { $0 } }, fails: { _ in false })
        let first = Launch(repository, file: file)
        defer { first.kill() }
        try #require(await eventually { first.detail.phase == .loaded && first.detail.withheldKeys == [] })
        isUnreadable.withLock { $0 = true }
        first.detail.titleDraft = "Plan the herb garden"
        await first.detail.commitTitle()
        #expect(first.undo.failure?.reason == .storage)
        #expect(await base.task("a") == Self.own)
        #expect(isOnDevice("Plan the herb garden"))
        isUnreadable.withLock { $0 = false }
        await first.undo.retry()
        #expect(first.undo.failure == nil)
        #expect(await base.task("a")?.title == "Plan the herb garden")
    }
}
