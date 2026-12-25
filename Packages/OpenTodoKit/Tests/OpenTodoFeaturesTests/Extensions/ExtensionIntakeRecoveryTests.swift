import Foundation
import OpenTodoExtensionBridge
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import OpenTodoWatchBridge
import Testing
@testable import OpenTodoFeatures

private let now = Fixtures.referenceDate
private let account = "account-1"
private let parentID = T.callPlumber.en

/// A shared folder and a ledger file in a fresh temporary folder.
private struct Folders {
    let root: URL
    let container: SharedContainer
    let ledger: URL

    init() {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ExtensionIntakeRecoveryTests-\(UUID().uuidString)", isDirectory: true)
        container = SharedContainer(url: root.appendingPathComponent("Group", isDirectory: true))
        ledger = root.appendingPathComponent("Account/Extensions/intake-ledger.json")
    }

    /// A directory in the file's place blocks reads and atomic writes even as root in CI.
    private var backup: URL { root.appendingPathComponent("saved-ledger") }

    func blockLedger() throws {
        let files = FileManager.default
        if files.fileExists(atPath: ledger.path) { try files.moveItem(at: ledger, to: backup) }
        try files.createDirectory(at: ledger, withIntermediateDirectories: true)
    }

    func restoreLedger() throws {
        let files = FileManager.default
        try files.removeItem(at: ledger)
        if files.fileExists(atPath: backup.path) { try files.moveItem(at: backup, to: ledger) }
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: root)
    }
}

/// The sample data with two open subtasks, `child-a` and `child-b`, of the task the widget
/// completes; offline, so that its outbox shows every command written.
private func makeRepository() async -> FixtureRepository {
    let data = Fixtures.sample(.english)
    let repository = FixtureRepository(
        projects: data.projects, tasks: data.tasks + twoSubtasks(of: parentID, at: now),
        calendar: Fixtures.referenceCalendar, now: { now })
    await repository.setOffline(true)
    return repository
}

private func intake(_ folders: Folders, _ repository: any Repository, accountID: String = account)
    -> ExtensionCommandIntake
{
    ExtensionCommandIntake(
        container: folders.container, accountID: accountID, repository: repository, ledgerFile: folders.ledger,
        now: { now })
}

private func completion(_ id: TaskID = parentID, account: String = account) -> ExtensionCommand {
    ExtensionCommand(accountID: account, action: .complete(id), issuedAt: now.addingTimeInterval(-30), source: .widget)
}

/// The widgets' state for `account`, with an empty list.
private func showing(_ account: String) -> SharedTodayState {
    SharedTodayState(account: SharedAccount(id: account), today: TodaySnapshot(generatedAt: now, items: []))
}

/// How many commands of the outbox change `task`: one per change, never a repeated one.
private func writes(of task: TaskID, in repository: FixtureRepository) async -> Int {
    await repository.pendingCommands().filter { $0.taskID == task }.count
}

/// Stop before the target write and release the suspended test task without
/// persisting progress. The next intake sees just the pre-crash ledger.
private func stoppedIntake(_ folders: Folders, _ base: FixtureRepository, before task: TaskID) async {
    let gate = WriteGate()
    let stopping = FailingWritesRepository(
        base: base, beforeWrite: { if $0.taskID == task { await gate.pass() } }, fails: { _ in Task.isCancelled })
    let app = intake(folders, stopping)
    let running = Task { await app.takeIn() }
    await gate.reached()
    running.cancel()
    await gate.open()
    _ = await running.value
}

/// Audit 4 (A2): a widget's completion of a task with subtasks is planned on disk before the
/// first change, and a later intake, also after a restart, finishes that plan: never more,
/// never twice.
@Suite("Taking in a widget's completion again after the app stopped")
struct ExtensionIntakeRecoveryTests {
    @Test(
        "Stopped after the task's own completion or after a subtask: a restart completes the subtasks planned, once",
        .timeLimit(.minutes(1)), arguments: ["child-a", "child-b"] as [TaskID])
    func resumesAfterStop(stoppedBefore: TaskID) async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let base = await makeRepository()
        let command = completion()
        try folders.container.enqueue(command)

        await stoppedIntake(folders, base, before: stoppedBefore)
        #expect(await base.task(parentID)?.completedAt == command.issuedAt)
        #expect(await base.task(stoppedBefore)?.isCompleted == false)
        // Not taken in yet (audit 1): the sign-out question counts it in the queue.
        let saves = ExtensionSaves(container: folders.container, accountID: account, ledgerFile: folders.ledger)
        #expect(saves.takenIn().isEmpty)
        #expect(saves.pending(since: []).waiting == [command.id])
        let planned = ExtensionCommandLedger.load(from: folders.ledger)?.plan(command.id)
        #expect(planned != nil, "Planned before the first write")

        // The app starts again: a new intake on the same database, queue and ledger.
        let report = await intake(folders, base).takeIn()
        #expect(report.stored == [command.id])
        #expect(report.partiallyStored.isEmpty)
        for task in [parentID, "child-a", "child-b"] as [TaskID] {
            #expect(await base.task(task)?.completedAt == command.issuedAt, "\(task) completed with the task")
            #expect(await writes(of: task, in: base) == 1, "\(task) written once")
        }
        #expect(folders.container.queuedCommands().isEmpty)
        #expect(ExtensionCommandLedger.load(from: folders.ledger)?.contains(command.id) == true)
        #expect(ExtensionCommandLedger.load(from: folders.ledger)?.plans == nil, "No plan left once finished")
    }

    @Test(
        "A subtask added, or one reopened, after the app stopped stays as it is",
        .timeLimit(.minutes(1)))
    func resumeLeavesLaterChanges() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let base = await makeRepository()
        let command = completion()
        try folders.container.enqueue(command)
        await stoppedIntake(folders, base, before: "child-b")

        // Before the intake runs again, the user reopens child-a and adds a subtask.
        let childA = try #require(await base.pendingCommands().first { $0.taskID == "child-a" })
        _ = try await base.undo(childA.id)
        let added = TaskItem(id: "child-c", title: "Added later", parentID: parentID, createdAt: now, position: 3)
        try await base.perform(.create(id: .generate(), task: added))

        let report = await intake(folders, base).takeIn()
        #expect(report.stored == [command.id])
        #expect(await base.task("child-b")?.completedAt == command.issuedAt)
        #expect(await base.task("child-a")?.isCompleted == false, "Reopened by the user")
        #expect(await base.task("child-c")?.isCompleted == false, "Not in the plan")
        #expect(folders.container.queuedCommands().isEmpty)
    }

    @Test(
        "A restart follows the setting as it is now: subtasks the account keeps open stay open",
        .timeLimit(.minutes(1)))
    func resumeFollowsSetting() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let base = await makeRepository()
        let command = completion()
        try folders.container.enqueue(command)
        await stoppedIntake(folders, base, before: "child-a")
        await base.setKeepsOpenSubtasks(true)

        let report = await intake(folders, base).takeIn()
        #expect(report.alreadyTakenIn == [command.id])
        #expect(await base.task(parentID)?.isCompleted == true)
        #expect(await base.task("child-a")?.isCompleted == false)
        #expect(await base.task("child-b")?.isCompleted == false)
        #expect(folders.container.queuedCommands().isEmpty)
    }

    @Test("An account that keeps open subtasks: only the task is completed")
    func keepsOpenSubtasks() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let base = await makeRepository()
        await base.setKeepsOpenSubtasks(true)
        let command = completion()
        try folders.container.enqueue(command)

        #expect(await intake(folders, base).takeIn().stored == [command.id])
        #expect(await base.task(parentID)?.completedAt == command.issuedAt)
        #expect(await base.task("child-a")?.isCompleted == false)
        #expect(await base.task("child-b")?.isCompleted == false)
    }

    @Test("Without a plan on disk nothing changes: the completion waits in the queue until the ledger can be written")
    func noPlanNoChange() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let base = await makeRepository()
        let command = completion()
        try folders.container.enqueue(command)
        let app = intake(folders, base)
        try folders.blockLedger()
        let blocked = await app.takeIn()
        #expect(blocked.stoppedEarly)
        #expect(!blocked.hasChanges)
        #expect(await base.pendingCommands().isEmpty, "Not even the task's own completion")
        #expect(folders.container.queuedCommands().map(\.id) == [command.id])

        try folders.restoreLedger()
        #expect(await app.takeIn().stored == [command.id])
        for task in [parentID, "child-a", "child-b"] as [TaskID] {
            #expect(await base.task(task)?.completedAt == command.issuedAt)
            #expect(await writes(of: task, in: base) == 1)
        }
        #expect(folders.container.queuedCommands().isEmpty)
    }

    @Test(
        "The ledger fails after the plan was written: a restart finds what was stored and writes the rest once",
        arguments: [false, true])
    func ledgerFailsAfterPlan(subtaskFails: Bool) async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let base = await makeRepository()
        let command = completion()
        try folders.container.enqueue(command)
        let failing = FailingTasks(subtaskFails ? ["child-b"] : [])
        // The plan is on disk by the first write; from then on the ledger cannot be written.
        let breaking = FailingWritesRepository(
            base: base,
            beforeWrite: { if $0.taskID == parentID { try? folders.blockLedger() } },
            fails: { failing.contains($0.taskID) })
        let first = await intake(folders, breaking).takeIn()
        #expect(first.hasChanges)
        #expect(folders.container.queuedCommands().map(\.id) == [command.id], "Kept: the ledger does not know it")

        // The app starts again; the ledger can be written, the subtask too.
        try folders.restoreLedger()
        failing.clear()
        let report = await intake(folders, base).takeIn()
        if subtaskFails {
            #expect(report.stored == [command.id])
        } else {
            #expect(report.alreadyTakenIn == [command.id])
        }
        for task in [parentID, "child-a", "child-b"] as [TaskID] {
            #expect(await base.task(task)?.completedAt == command.issuedAt)
            #expect(await writes(of: task, in: base) == 1)
        }
        #expect(folders.container.queuedCommands().isEmpty)
        #expect(ExtensionCommandLedger.load(from: folders.ledger)?.contains(command.id) == true)
    }

    @Test("A ledger that cannot be read is never replaced: the intake waits until it can read it")
    func unreadableLedger() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let base = await makeRepository()
        let command = completion()
        try folders.container.enqueue(command)
        let failing = FailingTasks(["child-b"])
        let blocked = FailingWritesRepository(base: base) { failing.contains($0.taskID) }
        #expect(await intake(folders, blocked).takeIn().partiallyStored == [command.id])
        let onDisk = try Data(contentsOf: folders.ledger)

        // The app starts again while the ledger cannot be read (data protection, an I/O error).
        failing.clear()
        try folders.blockLedger()
        let app = intake(folders, base)
        let waiting = await app.takeIn()
        #expect(waiting.stoppedEarly)
        #expect(!waiting.hasChanges)
        #expect(await base.task("child-b")?.isCompleted == false)
        #expect(folders.container.queuedCommands().map(\.id) == [command.id])
        try folders.restoreLedger()
        #expect(try Data(contentsOf: folders.ledger) == onDisk, "Not overwritten")

        #expect(await app.takeIn().stored == [command.id])
        #expect(await base.task("child-b")?.completedAt == command.issuedAt)
        for task in [parentID, "child-a", "child-b"] as [TaskID] {
            #expect(await writes(of: task, in: base) == 1)
        }
        #expect(folders.container.queuedCommands().isEmpty)
    }

    @Test("A plan whose completion left the queue (the widget withdrew it) is forgotten")
    func withdrawnPlan() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let base = await makeRepository()
        let command = completion()
        try folders.container.enqueue(command)
        let failing = FailingTasks(["child-b"])
        let app = intake(folders, FailingWritesRepository(base: base) { failing.contains($0.taskID) })
        #expect(await app.takeIn().partiallyStored == [command.id])
        #expect(ExtensionCommandLedger.load(from: folders.ledger)?.plan(command.id) != nil)

        // A reopen tap in the widget takes the queued completion back.
        folders.container.removeCommand(command.id)
        failing.clear()
        #expect(await app.takeIn() == ExtensionIntakeReport())
        #expect(ExtensionCommandLedger.load(from: folders.ledger)?.plans == nil)
        #expect(await base.task("child-b")?.isCompleted == false)
    }

    @Test("A ledger of an earlier build with an unfinished completion (#37) finishes it")
    func legacyUnfinished() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let base = await makeRepository()
        let command = completion()
        // What the earlier build stored before child-b failed.
        let task = try #require(await base.task(parentID))
        try await base.perform(.complete(task, at: command.issuedAt, id: command.id))
        let childA = try #require(await base.task("child-a"))
        try await base.perform(.complete(childA, at: command.issuedAt))
        try folders.container.enqueue(command)
        let legacy = #"{"entries":[],"unfinished":["\#(command.id.rawValue)",["child-b"]]}"#
        try FileManager.default.createDirectory(
            at: folders.ledger.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(legacy.utf8).write(to: folders.ledger)

        let report = await intake(folders, base).takeIn()
        #expect(report.stored == [command.id])
        #expect(await base.task("child-b")?.completedAt == command.issuedAt)
        for task in [parentID, "child-a", "child-b"] as [TaskID] {
            #expect(await writes(of: task, in: base) == 1)
        }
        #expect(folders.container.queuedCommands().isEmpty)
    }

    @Test(
        "An intake still running for a signed-out account takes in nothing more and leaves the next account's saves",
        .timeLimit(.minutes(1)))
    func staleIntakeAfterSwitch() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let (a, b) = (await makeRepository(), await makeRepository())
        let gate = WriteGate()
        let held = FailingWritesRepository(base: a, beforeWrite: { _ in await gate.pass() }, fails: { _ in false })
        try folders.container.writeState(showing("account-a"))
        let forA = completion(T.buyMilk.en, account: "account-a")
        try folders.container.enqueue(forA)

        // A's intake is storing A's completion when a widget tells it about another one...
        let intakeA = intake(folders, held, accountID: "account-a")
        let running = Task { await intakeA.takeIn() }
        await gate.reached()
        let follower = Task { await intakeA.takeIn() }
        while await !intakeA.hasFollowUpPass { await Task.yield() }
        // ...and the user switches to B: A is retired, B's list is published, B's widget saves.
        #expect(try folders.container.retire("account-a") { _ in true })
        try folders.container.writeState(showing("account-b"))
        let forB = completion(account: "account-b")
        try folders.container.enqueue(forB)
        await gate.open()

        let reportA = await running.value
        #expect(await follower.value == reportA)
        #expect(!reportA.dropped.contains(forB.id))
        #expect(folders.container.queuedCommands().map(\.id) == [forB.id], "B's save waits for B")
        #expect(await b.task(parentID)?.isCompleted == false)
        #expect(!FileManager.default.fileExists(atPath: folders.ledger.path), "Nothing written for A any more")

        let ledgerB = folders.root.appendingPathComponent("AccountB/Extensions/intake-ledger.json")
        let reportB = await ExtensionCommandIntake(
            container: folders.container, accountID: "account-b", repository: b, ledgerFile: ledgerB, now: { now }
        ).takeIn()
        #expect(reportB.stored == [forB.id])
        #expect(await b.task(parentID)?.isCompleted == true)
        #expect(await a.task(parentID)?.isCompleted == false, "Never on A")
    }

    @Test("A ledger entry never consumes the next account's command with the same ID")
    func reusedID() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let app = intake(folders, await makeRepository())
        var command = completion(T.buyMilk.en)
        try folders.container.enqueue(command)
        #expect(await app.takeIn().stored == [command.id])
        command.accountID = "account-b"
        try folders.container.writeState(showing(command.accountID))
        try folders.container.enqueue(command)
        #expect(await app.takeIn() == ExtensionIntakeReport())
        #expect(folders.container.queuedCommands() == [command])
    }

    @Test("An in-flight intake leaves a replacement from another account under the same ID")
    func replacedDuringWrite() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let command = completion(T.buyMilk.en)
        try folders.container.enqueue(command)
        let replacement = ExtensionCommand(
            id: command.id, accountID: "account-b", action: .complete(parentID), issuedAt: now, source: .widget)
        let swapping = FailingWritesRepository(
            base: await makeRepository(),
            beforeWrite: { _ in try? folders.container.enqueue(replacement) }, fails: { _ in false })
        #expect(await intake(folders, swapping).takeIn().stored == [command.id])
        #expect(folders.container.queuedCommands() == [replacement])
    }

    @Test("Retiring the account during the parent's write stops all later subtask writes")
    func retiredDuringPlan() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let base = await makeRepository()
        try folders.container.enqueue(completion())
        let retiring = FailingWritesRepository(
            base: base,
            beforeWrite: { command in
                if command.taskID == parentID {
                    _ = try? folders.container.retire(account) { _ in true }
                }
            }, fails: { _ in false })
        _ = await intake(folders, retiring).takeIn()
        #expect(folders.container.isRetired(account))
        #expect(await base.pendingCommands().map(\.taskID) == [parentID])
    }

    @Test("Another account's saves are removed only once it signed out, whatever the widgets show")
    func foreignSaves() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let base = await makeRepository()
        let retired = completion(T.buyMilk.en, account: "account-old")
        let unknown = completion(T.longTitle.en, account: "account-other")
        for command in [retired, unknown] { try folders.container.enqueue(command) }
        // A signed-out account's command (a copy left over from an earlier build, which kept the
        // widget's completions with the shares; audit R7).
        let completions = folders.container.url.appendingPathComponent("widget-changes", isDirectory: true)
        let copy = try Data(contentsOf: completions.appendingPathComponent("\(retired.id.rawValue).json"))
        #expect(try folders.container.retire("account-old") { _ in true })
        let queue = folders.container.url.appendingPathComponent("queue", isDirectory: true)
        try FileManager.default.createDirectory(at: queue, withIntermediateDirectories: true)
        try copy.write(to: queue.appendingPathComponent("\(retired.id.rawValue).json"))

        // Only the retired one goes.
        let first = await intake(folders, base).takeIn()
        #expect(first.dropped == [retired.id])
        #expect(folders.container.queuedCommands().map(\.id) == [unknown.id])

        // The widgets show this account now; the other one is still enrolled (issue #60).
        try folders.container.writeState(showing(account))
        let second = await intake(folders, base).takeIn()
        #expect(second.dropped.isEmpty)
        #expect(folders.container.queuedCommands() == [unknown])
        #expect(await base.pendingCommands().isEmpty)
    }

    /// Issue #60: a switch retires nobody, so the app closes the intake.
    @Test(
        "Switched A to B and back during A's write: that write is noted, the rest waits, and nothing is written twice",
        .timeLimit(.minutes(1)))
    func closedBySwitch() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let (a, b) = (await makeRepository(), await makeRepository())
        let gate = WriteGate()
        let held = FailingWritesRepository(base: a, beforeWrite: { _ in await gate.pass() }, fails: { _ in false })
        let first = completion(T.buyMilk.en, account: "account-a")
        var second = completion(T.longTitle.en, account: "account-a")
        second.issuedAt = first.issuedAt.addingTimeInterval(1)
        for command in [first, second] { try folders.container.enqueue(command) }

        let intakeA = intake(folders, held, accountID: "account-a")
        let running = Task { await intakeA.takeIn() }
        await gate.reached()
        // The switch: A's intake is closed in the middle of its first write.
        intakeA.close()
        let intakeB = ExtensionCommandIntake(
            container: folders.container, accountID: "account-b", repository: b,
            ledgerFile: folders.root.appendingPathComponent("AccountB/Extensions/intake-ledger.json"),
            after: intakeA, now: { now })
        let runningB = Task { await intakeB.takeIn() }
        // And back, before anything of that is done.
        intakeB.close()
        let back = ExtensionCommandIntake(
            container: folders.container, accountID: "account-a", repository: a, ledgerFile: folders.ledger,
            after: intakeB, now: { now })
        let runningBack = Task { await back.takeIn() }
        await gate.open()

        let report = await running.value
        #expect(report.stored == [first.id], "Handed to the repository before the switch")
        #expect(report.stoppedEarly)
        #expect(await runningB.value.stored.isEmpty)
        #expect(await runningBack.value.stored == [second.id])
        #expect(await back.takenInCommandIDs == [first.id, second.id], "Reads the ledger the closed intake wrote")
        #expect(await writes(of: T.buyMilk.en, in: a) == 1)
        #expect(await writes(of: T.longTitle.en, in: a) == 1)
        #expect(await b.pendingCommands().isEmpty)
        #expect(folders.container.queuedCommands().isEmpty)
    }

    @Test("Closed while the task is read: nothing is written, and the save waits for the account")
    func closedDuringRead() async throws {
        let folders = Folders()
        defer { folders.cleanUp() }
        let base = await makeRepository()
        let gate = WriteGate()
        let held = FailingWritesRepository(base: base, afterRead: { _ in await gate.pass() }, fails: { _ in false })
        let share = ExtensionCommand(
            accountID: account, action: .create(taskID: .generate(), title: "Buy stamps", notes: nil), issuedAt: now,
            source: .share)
        try folders.container.enqueue(share)
        let app = intake(folders, held)
        let running = Task { await app.takeIn() }
        await gate.reached()
        app.close()
        await gate.open()
        #expect(await running.value.stoppedEarly)
        #expect(await base.pendingCommands().isEmpty)
        #expect(folders.container.queuedCommands() == [share])
        #expect(await app.takeIn().stoppedEarly, "Closed for good")
        #expect(await intake(folders, base).takeIn().stored == [share.id])
    }
}
