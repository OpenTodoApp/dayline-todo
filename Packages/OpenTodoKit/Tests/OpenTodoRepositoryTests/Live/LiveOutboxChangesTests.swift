import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
@testable import OpenTodoPersistence
@testable import OpenTodoRepository
import Synchronization
import Testing

/// Issue #61: the notes added to a task, the Trash, a task's origin and the synced
/// preferences take the outbox as a sign to read their own value again. They follow its
/// commits and leave the counts to ``LiveRepository/status()``.
@Suite("LiveRepository: what follows the outbox without counting it", .timeLimit(.minutes(1)))
struct LiveOutboxChangesTests {
    private static let task: TaskID = "task"

    @Test("Nothing but the status counts the outbox, at its start or after a commit")
    func onlyTheStatusCounts() async throws {
        let account = try await Account(pooled: true)
        let repository = account.repository
        let notes = Values(repository.noteAppends(of: Self.task))
        let trash = Values(repository.trash())
        let origin = Values(repository.taskOrigin(Self.task))
        let order = Values(repository.dayOrder())
        let switches = [Values(repository.showsOthersTasks()), Values(repository.keepsOpenSubtasks())]
        #expect(await notes.latest { $0.isEmpty })
        #expect(await trash.latest { $0.isEmpty })
        #expect(await origin.latest { $0 == .absent })
        #expect(await order.latest { $0 == DayOrderSettings.none })
        for value in switches { #expect(await value.latest { !$0 }) }

        for number in 1...3 {
            try await account.queueNote(number)
            #expect(await notes.latest { $0.map(\.text) == ["Note \(number)"] })
        }
        #expect(account.log.counts == 0)

        let status = Values(repository.status())
        #expect(await status.latest { $0.pendingChangeCount == 1 })
        #expect(account.log.counts > 0, "The trace sees the query")
    }

    /// Without automatic sync no activity follows a local change, so only the commit can tell.
    @Test("A commit that leaves the counts equal is read, once", arguments: [false, true])
    func oneReadPerCommit(pooled: Bool) async throws {
        let account = try await Account(pooled: pooled)
        let notes = Values(account.repository.noteAppends(of: Self.task))
        #expect(await notes.latest { $0.isEmpty })
        try await account.queueNote(1)
        #expect(await notes.latest { $0.map(\.text) == ["Note 1"] })
        let counts = try await account.store.outboxSummary()

        for number in 2...4 {
            account.log.reset()
            try await account.queueNote(number)
            #expect(await notes.latest { $0.map(\.text) == ["Note \(number)"] })
            #expect(account.log.reads == 1)
        }
        #expect(try await account.store.outboxSummary() == counts)
    }

    @Test("An attempt to send reads nothing again, its answer does", arguments: [false, true])
    func attempts(pooled: Bool) async throws {
        let account = try await Account(pooled: pooled)
        let notes = Values(account.repository.noteAppends(of: Self.task))
        #expect(await notes.latest { $0.isEmpty })
        try await account.queueNote(1)
        #expect(await notes.latest { $0.first?.isPending == true })
        let ops = try await account.store.pendingOps(.all, limit: nil).map(\.id)

        account.log.reset()
        for _ in 1...3 { try await account.store.markOpsSent(ops) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(account.log.reads == 0)
        try await account.store.acknowledgeOps(ops)
        #expect(await notes.latest { $0.first?.isPending == false })
        #expect(account.log.reads == 1)
    }

    /// A long pull stores one exchange after another before the sync engine's activity changes.
    @Test("What an exchange brought is read when it is stored", arguments: [false, true])
    func storedExchange(pooled: Bool) async throws {
        let account = try await Account(pooled: pooled)
        let notes = Values(account.repository.noteAppends(of: Self.task))
        #expect(await notes.latest { $0.isEmpty })
        let received = ReceivedOp(
            id: "received", entity: .task(Self.task), field: NoteAppend.field("a"), value: Data(#""Pulled""#.utf8),
            ts: 1, device: "other-device")
        try await account.store.applyServerChanges(
            ServerChanges(ops: [received], cursor: 1, syncedAt: Fixtures.referenceDate))
        #expect(await notes.latest { $0 == [NoteAppend(id: "a", text: "Pulled", isPending: false)] })
    }

    @Test("Listeners that leave read nothing more, and one that comes later reads anew", arguments: [false, true])
    func cancellation(pooled: Bool) async throws {
        let account = try await Account(pooled: pooled)
        let listeners = (0..<5).map { _ in Values(account.repository.noteAppends(of: Self.task)) }
        try await account.queueNote(1)
        for listener in listeners { #expect(await listener.latest { $0.map(\.text) == ["Note 1"] }) }
        for listener in listeners { await listener.cancel() }
        for _ in 0..<20 {
            await Values(account.repository.noteAppends(of: Self.task)).cancel()
            // Dropped without being read.
            _ = account.repository.noteAppends(of: Self.task)
        }

        let number = try #require(try await account.notesUntilUnread(from: 2), "A read outlived its listener")
        #expect(listeners.allSatisfy { $0.last?.map(\.text) == ["Note 1"] })
        let late = Values(account.repository.noteAppends(of: Self.task))
        #expect(await late.latest { $0.map(\.text) == ["Note \(number)"] })
    }

    @Test("A read that fails, the first one too, is tried again without a new change")
    func failedReads() async throws {
        let account = try await Account(pooled: false)
        try await account.queueNote(1)
        try await account.hideRegisters()
        let notes = Values(account.repository.noteAppends(of: Self.task))
        #expect(await notes.latest { $0.isEmpty }, "Nothing was read yet")
        try await account.showRegisters()
        #expect(await notes.latest { $0.map(\.text) == ["Note 1"] })

        // The commit that brings the second note is one that cannot be read.
        try await account.hideRegisters(changingNoteTo: "Note 2")
        try await Task.sleep(for: .milliseconds(100))
        #expect(notes.last?.map(\.text) == ["Note 1"], "The last value stays")
        try await account.showRegisters()
        #expect(await notes.latest { $0.map(\.text) == ["Note 2"] })
    }

    @Test("The Trash follows a commit that leaves the counts equal", arguments: StoreKind.allCases)
    func trash(kind: StoreKind) async throws {
        let now = Fixtures.referenceDate
        func task(_ id: TaskID, isDeleted: Bool) -> TaskItem {
            TaskItem(id: id, title: "Synthetic", deletedAt: isDeleted ? now : nil, createdAt: now)
        }
        func deletion(of id: TaskID) -> LocalOp {
            LocalOp(entity: .task(id), field: "deleted_at", value: Data("1".utf8))
        }
        let h = try await Harness(kind, tasks: [task("first", isDeleted: false), task("second", isDeleted: false)])
        let trash = Values(h.repository.trash())
        #expect(await trash.latest { $0.isEmpty })
        try await h.store.applyLocalChange(
            LocalChange(
                commandID: "delete-first", tasks: [task("first", isDeleted: true)], ops: [deletion(of: "first")],
                now: now))
        #expect(await trash.latest { $0.map(\.id) == [.task("first")] })
        let counts = try await h.store.outboxSummary()

        // Takes back the first deletion and makes the other, in one commit.
        try await h.store.applyLocalChange(
            LocalChange(
                commandID: "delete-second", tasks: [task("first", isDeleted: false), task("second", isDeleted: true)],
                ops: [deletion(of: "second")], cancelling: "delete-first", now: now))
        #expect(await trash.latest { $0.map(\.id) == [.task("second")] })
        #expect(try await h.store.outboxSummary() == counts)
    }

    @Test("Once the database is closed a listener keeps its value and its stream")
    func closing() async throws {
        let account = try await Account(pooled: true)
        let notes = Values(account.repository.noteAppends(of: Self.task))
        #expect(await notes.latest { $0.isEmpty })
        try await account.queueNote(1)
        #expect(await notes.latest { $0.map(\.text) == ["Note 1"] })
        try await account.repository.closeForUpgrade()

        account.log.reset()
        await #expect(throws: (any Error).self) { try await account.queueNote(2) }
        account.repository.retryLocalReads()
        try await Task.sleep(for: .milliseconds(100))
        #expect(account.log.reads == 0)
        #expect(notes.last?.map(\.text) == ["Note 1"])
        #expect(!notes.hasEnded)
    }
}

/// A repository on SQLite, with a trace of what its connections read.
private struct Account {
    let store: SQLiteLocalStore
    let repository: LiveRepository
    let log: Log
    private let writer: any DatabaseWriter
    private let harness: Harness

    /// - Parameter pooled: A `DatabasePool` on a file, as for an ordinary account, or a
    ///   `DatabaseQueue`, as for an encrypted one.
    init(pooled: Bool) async throws {
        let log = Log()
        self.log = log
        var configuration = SQLiteLocalStore.configuration()
        configuration.prepareDatabase { db in
            db.trace { event in
                if case let .statement(statement) = event { log.record(statement.sql) }
            }
        }
        if pooled {
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("opentodo-outbox-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            writer = try DatabasePool(
                path: folder.appendingPathComponent("store.sqlite").path, configuration: configuration)
        } else {
            writer = try DatabaseQueue(configuration: configuration)
        }
        store = try SQLiteLocalStore(writer: writer, faultInjector: nil)
        harness = try await Harness()
        repository = harness.repository(store: store)
    }

    /// Adds "Note `number`" to the task's note, in place of the one before it, which was not
    /// sent: from the second on the outbox counts stay equal.
    func queueNote(_ number: Int) async throws {
        let op = LocalOp(
            entity: .task("task"), field: NoteAppend.field("a"), value: Data("\"Note \(number)\"".utf8))
        try await store.applyLocalChange(
            LocalChange(
                commandID: CommandID("note-\(number)"), ops: [op],
                cancelling: number > 1 ? CommandID("note-\(number - 1)") : nil, now: Fixtures.referenceDate))
    }

    /// Queues notes until five commits in a row are not read: a listener's reader ends in
    /// another task, which may still be waiting to run.
    /// - Returns: the number of the last note; `nil` when they were still read after ten seconds.
    func notesUntilUnread(from first: Int) async throws -> Int? {
        let deadline = ContinuousClock.now + .seconds(10)
        var number = first
        var quiet = 0
        while ContinuousClock.now < deadline {
            log.reset()
            try await queueNote(number)
            try await Task.sleep(for: .milliseconds(10))
            quiet = log.reads == 0 ? quiet + 1 : 0
            if quiet == 5 { return number }
            number += 1
        }
        return nil
    }

    /// Makes every read of the notes fail, and changes the queued note in the same commit.
    func hideRegisters(changingNoteTo text: String? = nil) async throws {
        try await writer.write { db in
            try db.execute(sql: "ALTER TABLE field_registers RENAME TO field_registers_away")
            guard let text else { return }
            try db.execute(sql: "UPDATE pending_ops SET value = ?", arguments: [Data("\"\(text)\"".utf8)])
        }
    }

    /// Changes no op, so only a retry can read the notes after it.
    func showRegisters() async throws {
        try await writer.write { db in
            try db.execute(sql: "ALTER TABLE field_registers_away RENAME TO field_registers")
        }
    }
}

private final class Log: Sendable {
    private let runs = Mutex((counts: 0, reads: 0))

    /// How often the outbox was counted.
    var counts: Int { runs.withLock { $0.counts } }
    /// How often the notes added to a task were read (`LocalStructure.noteAppends(of:in:)`);
    /// queueing a note reads no register of the task.
    var reads: Int { runs.withLock { $0.reads } }

    func record(_ sql: String) {
        if sql == SQLiteQueries.outboxCounts { runs.withLock { $0.counts += 1 } }
        if sql == "SELECT * FROM field_registers WHERE entity = ? AND entity_id = ? ORDER BY field" {
            runs.withLock { $0.reads += 1 }
        }
    }

    func reset() { runs.withLock { $0 = (0, 0) } }
}

/// Collects one listener's values until it is cancelled or dropped.
private final class Values<Element: Sendable>: Sendable {
    private let received = Mutex<(last: Element?, hasEnded: Bool)>((nil, false))
    private let reader = Mutex<Task<Void, Never>?>(nil)

    init(_ stream: AsyncStream<Element>) {
        let task = Task { [weak self] in
            for await value in stream { self?.received.withLock { $0.last = value } }
            self?.received.withLock { $0.hasEnded = true }
        }
        reader.withLock { $0 = task }
    }

    deinit { reader.withLock { $0?.cancel() } }

    var last: Element? { received.withLock { $0.last } }
    var hasEnded: Bool { received.withLock { $0.hasEnded } }

    /// Returns once the listener's loop has ended.
    func cancel() async {
        let task = reader.withLock { $0 }
        task?.cancel()
        await task?.value
    }

    /// `true` once the latest value satisfies `predicate`; `false` after ten seconds.
    func latest(_ predicate: (Element) -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if let last, predicate(last) { return true }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return false
    }
}
