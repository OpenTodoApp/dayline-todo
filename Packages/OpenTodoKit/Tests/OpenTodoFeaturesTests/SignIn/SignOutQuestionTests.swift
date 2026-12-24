import Foundation
import GRDB
import OpenTodoAPI
import OpenTodoExtensionBridge
import OpenTodoModel
import OpenTodoRepository
import OpenTodoWatchBridge
import Testing
@testable import OpenTodoFeatures

/// What the sign-out question and the account-switch question count (audit B-6, B-7): both
/// delete the account's data, the unsaved text of its task details too, so neither may say
/// that nothing is lost when something is, or when nobody could look.
@MainActor
@Suite("Sign-out question: what it counts")
struct SignOutQuestionTests {
    typealias Question = SignInGateModel.SignOutRequest

    @Test("Text the task details could not save counts with the unsent changes, on sign-out and on an account switch")
    func unsavedEdits() async throws {
        let setup = try await AccountSwitchTests.setUp(unsent: 1)
        defer { setup.cleanUp() }
        let store = try #require(setup.session.taskEditDrafts)
        let repository = try #require(setup.opened.repositories.first)
        let task = try #require(await repository.allTasks().first)
        let lists = TaskLists(repository: repository, editDrafts: store)

        // A comment kept on the device after its screen closed: it is never sent on its own.
        let comments = lists.commentsModel(task.id, accountID: "user-1")
        let commentsRun = Task { await comments.run() }
        try #require(await eventually { comments.canCompose })
        comments.draft = "Who has the key"
        commentsRun.cancel()
        await commentsRun.value
        // A subtask still being typed in a detail that is open.
        let detail = lists.detailModel(task.id)
        let detailRun = Task { await detail.run() }
        defer { detailRun.cancel() }
        try #require(await eventually { detail.phase == .loaded })
        detail.subtaskDraft = "Buy a hose"

        setup.session.gate.requestSignOut(unsentChangeCount: 1)
        #expect(setup.session.gate.signOutRequest == Question(unsentChangeCount: 3))
        setup.session.gate.cancelSignOut()

        try await AccountSwitchTests.renew(setup, as: "user-2")
        #expect(await eventually { setup.session.gate.accountSwitchRequest != nil })
        #expect(setup.session.gate.accountSwitchRequest?.unsentChangeCount == 3)
        setup.session.gate.cancelAccountSwitch()

        // Saved text is no longer counted.
        detail.subtaskDraft = ""
        #expect(setup.session.gate.signOutQuestion(unsentChangeCount: 1) == Question(unsentChangeCount: 2))
    }

    @Test("Unsent changes that can't be read are unknown, never 0")
    func unreadableOutbox() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
            "SignOutQuestionTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = folder.appendingPathComponent("store.sqlite")
        let url = try #require(URL(string: "https://example.invalid"))
        let server = try #require(ServerConfiguration(baseURL: url))
        let client = OpenTodoClient(server: server, transport: ScriptedTransport(), auth: NoAuth())
        let repository = try LiveRepository.open(databaseAt: database, client: client)
        try await repository.create(TaskDraft(title: "Unsent"))
        #expect(await UnsentChanges.count(in: repository) == 1)

        // The outbox can no longer be read, as in a damaged database.
        let other = try DatabaseQueue(path: database.path)
        try await other.write { try $0.execute(sql: "ALTER TABLE pending_ops RENAME TO pending_ops_unreadable") }

        let count = await UnsentChanges.count(in: repository)
        #expect(count == nil)
        let gate = SignInGateModel(account: SignInGateModelTests.account) {
            SignInModel(service: FakeSignInService(scenario: .tunnelOnly), defaultServer: "opentodo.example.com")
        }
        gate.requestSignOut(unsentChangeCount: count)
        #expect(gate.signOutRequest == Question(unsentChangeCount: 0, unsentChangesAreUnknown: true))
        #expect(gate.signOutRequest?.warnsAboutUnsentChanges == true)
    }

    // MARK: - What the extensions saved (audit 1)

    /// The session of `AccountSwitchTests.setUp(unsent:)` with a shared folder, as the live app
    /// has one, and the account's Today state in it, so the Share extension can save for it.
    @MainActor
    struct Shared {
        let setup: AccountSwitchTests.Setup
        let container: SharedContainer

        static func make() async throws -> Shared {
            let setup = try await AccountSwitchTests.setUp(unsent: 0)
            let container = SharedContainer(url: setup.fixture.directory.appendingPathComponent("Group"))
            setup.session.extensionContainer = container
            let shared = Shared(setup: setup, container: container)
            try shared.publish(for: shared.account)
            return shared
        }

        var account: String { setup.old.id.rawValue }
        var gate: SignInGateModel { setup.session.gate }
        var repository: FixtureRepository { setup.opened.repositories[0] }
        var ledger: URL { setup.folder.extensionCommandLedger }

        func publish(for account: String) throws {
            try container.writeState(
                SharedTodayState(
                    account: SharedAccount(id: account), today: TodaySnapshot(generatedAt: Date(), items: [])))
        }

        /// What the Share extension does for a sheet opened for `account`.
        func share(_ title: String, for account: String? = nil) throws -> ShareSaveResult {
            let draft = try #require(SharedTaskDraft(items: SharedItems(texts: [title])))
            return try container.queueSharedTask(
                draft, at: Date(), shownFor: SharedAccount(id: account ?? self.account))
        }

        func queued(_ title: String) throws -> ExtensionCommand {
            guard case let .queued(command) = try share(title) else { throw CancellationError() }
            return command
        }

        /// The app's intake for the account, on `repository` (the account's by default).
        func intake(_ repository: (any Repository)? = nil) -> ExtensionCommandIntake {
            ExtensionCommandIntake(
                container: container, accountID: account, repository: repository ?? self.repository, ledgerFile: ledger)
        }

        /// The question as the iPhone asks it.
        func ask() async {
            let repository = repository
            await gate.requestSignOut(counting: { await UnsentChanges.count(in: repository) })
        }

        /// Permission bits alone cannot simulate an unreadable file as root in Linux CI.
        func blockQueueRead() throws {
            let item = container.url.appendingPathComponent("queue/blocked.json")
            try FileManager.default.createDirectory(at: item, withIntermediateDirectories: true)
        }

        func cleanUp() { setup.cleanUp() }
    }

    @Test("A Share save the intake could not take in yet is counted, with an empty outbox")
    func blockedShareCounts() async throws {
        let shared = try await Shared.make()
        defer { shared.cleanUp() }
        let share = try shared.queued("Read later")
        // The database can't be written right now: the save stays queued.
        let blocked = FailingWritesRepository(base: shared.repository) { _ in true }
        #expect(await shared.intake(blocked).takeIn().stoppedEarly)
        #expect(await UnsentChanges.count(in: shared.repository) == 0, "The outbox is empty")

        await shared.ask()
        let question = try #require(shared.gate.signOutRequest)
        #expect(question.unsentChangeCount == 1)
        #expect(question.warnsAboutUnsentChanges, "The question names the unsent change")
        #expect(question.extensionSaves?.waiting == [share.id])
    }

    @Test("A second save while the question shows asks again; only what a question counted is discarded")
    func saveDuringQuestion() async throws {
        let shared = try await Shared.make()
        defer { shared.cleanUp() }
        let first = try shared.queued("First")
        await shared.ask()
        let asked = try #require(shared.gate.signOutRequest)
        #expect(asked.unsentChangeCount == 1)

        let second = try shared.queued("Second")
        shared.gate.confirmSignOut()
        #expect(shared.gate.account != nil, "Nothing signed out")
        #expect(shared.setup.session.account?.id == shared.setup.old.id)
        let again = try #require(shared.gate.signOutRequest)
        #expect(again.unsentChangeCount == 2)
        #expect(again.extensionSaves?.waiting == [first.id, second.id])
        #expect(!shared.container.isRetired(shared.account))
        #expect(shared.container.queuedCommandIDs(for: shared.account) == [first.id, second.id])
        // The dialog that closed after the button does not take the new question with it.
        shared.gate.cancelSignOut(asked)
        #expect(shared.gate.signOutRequest == again)

        shared.gate.confirmSignOut()
        #expect(shared.gate.account == nil)
        #expect(shared.gate.signOutRequest == nil)
        #expect(shared.container.isRetired(shared.account))
        #expect(shared.container.queuedCommandIDs(for: shared.account) == [])
        #expect(shared.container.readState() == .signedOut)
        // A sheet that was open for the account saves nothing now and keeps its draft.
        #expect(try shared.share("Too late") == .notSignedIn)
        #expect(shared.container.queuedCommandIDs(for: shared.account) == [])
    }

    @Test("A save taken in while the question shows asks again: the outbox was counted without it")
    func takenInDuringQuestion() async throws {
        let shared = try await Shared.make()
        defer { shared.cleanUp() }
        await shared.ask()
        let asked = try #require(shared.gate.signOutRequest)
        #expect(asked.unsentChangeCount == 0)
        #expect(!asked.warnsAboutUnsentChanges)

        let share = try shared.queued("Read later")
        #expect(await shared.intake().takeIn().stored == [share.id])
        #expect(shared.container.queuedCommandIDs(for: shared.account) == [], "Now in the outbox")

        shared.gate.confirmSignOut()
        let again = try #require(shared.gate.signOutRequest)
        #expect(again.unsentChangeCount == 1)
        #expect(again.extensionSaves?.takenInSince == [share.id])
        #expect(shared.gate.account != nil)

        shared.gate.confirmSignOut()
        #expect(shared.gate.account == nil)
    }

    @Test("A save taken in just before reading the outbox counts once")
    func takenInDuringCount() async throws {
        let shared = try await Shared.make()
        defer { shared.cleanUp() }
        _ = try shared.queued("Read later")
        let intake = shared.intake()
        let question = await shared.gate.signOutQuestion(counting: {
            await intake.takeIn()
            return await UnsentChanges.count(in: shared.repository)
        })
        #expect(question.unsentChangeCount == 1)
        #expect(!question.unsentChangesAreUnknown)
    }

    @Test("A save taken in already is counted once, also when its file is still queued")
    func takenInCountsOnce() async throws {
        let shared = try await Shared.make()
        defer { shared.cleanUp() }
        let share = try shared.queued("Read later")
        #expect(await shared.intake().takeIn().stored == [share.id])
        // The app stopped before it removed the file.
        try shared.container.enqueue(share)
        #expect(await UnsentChanges.count(in: shared.repository) == 1)

        await shared.ask()
        let question = try #require(shared.gate.signOutRequest)
        #expect(question.unsentChangeCount == 1, "In the outbox, not twice")
        #expect(question.extensionSaves?.waiting == [])

        shared.gate.confirmSignOut()
        #expect(shared.gate.account == nil, "Nothing more than counted")
    }

    @Test("A queue that can't be read makes the question unknown; confirming it signs out")
    func unreadableQueue() async throws {
        let shared = try await Shared.make()
        defer { shared.cleanUp() }
        _ = try shared.queued("Read later")
        try shared.blockQueueRead()

        await shared.ask()
        let question = try #require(shared.gate.signOutRequest)
        #expect(question.unsentChangesAreUnknown)
        #expect(question.warnsAboutUnsentChanges)
        #expect(question.extensionSaves?.isUnknown == true)

        shared.gate.confirmSignOut()
        #expect(shared.gate.account == nil, "The question said the changes may be lost")
        #expect(shared.container.isRetired(shared.account))
    }

    @Test("A question that counted the queue asks again once it can't be read")
    func queueBecomesUnreadable() async throws {
        let shared = try await Shared.make()
        defer { shared.cleanUp() }
        _ = try shared.queued("Read later")
        await shared.ask()
        #expect(shared.gate.signOutRequest?.unsentChangeCount == 1)
        try shared.blockQueueRead()

        shared.gate.confirmSignOut()
        #expect(shared.gate.account != nil)
        #expect(shared.gate.signOutRequest?.unsentChangesAreUnknown == true)
        #expect(!shared.container.isRetired(shared.account))
    }

    @Test("Cancelling keeps every save and the account's folder usable; after a restart they are taken in")
    func cancelKeepsSaves() async throws {
        let shared = try await Shared.make()
        defer { shared.cleanUp() }
        let first = try shared.queued("First")
        await shared.ask()
        shared.gate.cancelSignOut()
        #expect(shared.gate.signOutRequest == nil)
        #expect(!shared.container.isRetired(shared.account))
        let second = try shared.queued("Second")

        // A new launch: another view of the folder, a new intake.
        let relaunched = SharedContainer(url: shared.container.url)
        #expect(relaunched.queuedCommandIDs(for: shared.account) == [first.id, second.id])
        let report = await ExtensionCommandIntake(
            container: relaunched, accountID: shared.account, repository: shared.repository, ledgerFile: shared.ledger
        ).takeIn()
        #expect(Set(report.stored) == [first.id, second.id])
        #expect(await UnsentChanges.count(in: shared.repository) == 2)
    }

    @Test("Even an unknown count cannot bypass the lock when retiring an account")
    func retirementFailure() async throws {
        let shared = try await Shared.make()
        defer { shared.cleanUp() }
        let first = try shared.queued("Before the question")
        await shared.ask()
        let lock = shared.container.url.appendingPathComponent("queue.lock")
        try FileManager.default.removeItem(at: lock)
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        shared.gate.confirmSignOut()
        #expect(shared.gate.signOutRequest?.extensionSaves?.retirementFailed == true)
        #expect(shared.gate.account != nil)
        shared.gate.confirmSignOut()
        #expect(shared.gate.account != nil)
        #expect(shared.container.queuedCommandIDs(for: shared.account) == [first.id])

        try FileManager.default.removeItem(at: lock)
        shared.gate.cancelSignOut()
        await shared.ask()
        #expect(shared.gate.signOutRequest?.unsentChangeCount == 1)
        shared.gate.confirmSignOut()
        #expect(shared.container.isRetired(shared.account))
    }

    @Test("A Settings question from a previous account cannot sign out the next account")
    func staleSettingsQuestion() async throws {
        let shared = try await Shared.make()
        defer { shared.cleanUp() }
        let stale = await shared.gate.signOutQuestion(counting: { 0 })
        let queue = shared.container.url.appendingPathComponent("queue")
        try Data().write(to: queue)
        let unknown = await shared.gate.signOutQuestion(counting: { 0 })
        #expect(unknown.extensionSaves?.isUnknown == true)
        try FileManager.default.removeItem(at: queue)
        try await AccountSwitchTests.renew(shared.setup, as: "user-2")
        try #require(await eventually { shared.gate.accountSwitchRequest != nil })
        shared.gate.confirmAccountSwitch()
        try #require(
            await eventually {
                shared.setup.session.account.map { $0.id != shared.setup.old.id } ?? false
            })
        let next = try #require(shared.setup.session.account?.id.rawValue)
        try shared.publish(for: next)
        #expect(shared.gate.signOut(confirming: stale) == nil)
        #expect(shared.gate.signOut(confirming: unknown) == nil)
        #expect(shared.gate.account != nil)
        #expect(!shared.container.isRetired(next))
    }

    @Test("A failed retirement also stops an account switch and preserves the queue")
    func failedSwitch() async throws {
        let shared = try await Shared.make()
        defer { shared.cleanUp() }
        let first = try shared.queued("Keep this")
        try await AccountSwitchTests.renew(shared.setup, as: "user-2")
        try #require(await eventually { shared.gate.accountSwitchRequest != nil })
        let record = shared.container.url.appendingPathComponent("retired-accounts.json")
        try FileManager.default.createDirectory(at: record, withIntermediateDirectories: false)
        shared.gate.confirmAccountSwitch()
        #expect(shared.gate.accountSwitchRequest?.extensionSaves?.retirementFailed == true)
        shared.gate.cancelAccountSwitch()
        #expect(shared.setup.session.account?.id.rawValue == shared.account)
        #expect(shared.container.queuedCommandIDs(for: shared.account) == [first.id])
        try FileManager.default.removeItem(at: record)
        #expect(!shared.container.isRetired(shared.account))
    }

    @Test("The Mac's Settings confirm a question of their own and get the new one back")
    func settingsWindowQuestion() async throws {
        let shared = try await Shared.make()
        defer { shared.cleanUp() }
        let repository = shared.repository
        let question = await shared.gate.signOutQuestion(counting: { await UnsentChanges.count(in: repository) })
        #expect(shared.gate.signOutRequest == nil, "Asked by the window, not the gate")
        _ = try shared.queued("Saved meanwhile")

        let again = try #require(shared.gate.signOut(confirming: question))
        #expect(again.unsentChangeCount == 1)
        #expect(shared.gate.account != nil)
        #expect(shared.gate.signOut(confirming: again) == nil)
        #expect(shared.gate.account == nil)
        #expect(shared.container.queuedCommandIDs(for: shared.account) == [])
    }

    @Test("Switching to another account counts the saves, asks again for a new one, and leaves nothing of A to B")
    func accountSwitch() async throws {
        let shared = try await Shared.make()
        defer { shared.cleanUp() }
        let first = try shared.queued("First")
        try await AccountSwitchTests.renew(shared.setup, as: "user-2")
        #expect(await eventually { shared.gate.accountSwitchRequest != nil })
        let asked = try #require(shared.gate.accountSwitchRequest)
        #expect(asked.unsentChangeCount == 1)
        #expect(asked.extensionSaves?.waiting == [first.id])

        _ = try shared.queued("Second")
        shared.gate.confirmAccountSwitch()
        let again = try #require(shared.gate.accountSwitchRequest)
        #expect(again.unsentChangeCount == 2)
        #expect(again.newAccount == asked.newAccount)
        #expect(shared.setup.session.account?.id == shared.setup.old.id, "Nothing switched")
        shared.gate.cancelAccountSwitch(asked)
        #expect(shared.gate.accountSwitchRequest == again, "The closing dialog keeps the new question")

        shared.gate.confirmAccountSwitch()
        #expect(shared.container.isRetired(shared.account))
        #expect(shared.container.queuedCommandIDs(for: shared.account) == [])
        #expect(
            await eventually {
                shared.setup.session.account.map { $0.id != shared.setup.old.id } ?? false
            })
        let next = try #require(shared.setup.session.account?.id.rawValue)

        // B saves; A's cleanup (the app's reset after A closed) leaves that alone, and B's
        // intake takes in only B's.
        try shared.publish(for: next)
        guard case let .queued(forB) = try shared.share("For B", for: next) else {
            Issue.record("Not queued for B")
            return
        }
        try shared.container.reset(retiring: shared.account)
        #expect(shared.container.queuedCommandIDs(for: next) == [forB.id])
        let other = FixtureRepository(projects: [], tasks: [])
        let report = await ExtensionCommandIntake(
            container: shared.container, accountID: next, repository: other, ledgerFile: nil
        ).takeIn()
        #expect(report.stored == [forB.id])
        #expect(try await other.currentTask(forB.taskID) != nil)
    }

    @Test("Task edits that can't be read are unknown too")
    func unreadableEdits() {
        var files = QuickAddDraftFiles()
        files.read = { _ in throw CocoaError(.fileReadNoPermission) }
        let store = TaskEditDraftStore(
            file: FileManager.default.temporaryDirectory.appendingPathComponent("unreadable-edits.json"), files: files)
        #expect(store.unsavedEditCount == nil)
        let gate = SignInGateModel(account: SignInGateModelTests.account) {
            SignInModel(service: FakeSignInService(scenario: .tunnelOnly), defaultServer: "opentodo.example.com")
        }
        gate.unsavedEditCount = { store.unsavedEditCount }
        let question = gate.signOutQuestion(unsentChangeCount: 2)
        #expect(question == Question(unsentChangeCount: 2, unsentChangesAreUnknown: true))
    }
}
