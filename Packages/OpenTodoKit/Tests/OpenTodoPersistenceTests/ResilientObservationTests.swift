import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
import Synchronization
import Testing
@testable import OpenTodoPersistence

/// A damaged row or a failing database must not blank a list or end its stream.
@Suite("Resilient observations: damaged rows and failing reads")
struct ResilientObservationTests {
    private static let now = Fixtures.referenceDate
    private static let calendar = Fixtures.referenceCalendar

    /// Three open Inbox tasks, "bad" among them.
    private static func makeStore(
        reads: ReadFaults? = nil, retryDelay: @escaping @Sendable (Int) -> Duration = { _ in .milliseconds(5) }
    ) async throws -> (SQLiteLocalStore, DatabaseQueue) {
        let queue = try DatabaseQueue()
        let store = try SQLiteLocalStore(
            writer: queue, faultInjector: nil, readFaultInjector: { try reads?.check() }, retryDelay: retryDelay)
        try await store.write { tx in
            for (position, id) in ["first", "bad", "last"].enumerated() {
                try tx.upsertTask(TaskItem(
                    id: TaskID(id), title: "Synthetic \(id)", createdAt: Self.now, position: Double(position)))
            }
        }
        return (store, queue)
    }

    /// JSON, as the column's trigger needs, but no list of label IDs; and no date either.
    private static func damage(_ queue: DatabaseQueue, column: String, _ id: String = "bad") async throws {
        try await queue.write { db in
            try db.execute(sql: "UPDATE tasks SET \(column) = '[{}]' WHERE id = ?", arguments: [id])
        }
    }

    // MARK: Damaged rows

    @Test("A task with an unreadable value is left out and counted; the others stay listed",
        arguments: ["deadline", "label_ids"])
    func skipsDamagedRow(column: String) async throws {
        let (store, queue) = try await Self.makeStore()
        let inbox = store.observeInbox()
        let health = store.observeDataHealth()
        #expect(await value(from: inbox)?.map(\.id) == ["first", "bad", "last"])
        #expect(await value(from: health) == .healthy)

        try await Self.damage(queue, column: column)
        #expect(await value(from: inbox) { $0.map(\.id) == ["first", "last"] } != nil)
        #expect(await value(from: health) { $0.unreadableTaskCount == 1 } == LocalDataHealth(unreadableTaskCount: 1))

        // The stream goes on, and the row is still stored.
        try await store.write { try $0.upsertTask(TaskItem(id: "new", title: "New", createdAt: Self.now, position: 9)) }
        #expect(await value(from: inbox) { $0.map(\.id) == ["first", "last", "new"] } != nil)
        #expect(try await queue.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM tasks WHERE id = 'bad'") } == 1)

        // Writing the task whole again, as a sync does, brings it back.
        try await store.write { try $0.upsertTask(TaskItem(id: "bad", title: "Good", createdAt: Self.now, position: 1)) }
        #expect(await value(from: inbox) { $0.map(\.id) == ["first", "bad", "last", "new"] } != nil)
        #expect(await value(from: health) { $0 == .healthy } != nil)
    }

    @Test("A damaged task is counted once, however many lists leave it out")
    func countsTasksNotLists() async throws {
        let (store, queue) = try await Self.makeStore()
        try await Self.damage(queue, column: "label_ids")
        let (inbox, rows, search) = (store.observeInbox(), store.observeInboxRows(), store.observeSearch("synthetic"))
        for stream in [inbox, rows, search] {
            #expect(await value(from: stream)?.count == 2)
        }
        #expect(await value(from: store.observeDataHealth()) { $0 != .healthy }?.unreadableTaskCount == 1)
        _ = (inbox, rows, search)
    }

    @Test("What decides a write stays strict: snapshots and transactions throw on a damaged task")
    func strictReads() async throws {
        let (store, queue) = try await Self.makeStore()
        try await Self.damage(queue, column: "label_ids")
        for read in [
            { @Sendable () async throws -> Void in _ = try await store.inboxSnapshot() },
            { @Sendable () async throws -> Void in _ = try await store.visibleTaskSnapshot("bad") },
            { @Sendable () async throws -> Void in _ = try await store.write { try $0.task("bad") } },
        ] {
            let error = await #expect(throws: (any Error).self) { try await read() }
            #expect(error.map(LocalStoreError.isStorageFailure) == true)
        }
    }

    @Test("An unreadable task is not reported as gone")
    func visibleTaskIsNotNil() async throws {
        let (store, queue) = try await Self.makeStore()
        let task = Received(store.observeVisibleTask("bad"))
        #expect(await task.received { $0?.title == "Synthetic bad" })
        try await Self.damage(queue, column: "label_ids")
        #expect(await value(from: store.observeDataHealth()) { $0.unreadableTaskCount == 1 } != nil)
        try await store.write { try $0.upsertTask(TaskItem(id: "bad", title: "Good", createdAt: Self.now)) }
        #expect(await task.received { $0?.title == "Good" })
        #expect(!task.values.contains(nil))
    }

    @Test("The reminders of a damaged task are left out; the others still fire")
    func reminders() async throws {
        let (store, queue) = try await Self.makeStore()
        try await store.write { tx in
            for id in ["first", "bad"] {
                try tx.upsertReminder(Reminder(id: ReminderID(id), taskID: TaskID(id), kind: .absolute, fireAt: Self.now))
            }
        }
        #expect(try await store.reminderSnapshot().tasks.count == 2)
        try await Self.damage(queue, column: "label_ids")
        #expect(try await store.reminderSnapshot().tasks.map(\.id) == ["first"])
        #expect(await value(from: store.observeDataHealth()) { $0.unreadableTaskCount == 1 } != nil)
    }

    // MARK: Failing reads

    @Test("A failing query is run again until it works, and the list then catches up")
    func retries() async throws {
        let faults = ReadFaults()
        let (store, _) = try await Self.makeStore(reads: faults)
        let inbox = Received(store.observeInbox())
        let health = store.observeDataHealth()
        #expect(await inbox.received { $0.count == 3 })

        faults.isFailing = true
        try await store.write { try $0.upsertTask(TaskItem(id: "new", title: "New", createdAt: Self.now, position: 9)) }
        #expect(await value(from: health) { $0.isReadFailing } != nil)
        #expect(inbox.values.map(\.count) == [3], "The last rows stay; nothing is sent")

        faults.isFailing = false
        #expect(await inbox.received { $0.count == 4 })
        #expect(await value(from: health) { $0 == .healthy } != nil)
        #expect(try await store.inboxSnapshot().count == 4, "Nothing was lost meanwhile")
    }

    @Test("Asking for a retry reads at once, without waiting for the pause")
    func manualRetry() async throws {
        let faults = ReadFaults()
        faults.isFailing = true
        // The first retry is quick, so the failure is reported; then it would take an hour.
        let (store, _) = try await Self.makeStore(reads: faults) { $0 == 1 ? .milliseconds(1) : .seconds(3_600) }
        let inbox = Received(store.observeInbox())
        #expect(await value(from: store.observeDataHealth()) { $0.isReadFailing } != nil)
        faults.isFailing = false
        #expect(inbox.values.isEmpty)
        store.retryFailedReads()
        #expect(await inbox.received { $0.count == 3 })
        #expect(await value(from: store.observeDataHealth()) { $0 == .healthy } != nil)
    }

    @Test("One failure that the first retry clears is not reported")
    func singleFailure() async throws {
        let faults = ReadFaults(count: 1)
        let (store, _) = try await Self.makeStore(reads: faults)
        let health = Received(store.observeDataHealth())
        let inbox = store.observeInbox()
        #expect(await value(from: inbox)?.count == 3)
        #expect(await health.received { $0 == .healthy })
        #expect(health.values == [.healthy])
    }

    @Test("A list that is no longer shown no longer counts as failing")
    func dropped() async throws {
        let faults = ReadFaults()
        faults.isFailing = true
        let (store, _) = try await Self.makeStore(reads: faults)
        let health = store.observeDataHealth()
        let reader = Task { for await _ in store.observeInbox() {} }
        #expect(await value(from: health) { $0.isReadFailing } != nil)
        reader.cancel()
        #expect(await value(from: health) { !$0.isReadFailing } != nil)
    }

    @Test("Health observers can leave during publication without blocking the other windows")
    func concurrentHealthCancellation() async {
        let monitor = ReadHealthMonitor()
        let id = UUID()
        monitor.add(id) {}
        var window = monitor.stream().makeAsyncIterator()
        #expect(await window.next() == .healthy)

        for round in 1...64 {
            let (ready, signal) = AsyncStream<Void>.makeStream()
            let transient = monitor.stream()
            let reader = Task {
                for await _ in transient { signal.yield(()) }
            }
            var started = ready.makeAsyncIterator()
            _ = await started.next()
            // The reader has taken its initial value. Race its cancellation against
            // the next delivery and verify that the surviving window stays current.
            await withTaskGroup(of: Void.self) { group in
                group.addTask { reader.cancel() }
                group.addTask { monitor.update(id, unreadable: ["task-\(round)"], isFailing: true) }
            }
            await reader.value
            signal.finish()
            let failed = await window.next()
            #expect(failed?.unreadableTaskCount == 1)
            #expect(failed?.isReadFailing == true)
            monitor.update(id, unreadable: [], isFailing: false)
            #expect(await window.next() == .healthy)
        }
        monitor.remove(id)
    }

    @Test("The pauses grow from half a second to 30 seconds")
    func delays() {
        #expect(
            [1, 2, 3, 6, 7, 8, 1_000].map(SQLiteLocalStore.retryDelay(afterFailures:))
                == [.milliseconds(500), .seconds(1), .seconds(2), .seconds(16), .seconds(30), .seconds(30), .seconds(30)])
    }

    @Test("Only failures of the database count as storage failures")
    func classification() {
        #expect(LocalStoreError.isStorageFailure(DatabaseError(resultCode: .SQLITE_FULL)))
        #expect(LocalStoreError.isStorageFailure(LocalStoreError.corruptValue("x")))
        #expect(!LocalStoreError.isStorageFailure(CancellationError()))
        #expect(!LocalStoreError.isStorageFailure(CommandError.alreadyUndone("c")))
    }
}

/// Makes every observed query fail while on, or the next `count` of them.
final class ReadFaults: Sendable {
    private let state: Mutex<(isFailing: Bool, count: Int)>

    init(count: Int = 0) { state = Mutex((false, count)) }

    var isFailing: Bool {
        get { state.withLock { $0.isFailing } }
        set { state.withLock { $0.isFailing = newValue } }
    }

    func check() throws {
        let fails = state.withLock { state in
            if state.count > 0 {
                state.count -= 1
                return true
            }
            return state.isFailing
        }
        if fails { throw DatabaseError(resultCode: .SQLITE_IOERR) }
    }
}

/// Everything a stream sent so far. (A timeout on the stream itself would end it.)
final class Received<Element: Sendable>: Sendable {
    private let state: Mutex<[Element]>
    private let reader: Mutex<Task<Void, Never>?>

    /// Wait for registration before starting per-update deadlines. Keep the first
    /// value in the history and continue reading the same subscription.
    convenience init(awaitingFirst stream: AsyncStream<Element>) async throws {
        let first = try #require(await stream.first { _ in true })
        self.init(stream, initial: [first])
    }

    convenience init(_ stream: AsyncStream<Element>) {
        self.init(stream, initial: [])
    }

    private init(_ stream: AsyncStream<Element>, initial: [Element]) {
        state = Mutex(initial)
        reader = Mutex(nil)
        let task = Task { [weak self] in
            for await value in stream { self?.state.withLock { $0.append(value) } }
        }
        reader.withLock { $0 = task }
    }

    deinit { reader.withLock { $0?.cancel() } }

    var values: [Element] { state.withLock { $0 } }

    /// `true` once a value that satisfies `predicate` was sent; `false` after `timeout`.
    func received(timeout: Duration = .seconds(5), _ predicate: (Element) -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if values.contains(where: predicate) { return true }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return values.contains(where: predicate)
    }
}
