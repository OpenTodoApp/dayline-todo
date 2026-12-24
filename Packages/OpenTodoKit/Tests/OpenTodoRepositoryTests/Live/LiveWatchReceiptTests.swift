import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoWatchBridge
import Synchronization
import Testing
@testable import OpenTodoPersistence
@testable import OpenTodoRepository

@Suite("Durable Watch receipts")
struct LiveWatchReceiptTests {
    private let key = "fixture-account"
    private let task = TaskItem(id: "fixture-task", title: "Synthetic task", createdAt: Fixtures.referenceDate)

    private func repository(_ h: Harness, store: any LocalStore) -> LiveRepository {
        LiveRepository(
            store: store, client: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: .init(autoSync: false), dayChanges: .never)
    }

    private func bridge(_ repository: LiveRepository, _ transport: AckRecorder, storage: InMemoryWatchBridgeStorage)
        -> PhoneWatchBridge
    {
        PhoneWatchBridge(
            transport: transport, storage: storage,
            port: .init(
                perform: { command, shown in
                    try await repository.performFromWatch(command, for: shown)
                    return command.id
                }, commandSyncState: { try await repository.commandSyncStateSnapshot($0) },
                isRepeating: { try await repository.currentTask($0)?.isRecurring ?? false }),
            accountKey: key, calendar: Fixtures.referenceCalendar, timing: .immediate, now: { Fixtures.referenceDate })
    }

    private func complete(_ id: CommandID) throws -> WatchEnvelope {
        try .commands([.complete(task.id, id: id, issuedAt: Fixtures.referenceDate, accountKey: key)])
    }

    /// Completes the occurrence of `day`, as a Watch that names it does, tapped `seconds` before
    /// now. `isRepeating` is `nil` when its snapshot did not say so.
    private func complete(
        _ id: CommandID, showing day: CalendarDay, isRepeating: Bool? = true, tapped seconds: TimeInterval = 0
    ) throws -> WatchEnvelope {
        try .commands([
            .complete(
                task.id, id: id, issuedAt: Fixtures.referenceDate.addingTimeInterval(-seconds), accountKey: key,
                shown: WatchCommand.Shown(due: day, isRepeating: isRepeating))
        ])
    }

    private static let today = CalendarDay(year: 2026, month: 3, day: 11)

    /// A harness whose server holds the task as a weekly series due today, pulled once.
    private func weekly(_ kind: StoreKind, next: [CalendarDay]) async throws -> Harness {
        let h = try await Harness(kind)
        var series = task
        series.due = .allDay(Self.today)
        h.server.seedSeries(series, next: next)
        await h.repository.refresh()
        return h
    }

    /// The occurrence completions sent to the server.
    private func completions(_ h: Harness) -> [String] {
        h.server.requests.filter { $0.hasPrefix("POST") && $0.hasSuffix("/complete") }
    }

    @Test("A redelivered dictation cannot restore a deleted task after ledger loss", arguments: StoreKind.allCases)
    func redeliveryAfterDeletion(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        func dictation(_ id: CommandID) throws -> WatchEnvelope {
            try .commands([
                .createFromDictation(
                    title: task.title, taskID: task.id, id: id, issuedAt: task.createdAt, accountKey: key)
            ])
        }
        let first = AckRecorder()
        await bridge(h.repository, first, storage: InMemoryWatchBridgeStorage()).receive(try dictation("original"))
        #expect(first.stages(of: "original") == [.received])
        await h.repository.flush()
        let saved = try #require(try await h.task(task.id))
        try await h.repository.perform(.delete(saved))
        let deleted = try #require(try await h.task(task.id))
        try #require(deleted.isDeleted)
        let pending = try await h.outbox()

        // A pre-upgrade queue may use a fresh delivery ID when assigned back to this account.
        let second = AckRecorder()
        let restarted = repository(h, store: h.store)
        let phone = bridge(restarted, second, storage: InMemoryWatchBridgeStorage())
        await phone.receive(try dictation("reassigned"))
        #expect(second.stages(of: "reassigned") == [.rejected])
        let retry = AckRecorder()
        let reopened = repository(h, store: h.store)
        await bridge(reopened, retry, storage: InMemoryWatchBridgeStorage()).receive(try dictation("reassigned"))
        #expect(retry.stages(of: "reassigned") == [.rejected])
        #expect(try await reopened.commandSyncStateSnapshot("reassigned") == .rejected(reason: "not_found"))
        #expect(try await h.task(task.id) == deleted)
        #expect(try await h.outbox() == pending)
    }

    @Test("A receipt write failure rolls back the task and its outbox together")
    func receiptRollback() async throws {
        let h = try await Harness()
        let failing = Mutex(true)
        let store = try SQLiteLocalStore.inMemory(faultInjector: { step in
            if step == .watchReceiptWritten, failing.withLock({ $0 }) { throw CocoaError(.fileWriteOutOfSpace) }
        })
        try await store.write { [task] in try $0.upsertTask(task) }
        let repo = repository(h, store: store)
        let transport = AckRecorder()
        let phone = bridge(repo, transport, storage: InMemoryWatchBridgeStorage())
        let message = try complete("rollback")
        await phone.receive(message)
        #expect(transport.stages(of: "rollback").isEmpty)
        #expect(try await store.task(task.id)?.completedAt == nil)
        #expect(try await store.pendingOps(.all, limit: nil).isEmpty)

        failing.withLock { $0 = false }
        await phone.receive(message)
        #expect(transport.stages(of: "rollback") == [.received])
        #expect(try await store.task(task.id)?.completedAt == Fixtures.referenceDate)
    }

    @Test("The database recovers acknowledgement after a restart without the bridge ledger")
    func acknowledgedAfterRestart() async throws {
        let h = try await Harness()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = folder.appendingPathComponent("fixture.sqlite")
        let store = try SQLiteLocalStore(fileURL: database)
        h.server.seed(task)
        let repo = repository(h, store: store)
        await repo.refresh()
        let failingLedger = InMemoryWatchBridgeStorage()
        failingLedger.setSaveFailure(CocoaError(.fileWriteOutOfSpace))
        let first = AckRecorder()
        let command = try complete("restart")
        await bridge(repo, first, storage: failingLedger).receive(command)
        #expect(first.stages(of: "restart").isEmpty)
        await repo.flush()
        #expect(try await store.pendingOps(.all, limit: nil).isEmpty)
        try await store.write { try $0.setSyncMetadata(nil, for: CommandOutcomeLog.key) }
        let opCount = h.server.appliedOpCount

        let reopened = try SQLiteLocalStore(fileURL: database)
        let restarted = repository(h, store: reopened)
        let second = AckRecorder()
        await bridge(restarted, second, storage: InMemoryWatchBridgeStorage()).receive(command)
        #expect(second.stages(of: "restart") == [.received, .synced])
        #expect(try await reopened.pendingOps(.all, limit: nil).isEmpty)
        #expect(h.server.appliedOpCount == opCount)
    }

    @Test(
        "A Watch occurrence with a lost reply is confirmed after restart without another REST write",
        arguments: [false, true])
    func occurrenceAfterRestart(last: Bool) async throws {
        let h = try await Harness(.sqlite)
        let day = CalendarDay(year: 2026, month: 3, day: 11)
        let next = day.adding(days: 7)
        var series = task
        series.due = .allDay(day)
        h.server.seedSeries(series, next: last ? [] : [next])
        await h.repository.refresh()
        h.server.update {
            $0.dropOccurrenceResponses = 1
            $0.offlineAfterLostOccurrence = true
        }
        let first = AckRecorder()
        let command = try complete("occurrence")
        await bridge(h.repository, first, storage: InMemoryWatchBridgeStorage()).receive(command)
        #expect(first.stages(of: "occurrence").isEmpty)
        let requestCount = h.server.requests.filter { $0.hasPrefix("POST") && $0.hasSuffix("/complete") }.count
        #expect(requestCount == 1)

        h.server.update { $0.network = .up }
        let restarted = repository(h, store: h.store)
        let second = AckRecorder()
        await bridge(restarted, second, storage: InMemoryWatchBridgeStorage()).receive(command)
        #expect(second.stages(of: "occurrence") == [.received, .synced])
        #expect(h.server.requests.filter { $0.hasPrefix("POST") && $0.hasSuffix("/complete") }.count == requestCount)
        let saved = try #require(try await h.task(task.id))
        #expect(saved.due?.date == (last ? day : next))
        #expect(saved.isCompleted == last)
    }

    // MARK: - The occurrence the Watch showed (issue #10)

    /// Tapped seconds ago the time of the tap says nothing (the old guard began at a minute).
    @Test(
        "A series another device moved on is not completed for the occurrence shown before",
        arguments: StoreKind.allCases, [5.0, 3_600.0])
    func remoteAdvance(kind: StoreKind, tapped: TimeInterval) async throws {
        let next = Self.today.adding(days: 7)
        let h = try await weekly(kind, next: [next, next.adding(days: 7)])
        h.server.write(task.id, "due", .object(["date": .string(next.description)]), ts: 1_773_223_100_000)
        await h.repository.refresh()
        let before = try #require(try await h.task(task.id))
        try #require(before.due?.date == next)

        for (id, isRepeating) in [(CommandID("said"), true), (CommandID("unsaid"), nil)] as [(CommandID, Bool?)] {
            let command = try complete(id, showing: Self.today, isRepeating: isRepeating, tapped: tapped)
            let first = AckRecorder()
            await bridge(h.repository, first, storage: InMemoryWatchBridgeStorage()).receive(command)
            #expect(first.stages(of: id) == [.rejected])

            // Delivered again to a restarted app that lost the bridge's ledger.
            let second = AckRecorder()
            let restarted = repository(h, store: h.store)
            await bridge(restarted, second, storage: InMemoryWatchBridgeStorage()).receive(command)
            #expect(second.stages(of: id) == [.rejected])
        }
        #expect(completions(h).isEmpty)
        #expect(try await h.task(task.id) == before)
        #expect(try await h.outbox().isEmpty)
    }

    @Test("While this iPhone has not heard that the series moved on, the server refuses", arguments: StoreKind.allCases)
    func remoteAdvanceNotPulled(kind: StoreKind) async throws {
        let next = Self.today.adding(days: 7)
        let h = try await weekly(kind, next: [next, next.adding(days: 7)])
        h.server.write(task.id, "due", .object(["date": .string(next.description)]), ts: 1_773_223_100_000)
        try #require(try await h.task(task.id)?.due?.date == Self.today)

        let transport = AckRecorder()
        let phone = bridge(h.repository, transport, storage: InMemoryWatchBridgeStorage())
        let command = try complete("stale", showing: Self.today)
        await phone.receive(command)
        await phone.receive(command)
        #expect(Set(transport.stages(of: "stale")) == [.rejected])
        #expect(completions(h).allSatisfy { $0.contains("/occurrences/2026-03-11/") }, "never for the next date")
        await h.repository.refresh()
        let series = try #require(try await h.task(task.id))
        #expect(series.due?.date == next)
        #expect(!series.isCompleted)
        #expect(try await h.task(.occurrenceRecord(of: task.id, on: next)) == nil)
    }

    @Test("The occurrence shown is completed once, also when it is delivered again", arguments: StoreKind.allCases)
    func occurrenceShown(kind: StoreKind) async throws {
        let next = Self.today.adding(days: 7)
        let h = try await weekly(kind, next: [next, next.adding(days: 7)])
        let command = try complete("shown", showing: Self.today, tapped: 3_600)
        let first = AckRecorder()
        await bridge(h.repository, first, storage: InMemoryWatchBridgeStorage()).receive(command)
        #expect(first.stages(of: "shown") == [.received, .synced])
        #expect(completions(h) == ["POST /api/v1/tasks/fixture-task/occurrences/2026-03-11/complete"])

        let second = AckRecorder()
        let restarted = repository(h, store: h.store)
        await bridge(restarted, second, storage: InMemoryWatchBridgeStorage()).receive(command)
        #expect(second.stages(of: "shown") == [.received, .synced])
        #expect(completions(h).count == 1)
        #expect(try await h.task(task.id)?.due?.date == next)
    }

    @Test("A series standing on a done date is repaired, but not completed for the date it moves to")
    func repairDrift() async throws {
        let next = Self.today.adding(days: 7)
        let h = try await weekly(.sqlite, next: [next, next.adding(days: 7)])
        // An unsent edit keeps the pull from repairing the series.
        let series = try #require(try await h.task(task.id))
        var noted = series
        noted.notes = "Synthetic note"
        try await h.repository.perform(try #require(Command.update(series, to: noted)))
        let record = TaskID.occurrenceRecord(of: task.id, on: Self.today)
        h.server.seed(
            TaskItem(
                id: record, title: task.title, due: .allDay(Self.today), completedAt: Fixtures.referenceDate,
                createdAt: Fixtures.referenceDate), ts: 5)
        h.server.write(record, "series_id", .string(task.id.rawValue), ts: 5)
        h.server.write(record, "occurrence_date", .string(Self.today.description), ts: 5)
        h.server.update { [task] in $0.refuse = { $0.entityId == task.id.rawValue ? "rate_limited" : nil } }
        await h.repository.refresh()
        h.server.update { $0.refuse = { _ in nil } }
        try #require(try await h.task(task.id)?.due?.date == Self.today)
        #expect(try await h.task(record)?.isCompleted == true)

        let transport = AckRecorder()
        let command = try complete("drift", showing: Self.today)
        await bridge(h.repository, transport, storage: InMemoryWatchBridgeStorage()).receive(command)
        #expect(transport.stages(of: "drift") == [.rejected])
        #expect(completions(h).isEmpty)
        #expect(try await h.task(task.id)?.isCompleted == false)
        #expect(try await h.task(.occurrenceRecord(of: task.id, on: next)) == nil)
    }

    @Test("A lost reply is confirmed after a restart although the series moved on", arguments: StoreKind.allCases)
    func lostReply(kind: StoreKind) async throws {
        let next = Self.today.adding(days: 7)
        let h = try await weekly(kind, next: [next, next.adding(days: 7)])
        h.server.update {
            $0.dropOccurrenceResponses = 1
            $0.offlineAfterLostOccurrence = true
        }
        let command = try complete("lost", showing: Self.today)
        let first = AckRecorder()
        await bridge(h.repository, first, storage: InMemoryWatchBridgeStorage()).receive(command)
        #expect(first.stages(of: "lost").isEmpty)
        #expect(completions(h).count == 1)

        h.server.update { $0.network = .up }
        let restarted = repository(h, store: h.store)
        await restarted.refresh()
        try #require(try await h.task(task.id)?.due?.date == next)
        let second = AckRecorder()
        await bridge(restarted, second, storage: InMemoryWatchBridgeStorage()).receive(command)
        #expect(second.stages(of: "lost") == [.received, .synced])
        #expect(completions(h).count == 1)
        #expect(try await h.task(task.id)?.due?.date == next)
    }

    @Test("A task that does not repeat is completed although its date changed", arguments: StoreKind.allCases)
    func rescheduledTask(kind: StoreKind) async throws {
        var single = task
        single.due = .allDay(Self.today.adding(days: 1))
        let h = try await Harness(kind, tasks: [single])
        let transport = AckRecorder()
        let command = try complete("single", showing: Self.today, isRepeating: nil, tapped: 3_600)
        await bridge(h.repository, transport, storage: InMemoryWatchBridgeStorage()).receive(command)
        #expect(transport.stages(of: "single") == [.received])
        #expect(try await h.task(task.id)?.isCompleted == true)
        let pending = try await h.outbox()
        #expect(pending.map(\.field).sorted() == ["completed_at", "completed_by"])
        #expect(pending.allSatisfy { $0.commandID == "single" && $0.entity == .task(single.id) })
        #expect(completions(h).isEmpty)
    }
}
