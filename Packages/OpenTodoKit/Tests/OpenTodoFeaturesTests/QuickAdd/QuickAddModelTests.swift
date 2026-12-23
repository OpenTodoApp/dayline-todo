import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

@Suite("Quick Add")
@MainActor
struct QuickAddModelTests {
    let repository = makeRepository()
    let store = InMemoryQuickAddDraftStore()

    private var today: CalendarDay { CalendarDay(Fixtures.referenceDate, in: Fixtures.referenceCalendar) }

    /// A Quick Add model on the window's models, already observing.
    private func makeModel(
        store: (any QuickAddDraftStore)? = nil
    ) -> (QuickAddModel, TaskLists, Task<Void, Never>) {
        let (lists, run) = makeLists(repository)
        let model = QuickAddModel(
            repository: repository, projects: lists.projects, store: store ?? self.store,
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        return (model, lists, run)
    }

    // MARK: - Save

    @Test("A lock at the last save check keeps the draft and creates nothing until unlock")
    func lockedBeforeWrite() async {
        let (model, lists, run) = makeModel()
        defer { run.cancel() }
        let before = await repository.inboxSnapshot().count
        model.present(in: .inbox)
        model.title = "Plant beans"
        model.allowsSaving = { false }
        #expect(await !model.save())
        #expect(model.title == "Plant beans")
        #expect(await repository.inboxSnapshot().count == before)
        model.allowsSaving = { true }
        #expect(await model.save())
        #expect(await eventually { lists.inbox.tasks.contains { $0.title == "Plant beans" } })
        #expect(await repository.inboxSnapshot().count == before + 1)
    }

    @Test("\"Buy milk\" lands in the Inbox in one step and closes capture")
    func buyMilkLandsInInbox() async {
        let (model, lists, run) = makeModel()
        defer { run.cancel() }
        let before = await repository.inboxSnapshot().count

        model.present(in: .inbox)
        #expect(model.isPresented)
        model.title = "Buy milk"
        #expect(await model.save())

        let inbox = await repository.inboxSnapshot()
        #expect(inbox.count == before + 1)
        let created = inbox.first { $0.id == model.lastSaved?.task.id }
        #expect(created?.title == "Buy milk")
        #expect(created?.projectID == nil)
        #expect(created?.due == nil)
        #expect(!model.isPresented)
        #expect(model.title.isEmpty)
        #expect(model.phase == .editing)
        #expect(await eventually { lists.inbox.tasks.contains { $0.id == created?.id } })
    }

    @Test("The title is saved trimmed")
    func trimsTitle() async {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "  Buy milk \n"
        #expect(await model.save())
        #expect(model.lastSaved?.task.title == "Buy milk")
    }

    @Test("A blank title can't be saved", arguments: ["", "   ", "\n\t "])
    func blankTitle(_ title: String) async {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        let before = await repository.allTasks().count
        model.present(in: .inbox)
        model.title = title
        #expect(!model.canSave)
        #expect(await !model.save())
        #expect(await repository.allTasks().count == before)
        #expect(model.isPresented)
        #expect(model.lastSaved == nil)
    }

    @Test("A chosen project and due date are saved")
    func savesOptions() async {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Water the tomatoes"
        model.projectID = P.garden.en
        model.setDueDay(model.tomorrow)
        #expect(await model.save())
        let task = await repository.task(model.lastSaved!.task.id)
        #expect(task?.projectID == P.garden.en)
        #expect(task?.due == .allDay(today.adding(days: 1)))
    }

    @Test("A chosen priority is saved, and changing it is an edit")
    func savesPriority() async {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .inbox)
        #expect(model.priority == TaskItem.defaultPriority)
        model.priority = 1
        #expect(model.isEdited)
        model.priority = 9
        #expect(model.priority == TaskItem.defaultPriority, "Out-of-range values are clamped")
        model.priority = 0
        #expect(model.priority == 1)
        model.title = "Renew the passport"
        #expect(await model.save())
        #expect(await repository.task(model.lastSaved!.task.id)?.priority == 1)
        #expect(model.priority == TaskItem.defaultPriority, "The next draft starts without a priority")
    }

    @Test("Typed-date parsing is off by default")
    func noParsingByDefault() {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        #expect(model.parsing == nil)
    }

    @Test("A failed save keeps the draft, says why, and retries with the same command")
    func failedSaveKeepsDraft() async {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        await repository.setFailure(.throwingOnce(.timeout()))
        model.present(in: .inbox)
        model.title = "Buy milk"
        let commandID = model.draft.commandID

        #expect(await !model.save())
        #expect(model.phase == .failed(.error(.timeout())))
        #expect(model.failure == .error(.timeout()))
        #expect(model.title == "Buy milk")
        #expect(model.isPresented)
        #expect(store.draft?.title == "Buy milk", "The kept draft still survives termination")

        #expect(await model.save())
        #expect(model.lastSaved?.id == commandID)
        #expect(await repository.allTasks().contains { $0.title == "Buy milk" && $0.id == model.lastSaved?.task.id })
    }

    @Test("A project refused by the write after the check keeps the draft with its date and options (audit 5)")
    func refusedAtWrite() async {
        // The write refuses the project, as when another device deleted it after the check.
        let refusing = FailingWritesRepository(
            base: repository, error: CommandError.unsupported("refused", .readOnlyProject)
        ) { command in
            guard case let .create(_, task) = command else { return false }
            return task.projectID == P.garden.en
        }
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let model = QuickAddModel(
            repository: refusing, projects: lists.projects, store: store,
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        var announced = 0
        model.onSave = { _ in announced += 1 }
        model.present(in: .inbox)
        model.title = "Water the tomatoes"
        model.projectID = P.garden.en
        model.setDueDay(model.tomorrow)
        model.priority = 2
        let commandID = model.draft.commandID
        let before = await repository.allTasks().count

        #expect(await !model.save())
        #expect(model.failure == .projectUnavailable)
        #expect(model.isPresented && model.lastSaved == nil && announced == 0, "No success")
        #expect(model.title == "Water the tomatoes" && model.projectID == P.garden.en)
        #expect(model.due == .allDay(today.adding(days: 1)) && model.priority == 2)
        #expect(store.draft?.title == "Water the tomatoes")
        #expect(await repository.allTasks().count == before)

        model.projectID = P.home.en
        #expect(model.failure == nil, "Another target was chosen")
        #expect(await model.save())
        #expect(model.lastSaved?.id == commandID && announced == 1)
        let saved = await repository.allTasks().filter { $0.title == "Water the tomatoes" }
        #expect(saved.map(\.projectID) == [P.home.en])
        #expect(saved.first?.due == .allDay(today.adding(days: 1)) && saved.first?.priority == 2)
    }

    @Test("Saving while offline stores the task locally and closes")
    func offlineSave() async {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        await repository.setOffline(true)
        model.present(in: .inbox)
        model.title = "Buy milk"
        #expect(await model.save())
        let task = await repository.task(model.lastSaved!.task.id)
        #expect(task?.syncState == .notSynced)
    }

    // MARK: - Context defaults

    @Test("Context defaults: Inbox has nothing, Today is due today, a project is preselected")
    func contextDefaults() async {
        let (model, _, run) = makeModel()
        defer { run.cancel() }

        model.present(in: .inbox)
        #expect(model.projectID == nil)
        #expect(model.due == nil)
        #expect(!model.isEdited)

        model.present(in: .today)
        #expect(model.projectID == nil)
        #expect(model.due == .allDay(today))
        #expect(!model.isEdited)

        model.present(in: .project(P.home.en))
        #expect(model.projectID == P.home.en)
        #expect(model.due == nil)
        #expect(!model.isEdited)
        #expect(await eventually { model.projectName == "Home" })

        model.present(in: .day(today.adding(days: 3)))
        #expect(model.projectID == nil)
        #expect(model.due == .allDay(today.adding(days: 3)))
        #expect(!model.isEdited)
    }

    @Test("Saved from Today, the task is due today and shows in Today")
    func todayContextSave() async {
        let (model, lists, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .today)
        model.title = "Call the bank"
        #expect(await model.save())
        let id = model.lastSaved!.task.id
        #expect(await eventually { lists.today.tasks.contains { $0.id == id } })
        #expect(!lists.inbox.tasks.contains { $0.id == id })
    }

    @Test("Context from navigation: innermost project, else Today, else Inbox")
    func contextFromNavigation() {
        #expect(QuickAddContext(destination: .today, path: []) == .today)
        #expect(QuickAddContext(destination: .inbox, path: []) == .inbox)
        #expect(QuickAddContext(destination: .projects, path: []) == .inbox)
        #expect(QuickAddContext(destination: .search, path: []) == .inbox)
        #expect(
            QuickAddContext(destination: .projects, path: [.project(P.home.en), .task(T.labelBoxes.en)])
                == .project(P.home.en))
        #expect(
            QuickAddContext(destination: .projects, path: [.project(P.home.en), .project(P.longName.en)])
                == .project(P.longName.en))
    }

    @Test("A new context never overrides an option the user chose, and the title is kept")
    func contextKeepsUserChoices() {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Buy milk"
        model.present(in: .project(P.home.en))
        #expect(model.title == "Buy milk", "The typed title follows into the new context")
        #expect(model.projectID == P.home.en)

        model.projectID = P.work.en
        model.present(in: .today)
        #expect(model.projectID == P.work.en)
        #expect(model.due == nil)
    }

    // MARK: - Discard

    @Test("Cancel closes an unedited draft without asking")
    func cancelUnedited() {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .today)
        #expect(!model.isEdited, "The context's own date is not an edit")
        model.cancel()
        #expect(!model.isConfirmingDiscard)
        #expect(!model.isPresented)

        model.present(in: .inbox)
        model.title = "   "
        model.cancel()
        #expect(!model.isConfirmingDiscard, "A blank title is not an edit")
        #expect(!model.isPresented)
    }

    @Test("Cancel on an edited draft asks; Keep Editing keeps it, Discard drops it")
    func cancelEdited() {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Buy milk"
        #expect(model.isEdited)

        model.cancel()
        #expect(model.isConfirmingDiscard)
        #expect(model.isPresented)

        model.keepEditing()
        #expect(!model.isConfirmingDiscard)
        #expect(model.title == "Buy milk")

        model.cancel()
        model.discard()
        #expect(!model.isPresented)
        #expect(!model.isConfirmingDiscard)
        #expect(model.title.isEmpty)
        #expect(store.draft == nil)
    }

    @Test("Changing only an option is an edit too")
    func optionIsEdit() {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .today)
        model.setDueDay(nil)
        #expect(model.isEdited)
        model.cancel()
        #expect(model.isConfirmingDiscard)
    }

    // MARK: - Draft persistence

    @Test("An edited draft is stored on every change and removed once saved")
    func storesDraft() async {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .project(P.home.en))
        #expect(store.draft == nil, "Nothing to keep yet")
        model.title = "Fix the gate"
        #expect(store.draft?.title == "Fix the gate")
        #expect(store.draft?.projectID == P.home.en)
        #expect(await model.save())
        #expect(store.draft == nil)
    }

    @Test("A new model restores the stored draft, IDs included, and shows it again")
    func restoresDraft() async {
        let stored: QuickAddDraft
        do {
            let (first, _, run) = makeModel()
            first.present(in: .project(P.home.en))
            first.title = "Fix the gate"
            first.setDueDay(first.tomorrow)
            stored = first.draft
            run.cancel()
        }

        // The app was terminated, and its model with it; a new launch makes a new model on
        // the same store.
        let (second, _, run2) = makeModel()
        defer { run2.cancel() }
        #expect(second.draft == stored)
        #expect(!second.isPresented)
        #expect(second.presentRestoredDraft())
        #expect(second.isPresented)
        #expect(second.isEdited)
        #expect(await second.save())
        #expect(second.lastSaved?.id == stored.commandID)
        #expect(second.lastSaved?.task.id == stored.taskID)
    }

    @Test("Nothing to restore without an edited draft")
    func nothingToRestore() {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        #expect(!model.presentRestoredDraft())
        #expect(!model.isPresented)
    }

    @Test("The file store round-trips a draft and ignores missing or damaged files")
    func fileStoreRoundTrip() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("quick-add-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("nested/draft.json")
        let fileStore = FileQuickAddDraftStore(url: url)
        #expect(fileStore.load() == nil)

        let draft = QuickAddDraft(
            context: .project(P.home.en), title: "Fix the gate ✓ Tür", projectID: P.home.en,
            due: .zoned(today, hour: 9, minute: 30, timeZone: TimeZone(identifier: "Europe/Berlin")!),
            initialProjectID: P.home.en)
        fileStore.save(draft)
        #expect(FileQuickAddDraftStore(url: url).load() == draft, "Read back by a new store, as after a relaunch")

        fileStore.save(nil)
        #expect(fileStore.load() == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))

        try Data("not json".utf8).write(to: url)
        #expect(fileStore.load() == nil)
    }

    @Test("A model on a file store restores what an earlier model typed")
    func fileStoreWithModel() async {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("quick-add-tests-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let (first, _, run) = makeModel(store: FileQuickAddDraftStore(url: url))
        first.present(in: .inbox)
        first.title = "Buy milk"
        run.cancel()

        let (second, _, run2) = makeModel(store: FileQuickAddDraftStore(url: url))
        defer { run2.cancel() }
        #expect(second.title == "Buy milk")
        #expect(second.presentRestoredDraft())
    }

    // MARK: - Ramble

    @Test("No Ramble button while Ramble is unavailable")
    func rambleHiddenWithoutAction() {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        #expect(model.rambleAction == nil)
        #expect(!model.showsRambleButton)
        model.present(in: .inbox)
        model.startRamble()
        #expect(model.isPresented, "Without Ramble, nothing happens")
    }

    @Test("With Ramble available, the button switches to Ramble and keeps the typed draft")
    func rambleSwitchKeepsDraft() {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        var started = 0
        model.rambleAction = { started += 1 }
        #expect(model.showsRambleButton)
        model.present(in: .inbox)
        model.title = "Buy milk"
        model.startRamble()
        #expect(started == 1)
        #expect(!model.isPresented)
        #expect(!model.isConfirmingDiscard)
        #expect(model.title == "Buy milk")
        #expect(store.draft?.title == "Buy milk")

        model.rambleAction = nil
        #expect(!model.showsRambleButton, "Ramble can become unavailable again")
    }

    // MARK: - Undo

    @Test("Undo removes the created task; undoing the undo brings it back")
    func undoAndRedo() async {
        let (model, lists, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Buy milk"
        #expect(await model.save())
        let saved = model.lastSaved!
        #expect(await eventually { lists.inbox.tasks.contains { $0.id == saved.task.id } })

        let inverse = await model.undo(saved.id)
        #expect(inverse != nil)
        #expect(model.lastSaved == nil)
        #expect(await eventually { !lists.inbox.tasks.contains { $0.id == saved.task.id } })
        #expect(await repository.task(saved.task.id)?.isDeleted ?? true)

        // Redo (the Mac's ⇧⌘Z): undo the inverse.
        #expect(await model.undo(inverse!) != nil)
        #expect(await eventually { lists.inbox.tasks.contains { $0.id == saved.task.id } })
    }

    @Test("undoLastSave undoes the most recent save only once")
    func undoLastSave() async {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        #expect(await !model.undoLastSave())
        model.present(in: .inbox)
        model.title = "Buy milk"
        #expect(await model.save())
        let id = model.lastSaved!.task.id
        #expect(await model.undoLastSave())
        #expect(await repository.task(id)?.isDeleted == true)
        #expect(await !model.undoLastSave())
    }

    @Test("A failed undo keeps the task and reports the failure")
    func failedUndo() async {
        let (model, _, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Buy milk"
        #expect(await model.save())
        let saved = model.lastSaved!
        await repository.setFailure(.throwingOnce(.offline))
        #expect(await !model.undoLastSave())
        #expect(model.undoFailure == .error(.offline))
        #expect(model.lastSaved == saved)
        #expect(await repository.task(saved.task.id)?.isDeleted == false)

        model.dismissConfirmation()
        #expect(model.lastSaved == nil)
        #expect(model.undoFailure == nil)
    }

    @Test("Saving twice at once creates one task")
    func doubleSave() async {
        let slow = FixtureRepository(
            projects: [], tasks: [], latency: .milliseconds(50), calendar: Fixtures.referenceCalendar,
            now: { Fixtures.referenceDate })
        let (lists, run) = makeLists(slow)
        defer { run.cancel() }
        let model = QuickAddModel(
            repository: slow, projects: lists.projects, store: store,
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        model.present(in: .inbox)
        model.title = "Buy milk"
        async let first = model.save()
        async let second = model.save()
        let results = await [first, second]
        #expect(results.filter { $0 }.count == 1)
        #expect(await slow.allTasks().count == 1)
    }
}
