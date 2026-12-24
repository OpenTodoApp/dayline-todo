import Foundation
import OpenTodoExtensionBridge
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

// Issue #81: what the extensions saved as plain text before the app learned that the account is
// encrypted. It waits for the user, who adds or discards it while the account is unlocked
// (docs/encrypted-share-inbox-1.1.md, "Saved before the encryption").

private let now = Fixtures.referenceDate
private let account = "account-1"
private let personal = Workspace(id: "ws-personal", name: "Personal", isDefault: true)
private let work = Workspace(id: "ws-work", name: "Work")

/// Stands in for the account session, until a test locks it.
@MainActor
private final class Lock {
    var isUnlocked = true

    func lock() { isUnlocked = false }

    var reader: SealedShareReader {
        SealedShareReader(
            accountID: account, isUnlocked: { _ in self.isUnlocked },
            opener: { _ in
                guard self.isUnlocked else { return nil }
                return { _ in nil }
            })
    }
}

/// The account's server when it is asked for its workspaces, and what happens meanwhile.
@MainActor
private final class Server {
    var asked = 0
    var meanwhile: @MainActor () async -> Void = {}

    func check() async -> Bool {
        asked += 1
        await meanwhile()
        return true
    }
}

@MainActor
@Suite("Saved before the account was encrypted (issue #81)")
struct EarlierSavesTests {
    private let root: URL
    private let container: SharedContainer
    private let ledger: URL
    private let lock = Lock()

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("EarlierSavesTests-\(UUID().uuidString)", isDirectory: true)
        container = SharedContainer(url: root.appendingPathComponent("Group", isDirectory: true))
        ledger = root.appendingPathComponent("Account/Extensions/intake-ledger.json")
        try container.writeState(.withheld)
    }

    private func cleanUp() { try? FileManager.default.removeItem(at: root) }

    private func repository(_ tasks: [TaskItem] = [], workspaces: [Workspace] = []) -> FixtureRepository {
        FixtureRepository(tasks: tasks, calendar: Fixtures.referenceCalendar, now: { now }, workspaces: workspaces)
    }

    private func intake(
        _ repository: any Repository, after previous: ExtensionCommandIntake? = nil, review: ShareReview? = nil,
        checkWorkspaces: (@MainActor @Sendable () async -> Bool)? = nil
    ) -> ExtensionCommandIntake {
        ExtensionCommandIntake(
            container: container, accountID: account, repository: repository, ledgerFile: ledger,
            sealedShares: lock.reader, after: previous, letGo: { review?.letGo(of: $0) ?? true },
            checkWorkspaces: checkWorkspaces, now: { now })
    }

    /// One pass and what Settings shows after it, as the app does it.
    @discardableResult
    private func takeIn(_ intake: ExtensionCommandIntake, showing review: ShareReview) async -> ExtensionIntakeReport {
        let report = await intake.takeIn()
        review.show(nil, sealedReport: report, earlier: await intake.earlierSaves)
        return report
    }

    /// The account has the task of `share` already, for example since its first sync on this device,
    /// and nothing here knows the command that made it.
    @discardableResult
    private func store(
        _ share: ExtensionCommand, as title: String, in base: FixtureRepository, id: CommandID = .generate()
    ) async throws -> TaskItem {
        let task = TaskItem(id: share.taskID, title: title, createdAt: share.issuedAt)
        try await base.perform(.create(id: id, task: task))
        return task
    }

    /// What the extensions left while the account counted as an ordinary one.
    @discardableResult
    private func queue(
        _ action: ExtensionCommand.Action, for owner: String = account, in workspace: WorkspaceID? = nil,
        due: Due? = nil, after seconds: TimeInterval = 0
    ) throws -> ExtensionCommand {
        var source = ExtensionCommand.Source.widget
        if case .create = action { source = .share }
        let command = ExtensionCommand(
            accountID: owner, action: action, issuedAt: now.addingTimeInterval(seconds), source: source,
            destination: workspace.map { ExtensionCommand.Destination(workspaceID: $0) }, due: due)
        try container.enqueue(command)
        return command
    }

    private func queueShare(
        _ title: String, notes: String? = nil, for owner: String = account, in workspace: WorkspaceID? = nil,
        after seconds: TimeInterval = 0
    ) throws -> ExtensionCommand {
        try queue(
            .create(taskID: .generate(), title: title, notes: notes), for: owner, in: workspace, after: seconds)
    }

    private func draft(_ title: String, notes: String? = nil) -> SharedTaskDraft {
        SharedTaskDraft(title: title, notes: notes)
    }

    private func files(holding text: String) throws -> [String] {
        try #require(FileManager.default.subpaths(atPath: root.path)).filter { file in
            let data = (try? Data(contentsOf: root.appendingPathComponent(file))) ?? Data()
            return String(decoding: data, as: UTF8.self).contains(text)
        }
    }

    // MARK: - Nothing by itself

    @Test("The unlocked account lists its own entries, oldest first, and neither stores nor applies one")
    func listsOnly() async throws {
        defer { cleanUp() }
        let open = TaskItem(id: "open", title: "Open", createdAt: now)
        let done = TaskItem(id: "done", title: "Done", completedAt: now, createdAt: now)
        let second = try queueShare("Second", after: 2)
        let first = try queueShare("First")
        let completion = try queue(.complete(open.id), after: 1)
        let reopen = try queue(.reopen(done.id), after: 3)
        let gone = try queue(.complete("gone"), after: 4)
        let other = try queueShare("Other", for: "account-2")
        let waiting = container.queuedCommands()

        let base = repository([open, done])
        for _ in 0..<2 {
            let intake = intake(base)
            let report = await intake.takeIn()
            #expect(report == ExtensionIntakeReport())
            let saves = try #require(await intake.earlierSaves)
            #expect(saves.shares == [first, second])
            #expect(saves.widgetChanges.map(\.command) == [completion, reopen, gone])
            #expect(saves.widgetChanges.map(\.completes) == [true, false, true])
            #expect(
                saves.widgetChanges.map(\.task) == [.open(title: "Open"), .completed(title: "Done"), .missing])
            #expect(await intake.shareForReview == nil, "Its way out would write plain text again")
        }
        #expect(try await base.currentTask(open.id)?.isCompleted == false)
        #expect(try await base.currentTask(done.id)?.isCompleted == true)
        #expect(try await base.currentTask(first.taskID) == nil)
        #expect(container.queuedCommands() == waiting)
        #expect(waiting.contains(other))
    }

    @Test("Locked, closed or signed out: nothing is listed, added or discarded")
    func locked() async throws {
        defer { cleanUp() }
        let share = try queueShare("Private")
        let base = repository()
        let intake = intake(base)
        await intake.takeIn()
        #expect(await intake.earlierSaves?.shares == [share])

        lock.lock()
        #expect(await intake.addEarlierShare(share, with: draft("Private")) == .kept)
        #expect(await !intake.discardEarlierSaves([share]))
        await intake.takeIn()
        #expect(await intake.earlierSaves == nil)

        lock.isUnlocked = true
        await intake.takeIn()
        intake.close()
        #expect(await intake.addEarlierShare(share, with: draft("Private")) == .kept)
        #expect(await !intake.discardEarlierSaves([share]))
        #expect(container.queuedCommands() == [share])
        #expect(try await base.currentTask(share.taskID) == nil)

        let last = self.intake(base)
        await last.takeIn()
        #expect(container.queuedCommandIDs(for: account) == [share.id], "The sign-out question counts it")
        #expect(try container.retire(account) { _ in true })
        #expect(await last.addEarlierShare(share, with: draft("Private")) == .kept)
        #expect(try await base.currentTask(share.taskID) == nil)
    }

    @Test("Locked while the entries are read: none of them is listed")
    func lockedDuringRead() async throws {
        defer { cleanUp() }
        try queue(.complete("task"))
        let lock = lock
        let locking = FailingWritesRepository(
            base: repository([TaskItem(id: "task", title: "Private", createdAt: now)]),
            afterRead: { _ in await lock.lock() }, fails: { _ in false })
        let intake = intake(locking)
        await intake.takeIn()
        #expect(await intake.earlierSaves == nil)
    }

    // MARK: - Adding

    @Test("An added share becomes one task with the edited text, which reaches no file of the shared folder")
    func add() async throws {
        defer { cleanUp() }
        let share = try queueShare("Original", notes: "Notes")
        let next = try queueShare("Next", after: 1)
        let base = repository()
        let intake = intake(base)
        await intake.takeIn()
        #expect(await intake.addEarlierShare(next, with: draft("Next")) == .kept, "Not offered yet")
        #expect(await intake.addEarlierShare(share, with: draft("Edited", notes: "New")) == .added)
        let task = try #require(try await base.currentTask(share.taskID))
        #expect(task.title == "Edited")
        #expect(task.notes == "New")
        #expect(task.isInInbox)
        #expect(task.createdAt == share.issuedAt)
        #expect(container.queuedCommands() == [next])
        #expect(try files(holding: "Edited").isEmpty)
        #expect(try files(holding: "Original").isEmpty)

        // A second window, a restart, and the same file once more.
        #expect(await intake.addEarlierShare(share, with: draft("Edited", notes: "New")) == .alreadyAdded)
        #expect(await intake.addEarlierShare(share, with: draft("Twice")) == .changesNotSaved)
        try container.enqueue(share)
        let later = self.intake(base)
        #expect(await later.takeIn().alreadyTakenIn == [share.id])
        #expect(await later.earlierSaves?.shares == [next])
        #expect(try await base.currentTask(share.taskID)?.title == "Edited")
        #expect(container.queuedCommands() == [next])
    }

    @Test("Locked right before the write: nothing is stored and the share waits for the next unlock")
    func lockedDuringAdd() async throws {
        defer { cleanUp() }
        let share = try queueShare("Private")
        let lock = lock
        let isAdding = Mutex(false)
        let base = repository()
        let locking = FailingWritesRepository(
            base: base,
            afterRead: { _ in if isAdding.withLock({ $0 }) { await lock.lock() } }, fails: { _ in false })
        let intake = intake(locking)
        await intake.takeIn()
        isAdding.withLock { $0 = true }
        #expect(await intake.addEarlierShare(share, with: draft("Private")) == .kept)
        #expect(try await base.currentTask(share.taskID) == nil)
        #expect(container.queuedCommands() == [share])

        lock.isUnlocked = true
        #expect(await self.intake(base).takeIn() == ExtensionIntakeReport())
    }

    @Test("An entry that changed or went while the user looked at it is not stored")
    func changedMeanwhile() async throws {
        defer { cleanUp() }
        let share = try queueShare("Original")
        let base = repository()
        let intake = intake(base)
        await intake.takeIn()
        var replaced = share
        replaced.action = .create(taskID: share.taskID, title: "Replaced", notes: nil)
        try container.enqueue(replaced)
        #expect(await intake.addEarlierShare(share, with: draft("Original")) == .kept)
        #expect(await !intake.discardEarlierSaves([share]))
        #expect(container.queuedCommands() == [replaced])
        container.removeCommand(share.id)
        #expect(await intake.addEarlierShare(share, with: draft("Original")) == .kept)
        #expect(try await base.currentTask(share.taskID) == nil)
    }

    @Test("Whatever can't be stored keeps the share: a failed write, a refused text, one that is too long")
    func failedAdd() async throws {
        defer { cleanUp() }
        let share = try queueShare("Keep")
        let base = repository()
        let refusal = CommandError.unsupported(share.taskID, .encryptedValue)
        for error in [AppError.offline, refusal] as [any Error & Sendable] {
            let intake = intake(FailingWritesRepository(base: base, error: error) { _ in true })
            await intake.takeIn()
            #expect(await intake.addEarlierShare(share, with: draft("Keep")) == .kept)
            #expect(container.queuedCommands() == [share])
        }
        let intake = intake(base)
        await intake.takeIn()
        let long = String(repeating: "a", count: SyncValueSize.maximumBytesBeforeEncryption)
        #expect(await intake.addEarlierShare(share, with: draft("Keep", notes: long)) == .kept)
        #expect(await intake.addEarlierShare(share, with: draft("  ")) == .kept)
        #expect(container.queuedCommands() == [share])
        #expect(await intake.addEarlierShare(share, with: draft("Keep")) == .added)
    }

    @Test("An account that never synced here can't tell what the server has, so nothing is added yet")
    func neverSynced() async throws {
        defer { cleanUp() }
        let share = try queueShare("Keep")
        let base = repository()
        let intake = intake(FailingWritesRepository(base: base, hasNeverSynced: true) { _ in false })
        await intake.takeIn()
        #expect(await intake.earlierSaves?.shares == [share])
        #expect(await intake.addEarlierShare(share, with: draft("Keep")) == .kept)
        #expect(try await base.currentTask(share.taskID) == nil)
        #expect(container.queuedCommands() == [share])
    }

    @Test("A share goes to its own workspace, and to another one only when the user picks it")
    func destination() async throws {
        defer { cleanUp() }
        let kept = try queueShare("Kept", in: work.id)
        let lost = try queueShare("Lost", in: "ws-gone", after: 1)
        let base = repository(workspaces: [personal, work])
        let intake = intake(base)
        await intake.takeIn()
        #expect(await intake.earlierSaves?.workspaces == nil)
        let elsewhere = ExtensionCommand.Destination(workspaceID: personal.id)
        #expect(await intake.addEarlierShare(kept, with: draft("Kept"), destination: elsewhere) == .kept)
        #expect(await intake.addEarlierShare(kept, with: draft("Kept")) == .added)
        #expect(try await base.currentTask(kept.taskID)?.workspaceID == work.id)

        await intake.takeIn()
        #expect(await intake.earlierSaves?.workspaces == [personal, work])
        #expect(await intake.addEarlierShare(lost, with: draft("Lost")) == .kept)
        let gone = ExtensionCommand.Destination(workspaceID: "ws-gone")
        #expect(await intake.addEarlierShare(lost, with: draft("Lost"), destination: gone) == .kept)
        #expect(try await base.currentTask(lost.taskID) == nil)
        let picked = ExtensionCommand.Destination(workspaceID: work.id)
        #expect(await intake.addEarlierShare(lost, with: draft("Lost"), destination: picked) == .added)
        #expect(try await base.currentTask(lost.taskID)?.workspaceID == work.id)
        #expect(container.queuedCommands().isEmpty)
    }

    @Test(
        "A task from Siri that waited keeps its due date through every edit, also in another Inbox",
        arguments: [work.id, "ws-gone"],
        [Due.allDay(year: 2030, month: 3, day: 9), .floating(CalendarDay(year: 2030, month: 3, day: 8), hour: 9)])
    func dueOfTaskFromSiri(workspace: WorkspaceID, due: Due) async throws {
        defer { cleanUp() }
        let said = try queue(.create(taskID: .generate(), title: "Said", notes: nil), in: workspace, due: due)
        let base = repository(workspaces: [personal, work])
        let review = ShareReview()
        let intake = intake(base, review: review)
        await takeIn(intake, showing: review)
        let editor = try #require(review.editor)
        #expect(editor.command == said)
        editor.title = "Corrected"
        editor.notes = "More"
        if workspace != work.id { editor.place = ExtensionCommand.Destination(workspaceID: personal.id) }

        // A failed attempt first: what waits stays as Siri left it.
        lock.lock()
        #expect(await intake.addEarlierShare(said, with: editor.draft, destination: editor.place) == .kept)
        #expect(container.queuedCommands() == [said])
        lock.isUnlocked = true
        #expect(await intake.addEarlierShare(said, with: editor.draft, destination: editor.place) == .added)
        let task = try #require(try await base.currentTask(said.taskID))
        #expect(task.title == "Corrected")
        #expect(task.notes == "More")
        #expect(task.due == due)
        #expect(task.workspaceID == (workspace == work.id ? work.id : nil))
        #expect(container.queuedCommands().isEmpty)
        #expect(try files(holding: "Corrected").isEmpty)
    }

    @Test("Its server is asked at every save, not for the list, and a lock or a deletion found then stores nothing")
    func checksWorkspaceAtSave() async throws {
        defer { cleanUp() }
        let share = try queueShare("Kept", in: work.id)
        let base = repository(workspaces: [personal, work])
        let server = Server()
        let review = ShareReview()
        let intake = intake(base, review: review) { await server.check() }
        for _ in 0..<2 { await takeIn(intake, showing: review) }
        #expect(server.asked == 0, "It may wait for weeks, and every pass would wait for the server")
        #expect(review.editor?.places == [])

        server.meanwhile = { [lock] in lock.lock() }
        #expect(await intake.addEarlierShare(share, with: draft("Kept")) == .kept)
        #expect(server.asked == 1)
        lock.isUnlocked = true

        // What the server said for that attempt is old by now.
        server.meanwhile = { await base.setWorkspaces([personal]) }
        #expect(await intake.addEarlierShare(share, with: draft("Kept")) == .kept)
        #expect(server.asked == 2)
        #expect(try await base.currentTask(share.taskID) == nil)
        #expect(container.queuedCommands() == [share])

        // The pass after it offers the Inboxes that are left.
        await takeIn(intake, showing: review)
        #expect(review.editor?.places.map(\.workspace) == [personal])
        let picked = ExtensionCommand.Destination(workspaceID: personal.id)
        #expect(await intake.addEarlierShare(share, with: draft("Kept"), destination: picked) == .added)
        #expect(server.asked == 2, "The default workspace can't be deleted")
        #expect(container.queuedCommands().isEmpty)
    }

    @Test("Its server does not answer at the save: the share goes to its own Inbox, like a task typed offline")
    func savesOffline() async throws {
        defer { cleanUp() }
        let share = try queueShare("Offline", in: work.id)
        let base = repository(workspaces: [personal, work])
        let intake = intake(base) { false }
        await intake.takeIn()
        #expect(await intake.addEarlierShare(share, with: draft("Offline")) == .added)
        #expect(try await base.currentTask(share.taskID)?.workspaceID == work.id)
        #expect(container.queuedCommands().isEmpty)
    }

    @Test("Another account opens during the write: it is noted before the next intake reads the ledger")
    func switchDuringAdd() async throws {
        defer { cleanUp() }
        let share = try queueShare("Slow")
        let base = repository()
        let gate = WriteGate()
        let intake = intake(
            FailingWritesRepository(base: base, beforeWrite: { _ in await gate.pass() }, fails: { _ in false }))
        await intake.takeIn()
        let adding = Task { await intake.addEarlierShare(share, with: draft("Slow")) }
        await gate.reached()
        #expect(await !intake.discardEarlierSaves([share]), "It is being stored")
        intake.close()
        let next = self.intake(base, after: intake)
        let pass = Task { await next.takeIn() }
        await gate.open()
        #expect(await adding.value == .added)
        #expect(await pass.value == ExtensionIntakeReport())
        #expect(await next.takenInCommandIDs == [share.id])
        #expect(container.queuedCommands().isEmpty)
    }

    // MARK: - Taken in before

    @Test("An entry the account took in before is not offered again, also when its note was lost")
    func takenInBefore() async throws {
        defer { cleanUp() }
        let share = try queueShare("Shared")
        let completion = try queue(.complete("task"), after: 1)
        let base = repository([TaskItem(id: "task", title: "Task", createdAt: now)])
        // As an ordinary account, right before the encryption.
        let ordinary = ExtensionCommandIntake(
            container: container, accountID: account, repository: base, ledgerFile: ledger, now: { now })
        #expect(await ordinary.takeIn().stored == [share.id, completion.id])
        let task = try #require(try await base.currentTask(share.taskID))
        try await base.perform(.delete(task))
        for keepsLedger in [true, false] {
            // The app ended before it removed the files.
            try container.enqueue(share)
            try container.enqueue(completion)
            if !keepsLedger { try FileManager.default.removeItem(at: ledger) }
            let intake = intake(base)
            let report = await intake.takeIn()
            #expect(report.alreadyTakenIn == [share.id, completion.id])
            #expect(!report.hasChanges)
            #expect(await intake.earlierSaves == EarlierSaves())
            #expect(container.queuedCommands().isEmpty)
        }
        #expect(try await base.currentTask(share.taskID)?.isDeleted != false, "Deleted since, and it stays so")
    }

    @Test("Already there with another text: edits are not stored, not lost unseen, and make no second task")
    func editedButTakenInBefore() async throws {
        defer { cleanUp() }
        let share = try queueShare("Original", notes: "Notes")
        let base = repository()
        let review = ShareReview()
        let intake = intake(base, review: review)
        await takeIn(intake, showing: review)
        let editor = try #require(review.editor)
        editor.title = "Edited"
        try await store(share, as: "Changed in the web app", in: base)
        let stored = try await base.currentTask(share.taskID)

        // The app becomes active again while the user is typing.
        #expect(await takeIn(intake, showing: review) == ExtensionIntakeReport())
        try #require(review.editor === editor)
        #expect(await intake.addEarlierShare(share, with: editor.draft) == .changesNotSaved)
        editor.earlierResult = .changesNotSaved
        #expect(await takeIn(intake, showing: review) == ExtensionIntakeReport())
        #expect(review.editor === editor)
        #expect(editor.title == "Edited")
        #expect(try await base.currentTask(share.taskID) == stored)
        #expect(await base.inboxSnapshot().map(\.id) == [share.taskID])
        #expect(container.queuedCommands() == [share], "Unchanged, until the user discards it")
        #expect(try files(holding: "Edited").isEmpty)

        #expect(await intake.discardEarlierSaves([share]))
        await takeIn(intake, showing: review)
        #expect(review.editor == nil)
        #expect(try await base.currentTask(share.taskID) == stored)
        #expect(container.queuedCommands().isEmpty)
    }

    @Test("Already there: an entry with nothing new in it goes, and its task stays as it is")
    func uneditedAndTakenInBefore() async throws {
        defer { cleanUp() }
        let base = repository()
        let review = ShareReview()
        let intake = intake(base, review: review)
        // Saved as it was, and with an edit that the task has as well.
        for title in ["Original", "Edited"] {
            let share = try queueShare("Original")
            await takeIn(intake, showing: review)
            try #require(review.editor?.command == share)
            let stored = try await store(share, as: "Edited", in: base)
            #expect(await intake.addEarlierShare(share, with: draft(title)) == .alreadyAdded)
            #expect(try await base.currentTask(share.taskID)?.title == stored.title)
            #expect(container.queuedCommands().isEmpty)
        }
        // On screen, but not touched: the next pass removes it.
        let share = try queueShare("Original")
        await takeIn(intake, showing: review)
        try #require(review.editor?.command == share)
        try await store(share, as: "Edited", in: base)
        #expect(await takeIn(intake, showing: review).alreadyTakenIn == [share.id])
        #expect(review.editor == nil)
        #expect(container.queuedCommands().isEmpty)
    }

    @Test("Deleted since: saving says so, also without an edit, and the task stays deleted", arguments: [true, false])
    func deletedSince(isEdited: Bool) async throws {
        defer { cleanUp() }
        let share = try queueShare("Original")
        let base = repository()
        let review = ShareReview()
        let intake = intake(base, review: review)
        await takeIn(intake, showing: review)
        let editor = try #require(review.editor)
        if isEdited { editor.title = "Edited" }
        // The command is still known, so the pass after the answer could remove the entry.
        try await base.perform(.delete(store(share, as: "Original", in: base, id: share.id)))

        #expect(await intake.addEarlierShare(share, with: editor.draft) == .deletedSince)
        editor.earlierResult = .deletedSince
        #expect(await takeIn(intake, showing: review) == ExtensionIntakeReport())
        #expect(review.editor === editor, "Until the user has read it")
        #expect(try await base.currentTask(share.taskID) == nil)
        #expect(await base.inboxSnapshot().isEmpty)
        #expect(container.queuedCommands() == [share])

        // After a lock nothing of the edit is left, and the entry goes by itself.
        review.show(nil)
        #expect(await takeIn(self.intake(base, review: review), showing: review).alreadyTakenIn == [share.id])
        #expect(review.editor == nil)
        #expect(try await base.currentTask(share.taskID) == nil)
        #expect(container.queuedCommands().isEmpty)
    }

    @Test("Stored by someone else right before the write: the edit is not reported as added", arguments: [true, false])
    func collision(sameCommand: Bool) async throws {
        defer { cleanUp() }
        let share = try queueShare("Original")
        let base = repository()
        let colliding = FailingWritesRepository(
            base: base,
            beforeWrite: { command in
                let task = TaskItem(id: share.taskID, title: "Original", createdAt: now)
                _ = try? await base.perform(.create(id: sameCommand ? command.id : "other", task: task))
            }, fails: { _ in false })
        let intake = intake(colliding)
        await intake.takeIn()
        #expect(await intake.addEarlierShare(share, with: draft("Edited")) == .changesNotSaved)
        #expect(await base.inboxSnapshot().map(\.title) == ["Original"])
        #expect(container.queuedCommands() == [share])
        #expect(await intake.takenInCommandIDs.isEmpty)
    }

    @Test("Locked, closed or unreadable while the earlier task is looked up: nothing is said or removed")
    func unknownWhetherTakenInBefore() async throws {
        defer { cleanUp() }
        let share = try queueShare("Original")
        let base = repository()
        let lock = lock
        let reads = Mutex<[@MainActor @Sendable () -> Void]>([])
        let watched = FailingWritesRepository(
            base: base,
            afterRead: { _ in
                if let next = reads.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { await next() }
            }, fails: { _ in false })
        let locking = intake(watched)
        let closing = intake(watched)
        let unreadable = Mutex(false)
        let failing = intake(
            FailingWritesRepository(
                base: base, afterRead: { _ in unreadable.withLock { $0 = true } },
                failsRead: { _ in unreadable.withLock { $0 } }, fails: { _ in false }))
        for intake in [locking, closing, failing] { await intake.takeIn() }
        unreadable.withLock { $0 = false }
        try await store(share, as: "Changed", in: base)

        // The first read finds the task, the second one asks what it says.
        reads.withLock { $0 = [{}, { lock.lock() }] }
        #expect(await locking.addEarlierShare(share, with: draft("Edited")) == .kept)
        lock.isUnlocked = true
        reads.withLock { $0 = [{}, { closing.close() }] }
        #expect(await closing.addEarlierShare(share, with: draft("Edited")) == .kept)
        #expect(await failing.addEarlierShare(share, with: draft("Edited")) == .kept)
        #expect(try await base.currentTask(share.taskID)?.title == "Changed")
        #expect(container.queuedCommands() == [share])
    }

    @Test("Already there, and another Inbox was picked: the task is not moved, and the user learns that")
    func pickedButTakenInBefore() async throws {
        defer { cleanUp() }
        let share = try queueShare("Lost", in: "ws-gone")
        let base = repository(workspaces: [personal, work])
        let review = ShareReview()
        let intake = intake(base, review: review)
        await takeIn(intake, showing: review)
        let editor = try #require(review.editor)
        editor.place = ExtensionCommand.Destination(workspaceID: work.id)
        try await store(share, as: "Lost", in: base)
        #expect(await takeIn(intake, showing: review) == ExtensionIntakeReport())
        try #require(review.editor === editor)
        #expect(
            await intake.addEarlierShare(share, with: editor.draft, destination: editor.place) == .changesNotSaved)
        #expect(try await base.currentTask(share.taskID)?.workspaceID == nil)
        #expect(container.queuedCommands() == [share])
    }

    // MARK: - Discarding

    @Test("Discarding deletes exactly the entries the user saw, and changes no task")
    func discard() async throws {
        defer { cleanUp() }
        let task = TaskItem(id: "task", title: "Task", createdAt: now)
        let share = try queueShare("Mine")
        let completion = try queue(.complete(task.id))
        let base = repository([task])
        let intake = intake(base)
        await intake.takeIn()
        // Saved for another account, and one this account's list never showed.
        let other = try queueShare("Other", for: "account-2")
        let unseen = try queueShare("Unseen")
        #expect(await !intake.discardEarlierSaves([completion, other]))
        #expect(await !intake.discardEarlierSaves([unseen]))
        #expect(container.queuedCommands().count == 4)

        #expect(await intake.discardEarlierSaves([completion]))
        #expect(try await base.currentTask(task.id)?.isCompleted == false)
        #expect(await intake.discardEarlierSaves([share]))
        #expect(await intake.addEarlierShare(share, with: draft("Mine")) == .kept, "In another window")
        #expect(try await base.currentTask(share.taskID) == nil)
        #expect(Set(container.queuedCommands()) == [other, unseen])
        await intake.takeIn()
        #expect(await intake.earlierSaves?.shares == [unseen])
        #expect(await intake.earlierSaves?.widgetChanges == [])
    }

    @Test("A completion that was stored in part is shown, not finished, and forgotten when it is discarded")
    func partlyStored() async throws {
        defer { cleanUp() }
        let parent = TaskItem(id: "parent", title: "Parent", createdAt: now)
        let child = TaskItem(id: "child", title: "Child", parentID: parent.id, createdAt: now)
        let base = repository([parent, child])
        let completion = try queue(.complete(parent.id))
        let ordinary = ExtensionCommandIntake(
            container: container, accountID: account,
            repository: FailingWritesRepository(base: base) { $0.taskID == child.id }, ledgerFile: ledger,
            now: { now })
        #expect(await ordinary.takeIn().partiallyStored == [completion.id])

        let intake = intake(base)
        #expect(await intake.takeIn() == ExtensionIntakeReport())
        #expect(await intake.earlierSaves?.widgetChanges.map(\.task) == [.completed(title: "Parent")])
        #expect(try await base.currentTask(child.id)?.isCompleted == false)
        #expect(await intake.discardEarlierSaves([completion]))
        #expect(ExtensionCommandLedger.load(from: ledger)?.hasPlans == false)
        #expect(try await base.currentTask(child.id)?.isCompleted == false)
    }

    // MARK: - Review

    @Test("Review: edits stay while nothing is known, and go with the lock")
    func review() async throws {
        defer { cleanUp() }
        let share = try queueShare("Original", notes: "Notes")
        try queue(.complete("task"), after: 1)
        _ = try queueShare("Next", after: 2)
        let intake = intake(repository([TaskItem(id: "task", title: "Task", createdAt: now)]))
        let report = await intake.takeIn()
        let saves = try #require(await intake.earlierSaves)
        let review = ShareReview()
        review.show(nil, sealedReport: report, earlier: saves)
        let editor = try #require(review.editor)
        #expect(editor.command == share)
        #expect(editor.isEarlier)
        #expect(editor.draft.maximumTextBytes == SyncValueSize.maximumBytesBeforeEncryption)
        #expect(review.earlierShareCount == 2)
        #expect(review.earlierWidgetChanges.map(\.task) == [.open(title: "Task")])
        editor.title = "Edited"
        review.show(nil, sealedReport: report, earlier: saves)
        #expect(review.editor === editor)
        var interrupted = ExtensionIntakeReport()
        interrupted.stoppedEarly = true
        review.show(nil, sealedReport: interrupted, earlier: nil)
        #expect(review.editor === editor)
        #expect(review.editor?.title == "Edited")
        #expect(!review.earlierWidgetChanges.isEmpty)

        review.show(nil, sealedReport: report, earlier: EarlierSaves())
        #expect(review.editor == nil)
        #expect(review.earlierWidgetChanges.isEmpty)
        review.show(nil, sealedReport: report, earlier: saves)
        // What the app does when the account is locked, closed or signed out.
        review.show(nil)
        #expect(review.editor == nil)
        #expect(review.earlierShareCount == 0)
        #expect(review.earlierWidgetChanges.isEmpty)
        review.show(share)
        #expect(review.letGo(of: share))
        #expect(review.editor?.isEarlier == false, "Not one of these")
        #expect(review.editor?.draft.maximumTextBytes == SyncValueSize.maximumBytes)
    }
}
