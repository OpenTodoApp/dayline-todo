import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

/// A note draft and the server (issue #27): another device saves a revision of the note,
/// or turns it into a document, while this device is editing it. The task detail's model
/// is the iPhone screen's and the Mac inspector's alike; the tests follow what each does
/// with it (the iPhone saves the notes when their field loses the focus, the Mac also
/// when another task is selected). Invented notes only.
@Suite("Task detail note drafts and other devices (issue #27)")
@MainActor
struct TaskDetailNoteDraftTests {
    nonisolated static let now = Fixtures.referenceDate
    nonisolated static let project = Project(id: "garden", name: "Synthetic garden")
    /// The text both devices start from.
    nonisolated static let start = "Water the tomato plants."
    /// This device's edit.
    nonisolated static let mine = "Water the tomato plants.\n\n- [ ] Buy a hose"
    /// The other device's edit of the same text.
    nonisolated static let theirs = "Water the tomato plants every evening."
    nonisolated static let otherNotes = "Basil and chives."
    nonisolated static let cipherNotes = "enc:v1:bm90ZXMtY2lwaGVydGV4dA"

    init() async { await rushIsOver() }

    private func makeRepository() -> FixtureRepository {
        let tasks = [
            TaskItem(
                id: "note", title: "Plan the garden", notes: Self.start, projectID: Self.project.id,
                createdAt: Self.now),
            TaskItem(
                id: "other", title: "Order seeds", notes: Self.otherNotes, projectID: Self.project.id,
                createdAt: Self.now, position: 2),
        ]
        return FixtureRepository(
            projects: [Self.project], tasks: tasks, calendar: Fixtures.referenceCalendar, now: { Self.now })
    }

    /// A detail of the task on `lists`, found and followed.
    private func open(_ id: TaskID, _ lists: TaskLists) async -> (TaskDetailModel, Task<Void, Never>) {
        let model = lists.detailModel(id)
        let run = Task { await model.run() }
        _ = await eventually { model.phase == .loaded }
        return (model, run)
    }

    /// Another device saves `notes` for the task, and a sync brings its revision.
    private func otherDeviceSaves(_ notes: String?, in repository: FixtureRepository) async throws {
        var revised = try #require(await repository.task("note"))
        revised.notes = notes
        await repository.receiveRevision(revised)
    }

    /// The detail of "note" with this device's edit in the field and the other device's
    /// revision stored: two distinct edits of the same starting text.
    private func openWithBothEdits(
        _ repository: FixtureRepository, _ lists: TaskLists
    ) async throws -> (TaskDetailModel, Task<Void, Never>) {
        let (detail, run) = await open("note", lists)
        detail.notesDraft = Self.mine
        try await otherDeviceSaves(Self.theirs, in: repository)
        _ = await eventually { detail.task?.notes == Self.theirs }
        return (detail, run)
    }

    // MARK: The conflict

    @Test("Two edits of the same text: the other device's revision is not written over and the draft is not dropped")
    func bothVersionsAreKept() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = await open("note", lists)
        defer { detailRun.cancel() }
        #expect(detail.notesDraft == Self.start)
        #expect(detail.noteConflict == nil)

        // This device edits the text. Before its field is left, another device saves its
        // own edit of the same text.
        detail.notesDraft = Self.mine
        try await otherDeviceSaves(Self.theirs, in: repository)
        #expect(await eventually { detail.task?.notes == Self.theirs })

        // Both versions are there, and the draft is still in the field.
        let conflict = try #require(detail.noteConflict)
        #expect(conflict.draft == Self.mine)
        #expect(conflict.storedNotes == Self.theirs)
        #expect(detail.notesDraft == Self.mine)

        // Leaving the field saves nothing. Before issue #27 the draft replaced the
        // revision here, without a word.
        await detail.commitNotes()
        #expect(await repository.task("note")?.notes == Self.theirs)
        #expect(await repository.pendingCommands().isEmpty)
        #expect(lists.undo.toast == nil)
        #expect(detail.noteConflict == conflict)
        #expect(detail.notesDraft == Self.mine)
    }

    @Test("Keep My Draft saves the draft in place of the other version, and Undo brings that version back")
    func keepDraft() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = try await openWithBothEdits(repository, lists)
        defer { detailRun.cancel() }
        let conflict = try #require(detail.noteConflict)

        await detail.resolveNoteConflict(conflict, keeping: .draft)
        #expect(await repository.task("note")?.notes == Self.mine)
        #expect(detail.noteConflict == nil)
        #expect(detail.notesDraft == Self.mine)
        #expect(lists.undo.toast?.action == .notesChanged)
        #expect(lists.noteDrafts.draft(of: "note") == nil)

        await lists.undo.undo()
        #expect(await eventually { detail.notesDraft == Self.theirs })
        #expect(await repository.task("note")?.notes == Self.theirs)
        #expect(detail.noteConflict == nil)
    }

    @Test("A failed Keep My Draft still offers both versions after reopening the task")
    func failedConflictSave() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = try await openWithBothEdits(repository, lists)
        let conflict = try #require(detail.noteConflict)
        await repository.setFailure(.throwingOnce(.offline))
        await detail.resolveNoteConflict(conflict, keeping: .draft)
        #expect(detail.noteConflict == conflict)
        await detail.commitNotes()
        detailRun.cancel()
        #expect(await repository.task("note")?.notes == Self.theirs)
        #expect(await repository.pendingCommands().isEmpty)

        let (again, againRun) = await open("note", lists)
        defer { againRun.cancel() }
        #expect(again.noteConflict == conflict)
        await again.resolveNoteConflict(conflict, keeping: .draft)
        #expect(await repository.task("note")?.notes == Self.mine)
        #expect(lists.noteDrafts.draft(of: "note") == nil)
    }

    @Test("Keep Other Version drops the draft and writes nothing; the next edit saves as usual")
    func keepStoredVersion() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = try await openWithBothEdits(repository, lists)
        defer { detailRun.cancel() }
        let conflict = try #require(detail.noteConflict)

        await detail.resolveNoteConflict(conflict, keeping: .stored)
        #expect(detail.notesDraft == Self.theirs)
        #expect(detail.noteConflict == nil)
        #expect(await repository.task("note")?.notes == Self.theirs)
        #expect(await repository.pendingCommands().isEmpty)
        #expect(lists.undo.toast == nil)
        #expect(lists.noteDrafts.draft(of: "note") == nil)

        let next = Self.theirs + "\nAnd the basil."
        detail.notesDraft = next
        await detail.commitNotes()
        #expect(await repository.task("note")?.notes == next)
        #expect(detail.noteConflict == nil)
    }

    @Test("Cancel keeps both versions, and a choice for versions that changed since does nothing")
    func cancellation() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = try await openWithBothEdits(repository, lists)
        defer { detailRun.cancel() }
        let shown = try #require(detail.noteConflict)

        // The sheet is closed without a choice; the field is left again and again.
        await detail.commitNotes()
        await detail.commitNotes()
        #expect(detail.noteConflict == shown)
        #expect(await repository.task("note")?.notes == Self.theirs)

        // The draft is still the user's to edit.
        let longer = Self.mine + "\n- [ ] Mulch"
        detail.notesDraft = longer
        #expect(detail.noteConflict?.draft == longer)
        #expect(detail.noteConflict?.storedNotes == Self.theirs)

        // The other device saves once more while the first two versions are on screen:
        // the choice made for those is not applied to a version nobody saw.
        let latest = "Water the tomato plants at dawn."
        try await otherDeviceSaves(latest, in: repository)
        #expect(await eventually { detail.noteConflict?.storedNotes == latest })
        await detail.resolveNoteConflict(shown, keeping: .draft)
        await detail.resolveNoteConflict(shown, keeping: .stored)
        #expect(await repository.task("note")?.notes == latest)
        #expect(await repository.pendingCommands().isEmpty)
        #expect(detail.notesDraft == longer)
        #expect(detail.noteConflict?.draft == longer)
    }

    // MARK: Normal saves and reconnection

    @Test("Normal saves: an own save, another field changed elsewhere and the same text typed twice are no conflict")
    func normalSaves() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = await open("note", lists)
        defer { detailRun.cancel() }

        detail.notesDraft = Self.mine
        await detail.commitNotes()
        #expect(await repository.task("note")?.notes == Self.mine)
        #expect(lists.undo.toast?.action == .notesChanged)
        #expect(detail.noteConflict == nil)
        #expect(lists.noteDrafts.draft(of: "note") == nil)

        // Another device renames the task while the note is edited: the note it stored is
        // still the one the draft started from.
        let longer = Self.mine + "\n- [ ] Stakes"
        detail.notesDraft = longer
        var renamed = try #require(await repository.task("note"))
        renamed.title = "Plan the kitchen garden"
        await repository.receiveRevision(renamed)
        #expect(await eventually { detail.task?.title == "Plan the kitchen garden" })
        #expect(detail.noteConflict == nil)
        #expect(detail.notesDraft == longer)
        await detail.commitNotes()
        #expect(await repository.task("note")?.notes == longer)
        #expect(await repository.task("note")?.title == "Plan the kitchen garden")

        // Both devices typed the same text: there is nothing to choose and nothing to write.
        detail.notesDraft = Self.theirs
        try await otherDeviceSaves(Self.theirs, in: repository)
        #expect(await eventually { detail.task?.notes == Self.theirs })
        #expect(detail.noteConflict == nil)
        await detail.commitNotes()
        #expect(await repository.task("note")?.notes == Self.theirs)
        #expect(detail.unsavedNoteDraft == nil)
    }

    @Test("Reconnection: an own offline save is no conflict; a revision the sync brings then meets the draft")
    func reconnection() async throws {
        let repository = makeRepository()
        await repository.setOffline(true)
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = await open("note", lists)
        defer { detailRun.cancel() }

        // Offline, a save waits to be sent, and the user goes on typing.
        detail.notesDraft = Self.mine
        await detail.commitNotes()
        #expect(await repository.pendingCommands().count == 1)
        let longer = Self.mine + "\n- [ ] Stakes"
        detail.notesDraft = longer

        // Back online the own change is sent: it is not another device's revision.
        await repository.setOffline(false)
        #expect(await repository.pendingCommands().isEmpty)
        #expect(await eventually { detail.task?.syncState == .synced })
        #expect(detail.noteConflict == nil)
        #expect(detail.notesDraft == longer)

        // The same sync brings what another device saved meanwhile.
        try await otherDeviceSaves(Self.theirs, in: repository)
        #expect(await eventually { detail.noteConflict != nil })
        let conflict = try #require(detail.noteConflict)
        #expect(conflict.draft == longer)
        #expect(conflict.storedNotes == Self.theirs)
        await detail.commitNotes()
        #expect(await repository.task("note")?.notes == Self.theirs)

        await detail.resolveNoteConflict(conflict, keeping: .draft)
        #expect(await repository.task("note")?.notes == longer)
        #expect(await repository.pendingCommands().isEmpty)
        #expect(detail.noteConflict == nil)
    }

    // MARK: Typing that is taken back

    @Test("Typing taken back after the note changed elsewhere: leaving the field keeps the revision and shows it")
    func takenBack() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = try await openWithBothEdits(repository, lists)
        defer { detailRun.cancel() }
        #expect(detail.noteConflict != nil)

        // Deleted again, undone in the field, or a composition that was cancelled: the text
        // is the one the edit started from, not a wish to have it back.
        detail.notesDraft = Self.start
        #expect(detail.noteConflict == nil)
        await detail.commitNotes()
        #expect(await repository.task("note")?.notes == Self.theirs)
        #expect(lists.undo.toast == nil)
        #expect(detail.notesDraft == Self.theirs)
        #expect(detail.noteConflict == nil)
        #expect(lists.noteDrafts.draft(of: "note") == nil)

        // The next edit is one of the revision: saved as usual, and Undo brings it back.
        let next = Self.theirs + "\nAnd the basil."
        detail.notesDraft = next
        #expect(detail.noteConflict == nil)
        await detail.commitNotes()
        #expect(await repository.task("note")?.notes == next)
        await lists.undo.undo()
        #expect(await repository.task("note")?.notes == Self.theirs)
    }

    @Test("Text typed into an empty note and deleted again does not clear a note added elsewhere")
    func takenBackInEmptyNote() async throws {
        let repository = makeRepository()
        try await otherDeviceSaves(nil, in: repository)
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = await open("note", lists)
        defer { detailRun.cancel() }
        #expect(detail.notesDraft == "")

        detail.notesDraft = "Buy a hose"
        try await otherDeviceSaves(Self.theirs, in: repository)
        #expect(await eventually { detail.noteConflict != nil })
        detail.notesDraft = ""
        await detail.commitNotes()
        #expect(await repository.task("note")?.notes == Self.theirs)
        #expect(detail.notesDraft == Self.theirs)
    }

    @Test("Any other text is still an edit: a cleared note and an older version wait for the user's choice")
    func deliberateEdits() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = await open("note", lists)
        defer { detailRun.cancel() }
        // This device's saved note is what the next edit starts from.
        detail.notesDraft = Self.mine
        await detail.commitNotes()
        detail.notesDraft = Self.mine + "\n- [ ] Stakes"
        try await otherDeviceSaves(Self.theirs, in: repository)
        #expect(await eventually { detail.noteConflict != nil })

        for draft in ["", Self.start] {
            detail.notesDraft = draft
            await detail.commitNotes()
            #expect(await repository.task("note")?.notes == Self.theirs)
            #expect(detail.noteConflict?.draft == draft)
            #expect(detail.noteConflict?.storedNotes == Self.theirs)
        }
        let conflict = try #require(detail.noteConflict)
        await detail.resolveNoteConflict(conflict, keeping: .draft)
        #expect(await repository.task("note")?.notes == Self.start)
    }

    @Test("Undo while typing on, then the typing is taken back: the undone save does not return")
    func takenBackAfterUndo() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = await open("note", lists)
        defer { detailRun.cancel() }
        detail.notesDraft = Self.mine
        await detail.commitNotes()
        detail.notesDraft = Self.mine + "\n- [ ] Stakes"
        await lists.undo.undo()
        #expect(await eventually { detail.noteConflict?.storedNotes == Self.start })

        detail.notesDraft = Self.mine
        await detail.commitNotes()
        #expect(await repository.task("note")?.notes == Self.start)
        #expect(detail.notesDraft == Self.start)
    }

    @Test("Typing taken back while it is being saved is an edit of the saved note, and is saved too")
    func takenBackDuringSave() async throws {
        let base = makeRepository()
        let gate = WriteGate()
        let repository = FailingWritesRepository(
            base: base, beforeWrite: { _ in await gate.pass() }, fails: { _ in false })
        let lists = TaskLists(
            repository: repository, toastDuration: .seconds(60), now: { Self.now },
            calendar: Fixtures.referenceCalendar)
        let (detail, detailRun) = await open("note", lists)
        defer { detailRun.cancel() }
        detail.notesDraft = Self.mine
        let saving = Task { await detail.commitNotes() }
        await gate.reached()
        detail.notesDraft = Self.start
        await gate.open()
        await saving.value

        #expect(await eventually { detail.task?.notes == Self.mine })
        #expect(detail.notesDraft == Self.start)
        #expect(detail.noteConflict == nil)
        await detail.commitNotes()
        #expect(await base.task("note")?.notes == Self.start)
        #expect(detail.notesDraft == Self.start)
    }

    @Test("A kept draft that is taken back after reopening the task leaves the revision and is kept no longer")
    func takenBackAfterReopening() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = try await openWithBothEdits(repository, lists)
        await detail.commitNotes()
        detailRun.cancel()
        await detailRun.value

        // Another task is selected right after the typing was taken back.
        let (again, againRun) = await open("note", lists)
        #expect(again.noteConflict?.draft == Self.mine)
        again.notesDraft = Self.start
        again.leave()
        againRun.cancel()
        await againRun.value
        #expect(await eventually { lists.noteDrafts.draft(of: "note") == nil })
        #expect(await repository.task("note")?.notes == Self.theirs)

        let (last, lastRun) = await open("note", lists)
        defer { lastRun.cancel() }
        #expect(last.notesDraft == Self.theirs)
        #expect(last.noteConflict == nil)
    }

    @Test("A kept draft whose note is back at its starting text: once taken back, the next edit is saved unasked")
    func takenBackHeldDraft() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = try await openWithBothEdits(repository, lists)
        await detail.commitNotes()
        detailRun.cancel()
        await detailRun.value
        try await otherDeviceSaves(Self.start, in: repository)

        let (again, againRun) = await open("note", lists)
        defer { againRun.cancel() }
        #expect(again.noteConflict?.draft == Self.mine)
        #expect(again.noteConflict?.storedNotes == Self.start)
        again.notesDraft = Self.start
        await again.commitNotes()
        again.notesDraft = Self.mine
        #expect(again.noteConflict == nil)
        await again.commitNotes()
        #expect(await repository.task("note")?.notes == Self.mine)
    }

    // MARK: A note that becomes read-only

    @Test("A note that becomes a document during editing: the draft can be copied, the document is untouched")
    func becomesDocument() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = await open("note", lists)
        defer { detailRun.cancel() }

        detail.notesDraft = Self.mine
        let documentText = "Water the tomato plants.\n\nShared plan from the web app."
        var document = try #require(await repository.task("note"))
        document.notes = documentText
        document.serverFacts.hasNoteDocument = true
        await repository.receiveRevision(document)
        #expect(await eventually { detail.task?.canEditNotes == false })

        // The field shows the document, never the typed text in its place.
        #expect(detail.notesDraft == documentText)
        #expect(detail.unsavedNoteDraft == Self.mine)
        #expect(detail.noteConflict == nil)
        let task = try #require(detail.task)
        #expect(TaskDetailNotesMode(task: task, draft: detail.notesDraft, isEditing: true, isReadOnly: false)
            == .formatted(canEdit: false))

        // Leaving the field, or the task, writes nothing.
        await detail.commitNotes()
        #expect(await repository.task("note")?.notes == documentText)
        #expect(await repository.pendingCommands().isEmpty)
        #expect(detail.unsavedNoteDraft == Self.mine)
        #expect(lists.noteDrafts.draft(of: "note")?.unsaved == Self.mine)

        // Copied or not needed: the user drops it.
        detail.discardUnsavedNoteDraft()
        #expect(detail.unsavedNoteDraft == nil)
        #expect(lists.noteDrafts.draft(of: "note") == nil)
        #expect(await repository.task("note")?.notes == documentText)
    }

    @Test("A note that is encrypted during editing: no ciphertext in the field, the typed text can be copied")
    func becomesEncrypted() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = await open("note", lists)
        defer { detailRun.cancel() }

        detail.notesDraft = Self.mine
        try await otherDeviceSaves(Self.cipherNotes, in: repository)
        #expect(await eventually { detail.task?.areNotesEncrypted == true })
        #expect(detail.notesDraft == "")
        #expect(detail.unsavedNoteDraft == Self.mine)
        await detail.commitNotes()
        #expect(await repository.task("note")?.notes == Self.cipherNotes)
        #expect(await repository.pendingCommands().isEmpty)
    }

    @Test("Access decides: a view-only project sets the draft aside, and a task out of reach keeps nothing of it")
    func access() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = await open("note", lists)
        defer { detailRun.cancel() }

        // The project is archived on another device while the note is edited: the user
        // can still read the task, so the typed text is offered for copying.
        detail.notesDraft = Self.mine
        await repository.setArchived(true, of: Self.project.id)
        #expect(await eventually { detail.isReadOnly })
        #expect(detail.noteConflict == nil)
        await detail.commitNotes()
        #expect(detail.unsavedNoteDraft == Self.mine)
        #expect(detail.notesDraft == Self.start)
        #expect(await repository.task("note")?.notes == Self.start)
        #expect(await repository.pendingCommands().isEmpty)
        #expect(lists.noteDrafts.draft(of: "note")?.unsaved == Self.mine)

        // The task leaves the account (its shared project is gone): the draft holds text
        // of a note the user may no longer read, so nothing of it stays.
        await repository.simulatePurge(of: "note")
        #expect(await eventually { detail.phase == .missing })
        #expect(detail.unsavedNoteDraft == nil)
        #expect(detail.noteConflict == nil)
        #expect(detail.notesDraft == "")
        #expect(lists.noteDrafts.draft(of: "note") == nil)
        await detail.commitNotes()
        #expect(await repository.pendingCommands().isEmpty)
    }

    @Test("A task that goes out of reach with an unsettled conflict takes the draft with it")
    func conflictOutOfReach() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = try await openWithBothEdits(repository, lists)
        defer { detailRun.cancel() }
        let conflict = try #require(detail.noteConflict)
        await detail.commitNotes()
        #expect(lists.noteDrafts.draft(of: "note")?.draft == Self.mine)

        await repository.simulatePurge(of: "note")
        #expect(await eventually { detail.phase == .missing })
        #expect(detail.noteConflict == nil)
        #expect(lists.noteDrafts.draft(of: "note") == nil)
        // A choice made on a sheet that was still open writes nothing.
        await detail.resolveNoteConflict(conflict, keeping: .draft)
        #expect(await repository.pendingCommands().isEmpty)
        #expect(await repository.allTasks().contains { $0.id == "note" } == false)
    }

    @Test("Access loss removes a conflicted draft even after leaving the detail")
    func purgeAfterDismissal() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, observation) = try await openWithBothEdits(repository, lists)
        await detail.commitNotes()
        observation.cancel()
        await observation.value
        #expect(lists.noteDrafts.draft(of: "note")?.draft == Self.mine)
        await repository.simulatePurge(of: "note")
        #expect(await eventually { lists.noteDrafts.draft(of: "note") == nil })
    }

    // MARK: Another task, another account

    @Test("Selecting another task neither saves nor loses an unsettled draft, and never shows it on the other task")
    func taskSwitch() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = try await openWithBothEdits(repository, lists)

        // The Mac's inspector saves what was typed when another task is selected; the
        // iPhone's detail saves the field that had the focus when it closes.
        await detail.commitTitle()
        await detail.commitNotes()
        await detail.commitSubtask()
        detailRun.cancel()
        #expect(await repository.task("note")?.notes == Self.theirs)
        #expect(await repository.pendingCommands().isEmpty)

        let (other, otherRun) = await open("other", lists)
        #expect(other.notesDraft == Self.otherNotes)
        #expect(other.noteConflict == nil)
        #expect(other.unsavedNoteDraft == nil)
        await other.commitNotes()
        otherRun.cancel()
        #expect(await repository.task("other")?.notes == Self.otherNotes)

        // Back on the first task, both versions wait for the choice.
        let (again, againRun) = await open("note", lists)
        defer { againRun.cancel() }
        let conflict = try #require(again.noteConflict)
        #expect(conflict.draft == Self.mine)
        #expect(conflict.storedNotes == Self.theirs)
        #expect(again.notesDraft == Self.mine)
        await again.commitNotes()
        #expect(await repository.task("note")?.notes == Self.theirs)

        await again.resolveNoteConflict(conflict, keeping: .draft)
        #expect(await repository.task("note")?.notes == Self.mine)
        #expect(lists.noteDrafts.draft(of: "note") == nil)
    }

    @Test("A draft kept for a note that is a document by the time its task is opened again can only be copied")
    func reopenedAsDocument() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = try await openWithBothEdits(repository, lists)
        await detail.commitNotes()
        detailRun.cancel()

        var document = try #require(await repository.task("note"))
        document.serverFacts.hasNoteDocument = true
        await repository.receiveRevision(document)

        let (again, againRun) = await open("note", lists)
        defer { againRun.cancel() }
        #expect(again.noteConflict == nil)
        #expect(again.notesDraft == Self.theirs)
        #expect(again.unsavedNoteDraft == Self.mine)
        await again.commitNotes()
        #expect(await repository.task("note")?.notes == Self.theirs)
        #expect(await repository.pendingCommands().isEmpty)
    }

    @Test("Another account's lists never see the draft, even for a task with the same ID")
    func accountSwitch() async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = try await openWithBothEdits(repository, lists)
        await detail.commitNotes()
        detailRun.cancel()
        #expect(lists.noteDrafts.draft(of: "note")?.draft == Self.mine)

        // Signing in to another account rebuilds the lists on that account's repository.
        let otherAccount = makeRepository()
        let (otherLists, otherRun) = makeLists(otherAccount)
        defer { otherRun.cancel() }
        let (other, otherDetailRun) = await open("note", otherLists)
        defer { otherDetailRun.cancel() }
        #expect(otherLists.noteDrafts.draft(of: "note") == nil)
        #expect(other.notesDraft == Self.start)
        #expect(other.noteConflict == nil)
        #expect(other.unsavedNoteDraft == nil)
        await other.commitNotes()
        #expect(await otherAccount.task("note")?.notes == Self.start)
        #expect(await otherAccount.pendingCommands().isEmpty)
    }
}
