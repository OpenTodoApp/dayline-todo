import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// Text typed into a task's detail when the app ends (audit P0-2): the Mac's Quit, and the
/// iPhone and iPad going to the background and being ended there. A "launch" here is a new
/// store on the same file with new models on the same repository. Invented data only.
@Suite("Unsaved task edits when the app ends")
@MainActor
struct TaskEditDraftTests {
    nonisolated static let now = Fixtures.referenceDate
    nonisolated static let cipher = "enc:v1:bm90ZXMtY2lwaGVydGV4dA"

    struct DiskFull: Error {}

    private let file = FileManager.default.temporaryDirectory
        .appendingPathComponent("task-edits-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent("TaskEdits/drafts.json")

    init() async { await rushIsOver() }

    private func cleanUp() {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent().deletingLastPathComponent())
    }

    private func makeRepository() -> FixtureRepository {
        FixtureRepository(
            projects: [],
            tasks: [
                TaskItem(id: "a", title: "Plan the garden", notes: "Tomatoes", createdAt: Self.now),
                TaskItem(id: "b", title: "Order seeds", createdAt: Self.now, position: 2),
            ],
            calendar: Fixtures.referenceCalendar, now: { Self.now })
    }

    /// One launch of the app with the detail and the comments of one task on screen.
    @MainActor
    private final class Launch {
        let store: TaskEditDraftStore
        let lists: TaskLists
        let detail: TaskDetailModel
        let comments: TaskCommentsModel
        private var runs: [Task<Void, Never>] = []

        init(_ repository: FixtureRepository, store: TaskEditDraftStore, task: TaskID = "a") {
            self.store = store
            lists = TaskLists(
                repository: repository, editDrafts: store, toastDuration: .seconds(60), now: { TaskEditDraftTests.now },
                calendar: Fixtures.referenceCalendar)
            detail = lists.detailModel(task)
            comments = lists.commentsModel(task, accountID: "account-me")
            runs = [Task { [detail] in await detail.run() }, Task { [comments] in await comments.run() }]
        }

        func opened() async -> Bool {
            await eventually { self.detail.phase == .loaded && self.comments.canCompose }
        }

        /// The process is gone: nothing of it runs or writes any more.
        func kill() {
            store.close()
            for run in runs { run.cancel() }
        }

        /// The screen closes, the app goes on.
        func closeScreen() async {
            for run in runs { run.cancel() }
            for run in runs { await run.value }
        }
    }

    private func launch(_ repository: FixtureRepository, files: QuickAddDraftFiles = .init()) async throws -> Launch {
        let launch = Launch(repository, store: TaskEditDraftStore(file: file, files: files))
        try #require(await launch.opened())
        return launch
    }

    private func titles(_ repository: FixtureRepository) async -> [String] {
        await repository.allTasks().map(\.title).sorted()
    }

    // MARK: Quit and background

    @Test("Quit saves the title, the notes and the subtask; the comment is kept, not sent")
    func quit() async throws {
        defer { cleanUp() }
        let repository = makeRepository()
        let first = try await launch(repository)
        #expect(!first.store.needsSaving)
        first.detail.titleDraft = "Plan the herb garden"
        first.detail.notesDraft = "Basil"
        first.detail.subtaskDraft = "Buy a hose"
        first.comments.draft = "Who has the key"
        #expect(first.store.needsSaving)

        #expect(await first.store.saveAll(addsSubtasks: true))
        first.kill()
        let task = try #require(await repository.task("a"))
        #expect(task.title == "Plan the herb garden")
        #expect(task.notes == "Basil")
        #expect(await titles(repository) == ["Buy a hose", "Order seeds", "Plan the herb garden"])
        #expect(await repository.pendingCommands().allSatisfy { $0.kind != .addComment })

        let second = try await launch(repository)
        defer { second.kill() }
        #expect(await eventually { second.comments.draft == "Who has the key" })
        // What was saved is not offered or added again.
        #expect(second.detail.subtaskDraft.isEmpty)
        #expect(second.detail.titleDraft == "Plan the herb garden")
        #expect(await second.comments.send())
        second.store.recordAll()
        #expect(TaskEditDraftStore(file: file).drafts(of: "a", for: second.detail).isEmpty)
    }

    @Test("Going to the background saves title and notes; subtask and comment stay in their fields and survive")
    func background() async throws {
        defer { cleanUp() }
        let repository = makeRepository()
        let first = try await launch(repository)
        first.detail.titleDraft = "Plan the herb garden"
        first.detail.notesDraft = "Basil"
        first.detail.subtaskDraft = "Buy a h"
        first.comments.draft = "Who has"

        #expect(await first.store.saveAll(addsSubtasks: false))
        #expect(await repository.task("a")?.title == "Plan the herb garden")
        #expect(await repository.task("a")?.notes == "Basil")
        #expect(first.detail.subtaskDraft == "Buy a h")
        #expect(first.comments.draft == "Who has")
        #expect(await repository.allTasks().count == 2)
        first.kill()

        let second = try await launch(repository)
        defer { second.kill() }
        #expect(await eventually { second.detail.subtaskDraft == "Buy a h" && second.comments.draft == "Who has" })
    }

    @Test("Ended before the saves ran: the edits are saved when the task opens again")
    func endedBeforeSaving() async throws {
        defer { cleanUp() }
        let repository = makeRepository()
        let first = try await launch(repository)
        first.detail.titleDraft = "Plan the herb garden"
        first.detail.notesDraft = "Basil"
        #expect(first.store.recordAll())
        first.kill()
        #expect(await repository.task("a")?.title == "Plan the garden")

        let second = try await launch(repository)
        defer { second.kill() }
        #expect(await eventually { second.detail.task?.title == "Plan the herb garden" })
        #expect(await eventually { second.detail.task?.notes == "Basil" })
        #expect(second.detail.noteConflict == nil)
        #expect(await eventually { !second.store.needsSaving })
        #expect(second.store.drafts(of: "a", for: second.comments).isEmpty)
    }

    @Test("A cleared title is left alone in the background, and nothing is written for unchanged text")
    func nothingToSave() async throws {
        defer { cleanUp() }
        let repository = makeRepository()
        let first = try await launch(repository)
        defer { first.kill() }
        #expect(await first.store.saveAll(addsSubtasks: false))
        #expect(!FileManager.default.fileExists(atPath: file.path))
        first.detail.titleDraft = ""
        #expect(await first.store.saveAll(addsSubtasks: false))
        #expect(first.detail.titleDraft.isEmpty)
        #expect(await repository.pendingCommands().isEmpty)
    }

    @Test("Quit waits for a subtask whose write is still running")
    func writeInProgress() async throws {
        defer { cleanUp() }
        let repository = makeRepository()
        let first = try await launch(repository)
        defer { first.kill() }
        first.detail.subtaskDraft = "Buy a hose"
        first.detail.leave()
        #expect(first.store.needsSaving)
        #expect(await first.store.saveAll(addsSubtasks: true))
        #expect(await titles(repository) == ["Buy a hose", "Order seeds", "Plan the garden"])
        #expect(await eventually { !first.store.needsSaving })
    }

    // MARK: Failures

    @Test("Failed writes keep title, notes and subtask on the device, and the next launch has them")
    func failedWrites() async throws {
        defer { cleanUp() }
        let repository = makeRepository()
        let first = try await launch(repository)
        first.detail.titleDraft = "Plan the herb garden"
        first.detail.notesDraft = "Basil"
        first.detail.subtaskDraft = "Buy a hose"
        await repository.setFailure(.throwing(.offline))
        #expect(await first.store.saveAll(addsSubtasks: true), "Not saved, but on disk")
        first.kill()
        #expect(await repository.pendingCommands().isEmpty)

        await repository.setFailure(nil)
        let second = try await launch(repository)
        defer { second.kill() }
        #expect(await eventually { second.detail.task?.title == "Plan the herb garden" })
        #expect(await eventually { second.detail.task?.notes == "Basil" })
        #expect(second.detail.subtaskDraft == "Buy a hose")
        #expect(await repository.allTasks().count == 2, "Added when the user leaves the field, not twice")
    }

    @Test("Retry stores a failed edit and takes it off the device")
    func retryClears() async throws {
        defer { cleanUp() }
        let repository = makeRepository()
        let first = try await launch(repository)
        defer { first.kill() }
        first.detail.subtaskDraft = "Buy a hose"
        await repository.setFailure(.throwingOnce(.offline))
        await first.detail.commitSubtask()
        #expect(first.detail.unfinishedEdit?.subtasks == ["Buy a hose"])
        #expect(TaskEditDraftStore(file: file).drafts(of: "a", for: first.comments).map(\.subtasks) == [["Buy a hose"]])

        await first.lists.undo.retry()
        #expect(await eventually { first.detail.subtasks.map(\.title) == ["Buy a hose"] })
        #expect(await eventually { first.detail.unfinishedEdit == nil })
        #expect(await eventually { TaskEditDraftStore(file: file).drafts(of: "a", for: first.comments).isEmpty })
    }

    @Test("Ended between storing a subtask and updating the device's copy: added once, not twice (audit C-6)")
    func subtaskStoredBeforeTheEnd() async throws {
        defer { cleanUp() }
        let base = makeRepository()
        let gate = WriteGate()
        let repository = FailingWritesRepository(
            base: base, beforeWrite: { _ in await gate.pass() }, fails: { _ in false })
        let store = TaskEditDraftStore(file: file)
        let lists = TaskLists(
            repository: repository, editDrafts: store, toastDuration: .seconds(60), now: { Self.now },
            calendar: Fixtures.referenceCalendar)
        let detail = lists.detailModel("a")
        let run = Task { await detail.run() }
        try #require(await eventually { detail.phase == .loaded })
        detail.subtaskDraft = "Buy a hose"
        let adding = Task { await detail.commitSubtask() }
        await gate.reached()
        // The app goes to the background while the subtask is being written…
        #expect(store.recordAll())
        // …and is ended right after the write, before the device's copy is updated.
        store.close()
        await gate.open()
        #expect(await adding.value)
        run.cancel()
        #expect(await titles(base) == ["Buy a hose", "Order seeds", "Plan the garden"])

        let second = try await launch(base)
        #expect(await staysTrue { second.detail.subtaskDraft.isEmpty })
        #expect(await second.store.saveAll(addsSubtasks: true))
        #expect(await titles(base) == ["Buy a hose", "Order seeds", "Plan the garden"])
        second.kill()

        // The same for a write that failed and was retried.
        let third = try await launch(base)
        third.detail.subtaskDraft = "Water the beds"
        await base.setFailure(.throwingOnce(.offline))
        #expect(!(await third.detail.commitSubtask()))
        #expect(third.store.recordAll())
        third.store.close()
        await third.lists.undo.retry()
        #expect(await eventually { third.detail.subtasks.map(\.title).contains("Water the beds") })
        third.kill()
        let fourth = try await launch(base)
        defer { fourth.kill() }
        #expect(await staysTrue { fourth.detail.subtaskDraft.isEmpty })
        #expect(await fourth.store.saveAll(addsSubtasks: true))
        #expect(await titles(base) == ["Buy a hose", "Order seeds", "Plan the garden", "Water the beds"])
    }

    @Test("A full disk: saved edits are fine, text that is nowhere else is reported")
    func diskFull() async throws {
        defer { cleanUp() }
        let repository = makeRepository()
        var files = QuickAddDraftFiles()
        files.write = { _, _ in throw DiskFull() }
        let first = try await launch(repository, files: files)
        defer { first.kill() }
        first.detail.titleDraft = "Plan the herb garden"
        #expect(!first.store.recordAll())
        #expect(await first.store.saveAll(addsSubtasks: true), "Nothing is unsaved any more")
        #expect(await repository.task("a")?.title == "Plan the herb garden")
        first.comments.draft = "Who has the key"
        #expect(!first.store.recordAll())
    }

    @Test("A file that can't be read is moved aside, not replaced")
    func unreadableFile() async throws {
        defer { cleanUp() }
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("damaged".utf8).write(to: file)
        let first = try await launch(makeRepository())
        defer { first.kill() }
        first.comments.draft = "Who has the key"
        #expect(first.store.recordAll())
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(names.count == 2)
        let aside = try #require(names.first { $0 != "drafts.json" })
        #expect(try Data(contentsOf: folder.appendingPathComponent(aside)) == Data("damaged".utf8))
        #expect(TaskEditDraftStore(file: file).drafts(of: "a", for: first.detail).map(\.comment) == ["Who has the key"])
    }

    // MARK: Other versions

    @Test("Values that changed elsewhere meanwhile are not written over")
    func changedElsewhere() async throws {
        defer { cleanUp() }
        let repository = makeRepository()
        let first = try await launch(repository)
        first.detail.titleDraft = "Plan the herb garden"
        first.detail.notesDraft = "Basil"
        #expect(first.store.recordAll())
        first.kill()
        var theirs = try #require(await repository.task("a"))
        theirs.title = "Plan the balcony"
        theirs.notes = "Chives"
        await repository.receiveRevision(theirs)

        let second = try await launch(repository)
        #expect(await eventually { second.detail.titleDraft == "Plan the herb garden" })
        #expect(second.detail.noteConflict == NoteDraftConflict(draft: "Basil", storedNotes: "Chives"))
        // Also not by leaving the app again.
        #expect(await second.store.saveAll(addsSubtasks: true))
        second.kill()
        #expect(await repository.task("a")?.title == "Plan the balcony")
        #expect(await repository.task("a")?.notes == "Chives")

        let third = try await launch(repository)
        defer { third.kill() }
        #expect(await eventually { third.detail.titleDraft == "Plan the herb garden" })
        let conflict = try #require(third.detail.noteConflict)
        await third.detail.resolveNoteConflict(conflict, keeping: .draft)
        // The user leaves the title field.
        await third.detail.commitTitle()
        #expect(await repository.task("a")?.title == "Plan the herb garden")
        #expect(await repository.task("a")?.notes == "Basil")
        #expect(!third.store.needsSaving)
    }

    @Test("A title that changes elsewhere while the user types is not written over without the user (audit C-4)")
    func titleChangedWhileTyping() async throws {
        defer { cleanUp() }
        let repository = makeRepository()
        let first = try await launch(repository)
        first.detail.titleDraft = "Plan the herb garden"
        var theirs = try #require(await repository.task("a"))
        theirs.title = "Plan the balcony"
        await repository.receiveRevision(theirs)
        #expect(await eventually { first.detail.task?.title == "Plan the balcony" })
        #expect(first.detail.titleDraft == "Plan the herb garden")
        // The draft names what it was typed over, not the newer title.
        #expect(first.detail.unfinishedEdit?.title?.base == "Plan the garden")
        // Going to the background saves nothing over it.
        #expect(await first.store.saveAll(addsSubtasks: false))
        #expect(await repository.task("a")?.title == "Plan the balcony")
        first.kill()

        // Neither does the next launch, which shows the draft.
        let second = try await launch(repository)
        #expect(await eventually { second.detail.titleDraft == "Plan the herb garden" })
        #expect(await second.store.saveAll(addsSubtasks: true))
        #expect(await repository.task("a")?.title == "Plan the balcony")
        // The user leaves the field: their choice.
        await second.detail.commitTitle()
        #expect(await repository.task("a")?.title == "Plan the herb garden")
        second.kill()
    }

    @Test("Typing on while the title is being saved is no change elsewhere")
    func typingWhileTitleSaves() async throws {
        let gate = WriteGate()
        let repository = FailingWritesRepository(
            base: makeRepository(), beforeWrite: { _ in await gate.pass() }, fails: { _ in false })
        let lists = TaskLists(
            repository: repository, editDrafts: TaskEditDraftStore(), toastDuration: .seconds(60),
            now: { Self.now }, calendar: Fixtures.referenceCalendar)
        let detail = lists.detailModel("a")
        let run = Task { await detail.run() }
        defer { run.cancel() }
        try #require(await eventually { detail.phase == .loaded })
        detail.titleDraft = "Plan the herb"
        let saving = Task { await detail.commitTitle() }
        await gate.reached()
        detail.titleDraft = "Plan the herb garden"
        await gate.open()
        await saving.value
        #expect(await eventually { detail.task?.title == "Plan the herb" })
        #expect(detail.unfinishedEdit?.title?.base == "Plan the herb")
        await detail.finishEdits(addsSubtask: false)
        #expect(await repository.base.task("a")?.title == "Plan the herb garden")
    }

    @Test("A title typed over and taken back does not replace the one that came from elsewhere")
    func titleTakenBack() async throws {
        defer { cleanUp() }
        let repository = makeRepository()
        let first = try await launch(repository)
        defer { first.kill() }
        first.detail.titleDraft = "Plan the garden party"
        var theirs = try #require(await repository.task("a"))
        theirs.title = "Plan the balcony"
        await repository.receiveRevision(theirs)
        #expect(await eventually { first.detail.task?.title == "Plan the balcony" })

        // Deleted again up to a space, which a title never keeps.
        first.detail.titleDraft = "Plan the garden "
        #expect(!first.store.needsSaving)
        await first.detail.commitTitle()
        #expect(await repository.task("a")?.title == "Plan the balcony")
        #expect(first.detail.titleDraft == "Plan the balcony")
        #expect(first.lists.undo.toast == nil)

        // The next edit is saved as usual.
        first.detail.titleDraft = "Plan the balcony boxes"
        await first.detail.commitTitle()
        #expect(await repository.task("a")?.title == "Plan the balcony boxes")

        // Taken back before the field is left: it follows the task again.
        first.detail.titleDraft = "Plan the balcony boxes now"
        theirs = try #require(await repository.task("a"))
        theirs.title = "Plan the roof"
        await repository.receiveRevision(theirs)
        #expect(await eventually { first.detail.task?.title == "Plan the roof" })
        first.detail.titleDraft = "Plan the balcony boxes"
        theirs.title = "Plan the roof garden"
        await repository.receiveRevision(theirs)
        #expect(await eventually { first.detail.titleDraft == "Plan the roof garden" })
    }

    @Test("Taking back a failed title edit still keeps the revision from the other device")
    func titleTakenBackAfterFailure() async throws {
        defer { cleanUp() }
        let repository = makeRepository()
        let first = try await launch(repository)
        defer { first.kill() }
        first.detail.titleDraft = "Plan the garden party"
        var theirs = try #require(await repository.task("a"))
        theirs.title = "Plan the balcony"
        await repository.receiveRevision(theirs)
        try #require(await eventually { first.detail.task?.title == "Plan the balcony" })
        await repository.setFailure(.throwingOnce(.offline))
        await first.detail.commitTitle()
        try #require(first.lists.undo.failure != nil)
        #expect(first.detail.unfinishedEdit?.title?.base == "Plan the garden")
        first.detail.titleDraft = "Plan the garden"
        await first.detail.commitTitle()
        #expect(first.detail.titleDraft == "Plan the balcony")
        #expect(await repository.task("a")?.title == "Plan the balcony")
        #expect(await repository.pendingCommands().isEmpty)
        #expect(first.detail.unfinishedEdit?.title == nil)
    }

    @Test("A title taken back while it is being saved is an edit of the saved one, and is saved too")
    func titleTakenBackDuringSave() async throws {
        let gate = WriteGate()
        let repository = FailingWritesRepository(
            base: makeRepository(), beforeWrite: { _ in await gate.pass() }, fails: { _ in false })
        let lists = TaskLists(
            repository: repository, editDrafts: TaskEditDraftStore(), toastDuration: .seconds(60),
            now: { Self.now }, calendar: Fixtures.referenceCalendar)
        let detail = lists.detailModel("a")
        let run = Task { await detail.run() }
        defer { run.cancel() }
        try #require(await eventually { detail.phase == .loaded })
        detail.titleDraft = "Plan the herb garden"
        let saving = Task { await detail.commitTitle() }
        await gate.reached()
        detail.titleDraft = "Plan the garden"
        await gate.open()
        await saving.value
        #expect(await eventually { detail.task?.title == "Plan the herb garden" })
        #expect(detail.titleDraft == "Plan the garden")
        #expect(detail.unfinishedEdit?.title?.base == "Plan the herb garden")
        await detail.finishEdits(addsSubtask: false)
        #expect(await repository.base.task("a")?.title == "Plan the garden")
    }

    @Test("Edits restored at the next launch and taken back there leave the other versions and the device's file alone")
    func takenBackAfterRelaunch() async throws {
        defer { cleanUp() }
        let repository = makeRepository()
        let first = try await launch(repository)
        first.detail.titleDraft = "Plan the herb garden"
        first.detail.notesDraft = "Tomatoes and basil"
        var theirs = try #require(await repository.task("a"))
        theirs.title = "Plan the balcony"
        theirs.notes = "Chives"
        await repository.receiveRevision(theirs)
        #expect(await eventually { first.detail.noteConflict != nil })
        #expect(await first.store.saveAll(addsSubtasks: false))
        first.kill()

        let second = try await launch(repository)
        #expect(await eventually { second.detail.titleDraft == "Plan the herb garden" })
        #expect(second.detail.noteConflict == NoteDraftConflict(draft: "Tomatoes and basil", storedNotes: "Chives"))
        second.detail.titleDraft = "Plan the garden"
        second.detail.notesDraft = "Tomatoes"
        #expect(await second.store.saveAll(addsSubtasks: false))
        #expect(TaskEditDraftStore(file: file).drafts(of: "a", for: second.comments).isEmpty)
        await second.detail.commitTitle()
        second.kill()
        #expect(await repository.task("a")?.title == "Plan the balcony")
        #expect(await repository.task("a")?.notes == "Chives")

        let third = try await launch(repository)
        defer { third.kill() }
        #expect(await staysTrue { third.detail.titleDraft == "Plan the balcony" })
        #expect(third.detail.notesDraft == "Chives")
        #expect(third.detail.noteConflict == nil)
    }

    @Test("A title that an earlier build kept after it was taken back is dropped, not put into the field")
    func titleTakenBackInEarlierBuild() async throws {
        struct Stored: Encodable {
            var version = 1
            var drafts: [TaskEditDraft]
        }
        defer { cleanUp() }
        let kept = TaskEditDraft(
            id: UUID(), taskID: "a", title: TaskEditDraft.Edit(text: "Plan the terrace", base: "Plan the terrace"))
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(Stored(drafts: [kept])).write(to: file)

        let first = try await launch(makeRepository())
        defer { first.kill() }
        #expect(await eventually { first.store.drafts(of: "a", for: first.comments).isEmpty })
        #expect(first.detail.titleDraft == "Plan the garden")
        #expect(first.detail.unfinishedEdit == nil)
    }

    @Test("Text of an encrypted note is not written to the device")
    func encrypted() async throws {
        defer { cleanUp() }
        let repository = makeRepository()
        let first = try await launch(repository)
        defer { first.kill() }
        first.detail.notesDraft = "Basil"
        #expect(first.store.recordAll())
        var theirs = try #require(await repository.task("a"))
        theirs.notes = Self.cipher
        await repository.receiveRevision(theirs)
        #expect(await eventually { first.detail.unsavedNoteDraft == "Basil" })
        #expect(first.store.recordAll())
        #expect(try !String(contentsOf: file, encoding: .utf8).contains("Basil"))
    }

    @Test("A task that is gone takes its drafts along")
    func missingTask() async throws {
        defer { cleanUp() }
        let repository = makeRepository()
        let first = try await launch(repository)
        first.comments.draft = "Who has the key"
        #expect(first.store.recordAll())
        first.kill()

        let store = TaskEditDraftStore(file: file)
        await store.removeDrafts(ofTasksMissingIn: repository)
        #expect(store.drafts(of: "a", for: first.detail).count == 1)
        await store.removeDrafts(ofTasksMissingIn: OpenTodoFeaturesTests.makeRepository(empty: true))
        #expect(store.drafts(of: "a", for: first.detail).isEmpty)
        #expect(try !String(contentsOf: file, encoding: .utf8).contains("Who has the key"))
    }

    // MARK: Screens and accounts

    @Test("An unsent comment is back when the task opens again, and never on another task")
    func commentAfterLeaving() async throws {
        let repository = makeRepository()
        let store = TaskEditDraftStore()
        let first = Launch(repository, store: store)
        try #require(await first.opened())
        first.comments.draft = "Who has the key"
        // Another window on the same task does not take the text away.
        let window = Launch(repository, store: store)
        try #require(await window.opened())
        #expect(window.comments.draft.isEmpty)
        await window.closeScreen()
        await first.closeScreen()

        let other = Launch(repository, store: store, task: "b")
        try #require(await other.opened())
        #expect(await staysTrue { other.comments.draft.isEmpty })
        let again = Launch(repository, store: store)
        #expect(await eventually { again.comments.draft == "Who has the key" })
        await other.closeScreen()
        await again.closeScreen()
    }

    @Test("A comment being written follows the copy that takes the task's place (audit C-5)")
    func commentFollowsCopy() async throws {
        let sample = Fixtures.teamSample(.english)
        let repository = FixtureRepository(
            projects: sample.data.projects, tasks: sample.data.tasks, sections: sample.data.sections,
            labels: sample.data.labels, calendar: Fixtures.referenceCalendar, now: { Self.now }, team: sample.team)
        let store = TaskEditDraftStore()
        let lists = TaskLists(
            repository: repository, editDrafts: store, toastDuration: .seconds(60), now: { Self.now },
            calendar: Fixtures.referenceCalendar)
        let listsRun = Task { await lists.run() }
        defer { listsRun.cancel() }
        let renovation = ProjectID("fixture-en-renovation")
        let milk = Fixtures.SampleTask.buyMilk.id(.english)
        let detail = lists.detailModel(milk)
        let comments = lists.commentsModel(milk, accountID: "account-me")
        let detailRun = Task { await detail.run() }
        defer { detailRun.cancel() }
        let commentsRun = Task { await comments.run() }
        try #require(
            await eventually { detail.phase == .loaded && comments.canCompose && lists.team.team.sharesProjects })
        comments.draft = "Who has the key"

        // Into a shared project: a copy takes the task's place, the detail follows it, and
        // the screen builds the copy's comments (`.id(task.id)`) while the old ones close.
        await detail.moveToProject(renovation)
        try #require(await eventually { detail.taskID != milk && detail.task?.id == detail.taskID })
        let copy = lists.commentsModel(detail.taskID, accountID: "account-me")
        let copyRun = Task { await copy.run() }
        commentsRun.cancel()
        await commentsRun.value
        #expect(await eventually { copy.draft == "Who has the key" })
        // Once, not twice: the old field holds nothing any more.
        #expect(store.unsavedEditCount == 1)
        copy.draft = ""
        copyRun.cancel()
        await copyRun.value
        #expect(store.unsavedEditCount == 0)

        // Without the detail, the comments see the task go themselves.
        let plumber = try #require(await repository.task(Fixtures.SampleTask.callPlumber.id(.english)))
        let alone = lists.commentsModel(plumber.id, accountID: "account-me")
        let aloneRun = Task { await alone.run() }
        try #require(await eventually { alone.canCompose })
        alone.draft = "Ask about Tuesday"
        try #require(await lists.move(plumber, toProject: renovation))
        let plumberCopy = try #require(await repository.replacement(of: plumber.id))
        #expect(await eventually { alone.task == nil })
        aloneRun.cancel()
        await aloneRun.value
        let reopened = lists.commentsModel(plumberCopy, accountID: "account-me")
        let reopenedRun = Task { await reopened.run() }
        defer { reopenedRun.cancel() }
        #expect(await eventually { reopened.draft == "Ask about Tuesday" })
    }

    @Test("A closed account's editors write nothing, not even into a deleted folder")
    func closedStore() async throws {
        defer { cleanUp() }
        let first = try await launch(makeRepository())
        first.comments.draft = "Who has the key"
        first.detail.titleDraft = "Plan the herb garden"
        #expect(first.store.recordAll())
        first.store.close()
        cleanUp()
        #expect(!first.store.needsSaving)
        #expect(await first.store.saveAll(addsSubtasks: true))
        first.comments.keepDraft()
        await first.detail.commitTitle()
        await first.closeScreen()
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test("The store follows the account: its own folder, closed and deleted at sign-out, empty for the next one")
    func accounts() async throws {
        let setup = try await AccountSwitchTests.setUp(unsent: 0)
        defer { setup.cleanUp() }
        let store = try #require(setup.session.taskEditDrafts)
        let launch = Launch(makeRepository(), store: store)
        try #require(await launch.opened())
        launch.comments.draft = "Private to the first account"
        #expect(store.recordAll())
        #expect(FileManager.default.fileExists(atPath: setup.folder.taskEditDrafts.path))

        try await AccountSwitchTests.renew(setup, as: "user-2")
        #expect(await eventually { setup.session.gate.accountSwitchRequest != nil })
        setup.session.gate.confirmAccountSwitch()
        #expect(store.isClosed)
        #expect(await eventually { setup.opened.repositories.count == 2 })
        launch.comments.draft = "Typed in the old window"
        await launch.closeScreen()
        #expect(!FileManager.default.fileExists(atPath: setup.folder.url.path))

        let next = try #require(setup.session.taskEditDrafts)
        #expect(next !== store)
        #expect(next.drafts(of: "a", for: launch.detail).isEmpty)
    }
}
