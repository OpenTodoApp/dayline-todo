import Foundation
import OpenTodoExtensionBridge
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import OpenTodoWatchBridge
import Synchronization
import Testing
@testable import OpenTodoFeatures

private let now = Fixtures.referenceDate
private let account = "account-1"

/// A shared folder and a ledger file in a fresh temporary folder.
private struct Folders {
    let root: URL
    let container: SharedContainer
    let ledger: URL

    init() {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ExtensionIntakeTests-\(UUID().uuidString)", isDirectory: true)
        container = SharedContainer(url: root.appendingPathComponent("Group", isDirectory: true))
        ledger = root.appendingPathComponent("Account/Extensions/intake-ledger.json")
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: root)
    }
}

private func makeIntakeRepository(extra: [TaskItem] = []) -> FixtureRepository {
    let data = Fixtures.sample(.english)
    return FixtureRepository(
        projects: data.projects, tasks: data.tasks + extra, calendar: Fixtures.referenceCalendar, now: { now })
}

private func intake(_ folders: Folders, _ repository: any Repository, accountID: String = account)
    -> ExtensionCommandIntake
{
    ExtensionCommandIntake(
        container: folders.container, accountID: accountID, repository: repository, ledgerFile: folders.ledger,
        now: { now })
}

private func complete(_ id: TaskID, account: String = account, at date: Date = now) -> ExtensionCommand {
    ExtensionCommand(accountID: account, action: .complete(id), issuedAt: date, source: .widget)
}

/// What the checked circle of a widget row does (`ReopenTaskWidgetIntent`) for a row drawn
/// for the signed-in account: takes back the task's queued completions and queues a reopen.
private func tapReopen(_ id: TaskID, in folders: Folders, at date: Date) throws -> ExtensionCommand {
    if folders.container.readState()?.account == nil {
        _ = try folders.container.writeState(
            SharedTodayState(account: SharedAccount(id: account), today: TodaySnapshot(generatedAt: now, items: [])))
    }
    let reopening = try WidgetCompletion.reopen(
        taskID: id.rawValue, drawnFor: account, state: folders.container.readState(),
        queued: folders.container.queuedCommands(), at: date
    ).get()
    for withdrawn in reopening.withdrawn { folders.container.removeCommand(withdrawn) }
    try folders.container.enqueue(reopening.command)
    return reopening.command
}

private func create(_ title: String, notes: String? = nil, at date: Date = now) -> ExtensionCommand {
    ExtensionCommand(
        accountID: account, action: .create(taskID: .generate(), title: title, notes: notes), issuedAt: date,
        source: .share)
}

@Suite("Taking in what the extensions queued")
struct ExtensionIntakeTests {
    @Test("A widget completion completes the task with its open subtasks, under the queued command's ID")
    func completion() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let repository = makeIntakeRepository()
        let command = complete(T.longTitle.en, at: now.addingTimeInterval(-30))
        try folders.container.enqueue(command)

        let report = await intake(folders, repository).takeIn()
        #expect(report.stored == [command.id])
        #expect(report.hasChanges)
        let task = try #require(await currentValue(of: repository.task(T.longTitle.en)) ?? nil)
        #expect(task.completedAt == command.issuedAt, "Completed when the user tapped")
        #expect(await currentValue(of: repository.task(T.labelBoxes.en))??.completedAt == command.issuedAt)
        #expect(folders.container.queuedCommands().isEmpty)
        #expect(
            await repository.commandSyncStateSnapshot(command.id) != .unknown,
            "The task's own completion carries the queued ID")
    }

    @Test("Across midnight a widget tap keeps its time and never completes the next occurrence")
    func overnightCompletion() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let calendar = Fixtures.referenceCalendar
        let midnight = calendar.startOfDay(for: now)
        let tap = midnight.addingTimeInterval(-1)
        let due = Due.allDay(CalendarDay(midnight, in: calendar))
        var series = TaskItem(id: "series", title: "Water plants", due: due, createdAt: tap.addingTimeInterval(-60))
        series.serverFacts.recurrence = "every day"
        let repository = makeIntakeRepository(extra: [series])
        let stale = complete(series.id, at: tap)
        let ordinary = complete(T.callPlumber.en, at: tap)
        try folders.container.enqueue(stale)
        try folders.container.enqueue(ordinary)

        let report = await intake(folders, repository).takeIn()
        #expect(report.dropped == [stale.id])
        #expect(report.stored == [ordinary.id])
        #expect(try await repository.currentTask(T.callPlumber.en)?.completedAt == tap)
        let unchanged = try #require(try await repository.currentTask(series.id))
        #expect(!unchanged.isCompleted && unchanged.due == due)
        #expect(folders.container.queuedCommands().isEmpty)
    }

    @Test("A shared text becomes an Inbox task with its notes")
    func creation() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let repository = makeIntakeRepository()
        let command = create("  Read later  ", notes: "https://example.com/article\n")
        try folders.container.enqueue(command)

        let report = await intake(folders, repository).takeIn()
        #expect(report.stored == [command.id])
        let task = try #require(await currentValue(of: repository.task(command.taskID)) ?? nil)
        #expect(task.title == "Read later")
        #expect(task.notes == "https://example.com/article")
        #expect(task.isInInbox)
        #expect(task.createdAt == now)
    }

    @Test("A page saved in the Share extension becomes one Inbox task, also when taken in twice")
    func sharedPage() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let repository = makeIntakeRepository()
        try folders.container.writeState(
            SharedTodayState(account: SharedAccount(id: account), today: TodaySnapshot(generatedAt: now, items: [])))
        let page = try #require(URL(string: "https://example.com/notes"))
        let items = SharedItems(texts: ["Release notes for 2.0"], urls: [page])
        let draft = try #require(SharedTaskDraft(items: items))
        guard case let .queued(command) = try folders.container.queueSharedTask(draft, at: now) else {
            Issue.record("Not queued")
            return
        }

        #expect(await intake(folders, repository).takeIn().stored == [command.id])
        // The app restarted before it removed the file, and without its ledger.
        try folders.container.enqueue(command)
        try? FileManager.default.removeItem(at: folders.ledger)
        #expect(await intake(folders, repository).takeIn().stored.isEmpty)

        let inbox = await currentValue(of: repository.inbox()) ?? []
        let saved = inbox.filter { $0.title == "Release notes for 2.0" }
        #expect(saved.count == 1)
        #expect(saved.first?.id == command.taskID)
        #expect(saved.first?.notes == "https://example.com/notes")
    }

    @Test("Taking in again, also after a restart, performs nothing twice")
    func exactlyOnce() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let repository = makeIntakeRepository()
        let done = complete(T.callPlumber.en)
        let new = create("Buy stamps", at: now.addingTimeInterval(1))
        try folders.container.enqueue(done)
        try folders.container.enqueue(new)
        #expect(await intake(folders, repository).takeIn().stored == [done.id, new.id])

        // The files come back (the app stopped before removing them) and a new intake runs,
        // as after a restart: the ledger on disk recognises both.
        try folders.container.enqueue(done)
        try folders.container.enqueue(new)
        let again = await intake(folders, repository).takeIn()
        #expect(again.stored.isEmpty)
        #expect(Set(again.alreadyTakenIn) == [done.id, new.id])
        #expect(folders.container.queuedCommands().isEmpty)
        let created = await currentValue(of: repository.search("Buy stamps")) ?? []
        #expect(created.count == 1)
    }

    @Test("Without the ledger, the task itself tells that the change is there already")
    func lostLedger() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let repository = makeIntakeRepository()
        let done = complete(T.callPlumber.en)
        let new = create("Buy stamps", at: now.addingTimeInterval(1))
        try folders.container.enqueue(done)
        try folders.container.enqueue(new)
        _ = await intake(folders, repository).takeIn()
        try FileManager.default.removeItem(at: folders.ledger)

        try folders.container.enqueue(done)
        try folders.container.enqueue(new)
        let again = await intake(folders, repository).takeIn()
        #expect(again.stored.isEmpty)
        #expect(Set(again.alreadyTakenIn) == [done.id, new.id])
        #expect((await currentValue(of: repository.search("Buy stamps")) ?? []).count == 1)
    }

    @Test("Commands of a signed-out account, unknown tasks, repeating tasks and empty titles are dropped, reopens too")
    func dropped() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        var series = TaskItem(
            id: "series", title: "Water plants", due: .allDay(CalendarDay(now, in: Fixtures.referenceCalendar)),
            createdAt: now)
        series.serverFacts.recurrence = "every day"
        #expect(series.canChangeCompletion)
        let repository = makeIntakeRepository(extra: [series])
        let commands = [
            complete(T.callPlumber.en, account: "someone-else"),
            complete("unknown-task"),
            complete("series"),
            create("   "),
            ExtensionCommand(accountID: account, action: .reopen("unknown-task"), issuedAt: now, source: .widget),
            ExtensionCommand(accountID: account, action: .reopen("series"), issuedAt: now, source: .widget),
        ]
        for command in commands { try folders.container.enqueue(command) }
        // Signed out: nobody can take its command in any more. The copy is one left over from
        // an earlier build, for retiring removes the queued ones.
        let file = "\(commands[0].id.rawValue).json"
        let copy = try Data(contentsOf: folders.container.url.appendingPathComponent("widget-changes/\(file)"))
        #expect(try folders.container.retire("someone-else") { _ in true })
        let queue = folders.container.url.appendingPathComponent("queue", isDirectory: true)
        try FileManager.default.createDirectory(at: queue, withIntermediateDirectories: true)
        try copy.write(to: queue.appendingPathComponent(file))

        let report = await intake(folders, repository).takeIn()
        #expect(Set(report.dropped) == Set(commands.map(\.id)))
        #expect(report.stored.isEmpty)
        #expect(folders.container.queuedCommands().isEmpty)
        #expect(await currentValue(of: repository.task(T.callPlumber.en))??.isCompleted == false)
        #expect(await currentValue(of: repository.task("series"))??.isCompleted == false)
    }

    @Test("Two accounts with the same task ID: a completion queued for A waits for A and is never performed on B")
    func identicalIDsAcrossAccounts() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let (a, b) = (makeIntakeRepository(), makeIntakeRepository())
        let ledgerB = folders.root.appendingPathComponent("AccountB/Extensions/intake-ledger.json")
        // Queued in the widget while A was open; the app has switched to B since, and the
        // widgets show B.
        let forA = complete(T.callPlumber.en, account: "account-a")
        let forB = complete(T.buyMilk.en, account: "account-b", at: now.addingTimeInterval(1))
        try folders.container.enqueue(forA)
        try folders.container.enqueue(forB)
        let showsB = SharedTodayState(
            account: SharedAccount(id: "account-b"), today: TodaySnapshot(generatedAt: now, items: []))
        try folders.container.writeState(showsB)

        let intakeB = ExtensionCommandIntake(
            container: folders.container, accountID: "account-b", repository: b, ledgerFile: ledgerB, now: { now })
        let report = await intakeB.takeIn()
        #expect(report.dropped.isEmpty, "A is still enrolled: its save is not lost (issue #60)")
        #expect(report.stored == [forB.id])
        #expect(await b.task(T.callPlumber.en)?.isCompleted == false, "B's task with A's task ID stays open")
        #expect(await b.task(T.buyMilk.en)?.isCompleted == true)
        #expect(await intakeB.takenInCommandIDs == [forB.id], "A's command is not in B's ledger")
        #expect(folders.container.queuedCommands() == [forA])

        // Back on A: its completion is taken in, once, on A only; B's is not A's.
        let back = await ExtensionCommandIntake(
            container: folders.container, accountID: "account-a", repository: a, ledgerFile: folders.ledger,
            now: { now }
        ).takeIn()
        #expect(back.stored == [forA.id])
        #expect(folders.container.queuedCommands().isEmpty)
        #expect(await a.task(T.callPlumber.en)?.isCompleted == true)
        #expect(await b.task(T.callPlumber.en)?.isCompleted == false)
        #expect(await a.task(T.buyMilk.en)?.isCompleted == false)
    }

    @Test("A queued file that was renamed, or carries another command than its name says, is removed unapplied")
    func queueIntegrity() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let repository = makeIntakeRepository()
        let genuine = complete(T.callPlumber.en)
        try folders.container.enqueue(genuine)
        let queue = folders.container.url.appendingPathComponent("queue", isDirectory: true)
        let completions = folders.container.url.appendingPathComponent("widget-changes", isDirectory: true)
        // The genuine command's content under another command's name, in its own folder and in
        // the one an earlier build used (audit R7), and a damaged file.
        let copied = completions.appendingPathComponent("\(CommandID.generate().rawValue).json")
        try FileManager.default.copyItem(
            at: completions.appendingPathComponent("\(genuine.id.rawValue).json"), to: copied)
        try FileManager.default.createDirectory(at: queue, withIntermediateDirectories: true)
        let copiedEarlier = queue.appendingPathComponent("\(CommandID.generate().rawValue).json")
        try FileManager.default.copyItem(at: copied, to: copiedEarlier)
        let damaged = queue.appendingPathComponent("\(CommandID.generate().rawValue).json")
        try Data("{\"version\":1,\"accountID\":\"account-1\"}".utf8).write(to: damaged)

        let report = await intake(folders, repository).takeIn()
        #expect(report.stored == [genuine.id], "Performed once, under its own ID")
        #expect(report.dropped.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: copied.path))
        #expect(!FileManager.default.fileExists(atPath: copiedEarlier.path))
        #expect(!FileManager.default.fileExists(atPath: damaged.path))
        #expect(folders.container.queuedCommands().isEmpty)
    }

    @Test("A task completed elsewhere meanwhile needs nothing more")
    func completedMeanwhile() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let repository = makeIntakeRepository()
        let task = try #require(await currentValue(of: repository.task(T.callPlumber.en)) ?? nil)
        try await repository.perform(.complete(task, at: now.addingTimeInterval(-60)))
        let command = complete(T.callPlumber.en)
        try folders.container.enqueue(command)

        let report = await intake(folders, repository).takeIn()
        #expect(report.alreadyTakenIn == [command.id])
        #expect(await currentValue(of: repository.task(T.callPlumber.en))??.completedAt == now.addingTimeInterval(-60))
    }

    @Test("A command that cannot be stored stays queued with everything after it, in order")
    func notStored() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let failing = FailingWritesRepository(base: makeIntakeRepository()) { command in
            guard case .create = command else { return false }
            return true
        }
        let first = create("First", at: now.addingTimeInterval(-2))
        let second = complete(T.callPlumber.en, at: now.addingTimeInterval(-1))
        try folders.container.enqueue(second)
        try folders.container.enqueue(first)

        let report = await intake(folders, failing).takeIn()
        #expect(report.stoppedEarly)
        #expect(report.stored.isEmpty)
        #expect(folders.container.queuedCommands().map(\.id) == [first.id, second.id])
        #expect(await currentValue(of: failing.task(T.callPlumber.en))??.isCompleted == false)
    }

    @Test("A subtask that cannot be stored keeps the completion queued; a later intake, also after a restart, stores only it (#37)")
    func partialCompletion() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let base = makeIntakeRepository(extra: twoSubtasks(of: T.callPlumber.en, at: now))
        await base.setOffline(true)
        let blocked = FailingTasks(["child-b"])
        let failing = FailingWritesRepository(base: base) { blocked.contains($0.taskID) }
        let command = complete(T.callPlumber.en, at: now.addingTimeInterval(-30))
        try folders.container.enqueue(command)

        let first = await intake(folders, failing).takeIn()
        #expect(first.partiallyStored == [command.id])
        #expect(first.stored.isEmpty, "Not a full success")
        #expect(first.hasChanges, "The task's completion is stored and syncs")
        #expect(folders.container.queuedCommands().map(\.id) == [command.id], "Kept for the subtask")
        #expect(await base.task(T.callPlumber.en)?.completedAt == command.issuedAt)
        #expect(await base.task("child-a")?.completedAt == command.issuedAt)
        #expect(await base.task("child-b")?.isCompleted == false)
        let written = await base.pendingCommands().count

        // A restart while the subtask still fails: the ledger on disk remembers, and
        // nothing stored is written twice.
        let restarted = await intake(folders, failing).takeIn()
        #expect(restarted.partiallyStored == [command.id])
        #expect(await base.pendingCommands().count == written)

        // A successful sibling reopened by the user must stay open on retry.
        let sibling = try #require(await base.pendingCommands().first { $0.taskID == "child-a" })
        _ = try await base.undo(sibling.id)
        let beforeRetry = await base.pendingCommands().count
        blocked.clear()
        let retried = await intake(folders, failing).takeIn()
        #expect(retried.stored == [command.id])
        #expect(retried.partiallyStored.isEmpty)
        #expect(await base.task("child-b")?.completedAt == command.issuedAt)
        #expect(await base.task("child-a")?.isCompleted == false)
        #expect(await base.pendingCommands().count == beforeRetry + 1)
        #expect(folders.container.queuedCommands().isEmpty)

        // Delivered again: recognised, nothing performed.
        try folders.container.enqueue(command)
        let duplicate = await intake(folders, failing).takeIn()
        #expect(duplicate.alreadyTakenIn == [command.id])
        #expect(await base.pendingCommands().count == beforeRetry + 1)
    }

    @Test("A task reopened (Undo) before the retry keeps its subtasks as they are (#37)")
    func partialCompletionUndone() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let base = makeIntakeRepository(extra: twoSubtasks(of: T.callPlumber.en, at: now))
        let blocked = FailingTasks(["child-b"])
        let failing = FailingWritesRepository(base: base) { blocked.contains($0.taskID) }
        let command = complete(T.callPlumber.en)
        try folders.container.enqueue(command)
        #expect(await intake(folders, failing).takeIn().partiallyStored == [command.id])

        _ = try await base.undo(command.id)
        blocked.clear()
        let after = await intake(folders, failing).takeIn()
        #expect(after.alreadyTakenIn == [command.id])
        #expect(await base.task(T.callPlumber.en)?.isCompleted == false)
        #expect(await base.task("child-b")?.isCompleted == false, "Not completed under an open parent")
        #expect(folders.container.queuedCommands().isEmpty)
    }

    @Test("A subtask this client refuses (read-only) stays open and is not retried (#37)")
    func refusedSubtask() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let base = makeIntakeRepository(extra: twoSubtasks(of: T.callPlumber.en, at: now))
        let failing = FailingWritesRepository(
            base: base, error: CommandError.unsupported("child-b", .recurringCompletion)
        ) { $0.taskID == "child-b" }
        let command = complete(T.callPlumber.en)
        try folders.container.enqueue(command)

        let report = await intake(folders, failing).takeIn()
        #expect(report.stored == [command.id])
        #expect(report.partiallyStored.isEmpty)
        #expect(folders.container.queuedCommands().isEmpty)
        #expect(await base.task("child-a")?.isCompleted == true)
        #expect(await base.task("child-b")?.isCompleted == false)
    }

    @Test("Reopened in the widget after the app took its completion in: the task is reopened, once (audit G-3)")
    func reopenAfterIntake() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let repository = makeIntakeRepository()
        let done = complete(T.longTitle.en)
        try folders.container.enqueue(done)
        let app = intake(folders, repository)
        #expect(await app.takeIn().stored == [done.id])
        #expect(folders.container.queuedCommands().isEmpty)

        // The row on screen is of a timeline entry drawn while the completion was queued.
        let reopen = try tapReopen(T.longTitle.en, in: folders, at: now.addingTimeInterval(30))
        let report = await app.takeIn()
        #expect(report.stored == [reopen.id])
        #expect(report.hasChanges, "The app sends it")
        #expect(await repository.task(T.longTitle.en)?.isCompleted == false)
        #expect(
            await repository.task(T.labelBoxes.en)?.isCompleted == true,
            "Only the task: its subtask completed with it stays completed, as in the lists")
        #expect(
            await repository.commandSyncStateSnapshot(reopen.id) != .unknown, "The reopen carries the queued ID")
        #expect(folders.container.queuedCommands().isEmpty)
        #expect(await app.takenInCommandIDs == [done.id, reopen.id])

        // The file comes back after a restart (the app stopped before removing it): the
        // ledger on disk recognises it, nothing is written twice.
        let written = await repository.pendingCommands().count
        try folders.container.enqueue(reopen)
        let again = await intake(folders, repository).takeIn()
        #expect(again.alreadyTakenIn == [reopen.id])
        #expect(await repository.pendingCommands().count == written)
    }

    @Test("Reopened in the widget before the app took its completion in: nothing is written")
    func reopenWhileQueued() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let repository = makeIntakeRepository()
        try folders.container.enqueue(complete(T.callPlumber.en))
        let reopen = try tapReopen(T.callPlumber.en, in: folders, at: now.addingTimeInterval(30))
        #expect(folders.container.queuedCommands().map(\.id) == [reopen.id], "The completion is withdrawn")

        let written = await repository.pendingCommands().count
        let report = await intake(folders, repository).takeIn()
        #expect(report.alreadyTakenIn == [reopen.id])
        #expect(!report.hasChanges)
        #expect(await repository.pendingCommands().count == written)
        #expect(await repository.task(T.callPlumber.en)?.isCompleted == false)
        #expect(folders.container.queuedCommands().isEmpty)
    }

    @Test("A task completed again after the widget's reopen tap stays completed")
    func reopenOlderThanCompletion() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let repository = makeIntakeRepository()
        let done = complete(T.callPlumber.en)
        try folders.container.enqueue(done)
        #expect(await intake(folders, repository).takeIn().stored == [done.id])
        let reopen = try tapReopen(T.callPlumber.en, in: folders, at: now.addingTimeInterval(30))

        // Before the app takes the reopen in, the user reopens and completes the task in the app.
        let completed = try #require(await repository.task(T.callPlumber.en))
        try await repository.perform(try #require(Command.uncomplete(completed)))
        let reopened = try #require(await repository.task(T.callPlumber.en))
        try await repository.perform(.complete(reopened, at: now.addingTimeInterval(60)))

        let report = await intake(folders, repository).takeIn()
        #expect(report.alreadyTakenIn == [reopen.id])
        #expect(await repository.task(T.callPlumber.en)?.completedAt == now.addingTimeInterval(60))
    }

    @Test(
        "A call while an intake runs returns once its own commands are stored, with the report of both (audit VC-2)",
        .timeLimit(.minutes(1)))
    func overlappingIntakes() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let gate = WriteGate()
        let first = complete(T.callPlumber.en, at: now.addingTimeInterval(-2))
        let second = complete(T.buyMilk.en, at: now.addingTimeInterval(-1))
        let base = makeIntakeRepository()
        let repository = FailingWritesRepository(
            base: base, beforeWrite: { if $0.id == first.id { await gate.pass() } }, fails: { _ in false })
        let app = intake(folders, repository)
        try folders.container.enqueue(first)

        // The app takes in a widget's completion (the queue-changed notification)...
        let running = Task { await app.takeIn() }
        await gate.reached()
        // ...when the widget queues another one and the background flush takes in before it syncs.
        try folders.container.enqueue(second)
        let flush = Task { await app.takeIn() }
        while await !app.hasFollowUpPass { await Task.yield() }
        await gate.open()

        let flushed = await flush.value
        #expect(await base.task(T.buyMilk.en)?.isCompleted == true, "Stored before the flush syncs")
        #expect(flushed.stored == [first.id, second.id])
        #expect(await running.value == flushed)
        #expect(folders.container.queuedCommands().isEmpty)
        #expect(await app.takenInCommandIDs == [first.id, second.id])
    }

    @Test("A save stays queued until the ledger on disk knows it, and is stored once (audit 1)")
    func ledgerBeforeRemoval() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let repository = makeIntakeRepository()
        let share = create("Read later")
        try folders.container.enqueue(share)
        let first = intake(folders, repository)
        // The account's folder can't take the ledger: a file stands where its folder goes.
        let accountFolder = folders.root.appendingPathComponent("Account")
        try FileManager.default.createDirectory(at: folders.root, withIntermediateDirectories: true)
        try Data().write(to: accountFolder)

        #expect(await first.takeIn().stored == [share.id])
        #expect(
            folders.container.queuedCommands().map(\.id) == [share.id],
            "In the queue or in the ledger file: the sign-out question finds it in one of them")

        // The same intake again: it knows the save and still keeps the file.
        #expect(await first.takeIn().alreadyTakenIn == [share.id])
        #expect(folders.container.queuedCommands().map(\.id) == [share.id])

        // The folder can be written again.
        try FileManager.default.removeItem(at: accountFolder)
        #expect(await first.takeIn().alreadyTakenIn == [share.id])
        #expect(folders.container.queuedCommands().isEmpty)
        #expect(ExtensionCommandLedger.load(from: folders.ledger)?.contains(share.id) == true)
        let saved = await currentValue(of: repository.search("Read later")) ?? []
        #expect(saved.count == 1)
    }

    @Test("A ledger written before unfinished completions existed still loads")
    func oldLedgerLoads() throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let old = #"{"entries":[{"id":"cmd-1","takenInAt":0}]}"#
        try FileManager.default.createDirectory(
            at: folders.ledger.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(old.utf8).write(to: folders.ledger)
        let ledger = try #require(ExtensionCommandLedger.load(from: folders.ledger))
        #expect(ledger.contains("cmd-1"))
        #expect(!ledger.isUnfinished("cmd-1"))
    }
}

@Suite("The widgets' Today state")
struct SharedTodayPublisherTests {
    @Test("The open Today list, with repeating tasks marked, for the signed-in account")
    func state() async throws {
        var series = TaskItem(
            id: "series", title: "Stretch", due: .allDay(CalendarDay(now, in: Fixtures.referenceCalendar)),
            createdAt: now)
        series.serverFacts.recurrence = "every day"
        let repository = makeIntakeRepository(extra: [series])
        let ahead = try #require(await currentValue(of: repository.todayAhead(days: TodayAhead.sharedDays)))
        let buckets = ahead.buckets(now: now, calendar: Fixtures.referenceCalendar)
        let state = SharedTodayPublisher.state(
            account: SharedAccount(id: account), ahead: ahead, now: now, calendar: Fixtures.referenceCalendar,
            dayStartMinutes: 240)
        #expect(state.account?.id == account)
        #expect(state.today.items.map(\.id) == Array(buckets.all.map(\.id).prefix(TodaySnapshot.maximumItemCount)))
        #expect(state.today.items.allSatisfy { !$0.isCompleted })
        #expect(state.notCompletableTaskIDs == ["series"])
        #expect(state.today.dayStartMinutes == 240)
    }

    @Test("Each change is written once and reloads the widgets; an unchanged list does not")
    func publishes() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let repository = makeIntakeRepository()
        let reloads = Counter()
        let publisher = SharedTodayPublisher(
            container: folders.container, account: SharedAccount(id: account), calendar: Fixtures.referenceCalendar, timing: .immediate, now: { now },
            onChange: { reloads.increment() })
        let ahead = try #require(await currentValue(of: repository.todayAhead(days: TodayAhead.sharedDays)))
        let buckets = ahead.buckets(now: now, calendar: Fixtures.referenceCalendar)
        await publisher.todayChanged(ahead)
        await publisher.todayChanged(ahead)
        #expect(reloads.value == 1)
        #expect(folders.container.readState()?.today.items.map(\.id) == buckets.all.map(\.id))

        let task = try #require(buckets.all.first)
        try await repository.perform(.complete(task, at: now))
        let after = try #require(await currentValue(of: repository.todayAhead(days: TodayAhead.sharedDays)))
        await publisher.todayChanged(after)
        #expect(reloads.value == 2)
        #expect(folders.container.readState()?.today.items.contains { $0.id == task.id } == false)
    }

    @Test("After a background sync the list is written at once, without waiting for its turn")
    func publishesNow() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let repository = makeIntakeRepository()
        let reloads = Counter()
        // A list waiting for its turn would be written only after an hour.
        let waiting = SharedTodayPublisher.Timing(interval: 3_600, sleep: { seconds in
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        })
        let publisher = SharedTodayPublisher(
            container: folders.container, account: SharedAccount(id: account), calendar: Fixtures.referenceCalendar, timing: waiting, now: { now },
            onChange: { reloads.increment() })
        let ahead = try #require(await currentValue(of: repository.todayAhead(days: TodayAhead.sharedDays)))
        let buckets = ahead.buckets(now: now, calendar: Fixtures.referenceCalendar)
        await publisher.todayChanged(ahead)
        #expect(folders.container.readState()?.account == nil)
        #expect(await publisher.publishNow(ahead))
        #expect(reloads.value == 1)
        #expect(folders.container.readState()?.today.items.map(\.id) == buckets.all.map(\.id))
        // Unchanged (compared with the stored today state): nothing is written and the
        // widgets are not reloaded, which saves WidgetKit's reload budget.
        #expect(await publisher.publishNow(ahead) == false)
        #expect(reloads.value == 1)
        await publisher.stop()
        #expect(await publisher.publishNow(ahead) == false)
    }

    @Test("A stopped publisher writes nothing more, not even the list waiting for its turn")
    func stops() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let repository = makeIntakeRepository()
        let reloads = Counter()
        // The waiting list would be written only after an hour.
        let waiting = SharedTodayPublisher.Timing(interval: 3_600, sleep: { seconds in
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        })
        let publisher = SharedTodayPublisher(
            container: folders.container, account: SharedAccount(id: account), calendar: Fixtures.referenceCalendar, timing: waiting, now: { now },
            onChange: { reloads.increment() })
        let ahead = try #require(await currentValue(of: repository.todayAhead(days: TodayAhead.sharedDays)))
        await publisher.todayChanged(ahead)
        await publisher.stop()
        await publisher.todayChanged(ahead)
        try folders.container.reset()
        #expect(reloads.value == 0)
        #expect(folders.container.readState()?.account == nil)
    }

    @Test("Only the live app shares data with its extensions; fixtures and the fake sign-in never")
    func launchModes() {
        #expect(AppLaunchMode.live.sharesDataWithExtensions)
        #expect(!AppLaunchMode.fixtures.sharesDataWithExtensions)
        #expect(!AppLaunchMode.fakeSignIn.sharesDataWithExtensions)
    }
}

/// Counts calls from any thread.
private final class Counter: Sendable {
    private let count = Mutex(0)
    var value: Int { count.withLock { $0 } }
    func increment() { count.withLock { $0 += 1 } }
}
