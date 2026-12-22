import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing

private let personal = Workspace(id: "ws-personal", name: "Personal", isDefault: true, role: "owner")
private let work = Workspace(id: "ws-work", name: "Work", role: "owner")

/// Text that comes from outside while Quick Add's draft may be stored as a task already (the
/// Mac's Services, issues #49 and #59): ``QuickAddModel/waitUntilReady()`` lets it in only once
/// that is known, no text is dropped, and a task is written once. Invented data only.
@Suite("Quick Add: ready for text from outside", .timeLimit(.minutes(1)))
@MainActor
struct QuickAddReadinessTests {
    private let base = FixtureRepository(
        projects: [], tasks: [], calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate },
        workspaces: [personal, work])

    private func makeModel(_ repository: any Repository, store: any QuickAddDraftStore) -> QuickAddModel {
        QuickAddModel(
            repository: repository,
            projects: ProjectsModel(repository: repository, status: StatusModel(repository: repository)),
            store: store, calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
    }

    private func scoped(_ repository: any Repository) -> WorkspaceScopedRepository {
        WorkspaceScopedRepository(
            base: repository, selection: WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore()))
    }

    /// As `QuickEntryController.present(from:title:notes:)` adds what Services sends.
    private func add(_ text: String, notes: String? = nil, to model: QuickAddModel) async {
        await model.waitUntilReady()
        model.present(in: .inbox)
        model.title = model.title.isEmpty ? text : model.title + " " + text
        if let notes { model.attachNotes(QuickAddNotes(notes)) }
    }

    /// A draft whose task is stored, as an app that ended before removing it leaves it.
    private func leftover(_ title: String = "Buy milk", workspace: Workspace? = nil) async throws -> QuickAddDraft {
        var draft = QuickAddDraft(context: .inbox, title: title)
        draft.workspace = workspace
        try await base.perform(.create(id: draft.commandID, task: draft.task(createdAt: Fixtures.referenceDate)))
        return draft
    }

    private func titles() async -> [String] { await base.allTasks().map(\.title).sorted() }

    /// `base`, which stores the first task but says that it failed.
    private func losingFirstAnswer() -> FailingWritesRepository {
        let isFirst = Mutex(true)
        return FailingWritesRepository(
            base: base, error: AppError.timeout(),
            beforeWrite: { [base] command in
                if isFirst.withLock({ $0 }) { _ = try? await base.perform(command) }
            },
            fails: { _ in
                isFirst.withLock { first in
                    defer { first = false }
                    return first
                }
            })
    }

    // MARK: - Reopened

    @Test("A stored draft found only when Quick Add opens again does not get the next text")
    func freeDraft() async throws {
        let drafts = InMemoryQuickAddDraftStore()
        let model = makeModel(base, store: drafts)
        drafts.save(try await leftover())
        await add("Call Sam", notes: "About Friday", to: model)
        #expect(model.title == "Call Sam" && model.attachedNotes?.text == "About Friday")
        #expect(await model.save())
        #expect(await titles() == ["Buy milk", "Call Sam"])
        #expect(drafts.draft == nil)
    }

    @Test("Nor does one whose file can be read again by then")
    func readableAgain() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("draft.json")
        FileQuickAddDraftStore(url: url).save(try await leftover())
        let failsReading = Mutex(true)
        var files = QuickAddDraftFiles()
        let read = files.read
        files.read = { url in
            if failsReading.withLock({ $0 }) { throw CocoaError(.fileReadNoPermission) }
            return try read(url)
        }
        let model = makeModel(base, store: FileQuickAddDraftStore(url: url, files: files))
        #expect(model.title.isEmpty && model.draftProblem == .unreadable)
        failsReading.withLock { $0 = false }
        await add("Call Sam", to: model)
        #expect(model.title == "Call Sam" && model.draftProblem == nil)
        #expect(await model.save())
        #expect(await titles() == ["Buy milk", "Call Sam"])
        #expect(FileQuickAddDraftStore(url: url).load() == nil)
    }

    @Test("A draft that was never stored keeps its text, and the new text follows it")
    func unsavedDraft() async {
        let drafts = InMemoryQuickAddDraftStore()
        let model = makeModel(base, store: drafts)
        drafts.save(QuickAddDraft(context: .inbox, title: "Buy milk"))
        await add("and bread", to: model)
        #expect(model.title == "Buy milk and bread")
        #expect(await model.save())
        #expect(await titles() == ["Buy milk and bread"])
    }

    @Test("Search prefills the next task only after a saved draft is identified")
    func searchAfterExit() async throws {
        let drafts = InMemoryQuickAddDraftStore()
        let model = makeModel(base, store: drafts)
        drafts.save(try await leftover())
        await model.presentFromSearch(title: "Call Sam", from: "search-add-task")
        #expect(model.isPresented && model.title == "Call Sam")
        #expect(drafts.draft?.title == "Call Sam")
        #expect(await titles() == ["Buy milk"])
    }

    @Test("An unsaved draft keeps its own title when Search opens it")
    func searchOverDraft() async {
        let drafts = InMemoryQuickAddDraftStore(draft: QuickAddDraft(context: .inbox, title: "Still typing"))
        let model = makeModel(base, store: drafts)
        await model.presentFromSearch(title: "Call Sam", from: "search-add-task")
        #expect(model.isPresented && model.title == "Still typing")
        #expect(drafts.draft?.title == "Still typing")
    }

    @Test(
        "A pending Search request cannot reopen capture after leaving the destination",
        arguments: ["query", "account", "workspace"])
    func staleSearch(reason: String) async throws {
        let gate = WriteGate()
        let repository = scoped(
            FailingWritesRepository(base: base, afterRead: { _ in await gate.pass() }, fails: { _ in false }))
        let drafts = InMemoryQuickAddDraftStore(draft: try await leftover(workspace: personal))
        let model = makeModel(repository, store: drafts)
        await gate.reached()
        let adding = Task.immediate { await model.presentFromSearch(title: "Call Sam", from: "search-add-task") }
        switch reason {
        case "query": adding.cancel()
        case "account": model.invalidate()
        default: repository.selection.choose(work.id)
        }
        await gate.open()
        await adding.value
        #expect(!model.isPresented && model.title != "Call Sam")
        #expect(drafts.draft?.title != "Call Sam")
        #expect(await titles() == ["Buy milk"])
    }

    // MARK: - Cancelled

    @Test("A cancelled caller is not told too early that a save has ended")
    func cancelledDuringSave() async {
        let gate = WriteGate()
        let held = FailingWritesRepository(
            base: base, beforeWrite: { _ in await gate.pass() }, fails: { _ in false })
        let model = makeModel(held, store: InMemoryQuickAddDraftStore())
        model.title = "Buy milk"
        let saving = Task { await model.save() }
        await gate.reached()
        let adding = Task.immediate { await add("Call Sam", to: model) }
        adding.cancel()
        #expect(await staysTrue(for: .milliseconds(50)) { model.title == "Buy milk" })
        await gate.open()
        #expect(await saving.value)
        await adding.value
        #expect(model.title == "Call Sam")
        #expect(await titles() == ["Buy milk"])
    }

    @Test("Ending the model ends the wait, however late its account answers")
    func endedDuringCheck() async throws {
        let gate = WriteGate()
        let held = FailingWritesRepository(
            base: base, afterRead: { _ in await gate.pass() }, fails: { _ in false })
        let drafts = InMemoryQuickAddDraftStore(draft: try await leftover())
        let model = makeModel(held, store: drafts)
        await gate.reached()
        var isReady = false
        let waiting = Task.immediate {
            await model.waitUntilReady()
            isReady = true
        }
        #expect(!isReady)
        model.invalidate()
        #expect(await eventually(timeout: .seconds(5)) { isReady })
        await gate.open()
        await waiting.value
        // The late answer changes nothing on the account that was left.
        #expect(await staysTrue(for: .milliseconds(50)) { model.title == "Buy milk" && drafts.draft != nil })
    }

    // MARK: - Lost answers

    @Test("Text after a save that failed on the way back is a task of its own", arguments: [nil, "About Friday"])
    func afterLostAnswer(notes: String?) async {
        let model = makeModel(losingFirstAnswer(), store: InMemoryQuickAddDraftStore())
        await add("Buy milk", notes: notes, to: model)
        #expect(await !model.save())
        #expect(model.failure == .error(.timeout()) && model.title == "Buy milk")
        await add("Call Sam", to: model)
        #expect(model.title == "Call Sam" && model.failure == nil && model.attachedNotes == nil)
        #expect(await model.save())
        #expect(await titles() == ["Buy milk", "Call Sam"])
    }

    @Test("A retry of a task with notes that was stored writes nothing twice")
    func retryWithNotes() async {
        let model = makeModel(losingFirstAnswer(), store: InMemoryQuickAddDraftStore())
        await add("Buy milk", notes: "Two bottles", to: model)
        #expect(await !model.save())
        #expect(await model.save())
        #expect(model.title.isEmpty && model.attachedNotes == nil)
        #expect(await base.allTasks().map(\.notes) == ["Two bottles"])
    }

    @Test("Notes added before the retry are not dropped")
    func notesAfterLostAnswer() async {
        let model = makeModel(losingFirstAnswer(), store: InMemoryQuickAddDraftStore())
        model.title = "Buy milk"
        #expect(await !model.save())
        model.attachNotes(QuickAddNotes("Two bottles"))
        #expect(await model.save())
        #expect(await base.allTasks().compactMap(\.notes) == ["Two bottles"])
    }

    // MARK: - The account left and opened again

    @Test(
        "A write of the session before that ends late neither takes the new text nor is repeated",
        arguments: [true, false])
    func lateWrite(addsText: Bool) async {
        let drafts = InMemoryQuickAddDraftStore()
        let gate = WriteGate()
        let closing = AccountQuickAddDraftStore(drafts)
        let first = makeModel(
            FailingWritesRepository(base: base, beforeWrite: { _ in await gate.pass() }, fails: { _ in false }),
            store: closing)
        first.title = "Buy milk"
        let writing = Task { await first.save() }
        await gate.reached()
        // The account changes and comes back while that write is on its way.
        closing.close()
        first.invalidate()
        let second = makeModel(
            FailingWritesRepository(
                base: base,
                beforeWrite: { _ in
                    // It ends after the last check, just before the new task is written.
                    await gate.open()
                    _ = await writing.value
                }, fails: { _ in false }),
            store: drafts)
        if addsText { await add("Call Sam", to: second) }
        #expect(second.title == (addsText ? "Buy milk Call Sam" : "Buy milk"))
        #expect(await second.save())
        #expect(await titles() == (addsText ? ["Buy milk", "Buy milk Call Sam"] : ["Buy milk"]))
    }

    // MARK: - Workspaces

    @Test("Workspaces switched during a late check: the text goes to the one shown, the stored task stays")
    func workspaceSwitch() async throws {
        let gate = WriteGate()
        let repository = scoped(
            FailingWritesRepository(base: base, afterRead: { _ in await gate.pass() }, fails: { _ in false }))
        let drafts = InMemoryQuickAddDraftStore(draft: try await leftover(workspace: personal))
        let model = makeModel(repository, store: drafts)
        await gate.reached()
        #expect(await eventually { model.draftWorkspace == personal && model.showsDraftWorkspace })
        let adding = Task.immediate { await add("Call Sam", to: model) }
        for workspace in [work.id, personal.id, work.id] { repository.selection.choose(workspace) }
        #expect(await eventually { model.workspaceFailure == .otherWorkspace })
        #expect(model.title == "Buy milk", "Nothing is added before the answer")
        await gate.open()
        await adding.value
        #expect(model.title == "Call Sam" && model.draftWorkspace == work)
        #expect(await model.save())
        let places = Dictionary(uniqueKeysWithValues: await base.allTasks().map { ($0.title, $0.workspaceID) })
        #expect(places == ["Buy milk": nil, "Call Sam": work.id])
    }

    @Test("A draft taken to another workspace after a lost answer keeps its text there")
    func movedAfterLostAnswer() async throws {
        let repository = scoped(losingFirstAnswer())
        let model = makeModel(repository, store: InMemoryQuickAddDraftStore())
        #expect(await eventually { model.draftWorkspace == personal })
        model.present(in: .inbox)
        model.title = "Buy milk"
        #expect(await !model.save())
        repository.selection.choose(work.id)
        #expect(await eventually { model.workspaceFailure == .otherWorkspace })
        model.projectID = nil
        #expect(model.draftWorkspace == work)
        await add("and bread", to: model)
        #expect(model.title == "Buy milk and bread")
        #expect(await model.save())
        let places = Dictionary(uniqueKeysWithValues: await base.allTasks().map { ($0.title, $0.workspaceID) })
        #expect(places == ["Buy milk": nil, "Buy milk and bread": work.id])
    }
}

extension FailingWritesRepository {
    /// The fixture's, like everything else: without them no draft has a workspace.
    func workspaces() -> AsyncStream<[Workspace]> { base.workspaces() }
}
