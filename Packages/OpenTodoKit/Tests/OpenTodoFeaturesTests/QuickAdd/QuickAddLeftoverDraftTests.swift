import Foundation
import OpenTodoAPI
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing

/// The app ended after Quick Add stored a task and before its draft was removed. Then the task,
/// its section or its label was changed or deleted, here or on another device (issue #59). A draft
/// the user left alone must not bring any of that back; one the user edited must not be lost.
///
/// QuickAddDestinationRetryTests cover the same draft while its task is as it was. Invented data
/// only.
@Suite("Quick Add: a leftover draft whose task has changed", .timeLimit(.minutes(1)))
@MainActor
struct QuickAddLeftoverDraftTests {
    /// What happened to the stored task before the app started again.
    enum Change: CaseIterable, Sendable { case renamed, moved, deleted, undone, sectionDeleted, labelDeleted }

    /// What the user did while the save was unanswered.
    enum Edit: CaseIterable, Sendable { case shortened, extended, otherProject, inbox, priority, date }

    private let market = ProjectSection(id: "market", name: "Market", projectID: "errands", position: 1)

    private func account() -> FixtureRepository {
        FixtureRepository(
            projects: [
                Project(id: "errands", name: "Errands", position: 1), Project(id: "plans", name: "Plans", position: 2),
            ],
            sections: [market], labels: [TaskLabel(id: "home", name: "home", position: 1)],
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
    }

    private func makeModel(
        _ repository: any Repository, store: any QuickAddDraftStore, now: Date = Fixtures.referenceDate
    ) -> QuickAddModel {
        QuickAddModel(
            repository: repository,
            projects: ProjectsModel(repository: repository, status: StatusModel(repository: repository)),
            store: store,
            parsing: LocalQuickAddParser(
                repository: repository, calendar: Fixtures.referenceCalendar, now: { now }),
            // Typing never pauses long enough: only a save reads the line.
            parseDelay: .seconds(3_600), calendar: Fixtures.referenceCalendar, now: { now })
    }

    /// The draft on disk when the app ends in the middle of saving `line` in Errands › Market: the
    /// write was sent, and its answer never came.
    /// - Parameters:
    ///   - stores: Whether the task was stored by then.
    ///   - edit: What the user does while the save runs.
    private func interruptedSave(
        of line: String, in repository: FixtureRepository, stores: Bool = true, notes: String? = nil,
        edit: @MainActor (QuickAddModel) -> Void = { _ in }
    ) async throws -> QuickAddDraft {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("draft.json")
        let gate = WriteGate()
        let unanswered = FailingWritesRepository(
            base: repository,
            beforeWrite: { command in
                if stores { _ = try? await repository.perform(command) }
                await gate.pass()
            }, fails: { _ in !stores })
        // The app's stack: what is typed reaches the file half a second later, or on leaving.
        let store = CoalescingQuickAddDraftStore(FileQuickAddDraftStore(url: url), delay: .seconds(60))
        let model = makeModel(unanswered, store: store)
        model.presentInline(in: "errands", section: market)
        model.title = line
        if let notes { model.attachNotes(QuickAddNotes(notes)) }
        let saving = Task { await model.save() }
        await gate.reached()
        edit(model)
        store.flush()
        let left = FileQuickAddDraftStore(url: url).load()
        // The app has ended: whatever the write answers now reaches nobody.
        model.invalidate()
        await gate.open()
        #expect(await !saving.value)
        return try #require(left)
    }

    private func make(_ change: Change, to saved: QuickAddDraft, in repository: FixtureRepository) async throws {
        var task = try #require(await repository.task(saved.taskID))
        switch change {
        case .renamed:
            task.title = "Buy rechargeable batteries"
            await repository.receiveRevision(task)
        case .moved:
            task.projectID = "plans"
            task.sectionID = nil
            await repository.receiveRevision(task)
        case .deleted:
            task.deletedAt = Fixtures.referenceDate
            await repository.receiveRevision(task)
        case .undone:
            try await repository.undo(saved.commandID)
        case .sectionDeleted:
            try await repository.perform(StructureCommand(.deleteSection("market")))
            #expect(await repository.task(saved.taskID)?.sectionID == nil)
        case .labelDeleted:
            try await repository.perform(StructureCommand(.deleteLabel("home")))
            #expect(await repository.task(saved.taskID)?.labelIDs == [])
        }
    }

    private func titles(_ repository: FixtureRepository) async -> [String] {
        await repository.allTasks().map(\.title).sorted()
    }

    // MARK: - Left alone

    @Test("It is not offered again, and the next task is one of its own", arguments: Change.allCases)
    func notOffered(change: Change) async throws {
        let repository = account()
        let left = try await interruptedSave(of: "Buy batteries @home", in: repository)
        let stored = try #require(await repository.task(left.taskID))
        #expect(stored.title == "Buy batteries" && stored.sectionID == "market" && stored.labelIDs == ["home"])
        try await make(change, to: left, in: repository)
        let before = await titles(repository)

        let drafts = InMemoryQuickAddDraftStore(draft: left)
        let model = makeModel(repository, store: drafts)
        #expect(model.presentRestoredDraft())
        await model.waitUntilReady()
        #expect(model.title.isEmpty && !model.isEdited)
        #expect(!model.isPresented, "Only the draft had opened it")
        #expect(drafts.draft == nil)

        model.present(in: .inbox)
        model.title = "Collect the parcel"
        #expect(await model.save())
        #expect(await titles(repository) == (before + ["Collect the parcel"]).sorted())
    }

    @Test("Add pressed before that is known writes nothing", arguments: Change.allCases)
    func addedAtOnce(change: Change) async throws {
        let repository = account()
        let left = try await interruptedSave(of: "Buy batteries @home", in: repository)
        try await make(change, to: left, in: repository)
        let before = await repository.allTasks()

        let drafts = InMemoryQuickAddDraftStore(draft: left)
        let model = makeModel(repository, store: drafts)
        #expect(await model.save())
        #expect(model.title.isEmpty && model.failure == nil && model.lastSaved == nil)
        #expect(drafts.draft == nil)
        #expect(await repository.allTasks() == before)
    }

    @Test("Nor does Add on the next day, when the words mean another date")
    func addedNextDay() async throws {
        let repository = account()
        let left = try await interruptedSave(of: "Call Sam tomorrow", in: repository)
        let before = await repository.allTasks()
        let today = CalendarDay(Fixtures.referenceDate, in: Fixtures.referenceCalendar)
        #expect(before.map(\.due) == [.allDay(today.adding(days: 1))])

        let model = makeModel(
            repository, store: InMemoryQuickAddDraftStore(draft: left),
            now: Fixtures.referenceDate.addingTimeInterval(24 * 60 * 60))
        #expect(await model.save())
        #expect(await repository.allTasks() == before)
    }

    @Test("Text typed and deleted again during the save is no edit")
    func typedAndDeleted() async throws {
        let repository = account()
        let left = try await interruptedSave(of: "Buy batteries", in: repository) { model in
            model.title = "Buy batteries and"
            model.title = "Buy batteries"
        }
        try await make(.deleted, to: left, in: repository)
        let model = makeModel(repository, store: InMemoryQuickAddDraftStore(draft: left))
        await model.waitUntilReady()
        #expect(model.title.isEmpty)
        #expect(await repository.allTasks().isEmpty)
    }

    @Test("Notes are not kept with what was sent, and don't make the draft another one")
    func sentWithNotes() async throws {
        let repository = account()
        let left = try await interruptedSave(of: "Buy batteries", in: repository, notes: "Two packs")
        #expect(await repository.task(left.taskID)?.notes == "Two packs")
        let json = String(decoding: try JSONEncoder().encode(left), as: UTF8.self)
        #expect(json.contains("Buy batteries") && !json.contains("Two packs"))
        try await make(.deleted, to: left, in: repository)
        let model = makeModel(repository, store: InMemoryQuickAddDraftStore(draft: left))
        await model.waitUntilReady()
        #expect(model.title.isEmpty)
        #expect(await repository.allTasks().isEmpty)
    }

    // MARK: - Edited

    private func make(_ edit: Edit, in model: QuickAddModel) {
        switch edit {
        case .shortened: model.title = "Buy batteries"
        case .extended: model.title = "Buy batteries for the torch and a lamp"
        case .otherProject: model.projectID = "plans"
        case .inbox: model.projectID = nil
        case .priority: model.priority = 1
        case .date: model.setDueDay(model.today)
        }
    }

    /// What the user can have chosen for `task`.
    private func choices(_ task: TaskItem) -> [String] {
        [
            task.title, task.projectID?.rawValue ?? "", task.sectionID?.rawValue ?? "", String(task.priority),
            String(describing: task.due),
        ]
    }

    @Test(
        "An edit made during the save is offered and saved once, as a task of its own", arguments: Edit.allCases,
        [false, true])
    func edited(edit: Edit, deletedSince: Bool) async throws {
        let repository = account()
        let left = try await interruptedSave(of: "Buy batteries for the torch", in: repository) { make(edit, in: $0) }
        let stored = try #require(await repository.task(left.taskID))
        let wanted = left.task(createdAt: Fixtures.referenceDate)
        #expect(stored.title == "Buy batteries for the torch" && choices(stored) != choices(wanted))
        if deletedSince { try await make(.deleted, to: left, in: repository) }

        let drafts = InMemoryQuickAddDraftStore(draft: left)
        let model = makeModel(repository, store: drafts)
        await model.waitUntilReady()
        #expect(model.title == left.title)
        #expect(choices(model.draft.task(createdAt: Fixtures.referenceDate)) == choices(wanted))
        #expect(model.draft.commandID != left.commandID && drafts.draft == model.draft, "Stored under its new ID")

        #expect(await model.save())
        let added = try #require(model.lastSaved?.task)
        #expect(added.id != left.taskID && choices(added) == choices(wanted))
        #expect(await repository.allTasks().count == (deletedSince ? 1 : 2))
        #expect(await repository.task(left.taskID)?.isDeleted == deletedSince)
        #expect(await repository.task(left.taskID)?.title == "Buy batteries for the torch")
        #expect(drafts.draft == nil)
    }

    @Test("Text added after the restart is a task of its own", arguments: Change.allCases)
    func editedAfterRestart(change: Change) async throws {
        let repository = account()
        let left = try await interruptedSave(of: "Buy batteries @home", in: repository)
        try await make(change, to: left, in: repository)
        let before = await repository.allTasks().count
        let model = makeModel(repository, store: InMemoryQuickAddDraftStore(draft: left))
        model.title = "Buy batteries and a lamp"
        // Its section may be gone: the Inbox takes it.
        model.projectID = nil
        #expect(await model.save())
        let added = try #require(model.lastSaved?.task)
        #expect(added.id != left.taskID && added.title == "Buy batteries and a lamp" && added.projectID == nil)
        #expect(await repository.allTasks().count == before + 1)
    }

    // MARK: - Not stored

    @Test("A task that was sent and never stored is offered, and saved with the same command")
    func neverStored() async throws {
        let repository = account()
        let left = try await interruptedSave(of: "Buy batteries", in: repository, stores: false)
        #expect(await repository.allTasks().isEmpty)
        let model = makeModel(repository, store: InMemoryQuickAddDraftStore(draft: left))
        await model.waitUntilReady()
        #expect(model.title == "Buy batteries" && model.draft.section?.id == "market")
        #expect(await model.save())
        #expect(model.lastSaved?.id == left.commandID)
        #expect(await titles(repository) == ["Buy batteries"])
    }

    @Test("A task the server refused was not deleted by anyone: its text is offered again")
    func refused() async throws {
        let repository = account()
        await repository.setFailure(.rejecting(reason: "forbidden"))
        let left = try await interruptedSave(of: "Buy batteries", in: repository)
        await repository.setFailure(nil)
        #expect(await repository.allTasks().isEmpty)
        let model = makeModel(repository, store: InMemoryQuickAddDraftStore(draft: left))
        await model.waitUntilReady()
        #expect(model.title == "Buy batteries")
        #expect(await model.save())
        #expect(model.lastSaved?.id != left.commandID)
        #expect(await titles(repository) == ["Buy batteries"])
    }

    // MARK: - Retried without a restart

    /// `base`, which stores the first task but says that it failed.
    private func losingFirstAnswer(_ base: FixtureRepository) -> FailingWritesRepository {
        let isFirst = Mutex(true)
        return FailingWritesRepository(
            base: base, error: AppError.timeout(),
            beforeWrite: { command in
                if isFirst.withLock({ $0 }) { _ = try? await base.perform(command) }
            },
            fails: { _ in
                isFirst.withLock { first in
                    defer { first = false }
                    return first
                }
            })
    }

    @Test("A retry after a lost answer does not bring back a deleted task", arguments: [nil, "Two packs"])
    func retried(notes: String?) async throws {
        let repository = account()
        let model = makeModel(losingFirstAnswer(repository), store: InMemoryQuickAddDraftStore())
        model.title = "Buy batteries"
        if let notes { model.attachNotes(QuickAddNotes(notes)) }
        #expect(await !model.save())
        #expect(model.failure == .error(.timeout()) && model.title == "Buy batteries")
        try await make(.deleted, to: model.draft, in: repository)
        #expect(await model.save())
        #expect(model.title.isEmpty && model.failure == nil && model.lastSaved == nil)
        #expect(await repository.allTasks().isEmpty)
    }

    @Test("Nor does it add the task again when its label was deleted")
    func retriedWithoutLabel() async throws {
        let repository = account()
        let model = makeModel(losingFirstAnswer(repository), store: InMemoryQuickAddDraftStore())
        model.present(in: .inbox)
        #expect(await eventually { !model.knownLabels.isEmpty })
        model.title = "Buy batteries @home"
        #expect(await !model.save())
        try await make(.labelDeleted, to: model.draft, in: repository)
        #expect(await model.save())
        #expect(model.title.isEmpty)
        #expect(await titles(repository) == ["Buy batteries"])
    }

    @Test("Notes and a destination chosen before the retry are not dropped", arguments: [false, true])
    func retriedWithEdit(deletedSince: Bool) async throws {
        let repository = account()
        let model = makeModel(losingFirstAnswer(repository), store: InMemoryQuickAddDraftStore())
        model.title = "Buy batteries"
        #expect(await !model.save())
        let sent = model.draft
        if deletedSince { try await make(.deleted, to: sent, in: repository) }
        model.projectID = "plans"
        model.attachNotes(QuickAddNotes("Two packs"))
        #expect(await model.save())
        let added = try #require(await repository.allTasks().first { $0.id != sent.taskID })
        #expect(added.projectID == "plans" && added.notes == "Two packs")
        #expect(await repository.allTasks().count == (deletedSince ? 1 : 2))
    }

    // MARK: - Accounts and earlier versions

    @Test("What was sent to one account says nothing about another one with the same IDs")
    func otherAccount() async throws {
        let (first, second) = (account(), account())
        let left = try await interruptedSave(of: "Buy batteries", in: first)
        try await make(.deleted, to: left, in: first)
        let drafts = InMemoryQuickAddDraftStore(draft: left)
        let model = makeModel(second, store: drafts)
        await model.waitUntilReady()
        #expect(model.title == "Buy batteries" && drafts.draft?.title == "Buy batteries")
        #expect(await model.save())
        #expect(await titles(second) == ["Buy batteries"])
        #expect(await first.allTasks().isEmpty)
    }

    /// Such a draft can have been edited during the save, and nothing says so. The task has to.
    @Test("A draft of an earlier version is only dropped while its task is as it was", arguments: [false, true])
    func earlierVersion(deletedSince: Bool) async throws {
        let repository = account()
        let left = try await interruptedSave(of: "Buy batteries", in: repository)
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(left))
        var object = try #require(json as? [String: Any])
        object["sentCopy"] = nil
        let earlier = try JSONDecoder().decode(
            QuickAddDraft.self, from: JSONSerialization.data(withJSONObject: object))
        if deletedSince { try await make(.deleted, to: left, in: repository) }
        let model = makeModel(repository, store: InMemoryQuickAddDraftStore(draft: earlier))
        await model.waitUntilReady()
        #expect(model.title == (deletedSince ? "Buy batteries" : ""))
        #expect(await repository.allTasks().count == (deletedSince ? 0 : 1))
    }

    // MARK: - On the account's own database

    enum LiveChange: CaseIterable, Sendable { case deleted, undone, sectionDeleted, labelDeleted, projectDeleted }

    @Test("Offline, on the account's own database, nothing comes back either", arguments: LiveChange.allCases)
    func liveRepository(change: LiveChange) async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuickAddLeftover-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let address = try #require(URL(string: "https://\(liveHost)"))
        let server = try #require(ServerConfiguration(baseURL: address))
        let client = OpenTodoClient(
            server: server, transport: ScriptedTransport(),
            auth: OpenTodoTokenAuth(token: OpenTodoAPI.Secret(liveToken)),
            retryPolicy: RetryPolicy(maximumAttempts: 1), environment: testEnvironment)
        let repository = try LiveRepository.open(
            databaseAt: folder.appendingPathComponent("db.sqlite"), client: client,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }))
        for intent: StructureIntent in [
            .createProject("errands", name: "Errands", color: "#22c55e", parentID: nil, workspaceID: nil),
            .createSection("market", projectID: "errands", name: "Market"),
            .createLabel("home", name: "home", color: nil, workspaceID: nil),
        ] {
            try await repository.perform(StructureCommand(intent))
        }

        // The file can't be removed, so it stays as it does when the app ends before that.
        let url = folder.appendingPathComponent("draft.json")
        var files = QuickAddDraftFiles()
        files.remove = { _ in throw CocoaError(.fileWriteNoPermission) }
        files.overwrite = { _, _ in throw CocoaError(.fileWriteNoPermission) }
        let first = makeModel(repository, store: FileQuickAddDraftStore(url: url, files: files))
        first.presentInline(in: "errands", section: market)
        first.title = "Buy batteries @home"
        #expect(await first.save())
        let saved = try #require(first.lastSaved)
        #expect(saved.task.sectionID == "market" && saved.task.labelIDs == ["home"])

        switch change {
        case .deleted:
            let task = try #require(try await repository.currentTask(saved.task.id))
            try await repository.perform(.delete(id: .generate(), task: task))
        case .undone: try await repository.undo(saved.id)
        case .sectionDeleted: try await repository.perform(StructureCommand(.deleteSection("market")))
        case .labelDeleted: try await repository.perform(StructureCommand(.deleteLabel("home")))
        case .projectDeleted: try await repository.perform(StructureCommand(.deleteProject("errands")))
        }
        let unsent = try await repository.unsentChangeCount()

        let store = FileQuickAddDraftStore(url: url)
        #expect(store.load()?.commandID == saved.id, "The next launch finds the draft")
        let model = makeModel(repository, store: store)
        await model.waitUntilReady()
        #expect(model.title.isEmpty && !model.isEdited)
        #expect(FileQuickAddDraftStore(url: url).load() == nil)
        #expect(try await repository.unsentChangeCount() == unsent)
        try await repository.closeForUpgrade()
    }
}
