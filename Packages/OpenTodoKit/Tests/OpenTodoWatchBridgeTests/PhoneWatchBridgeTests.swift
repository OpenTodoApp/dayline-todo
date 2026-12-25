import Foundation
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoWatchBridge

@Suite("iPhone command intake and acks")
struct PhoneIntakeTests {
    let transport = FakeTransport()
    let port = FakePort()
    let storage = InMemoryWatchBridgeStorage()

    func makeBridge(storage: InMemoryWatchBridgeStorage? = nil) -> PhoneWatchBridge {
        PhoneWatchBridge(
            transport: transport, storage: storage ?? self.storage, port: port.port, accountKey: fixtureAccountKey, calendar: Times.calendar,
            timing: .immediate, now: { Times.now })
    }

    let complete = WatchCommand.complete("task-a", id: "cmd-1", issuedAt: Times.now)
    let dictate = WatchCommand.createFromDictation(
        title: "Task b", taskID: "task-b", id: "cmd-2", issuedAt: Times.at(1))
    let uncomplete = WatchCommand.uncomplete("task-a", id: "cmd-3", issuedAt: Times.at(2))

    // MARK: Dedupe

    @Test("The same command delivered twice is performed once and acked again")
    func sameCommandTwice() async {
        let bridge = makeBridge()
        await bridge.receive(commandsEnvelope(complete))
        await bridge.receive(commandsEnvelope(complete))
        #expect(port.performedIDs == ["cmd-1"])
        #expect(transport.stages(of: "cmd-1") == [.received, .received])
        // Also through the immediate channel while reachable.
        #expect(transport.acks(.now).map(\.stage) == [.received, .received])
    }

    @Test("Duplicates are recognised after an iPhone restart")
    func afterRestart() async {
        await makeBridge().receive(commandsEnvelope(complete, dictate))
        let restarted = makeBridge()
        await restarted.receive(commandsEnvelope(complete, dictate))
        #expect(port.performedIDs == ["cmd-1", "cmd-2"])
        #expect(await restarted.knownCommandIDs == ["cmd-1", "cmd-2"])
        #expect(transport.stages(of: "cmd-2") == [.received, .received])
    }

    @Test("The bridge waits for a successful receipt write before acknowledging")
    func receiptWriteFailure() async {
        let bridge = makeBridge()
        storage.setSaveFailure(CocoaError(.fileWriteOutOfSpace))
        await bridge.receive(commandsEnvelope(complete))
        #expect(transport.acks().isEmpty)

        storage.setSaveFailure(nil)
        await bridge.receive(commandsEnvelope(complete))
        #expect(port.performedIDs == [complete.id])
        #expect(transport.stages(of: complete.id) == [.received])
    }

    @Test("Without the ledger a repeated dictation is recognised by its task ID, not rejected")
    func repeatedDictationWithoutLedger() async {
        await makeBridge().receive(commandsEnvelope(dictate))
        // Ledger lost (new storage); the Repository refuses to create the task again.
        port.fail(dictate.id, with: CommandError.taskAlreadyExists("task-b"))
        await makeBridge(storage: InMemoryWatchBridgeStorage()).receive(commandsEnvelope(dictate))
        #expect(transport.stages(of: "cmd-2") == [.received, .received])
    }

    @Test("A dictated task under a new delivery ID is not performed again; it follows the first one (audit 2)")
    func redeliveredDictation() async {
        let bridge = makeBridge()
        await bridge.receive(commandsEnvelope(dictate))
        let again = WatchCommand.createFromDictation(
            title: "Task b", taskID: "task-b", id: "cmd-2b", issuedAt: Times.at(1))
        await bridge.receive(commandsEnvelope(again))
        #expect(port.performedIDs == ["cmd-2"])
        #expect(transport.stages(of: "cmd-2b") == [.received])
        #expect(await bridge.knownCommandIDs == ["cmd-2", "cmd-2b"])

        // Also after a restart: the ledger keeps which command the new ID follows.
        port.setProgress(.synced, of: "cmd-2")
        let restarted = makeBridge()
        await restarted.refreshProgress()
        #expect(transport.stages(of: "cmd-2") == [.received, .synced])
        #expect(transport.stages(of: "cmd-2b") == [.received, .synced])
        await restarted.receive(commandsEnvelope(again))
        #expect(transport.stages(of: "cmd-2b") == [.received, .synced, .synced], "A status query")
        #expect(port.performedIDs == ["cmd-2"])
    }

    @Test("Only a dictated task is found by its task ID; a completion of it is its own command")
    func completionOfDictatedTask() async {
        let bridge = makeBridge()
        await bridge.receive(commandsEnvelope(dictate))
        await bridge.receive(commandsEnvelope(.complete("task-b", id: "cmd-4", issuedAt: Times.at(3))))
        #expect(port.performedIDs == ["cmd-2", "cmd-4"])
    }

    @Test("Commands are performed in Watch order, whatever order the deliveries arrive in")
    func outOfOrderDelivery() async {
        let bridge = makeBridge()
        // A sendMessage batch overtakes the older transferUserInfo of the first command.
        await bridge.receive(commandsEnvelope(complete, dictate, uncomplete))
        await bridge.receive(commandsEnvelope(complete))
        await bridge.receive(commandsEnvelope(complete, dictate))
        #expect(port.performedIDs == ["cmd-1", "cmd-2", "cmd-3"])
        // A late single delivery of a command never re-applies it after a newer one.
        await bridge.receive(commandsEnvelope(complete))
        #expect(port.performedIDs == ["cmd-1", "cmd-2", "cmd-3"])
    }

    @Test("A batch stops at a command that could not be stored, and resumes in order")
    func stopsAtUnstored() async {
        let bridge = makeBridge()
        port.fail(complete.id, with: AppError.contract())
        await bridge.receive(commandsEnvelope(complete, dictate))
        #expect(port.performedIDs.isEmpty)
        #expect(transport.acks().isEmpty)
        // The Watch sends the batch again later.
        port.fail(complete.id, with: nil)
        await bridge.receive(commandsEnvelope(complete, dictate))
        #expect(port.performedIDs == ["cmd-1", "cmd-2"])
    }

    @Test("Concurrent deliveries are processed one after another")
    func concurrentDeliveries() async {
        let bridge = makeBridge()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<5 {
                group.addTask { await bridge.receive(commandsEnvelope(complete, dictate, uncomplete)) }
            }
        }
        #expect(port.performedIDs == ["cmd-1", "cmd-2", "cmd-3"])
    }

    // MARK: Conversion

    @Test("Watch commands become Repository commands with the same ID")
    func conversion() async {
        let bridge = makeBridge()
        await bridge.receive(commandsEnvelope(complete, dictate, uncomplete))
        let expected: [Command] = [
            .complete(id: "cmd-1", taskID: "task-a", completedAt: Times.now),
            .create(
                id: "cmd-2", task: TaskItem(draft: TaskDraft(title: "Task b"), id: "task-b", createdAt: Times.at(1))),
            // The completion time removed is the one the Watch's completion set.
            .uncomplete(id: "cmd-3", taskID: "task-a", previouslyCompletedAt: Times.now),
        ]
        #expect(port.performed == expected)
    }

    @Test("A blank dictation is rejected without touching the Repository")
    func blankDictation() async {
        let bridge = makeBridge()
        let blank = WatchCommand.createFromDictation(title: "  ", taskID: "task-z", id: "cmd-9", issuedAt: Times.now)
        await bridge.receive(commandsEnvelope(blank))
        #expect(port.performed.isEmpty)
        #expect(transport.acks() == [.rejected("cmd-9", reason: "invalid")])
    }

    @Test("A command that no longer fits its task is rejected, and later ones still run")
    func commandError() async {
        let bridge = makeBridge()
        port.fail(complete.id, with: CommandError.taskNotFound("task-a"))
        await bridge.receive(commandsEnvelope(complete, dictate))
        #expect(transport.stages(of: "cmd-1") == [.rejected])
        #expect(transport.acks().first { $0.id == "cmd-1" }?.reason == "not_found")
        #expect(port.performedIDs == ["cmd-2"])
        // A repeat gets the same final answer.
        await bridge.receive(commandsEnvelope(complete))
        #expect(transport.stages(of: "cmd-1") == [.rejected, .rejected])
    }

    // MARK: Ack ordering

    @Test("received comes first; synced only once the Repository reports the server's confirmation")
    func receivedThenSynced() async {
        let bridge = makeBridge()
        await bridge.receive(commandsEnvelope(complete))
        #expect(transport.stages(of: "cmd-1") == [.received])
        port.setProgress(.pending, of: "cmd-1")
        await bridge.refreshProgress()
        #expect(transport.stages(of: "cmd-1") == [.received])
        port.setProgress(.synced, of: "cmd-1")
        await bridge.refreshProgress()
        await bridge.refreshProgress()
        #expect(transport.stages(of: "cmd-1") == [.received, .synced])
        #expect(transport.acks(.now).map(\.stage) == [.received, .synced])
    }

    @Test("Already synced at intake: received still goes out first")
    func syncedAtIntake() async {
        port.setProgress(.synced, of: "cmd-1")
        let bridge = makeBridge()
        await bridge.receive(commandsEnvelope(complete))
        #expect(transport.stages(of: "cmd-1") == [.received, .synced])
    }

    @Test("A repository that cannot tell never produces synced")
    func unknownProgress() async {
        let bridge = makeBridge()
        await bridge.receive(commandsEnvelope(complete))
        await bridge.refreshProgress()
        #expect(transport.stages(of: "cmd-1") == [.received])
    }

    @Test("Failure, retry and success: failed, then synced; failure reasons are passed on")
    func failedThenSynced() async {
        let bridge = makeBridge()
        await bridge.receive(commandsEnvelope(complete))
        port.setProgress(.failed(.accessExpired), of: "cmd-1")
        await bridge.refreshProgress()
        await bridge.refreshProgress()
        port.setProgress(.pending, of: "cmd-1")  // retried on the iPhone
        await bridge.refreshProgress()
        port.setProgress(.synced, of: "cmd-1")
        await bridge.refreshProgress()
        #expect(transport.stages(of: "cmd-1") == [.received, .failed, .synced])
        #expect(transport.acks().first { $0.stage == .failed }?.failure == .accessExpired)
    }

    @Test("Rejection by the server is final")
    func rejectedBySever() async {
        let bridge = makeBridge()
        await bridge.receive(commandsEnvelope(complete))
        port.setProgress(.rejected(reason: "forbidden"), of: "cmd-1")
        await bridge.refreshProgress()
        port.setProgress(.synced, of: "cmd-1")
        await bridge.refreshProgress()
        #expect(transport.stages(of: "cmd-1") == [.received, .rejected])
    }

    @Test("Commands received before a restart still get their synced ack")
    func syncedAfterRestart() async {
        await makeBridge().receive(commandsEnvelope(complete))
        transport.clear()
        port.setProgress(.synced, of: "cmd-1")
        let restarted = makeBridge()
        await restarted.refreshProgress()
        #expect(transport.stages(of: "cmd-1") == [.synced])
        // A status query from the Watch after that gets the final answer.
        await restarted.receive(commandsEnvelope(complete))
        #expect(transport.stages(of: "cmd-1") == [.synced, .synced])
        #expect(port.performedIDs == ["cmd-1"])
    }

    @Test("Acks use only the queued channel while the Watch is not reachable")
    func unreachable() async {
        transport.setReachable(false)
        let bridge = makeBridge()
        await bridge.receive(commandsEnvelope(complete))
        #expect(transport.stages(of: "cmd-1") == [.received])
        #expect(transport.acks(.now).isEmpty)
    }

    // MARK: Schema

    @Test("Commands from another schema version are neither performed nor acked")
    func schemaMismatch() async {
        let bridge = makeBridge()
        var envelope = commandsEnvelope(complete)
        envelope.schemaVersion = WatchSchema.version + 1
        await bridge.receive(envelope)
        #expect(port.performed.isEmpty)
        #expect(transport.acks().isEmpty)
        #expect(await bridge.peerCompatibility == .incompatible(peerVersion: WatchSchema.version + 1))
        // Once the Watch is updated, the same command goes through.
        await bridge.receive(commandsEnvelope(complete))
        #expect(port.performedIDs == ["cmd-1"])
        #expect(await bridge.peerCompatibility == .compatible)
    }

    @Test("Messages meant for the Watch, and malformed ones, are ignored")
    func wrongDirection() async throws {
        let bridge = makeBridge()
        await bridge.receive(try .ack(.synced("cmd-1")))
        await bridge.receive(WatchEnvelope(kind: .commands, body: Data("x".utf8)))
        #expect(port.performed.isEmpty)
        #expect(transport.acks().isEmpty)
    }
}

@Suite("iPhone intake against FixtureRepository")
struct PhoneIntakeFixtureTests {
    let transport = FakeTransport()

    func makeRepository() -> FixtureRepository {
        FixtureRepository(tasks: Tasks.all, calendar: Times.calendar, now: { Times.now })
    }

    func makeBridge(_ repository: FixtureRepository) -> PhoneWatchBridge {
        PhoneWatchBridge(
            transport: transport, storage: InMemoryWatchBridgeStorage(), port: fixturePort(repository), accountKey: fixtureAccountKey,
            calendar: Times.calendar, timing: .immediate, now: { Times.now })
    }

    let complete = WatchCommand.complete(Tasks.today.id, id: "cmd-1", issuedAt: Times.now)

    @Test("Online: the change is stored, synced and acked in order")
    func online() async {
        let repository = makeRepository()
        await makeBridge(repository).receive(commandsEnvelope(complete))
        #expect(await repository.task(Tasks.today.id)?.isCompleted == true)
        #expect(transport.stages(of: "cmd-1") == [.received, .synced])
    }

    @Test("Offline: received only, synced once the repository is back online")
    func offline() async {
        let repository = makeRepository()
        await repository.setOffline(true)
        let bridge = makeBridge(repository)
        await bridge.receive(commandsEnvelope(complete))
        #expect(transport.stages(of: "cmd-1") == [.received])
        await repository.setOffline(false)
        await bridge.refreshProgress()
        #expect(transport.stages(of: "cmd-1") == [.received, .synced])
    }

    @Test("Sync failure: failed with the reason; the change is kept on the iPhone")
    func failingSync() async {
        let repository = makeRepository()
        await repository.setFailure(.failingSync(.expired))
        await makeBridge(repository).receive(commandsEnvelope(complete))
        #expect(transport.stages(of: "cmd-1") == [.received, .failed])
        #expect(transport.acks().last?.failure == .expired)
        #expect(await repository.pendingCommands().map(\.id) == ["cmd-1"])
    }

    @Test("Refused by the server: rejected")
    func rejecting() async {
        let repository = makeRepository()
        await repository.setFailure(.rejecting(reason: "forbidden"))
        await makeBridge(repository).receive(commandsEnvelope(complete))
        #expect(transport.stages(of: "cmd-1") == [.received, .rejected])
        #expect(transport.acks().last?.reason == "forbidden")
    }

    @Test("Storing fails: no ack, the Watch keeps the command")
    func throwing() async {
        let repository = makeRepository()
        await repository.setFailure(.throwing(.timeout()))
        await makeBridge(repository).receive(commandsEnvelope(complete))
        #expect(transport.acks().isEmpty)
        #expect(await repository.task(Tasks.today.id)?.isCompleted == false)
    }

    @Test("A repeating task: the occurrence is completed through the server; reopening reopens its record (#221)")
    func repeatingTask() async throws {
        var series = Tasks.task("series", due: .allDay(Times.today))
        series.serverFacts.recurrence = "every day"
        let repository = FixtureRepository(tasks: Tasks.all + [series], calendar: Times.calendar, now: { Times.now })
        await repository.setOccurrenceDates([Times.today.adding(days: 1)], of: series.id)
        let bridge = makeBridge(repository)
        await bridge.todayChanged(await repository.todaySnapshot())

        await bridge.receive(commandsEnvelope(.complete(series.id, id: "cmd-1", issuedAt: Times.now)))
        let record = TaskID("\(series.id.rawValue):\(Times.today)")
        #expect(await repository.task(series.id)?.due == .allDay(Times.today.adding(days: 1)))
        #expect(await repository.task(record)?.completedAt == Times.now)
        #expect(transport.stages(of: "cmd-1") == [.received, .synced])

        // The Watch shows the record of today's occurrence, completed, not the series.
        await bridge.completedTodayChanged(await repository.completedTodaySnapshot())
        await bridge.todayChanged(await repository.todaySnapshot())
        let snapshot = try #require(transport.snapshots.last)
        #expect(snapshot.items.filter(\.isCompleted).map(\.id) == [record])

        // Reopened on the Watch (its row still names the series): the record reopens.
        await bridge.receive(commandsEnvelope(.uncomplete(series.id, id: "cmd-2", issuedAt: Times.at(1))))
        #expect(await repository.task(record)?.isCompleted == false)
        #expect(await repository.task(series.id)?.due == .allDay(Times.today.adding(days: 1)))
        #expect(transport.stages(of: "cmd-2") == [.received, .synced])
    }

    @Test("A dictated task goes to the Inbox with the Watch's task ID")
    func dictation() async {
        let repository = makeRepository()
        let dictate = WatchCommand.createFromDictation(
            title: "Task new", taskID: "task-new", id: "cmd-2", issuedAt: Times.now)
        await makeBridge(repository).receive(commandsEnvelope(dictate))
        #expect(await repository.inboxSnapshot().contains { $0.id == "task-new" && $0.title == "Task new" })
        #expect(transport.stages(of: "cmd-2") == [.received, .synced])
    }
}

@Suite("iPhone snapshot publishing")
struct PhoneSnapshotTests {
    let transport = FakeTransport()
    let port = FakePort()
    let clock = TestClock()

    func makeBridge(timing: PhoneWatchBridge.Timing = .immediate) -> PhoneWatchBridge {
        PhoneWatchBridge(
            transport: transport, storage: InMemoryWatchBridgeStorage(), port: port.port, accountKey: fixtureAccountKey, calendar: Times.calendar,
            timing: timing, now: clock.closure)
    }

    @Test("Today buckets are published as a snapshot; unchanged content is not sent again")
    func publishes() async throws {
        let bridge = makeBridge()
        await bridge.todayChanged(Tasks.buckets)
        let snapshot = try #require(transport.snapshots.last)
        #expect(snapshot.items.map(\.id) == [Tasks.overdue.id, Tasks.today.id, Tasks.timed.id])
        #expect(snapshot.items.map(\.isOverdue) == [true, false, false])
        #expect(snapshot.totalCount == 3)
        clock.advance(by: 60)
        await bridge.todayChanged(Tasks.buckets)
        #expect(transport.snapshots.count == 1)
        await bridge.republish()
        #expect(transport.snapshots.count == 2)
    }

    @Test("Nothing is published before the first Today list")
    func nothingBeforeToday() async {
        let bridge = makeBridge()
        await bridge.receive(commandsEnvelope(.complete("task-a", id: "cmd-1", issuedAt: Times.now)))
        #expect(transport.snapshots.isEmpty)
    }

    @Test("A task completed from the Watch stays in the snapshot, completed, for the day")
    func completedFromWatch() async throws {
        let bridge = makeBridge()
        await bridge.todayChanged(Tasks.buckets)
        let complete = WatchCommand.complete(Tasks.overdue.id, id: "cmd-1", issuedAt: Times.now)
        await bridge.receive(commandsEnvelope(complete))
        // The Repository's next Today list no longer has it.
        var completedTask = Tasks.overdue
        completedTask.completedAt = Times.now
        let after = TodayBucketing.buckets(
            for: [completedTask, Tasks.today, Tasks.timed], now: Times.now, calendar: Times.calendar)
        await bridge.todayChanged(after)
        let snapshot = try #require(transport.snapshots.last)
        #expect(snapshot.items.map(\.id) == [Tasks.today.id, Tasks.timed.id, Tasks.overdue.id])
        let row = try #require(snapshot.items.last)
        #expect(row.isCompleted)
        #expect(row.completedAt == Times.now)
        #expect(row.isOverdue)
        #expect(snapshot.totalCount == 2)
        #expect(!snapshot.isTruncated)
        #expect(snapshot.appliedCommandIDs == ["cmd-1"])

        // Reopened on the iPhone: the open row wins.
        await bridge.todayChanged(Tasks.buckets)
        #expect(transport.snapshots.last?.items.map(\.isCompleted) == [false, false, false])

        // Next day: completed rows from yesterday are gone.
        await bridge.todayChanged(after)
        #expect(transport.snapshots.last?.items.last?.isCompleted == true)
        clock.advance(by: 86_400)
        await bridge.todayChanged(after)
        #expect(transport.snapshots.last?.items.contains { $0.isCompleted } == false)
    }

    @Test("Uncompleting from the Watch removes the completed row")
    func uncompletedFromWatch() async {
        let bridge = makeBridge()
        await bridge.todayChanged(Tasks.buckets)
        await bridge.receive(commandsEnvelope(.complete(Tasks.today.id, id: "cmd-1", issuedAt: Times.now)))
        await bridge.receive(commandsEnvelope(.uncomplete(Tasks.today.id, id: "cmd-2", issuedAt: Times.at(1))))
        await bridge.todayChanged(TodayBuckets(overdue: [Tasks.overdue], today: [Tasks.timed]))
        #expect(transport.snapshots.last?.items.contains { $0.id == Tasks.today.id } == false)
        #expect(transport.snapshots.last?.appliedCommandIDs == ["cmd-1", "cmd-2"])
    }

    /// Issue #81: the bridge keeps these rows itself, so nothing else takes them off.
    @Test("A row completed from the Watch goes once a server restore took its task out of sight")
    func completedThenHidden() async throws {
        let bridge = makeBridge()
        await bridge.todayChanged(Tasks.buckets)
        await bridge.refreshProgress()
        #expect(port.askedAboutHidden.isEmpty, "Nothing is kept, so nothing is asked")
        await bridge.receive(
            commandsEnvelope(
                .complete(Tasks.overdue.id, id: "cmd-1", issuedAt: Times.now),
                .complete(Tasks.today.id, id: "cmd-2", issuedAt: Times.now)))
        let after = TodayBuckets(overdue: [], today: [Tasks.timed])
        await bridge.todayChanged(after)
        #expect(transport.snapshots.last?.items.map(\.id) == [Tasks.timed.id, Tasks.overdue.id, Tasks.today.id])

        // The lists lack both all the same. Only the restore's own answer takes a row off.
        await bridge.refreshProgress()
        #expect(transport.snapshots.last?.items.count == 3)
        let sent = transport.snapshots.count
        port.hide([Tasks.overdue.id])
        await bridge.refreshProgress()
        #expect(transport.snapshots.count == sent + 1)
        let snapshot = try #require(transport.snapshots.last)
        #expect(snapshot.items.map(\.id) == [Tasks.timed.id, Tasks.today.id])
        #expect(snapshot.appliedCommandIDs == ["cmd-1", "cmd-2"])
        #expect(port.askedAboutHidden.last == [Tasks.overdue.id, Tasks.today.id])

        await bridge.refreshProgress()
        #expect(transport.snapshots.count == sent + 1)
        #expect(port.askedAboutHidden.last == [Tasks.today.id])
    }

    @Test("After the account closed, a restore's answer sends nothing more")
    func hiddenAfterClose() async {
        let bridge = makeBridge()
        await bridge.todayChanged(Tasks.buckets)
        await bridge.receive(commandsEnvelope(.complete(Tasks.today.id, id: "cmd-1", issuedAt: Times.now)))
        let sent = transport.snapshots.count
        let asked = port.askedAboutHidden.count
        port.hide([Tasks.today.id])
        bridge.close()
        await bridge.refreshProgress()
        #expect(transport.snapshots.count == sent)
        #expect(port.askedAboutHidden.count == asked)
    }

    @Test("An account that closes while a restore's answer is on its way sends nothing more")
    func closedBeforeHiddenAnswer() async {
        let bridge = makeBridge()
        await bridge.todayChanged(Tasks.buckets)
        await bridge.receive(commandsEnvelope(.complete(Tasks.today.id, id: "cmd-1", issuedAt: Times.now)))
        let sent = transport.snapshots.count
        port.hide([Tasks.today.id])
        port.whileAskedAboutHidden { bridge.close() }
        await bridge.refreshProgress()
        #expect(port.askedAboutHidden.last == [Tasks.today.id])
        #expect(transport.snapshots.count == sent)
    }

    @Test("Rejected commands are not listed as applied")
    func rejectedNotApplied() async {
        let bridge = makeBridge()
        await bridge.todayChanged(Tasks.buckets)
        port.fail("cmd-1", with: CommandError.taskNotFound(Tasks.today.id))
        await bridge.receive(commandsEnvelope(.complete(Tasks.today.id, id: "cmd-1", issuedAt: Times.now)))
        await bridge.republish()
        #expect(transport.snapshots.last?.appliedCommandIDs == [])
    }

    @Test("Publishing is throttled, and waits briefly for the Today list after Watch commands")
    func throttle() {
        let timing = PhoneWatchBridge.Timing(snapshotInterval: 1, bucketsTimeout: 2)
        #expect(timing.publishDelay(now: Times.now, lastPublishedAt: nil, awaitingBucketsSince: nil) == 0)
        #expect(timing.publishDelay(now: Times.at(0.25), lastPublishedAt: Times.now, awaitingBucketsSince: nil) == 0.75)
        #expect(timing.publishDelay(now: Times.at(5), lastPublishedAt: Times.now, awaitingBucketsSince: nil) == 0)
        #expect(
            timing.publishDelay(now: Times.at(5.5), lastPublishedAt: Times.now, awaitingBucketsSince: Times.at(5))
                == 1.5)
        #expect(
            timing.publishDelay(now: Times.at(9), lastPublishedAt: Times.now, awaitingBucketsSince: Times.at(5)) == 0)
    }

    @Test("A throttled publish sends the latest content once")
    func throttledPublish() async throws {
        let waits = WaitRecorder()
        let bridge = makeBridge(
            timing: PhoneWatchBridge.Timing(
                snapshotInterval: 1, bucketsTimeout: 2, sleep: { seconds in try await waits.wait(seconds) }))
        await bridge.todayChanged(Tasks.buckets)
        #expect(transport.snapshots.count == 1)
        // Two quick changes within the interval: one delayed publish with the latest.
        await bridge.todayChanged(TodayBuckets(today: [Tasks.today]))
        await bridge.todayChanged(TodayBuckets(today: [Tasks.timed]))
        #expect(transport.snapshots.count == 1)
        // Release every pending wait (the cancelled first one and the latest one).
        for _ in 0..<1_000 where transport.snapshots.count < 2 {
            await waits.releaseAll()
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        #expect(transport.snapshots.count == 2)
        #expect(transport.snapshots.last?.items.map(\.id) == [Tasks.timed.id])
        #expect(waits.requested.allSatisfy { $0 == 1 })
    }

    @Test("Many tasks: capped, with room kept for completed rows")
    func capped() async throws {
        let bridge = makeBridge()
        let many = (0..<80).map { Tasks.task("bulk-\($0)", due: .allDay(Times.today)) }
        let buckets = TodayBuckets(today: many)
        await bridge.todayChanged(buckets)
        await bridge.receive(commandsEnvelope(.complete(many[0].id, id: "cmd-1", issuedAt: Times.now)))
        await bridge.todayChanged(TodayBuckets(today: Array(many.dropFirst())))
        let snapshot = try #require(transport.snapshots.last)
        #expect(snapshot.items.count == TodaySnapshot.maximumItemCount)
        #expect(snapshot.items.last?.id == many[0].id)
        #expect(snapshot.openItemCount == TodaySnapshot.maximumItemCount - 1)
        #expect(snapshot.totalCount == 79)
        #expect(snapshot.hiddenCount == 79 - 49)
        #expect(try WatchEnvelope.snapshot(snapshot).body.count < 20_000)
    }

    @Test("A new day start from the repository reaches the next snapshot: its Today and the day start it carries")
    func dayStartChange() async throws {
        let dayStart = DayStartBox()
        // 02:00 on Thursday the 12th in Berlin.
        let night = Times.at(15 * 3_600)
        let port = PhoneWatchBridge.Port(
            perform: { command, _ in command.id }, progress: { _, _ in nil }, dayStartMinutes: { dayStart.minutes })
        let bridge = PhoneWatchBridge(
            transport: transport, storage: InMemoryWatchBridgeStorage(), port: port, accountKey: fixtureAccountKey,
            calendar: Times.calendar, timing: .immediate, now: { night })
        let ahead = TodayAhead(tasks: [Tasks.tomorrow], through: Times.today.adding(days: TodayAhead.sharedDays))

        await bridge.todayChanged(ahead)
        let midnight = try #require(transport.snapshots.last)
        #expect(midnight.dayStartMinutes == nil)
        #expect(midnight.items.map(\.id) == [Tasks.tomorrow.id], "Thursday has begun at midnight")

        // The repository synced a 04:00 day start: at 02:00 it is still Wednesday.
        dayStart.minutes = 4 * 60
        await bridge.todayChanged(ahead)
        let atFour = try #require(transport.snapshots.last)
        #expect(atFour.dayStartMinutes == 4 * 60)
        #expect(atFour.items.isEmpty)
        #expect(atFour.ahead?.map(\.day) == [Times.today.adding(days: 1)])
        #expect(atFour.ahead?.first?.items.map(\.id) == [Tasks.tomorrow.id])
    }
}

/// The account's day start as the repository applies it, changed by the test.
private final class DayStartBox: Sendable {
    private let value = Mutex<Int?>(nil)

    var minutes: Int? {
        get { value.withLock { $0 } }
        set { value.withLock { $0 = newValue } }
    }
}

/// Sleeps that end when the test says so.
final class WaitRecorder: Sendable {
    private let state = Mutex<(requested: [TimeInterval], waiting: [CheckedContinuation<Void, Never>])>(([], []))

    var requested: [TimeInterval] { state.withLock { $0.requested } }

    func wait(_ seconds: TimeInterval) async throws {
        await withCheckedContinuation { continuation in
            state.withLock { state in
                state.requested.append(seconds)
                state.waiting.append(continuation)
            }
        }
        try Task.checkCancellation()
    }

    func releaseAll() async {
        // Let the waiting task reach its continuation first.
        for _ in 0..<100 where state.withLock({ $0.waiting.isEmpty }) {
            await Task.yield()
        }
        let waiting = state.withLock { state in
            defer { state.waiting.removeAll() }
            return state.waiting
        }
        for continuation in waiting { continuation.resume() }
    }
}
