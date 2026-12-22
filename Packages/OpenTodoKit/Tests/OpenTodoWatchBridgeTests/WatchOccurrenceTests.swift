import Foundation
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoWatchBridge

// Issue #10: a repeating task keeps its ID when it moves on. A completion made on the Watch names
// the occurrence it showed, so one that arrives late never completes, or seems to complete, the
// next one. Synthetic tasks only.

private let yesterday = Times.today.adding(days: -1)
private let tomorrow = Times.today.adding(days: 1)
private let garden = ProjectID("garden")

/// "Every day", standing on `day`.
private func series(on day: CalendarDay, repeats: Bool = true) -> TaskItem {
    var task = Tasks.task("series", due: .allDay(day))
    task.projectID = garden
    if repeats { task.serverFacts.recurrence = "every day" }
    return task
}

private let seriesID = TaskID("task-series")

/// What the iPhone sends while `task` is in Today and in a project the Watch shows.
private func snapshot(_ task: TaskItem, at seconds: TimeInterval = 0, applied: [CommandID] = []) -> TodaySnapshot {
    var snapshot = TodaySnapshot(
        generatedAt: Times.at(seconds),
        buckets: TodayBucketing.buckets(for: [task], now: Times.now, calendar: Times.calendar),
        appliedCommandIDs: applied, accountKey: fixtureAccountKey)
    let source = WatchListSource(
        inbox: [], upcoming: [], projects: [WatchListSource.Project(id: garden, name: "Garden", tasks: [task])])
    snapshot.setLists(WatchLists(source: source, today: Times.today))
    return snapshot
}

private func json(_ data: Data) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

/// `value` without any `key`, at every depth: what an app that does not know it writes.
private func removing(_ key: String, from value: Any) -> Any {
    if let object = value as? [String: Any] {
        return object.filter { $0.key != key }.mapValues { removing(key, from: $0) }
    }
    return (value as? [Any])?.map { removing(key, from: $0) } ?? value
}

@Suite("Watch occurrences: on the wire")
struct WatchOccurrenceWireTests {
    private let shown = WatchCommand.Shown(due: yesterday, isRepeating: true)

    @Test("A change names the date its row showed, and the row says that its task repeats")
    func roundTrip() throws {
        let commands = [
            WatchCommand.complete(
                seriesID, id: "c", issuedAt: Times.now, accountKey: fixtureAccountKey, shown: shown),
            .uncomplete(
                Tasks.today.id, id: "u", issuedAt: Times.now, accountKey: fixtureAccountKey,
                shown: WatchCommand.Shown(due: Times.today)),
        ]
        #expect(try WatchEnvelope.commands(commands).decode() == .commands(commands))
        let sent = snapshot(series(on: yesterday))
        #expect(try WatchEnvelope.snapshot(sent).decode() == .snapshot(sent))
        #expect(sent.items.map(\.occurrence) == [yesterday])
        #expect(WatchSchema.version == 2, "Additive: an older peer still understands both")
    }

    @Test("A task that does not repeat costs the snapshot nothing")
    func onlyWhenRepeating() throws {
        let item = try #require(snapshot(series(on: yesterday, repeats: false)).items.first)
        #expect(item.occurrence == nil)
        #expect(try json(WatchMessageCoder.encode(item))["isRepeating"] == nil)
        #expect(WatchCommand.Shown(item) == WatchCommand.Shown(due: yesterday))
        let repeating = try #require(snapshot(series(on: yesterday)).items.first)
        #expect(try json(WatchMessageCoder.encode(repeating))["isRepeating"] as? Bool == true)
        #expect(WatchCommand.Shown(repeating) == shown)
    }

    @Test("Messages of older apps read as before; a date that cannot be read is not dropped")
    func compatibility() throws {
        let command = WatchCommand.complete(
            seriesID, id: "c", issuedAt: Times.now, accountKey: fixtureAccountKey, shown: shown)
        var body = try json(WatchMessageCoder.encode(command))
        body["shown"] = nil
        let older = try WatchMessageCoder.decode(
            WatchCommand.self, from: JSONSerialization.data(withJSONObject: body))
        #expect(older == .complete(seriesID, id: "c", issuedAt: Times.now, accountKey: fixtureAccountKey))

        body["shown"] = ["due": "some day", "isRepeating": true]
        let unreadable = try JSONSerialization.data(withJSONObject: body)
        #expect(throws: (any Error).self) { try WatchMessageCoder.decode(WatchCommand.self, from: unreadable) }

        let sent = snapshot(series(on: yesterday))
        let stripped = removing("isRepeating", from: try json(WatchMessageCoder.encode(sent)))
        let olderSnapshot = try WatchMessageCoder.decode(
            TodaySnapshot.self, from: JSONSerialization.data(withJSONObject: stripped))
        #expect(olderSnapshot.items.map(\.id) == [seriesID])
        #expect(olderSnapshot.items.map(\.occurrence) == [nil])
    }

    @Test("A change assigned to another delivery keeps its date")
    func assigned() {
        let command = WatchCommand.complete(seriesID, id: "c", issuedAt: Times.now, shown: shown)
        #expect(command.assigned(toAccount: "account-b", as: "d").shown == shown)
    }
}

@Suite("Watch occurrences: what the Watch shows and sends")
@MainActor
struct WatchOccurrenceStoreTests {
    let clock = TestClock()
    let outboxStorage = InMemoryWatchBridgeStorage()
    let snapshotStorage = InMemoryWatchBridgeStorage()

    /// A store on the shared storages; a second call is a restarted Watch app.
    private func makeStore() -> WatchTodayStore {
        WatchTodayStore(
            outbox: WatchCommandOutbox(storage: outboxStorage, now: clock.closure),
            snapshotStorage: snapshotStorage, calendar: Times.calendar, now: clock.closure)
    }

    private func todayRow(_ store: WatchTodayStore) throws -> WatchTodayContent.Row {
        try #require(store.content().row(for: seriesID))
    }

    private func listRow(_ store: WatchTodayStore) throws -> WatchListsContent.Row {
        try #require(store.lists()?.list(.project(garden))?.row(for: seriesID))
    }

    private func openInComplication(_ store: WatchTodayStore) -> Int? {
        let made = WatchComplicationSnapshot(
            snapshot: store.snapshot, queue: store.queue, now: clock.now, calendar: Times.calendar)
        guard case let .day(day) = made.display(at: clock.now, calendar: Times.calendar) else { return nil }
        return day.openCount
    }

    @Test("Once the series moved on, the waiting completion says nothing about the next occurrence")
    func remoteAdvance() throws {
        let store = makeStore()
        store.receive(.snapshot(snapshot(series(on: yesterday))))
        #expect(store.complete(seriesID))
        let id = try #require(store.queue.changes.first?.id)
        #expect(try todayRow(store).isCompleted)
        #expect(try listRow(store).isCompleted)
        #expect(openInComplication(store) == 0)

        // Completed in the web app meanwhile; the Watch's own change is still on its way.
        store.receive(.snapshot(snapshot(series(on: Times.today), at: 60)))
        for state in [SyncState.savedOnWatch, .rejected(reason: "invalid")] {
            if state != .savedOnWatch { store.receive(.ack(.rejected(id, reason: "invalid"))) }
            #expect(store.queue.changes.map(\.state) == [state])
            #expect(try !todayRow(store).isCompleted)
            #expect(try todayRow(store).change == nil)
            #expect(try !listRow(store).isCompleted)
            #expect(try listRow(store).change == nil)
            #expect(openInComplication(store) == 1)
        }
    }

    @Test("Each completion of the series goes out with the date of its own row")
    func twoOccurrences() throws {
        let store = makeStore()
        store.receive(.snapshot(snapshot(series(on: yesterday))))
        store.complete(seriesID)
        store.receive(.snapshot(snapshot(series(on: Times.today), at: 60)))
        store.complete(seriesID)
        #expect(try todayRow(store).isCompleted)
        store.uncomplete(seriesID)
        #expect(try !todayRow(store).isCompleted)
        #expect(store.queue.changes.map(\.command.kind) == [.complete, .complete, .uncomplete])
        #expect(store.queue.changes.map(\.command.shown?.due) == [yesterday, Times.today, Times.today])
        #expect(store.queue.changes.allSatisfy { $0.command.shown?.isRepeating == true })
    }

    @Test("A row drawn before the series moved on names its own date")
    func rowDrawnEarlier() throws {
        let store = makeStore()
        store.receive(.snapshot(snapshot(series(on: yesterday))))
        let drawn = try todayRow(store).item
        store.receive(.snapshot(snapshot(series(on: Times.today), at: 60)))
        store.complete(seriesID, shown: drawn)
        #expect(store.queue.changes.map(\.command.shown?.due) == [yesterday])
        #expect(try !todayRow(store).isCompleted)
    }

    @Test("A task that does not repeat stays completed when its date changes")
    func rescheduled() throws {
        let store = makeStore()
        store.receive(.snapshot(snapshot(series(on: yesterday, repeats: false))))
        store.complete(seriesID)
        store.receive(.snapshot(snapshot(series(on: Times.today, repeats: false), at: 60)))
        #expect(try todayRow(store).isCompleted)
        #expect(try todayRow(store).change == .savedOnWatch)
        #expect(try listRow(store).isCompleted)
        #expect(openInComplication(store) == 0)
    }

    @Test("After a relaunch, and in every resend, the change still names the date it was made for")
    func relaunch() throws {
        let first = makeStore()
        first.receive(.snapshot(snapshot(series(on: yesterday))))
        first.complete(seriesID)
        let sent = try #require(first.delivery(isPhoneReachable: false, force: true)).commands

        let restarted = makeStore()
        #expect(try todayRow(restarted).isCompleted)
        #expect(restarted.receive(.snapshot(snapshot(series(on: Times.today), at: 60))))
        clock.advance(by: 3_600)
        let resent = try #require(restarted.delivery(isPhoneReachable: true, force: true)).commands
        #expect(resent == sent)
        #expect(resent.map(\.shown) == [WatchCommand.Shown(due: yesterday, isRepeating: true)])
        #expect(try !todayRow(makeStore()).isCompleted)
    }

    @Test("A queue saved by an older Watch app loads and goes by the task alone, as it did")
    func olderQueue() throws {
        let first = makeStore()
        first.receive(.snapshot(snapshot(series(on: yesterday))))
        first.complete(seriesID)
        let saved = removing("shown", from: try json(#require(outboxStorage.data)))
        try outboxStorage.save(JSONSerialization.data(withJSONObject: saved))

        let updated = makeStore()
        #expect(updated.queue.changes.map(\.id) == first.queue.changes.map(\.id))
        #expect(updated.queue.changes.map(\.command.shown) == [nil])
        #expect(try todayRow(updated).isCompleted)
        #expect(try todayRow(updated).change == .savedOnWatch)
    }
}

@Suite("Watch occurrences: what the iPhone performs")
struct WatchOccurrenceBridgeTests {
    private let transport = FakeTransport()

    private func repository(_ task: TaskItem) -> FixtureRepository {
        FixtureRepository(tasks: Tasks.all + [task], calendar: Times.calendar, now: { Times.now })
    }

    private func bridge(
        _ port: PhoneWatchBridge.Port, storage: InMemoryWatchBridgeStorage = InMemoryWatchBridgeStorage()
    ) -> PhoneWatchBridge {
        PhoneWatchBridge(
            transport: transport, storage: storage, port: port, accountKey: fixtureAccountKey,
            calendar: Times.calendar, timing: .immediate, now: { Times.now })
    }

    private func complete(
        _ day: CalendarDay, isRepeating: Bool? = true, id: CommandID = "cmd-1", at seconds: TimeInterval = 0
    ) -> WatchCommand {
        .complete(
            seriesID, id: id, issuedAt: Times.at(seconds),
            shown: WatchCommand.Shown(due: day, isRepeating: isRepeating))
    }

    private func record(_ day: CalendarDay) -> TaskID { TaskID("\(seriesID.rawValue):\(day)") }

    /// `nil`: the snapshot the Watch showed did not say that the task repeats (an older iPhone
    /// app, or the task got its rule later).
    @Test("The series moved on before the completion arrived: refused, nothing completed", arguments: [true, nil])
    func remoteAdvance(isRepeating: Bool?) async throws {
        let repository = repository(series(on: Times.today))
        await repository.setOccurrenceDates([tomorrow], of: seriesID)
        let storage = InMemoryWatchBridgeStorage()
        let phone = bridge(fixturePort(repository), storage: storage)
        await phone.todayChanged(await repository.todaySnapshot())
        let before = await repository.task(seriesID)

        let late = commandsEnvelope(complete(yesterday, isRepeating: isRepeating, at: -30))
        await phone.receive(late)
        await phone.receive(late)
        // Delivered once more to a restarted iPhone app, with and without its ledger.
        await bridge(fixturePort(repository), storage: storage).receive(late)
        await bridge(fixturePort(repository)).receive(late)

        #expect(Set(transport.stages(of: "cmd-1")) == [.rejected], "never received or synced")
        #expect(await repository.task(seriesID) == before)
        #expect(await repository.task(record(Times.today)) == nil)
        #expect(await repository.completedTodaySnapshot().isEmpty)
        #expect(await repository.pendingCommands().isEmpty)
        await phone.republish()
        let row = try #require(transport.snapshots.last?.items.first { $0.id == seriesID })
        #expect(!row.isCompleted)
    }

    @Test("The occurrence shown is completed once, however often the completion arrives", arguments: [true, nil])
    func duplicates(isRepeating: Bool?) async throws {
        let repository = repository(series(on: Times.today))
        await repository.setOccurrenceDates([tomorrow, tomorrow.adding(days: 1)], of: seriesID)
        let storage = InMemoryWatchBridgeStorage()
        let message = commandsEnvelope(complete(Times.today, isRepeating: isRepeating))
        let phone = bridge(fixturePort(repository), storage: storage)
        await phone.receive(message)
        await phone.receive(message)
        await bridge(fixturePort(repository), storage: storage).receive(message)

        #expect(await repository.task(record(Times.today))?.isCompleted == true)
        #expect(await repository.task(seriesID)?.due == .allDay(tomorrow))
        #expect(await repository.task(record(tomorrow)) == nil)
        #expect(transport.stages(of: "cmd-1").first == .received)
        #expect(!transport.stages(of: "cmd-1").contains(.rejected))

        // Tapped again on the same row, a new change: that occurrence is done.
        await phone.receive(commandsEnvelope(complete(Times.today, isRepeating: isRepeating, id: "cmd-2", at: 1)))
        #expect(transport.stages(of: "cmd-2") == [.rejected])
        #expect(await repository.task(seriesID)?.due == .allDay(tomorrow))
    }

    @Test("A task that does not repeat is completed although it was rescheduled")
    func rescheduled() async {
        let repository = repository(series(on: Times.today, repeats: false))
        await bridge(fixturePort(repository)).receive(commandsEnvelope(complete(yesterday, isRepeating: nil)))
        #expect(await repository.task(seriesID)?.isCompleted == true)
        #expect(transport.stages(of: "cmd-1") == [.received, .synced])
    }

    @Test("A task whose rule was removed is not the occurrence that was completed")
    func ruleRemoved() async {
        let repository = repository(series(on: Times.today, repeats: false))
        await bridge(fixturePort(repository)).receive(commandsEnvelope(complete(Times.today)))
        #expect(await repository.task(seriesID)?.isCompleted == false)
        #expect(transport.stages(of: "cmd-1") == [.rejected])
    }

    @Test("While the iPhone cannot tell whether the task repeats, nothing is performed or acked")
    func unknownWhetherRepeating() async {
        let failing = Mutex(true)
        let port = FakePort()
        var wired = port.port
        wired.isRepeating = { _ in
            if failing.withLock({ $0 }) { throw TestFailure.diskFull }
            return true
        }
        let phone = bridge(wired)
        let message = commandsEnvelope(complete(yesterday, isRepeating: nil))
        await phone.receive(message)
        #expect(port.performed.isEmpty)
        #expect(transport.acks().isEmpty)

        // The Watch sends it again.
        failing.withLock { $0 = false }
        await phone.receive(message)
        #expect(
            port.performed == [
                .complete(id: "cmd-1", taskID: seriesID, completedAt: Times.now, occurrence: yesterday)
            ])
        #expect(transport.stages(of: "cmd-1") == [.received])
    }

    @Test("A completion without a date, from an older Watch app, is passed on as before")
    func olderWatch() async {
        let port = FakePort()
        await bridge(port.port).receive(commandsEnvelope(.complete(seriesID, id: "cmd-1", issuedAt: Times.now)))
        #expect(port.performed == [.complete(id: "cmd-1", taskID: seriesID, completedAt: Times.now)])
    }

    @Test("Mark as not done reopens the occurrence shown, not the one completed last")
    func reopen() async {
        let repository = repository(series(on: yesterday))
        await repository.setOccurrenceDates([Times.today, tomorrow], of: seriesID)
        let phone = bridge(fixturePort(repository))
        await phone.receive(commandsEnvelope(complete(yesterday, at: -20)))
        await phone.receive(commandsEnvelope(complete(Times.today, id: "cmd-2", at: -10)))
        await phone.completedTodayChanged(await repository.completedTodaySnapshot())
        #expect(await repository.task(seriesID)?.due == .allDay(tomorrow))

        func reopen(_ day: CalendarDay, id: CommandID) -> WatchEnvelope {
            commandsEnvelope(
                .uncomplete(
                    seriesID, id: id, issuedAt: Times.now, shown: WatchCommand.Shown(due: day, isRepeating: true)))
        }
        await phone.receive(reopen(yesterday, id: "cmd-3"))
        #expect(await repository.task(record(yesterday))?.isCompleted == false)
        #expect(await repository.task(record(Times.today))?.isCompleted == true)
        #expect(transport.stages(of: "cmd-3") == [.received, .synced])

        // No record of that date: another occurrence is not reopened in its place.
        await phone.receive(reopen(tomorrow, id: "cmd-4"))
        #expect(transport.stages(of: "cmd-4") == [.rejected])
        #expect(await repository.task(record(Times.today))?.isCompleted == true)
        #expect(await repository.task(seriesID)?.due == .allDay(tomorrow))
    }
}
