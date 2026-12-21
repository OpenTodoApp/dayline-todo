import Foundation
import OpenTodoCredentials
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// Issue #81: a Debug session that opts in to encrypted sessions is restricted, and keeps
/// the Quick Add draft, the Mac's Quick Entry draft and unsaved task edits in memory only.
/// Nothing typed there is written to the account's folder, and a plaintext draft an earlier,
/// ordinary launch left there is neither read nor overwritten nor deleted. Ordinary sessions
/// keep their files as before. Invented data only.
@MainActor
@Suite("Drafts of a restricted session (issue #81)")
struct RestrictedSessionDraftTests {
    let fixture = AccountFixture()

    func cleanUp() { try? FileManager.default.removeItem(at: fixture.directory) }

    func session(exposure: AccountContentExposure) -> AccountSession {
        AccountSession(
            manager: fixture.manager(),
            signInService: LiveSignInService(
                transport: fixture.transport, presenter: fixture.presenter, environment: testEnvironment),
            transport: PausableTransport(fixture.transport), defaultServer: liveHost,
            contentExposure: exposure
        ) { _, _, _ in
            OpenedRepository(repository: FixtureRepository(projects: [], tasks: []))
        }
    }

    /// The drafts an earlier, ordinary launch left in `folder`, in the clear.
    func leaveEarlierDrafts(in folder: AccountDataFolder) throws {
        FileQuickAddDraftStore(url: folder.quickAddDraft).save(QuickAddDraft(context: .inbox, title: "Earlier draft"))
        FileQuickAddDraftStore(url: folder.quickEntryDraft).save(
            QuickAddDraft(context: .inbox, title: "Earlier entry"))
        let edits = TaskEditDraftStore(file: folder.taskEditDrafts)
        let editor = StubEditor(taskID: "t1", comment: "Earlier comment")
        // The store holds its editors weakly.
        withExtendedLifetime(editor) {
            edits.register(editor)
            #expect(edits.recordAll())
        }
        try #require(FileManager.default.fileExists(atPath: folder.quickAddDraft.path))
        try #require(FileManager.default.fileExists(atPath: folder.quickEntryDraft.path))
        try #require(FileManager.default.fileExists(atPath: folder.taskEditDrafts.path))
    }

    func contents(of folder: AccountDataFolder) -> [Data?] {
        [folder.quickAddDraft, folder.quickEntryDraft, folder.taskEditDrafts].map { try? Data(contentsOf: $0) }
    }

    func temporaryFolder() -> AccountDataFolder {
        AccountDataFolder(url: fixture.directory.appendingPathComponent(UUID().uuidString, isDirectory: true))
    }

    // MARK: - The stores

    @Test("A restricted account's drafts read no earlier file and write none")
    func restrictedStoresStayInMemory() throws {
        defer { cleanUp() }
        let folder = temporaryFolder()
        try leaveEarlierDrafts(in: folder)
        let before = contents(of: folder)

        let drafts = AccountDrafts.open(in: folder, exposure: .restricted)
        #expect(drafts.quickAdd.load() == nil)
        #expect(drafts.quickAdd.problem == nil)
        #expect(drafts.quickEntry.load() == nil)
        #expect(drafts.taskEdits.isSessionOnly)
        #expect(drafts.taskEdits.unsavedEditCount == 0)

        drafts.quickAdd.save(QuickAddDraft(context: .inbox, title: "Secret plan"))
        drafts.quickEntry.save(QuickAddDraft(context: .inbox, title: "Secret entry"))
        drafts.quickAdd.flush()
        drafts.quickEntry.flush()
        let editor = StubEditor(taskID: "t2", comment: "Secret comment")
        withExtendedLifetime(editor) {
            drafts.taskEdits.register(editor)
            drafts.taskEdits.recordAll()
        }

        // Held for this session …
        #expect(drafts.quickAdd.load()?.title == "Secret plan")
        #expect(drafts.quickEntry.load()?.title == "Secret entry")
        #expect(drafts.quickAdd.problem == .sessionOnly)
        #expect(drafts.quickEntry.problem == .sessionOnly)
        drafts.quickAdd.save(nil)
        #expect(drafts.quickAdd.problem == nil)
        #expect(drafts.quickEntry.problem == .sessionOnly)
        #expect(drafts.taskEdits.unsavedEditCount == 1)
        // … and the earlier files are exactly as they were: not read, not overwritten, kept.
        #expect(contents(of: folder) == before)
    }

    @Test("A restricted account writes nothing into a folder without drafts")
    func restrictedStoresCreateNoFile() throws {
        defer { cleanUp() }
        let folder = temporaryFolder()
        let drafts = AccountDrafts.open(in: folder, exposure: .restricted)
        drafts.quickAdd.save(QuickAddDraft(context: .inbox, title: "Secret plan"))
        drafts.quickEntry.save(QuickAddDraft(context: .inbox, title: "Secret entry"))
        drafts.quickAdd.flush()
        drafts.quickEntry.flush()
        let editor = StubEditor(taskID: "t2", subtasks: ["Secret subtask"])
        withExtendedLifetime(editor) {
            drafts.taskEdits.register(editor)
            drafts.taskEdits.recordAll()
        }
        #expect(!FileManager.default.fileExists(atPath: folder.url.path))
    }

    @Test("An ordinary account keeps its drafts in its folder, as before")
    func allowedStoresUseFiles() throws {
        defer { cleanUp() }
        let folder = temporaryFolder()
        try leaveEarlierDrafts(in: folder)
        let drafts = AccountDrafts.open(in: folder, exposure: .allowed)
        #expect(drafts.quickAdd.load()?.title == "Earlier draft")
        #expect(drafts.quickEntry.load()?.title == "Earlier entry")
        #expect(!drafts.taskEdits.isSessionOnly)
        #expect(drafts.taskEdits.unsavedEditCount == 1)
    }

    @Test("A session-only store reports text that would be lost when the app ends")
    func sessionOnlyRecordAllReportsLoss() {
        let store = TaskEditDraftStore.sessionOnly()
        #expect(store.recordAll())
        let editor = StubEditor(taskID: "t3", comment: "Who has the key")
        withExtendedLifetime(editor) {
            store.register(editor)
            // The Mac's Quit asks before this text goes (`MacQuit`).
            #expect(!store.recordAll())
            editor.edit = nil
            #expect(store.recordAll())
        }

        // The fixtures' memory store answers as before.
        let fixtures = TaskEditDraftStore()
        let other = StubEditor(taskID: "t3", comment: "Who has the key")
        withExtendedLifetime(other) {
            fixtures.register(other)
            #expect(fixtures.recordAll())
        }
        #expect(!fixtures.isSessionOnly)
    }

    // MARK: - The session

    @Test("A restricted session neither shows nor touches an earlier plaintext draft of its account")
    func restrictedSessionIgnoresEarlierDrafts() throws {
        defer { cleanUp() }
        let stored = fixture.manager().store(signInResult(access: nil)).account
        let folder = try #require(fixture.manager().dataFolder(for: stored.id))
        try leaveEarlierDrafts(in: folder)
        let before = contents(of: folder)

        let session = session(exposure: .restricted)
        #expect(session.repository != nil)
        let quickAdd = try #require(session.quickAddDraftStore)
        let quickEntry = try #require(session.quickEntryDraftStore)
        let edits = try #require(session.taskEditDrafts)
        #expect(quickAdd.load() == nil)
        #expect(quickEntry.load() == nil)
        #expect(edits.isSessionOnly)
        #expect(edits.unsavedEditCount == 0)

        quickAdd.save(QuickAddDraft(context: .inbox, title: "Secret plan"))
        quickAdd.flush()
        #expect(contents(of: folder) == before)

        // The next restricted launch starts without this session's draft.
        let next = self.session(exposure: .restricted)
        #expect(next.quickAddDraftStore?.load() == nil)
    }

    @Test("An ordinary session still offers its account's draft from the previous launch")
    func ordinarySessionKeepsDrafts() throws {
        defer { cleanUp() }
        let stored = fixture.manager().store(signInResult(access: nil)).account
        let folder = try #require(fixture.manager().dataFolder(for: stored.id))
        try leaveEarlierDrafts(in: folder)

        let session = session(exposure: .allowed)
        #expect(session.quickAddDraftStore?.load()?.title == "Earlier draft")
        #expect(session.quickEntryDraftStore?.load()?.title == "Earlier entry")
        #expect(session.taskEditDrafts?.isSessionOnly == false)
        #expect(session.taskEditDrafts?.unsavedEditCount == 1)
    }
}

/// An editor holding one draft, standing in for a task detail or a comment field.
@MainActor
private final class StubEditor: TaskEditor {
    let editorID = UUID()
    var edit: TaskEditDraft?
    var isEditorOpen: Bool { true }
    var isSavingEdits: Bool { false }
    var unfinishedEdit: TaskEditDraft? { edit }

    /// The draft carries the editor's ID, as a task detail's does.
    init(taskID: TaskID, subtasks: [String] = [], comment: String? = nil) {
        edit = TaskEditDraft(id: editorID, taskID: taskID, subtasks: subtasks, comment: comment)
    }

    func finishEdits(addsSubtask: Bool) async {}
}
