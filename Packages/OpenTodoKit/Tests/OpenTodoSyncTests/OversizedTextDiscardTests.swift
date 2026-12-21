#if DEBUG && canImport(CryptoKit)
import CryptoKit
import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// The user's explicit discard of one private title or description edit too large to send
/// once sealed, with no later correction (issue #81). Only that op leaves the outbox, the
/// confirmed value comes back, and nothing is sent or acknowledged. Synthetic data only.
@Suite("Discarding one oversized private text edit (issue #81)")
struct OversizedTextDiscardTests {
    private static let server = URL(string: "https://todo.example.test")!
    private let device = "opentodo-apple:test-device"
    private let task: EntityRef = .task("t")
    private let oversized = String(repeating: "a", count: 52_000)
    private let confirmedTitle = "Confirmed title"
    private let confirmedNotes = "Confirmed notes"
    private let edited: Int64 = 1_766_000_000_000

    // MARK: - Fixtures

    /// An encrypted store of `user-1`: a personal project `p`, a shared project `s` and task
    /// `t` confirmed in `project` with a title and notes; its row shows `rowTitle`/`rowNotes`.
    private func makeStore(
        project: String = "p", rowTitle: String? = nil, rowNotes: String? = nil, marked: Bool = true,
        titleRegister: String? = nil, registerTS: Int64 = 1
    ) async throws -> InMemoryLocalStore {
        let store = InMemoryLocalStore(deviceID: device)
        try await store.write { tx in
            try tx.setSyncMetadata(Data("user-1".utf8), for: StoreScopeEvidence.accountUserIDKey)
            if marked { try tx.setSyncMetadata(Data([1]), for: "requires_encrypted_sync") }
            try tx.setSyncCheckpoint(SyncCheckpoint(deviceID: device, cursor: 9, generation: "gen-1"))
            for project in ["p", "s"] {
                try tx.writeFieldRegister(
                    FieldRegister(
                        entity: .project(ProjectID(project)), field: "name", value: JSONCoding.encode(project), ts: 1,
                        device: "d"))
            }
            let registers: [(String, Data)] = [
                ("project_id", JSONCoding.encode(project)),
                ("title", JSONCoding.encode(titleRegister ?? confirmedTitle)),
                ("description", JSONCoding.encode(confirmedNotes)),
                ("created_at", JSONCoding.encode(1_000)),
            ]
            for (field, value) in registers {
                try tx.writeFieldRegister(
                    FieldRegister(entity: task, field: field, value: value, ts: registerTS, device: "d"))
            }
            try SyncMetadata(sharedProjects: ["s"]).write(tx)
            try tx.setSyncMetadata(
                JSONCoding.encode([
                    ProjectMembership(
                        projectID: ProjectID("s"), role: ProjectRole("editor"), ownerID: UserID("owner-1"))
                ]), for: TeamDirectory.key)
            try tx.upsertTask(
                TaskItem(
                    id: TaskID("t"), title: rowTitle ?? oversized, notes: rowNotes ?? confirmedNotes,
                    projectID: ProjectID(project), createdAt: Date(timeIntervalSince1970: 1)))
        }
        return store
    }

    @discardableResult
    private func enqueue(
        _ id: String, entity: EntityRef? = nil, field: String = "title", _ value: JSONValue, ts: Int64? = nil,
        device: String? = nil, command: String = "edit", in store: InMemoryLocalStore
    ) async throws -> OpID {
        let entity = entity ?? task
        let device = device ?? self.device
        let ts = ts ?? edited
        return try await store.write { tx in
            try tx.insertPendingOp(
                PendingOp(
                    id: OpID(id), commandID: CommandID(command), entity: entity, field: field,
                    value: JSONCoding.encode(value), ts: ts, device: device, createdAt: Date().addingTimeInterval(-60))
            ).id
        }
    }

    /// The request for exactly `ids`, marked as sent as planning does.
    private func plan(_ ids: [OpID], in store: InMemoryLocalStore) async throws -> SyncRequest {
        try await store.write { tx in
            try tx.markOpsSent(ids)
            let wanted = Set(ids)
            let pending = try tx.pendingOps(.all, limit: nil).filter { wanted.contains($0.id) }
            let checkpoint = try tx.syncCheckpoint()
            return SyncRequest(
                device: checkpoint.deviceID, cursor: checkpoint.cursor,
                ops: pending.compactMap { OutboxBatchPlanner.wireOp($0, deviceID: checkpoint.deviceID) })
        }
    }

    private func outbox(_ store: InMemoryLocalStore, accountID: String = "home") -> EncryptedOutbox {
        EncryptedOutbox(accountID: accountID, server: Self.server, store: store)
    }

    private func exchange() throws -> EncryptedExchange {
        EncryptedExchange(cipher: try EncryptedContent(key: SymmetricKey(size: .bits256)))
    }

    private func prepare(_ request: SyncRequest, store: InMemoryLocalStore) async throws -> OversizedTextDiscard? {
        try await outbox(store).prepareDiscard(request, user: "user-1", exchange: try exchange())
    }

    private func discard(
        _ ticket: OversizedTextDiscard, store: InMemoryLocalStore, accountID: String = "home", user: String = "user-1",
        isCurrent: @Sendable @escaping () -> Bool = { true }
    ) async throws -> Bool {
        try await outbox(store, accountID: accountID).discard(
            ticket, user: user, exchange: try exchange(), isCurrent: isCurrent)
    }

    private func pending(_ store: InMemoryLocalStore) async -> [PendingOp] {
        await store.pendingOps(.all, limit: nil)
    }

    /// The oversized title, planned alone.
    private func oversizedTitle(_ store: InMemoryLocalStore) async throws -> (OpID, SyncRequest) {
        let op = try await enqueue("big", .string(oversized), in: store)
        return (op, try await plan([op], in: store))
    }

    // MARK: - Positive

    @Test("The oversized title is dropped and the confirmed title shown and searchable again")
    func discardsTitle() async throws {
        let store = try await makeStore()
        let (_, request) = try await oversizedTitle(store)
        let ticket = try #require(try await prepare(request, store: store))
        #expect(ticket.isTitle)
        #expect(ticket.taskID == TaskID("t"))
        #expect(!String(describing: ticket).contains("aaaa"))
        #expect(!String(describing: ticket).contains(confirmedTitle))

        #expect(try await discard(ticket, store: store))
        #expect(await pending(store).isEmpty)
        let row = try #require(await store.task(TaskID("t")))
        #expect(row.title == confirmedTitle)
        #expect(row.notes == confirmedNotes)
        #expect(await store.searchSnapshot("Confirmed").map(\.id) == [TaskID("t")])
        #expect(await store.searchSnapshot("aaaa").isEmpty)
        // Never sent, acknowledged or synced: cursor and registers stay as they were.
        #expect(await store.syncCheckpoint().cursor == 9)
        #expect(await store.fieldRegisters().first { $0.entity == task && $0.field == "title" }?.ts == 1)
        let record = try await store.commandRecord(CommandID("edit"))
        #expect(record.ops.isEmpty)
        #expect(record.outcome == .cancelled)
    }

    @Test("An oversized description is dropped the same way")
    func discardsDescription() async throws {
        let store = try await makeStore(rowTitle: confirmedTitle, rowNotes: oversized)
        let op = try await enqueue("big", field: "description", .string(oversized), in: store)
        let request = try await plan([op], in: store)
        let ticket = try #require(try await prepare(request, store: store))
        #expect(!ticket.isTitle)
        #expect(try await discard(ticket, store: store))
        #expect(await pending(store).isEmpty)
        #expect(await store.task(TaskID("t"))?.notes == confirmedNotes)
    }

    @Test("Discarding the first notes restores an explicit null, not the oversized text")
    func absentNotes() async throws {
        let store = try await makeStore(rowTitle: confirmedTitle, rowNotes: oversized)
        try await store.write { tx in
            try tx.writeFieldRegister(
                FieldRegister(
                    entity: task, field: "description", value: JSONCoding.encode(JSONValue.null), ts: 2, device: "d"))
        }
        let op = try await enqueue("big", field: "description", .string(oversized), in: store)
        let request = try await plan([op], in: store)
        let ticket = try #require(try await prepare(request, store: store))
        #expect(try await discard(ticket, store: store))
        let restored = try #require(await store.task(TaskID("t")))
        #expect(restored.notes == nil)
        #expect(restored.title == confirmedTitle)
    }

    @Test("Other entities' ops in the request and outbox are untouched")
    func othersUntouched() async throws {
        let store = try await makeStore()
        let other: EntityRef = .label("l")
        try await store.write { tx in
            try tx.writeFieldRegister(
                FieldRegister(entity: other, field: "name", value: JSONCoding.encode("Label"), ts: 1, device: "d"))
        }
        let label = try await enqueue(
            "label", entity: other, field: "name", .string("Renamed"), command: "rename",
            in: store)
        let big = try await enqueue("big", .string(oversized), in: store)
        let request = try await plan([label, big], in: store)
        let ticket = try #require(try await prepare(request, store: store))
        #expect(try await discard(ticket, store: store))
        #expect(await pending(store).map(\.id) == [label])
    }

    // MARK: - Ticket and transaction

    @Test("A change of the row after preparing makes the ticket stale")
    func staleRow() async throws {
        let store = try await makeStore()
        let (big, request) = try await oversizedTitle(store)
        let ticket = try #require(try await prepare(request, store: store))
        try await store.write { tx in
            var row = try #require(try tx.task(TaskID("t")))
            row.priority = row.priority == 1 ? 2 : 1
            try tx.upsertTask(row)
        }
        #expect(try await !discard(ticket, store: store))
        #expect(await pending(store).map(\.id) == [big])
    }

    @Test("A newer confirmation after preparing makes the ticket stale")
    func staleConfirmation() async throws {
        let store = try await makeStore()
        let (big, request) = try await oversizedTitle(store)
        let ticket = try #require(try await prepare(request, store: store))
        try await store.write { tx in
            try tx.writeFieldRegister(
                FieldRegister(entity: task, field: "title", value: JSONCoding.encode("Other"), ts: 2, device: "d"))
        }
        #expect(try await !discard(ticket, store: store))
        #expect(await pending(store).map(\.id) == [big])
    }

    @Test("A moved cursor makes the ticket stale")
    func staleCheckpoint() async throws {
        let store = try await makeStore()
        let (big, request) = try await oversizedTitle(store)
        let ticket = try #require(try await prepare(request, store: store))
        try await store.write { tx in
            var checkpoint = try tx.syncCheckpoint()
            checkpoint.cursor = 10
            try tx.setSyncCheckpoint(checkpoint)
        }
        #expect(try await !discard(ticket, store: store))
        #expect(await pending(store).map(\.id) == [big])
    }

    @Test("Another account, server user or recorded user never uses the ticket")
    func otherAccount() async throws {
        let store = try await makeStore()
        let (big, request) = try await oversizedTitle(store)
        let ticket = try #require(try await prepare(request, store: store))
        #expect(try await !discard(ticket, store: store, accountID: "work"))
        #expect(try await !discard(ticket, store: store, user: "user-2"))
        try await store.write { tx in
            try tx.setSyncMetadata(Data("user-2".utf8), for: StoreScopeEvidence.accountUserIDKey)
        }
        #expect(try await !discard(ticket, store: store, user: "user-2"))
        #expect(await pending(store).map(\.id) == [big])
    }

    @Test("A session that is no longer current changes nothing")
    func notCurrent() async throws {
        let store = try await makeStore()
        let (big, request) = try await oversizedTitle(store)
        let ticket = try #require(try await prepare(request, store: store))
        #expect(try await !discard(ticket, store: store, isCurrent: { false }))
        #expect(await pending(store).map(\.id) == [big])
    }

    @Test("A session that stops being current just before the commit rolls everything back")
    func notCurrentAtCommit() async throws {
        let store = try await makeStore()
        let (big, request) = try await oversizedTitle(store)
        let ticket = try #require(try await prepare(request, store: store))
        let calls = Counter()
        #expect(try await !discard(ticket, store: store, isCurrent: { calls.next() == 0 }))
        #expect(calls.value == 2)
        #expect(await pending(store).map(\.id) == [big])
        #expect(await store.task(TaskID("t"))?.title == oversized)
        #expect(try await store.commandRecord(CommandID("edit")).outcome == nil)
    }

    @Test("Cancellation just before the commit rolls everything back")
    func cancelledAtCommit() async throws {
        let store = try await makeStore()
        let (big, request) = try await oversizedTitle(store)
        let ticket = try #require(try await prepare(request, store: store))
        let calls = Counter()
        await #expect(throws: CancellationError.self) {
            _ = try await Task {
                try await discard(ticket, store: store) {
                    if calls.next() == 1 { withUnsafeCurrentTask { $0?.cancel() } }
                    return true
                }
            }.value
        }
        #expect(await pending(store).map(\.id) == [big])
        #expect(await store.task(TaskID("t"))?.title == oversized)
    }

    @Test("A ticket is used once")
    func usedOnce() async throws {
        let store = try await makeStore()
        let (_, request) = try await oversizedTitle(store)
        let ticket = try #require(try await prepare(request, store: store))
        #expect(try await discard(ticket, store: store))
        #expect(try await !discard(ticket, store: store))
    }

    // MARK: - Refused

    @Test("A value the writer can seal is not offered")
    func fits() async throws {
        let store = try await makeStore(rowTitle: "Short")
        let op = try await enqueue("small", .string("Short"), in: store)
        let request = try await plan([op], in: store)
        #expect(try await prepare(request, store: store) == nil)
    }

    @Test("A store without the encryption marker is refused")
    func unmarked() async throws {
        let store = try await makeStore(marked: false)
        let (_, request) = try await oversizedTitle(store)
        #expect(try await prepare(request, store: store) == nil)
    }

    @Test("A task in a shared project is refused")
    func sharedTask() async throws {
        let store = try await makeStore(project: "s")
        let (_, request) = try await oversizedTitle(store)
        #expect(try await prepare(request, store: store) == nil)
    }

    @Test("A queued move into a shared project is refused")
    func movedToShared() async throws {
        let store = try await makeStore()
        let (_, request) = try await oversizedTitle(store)
        try await enqueue("move", field: "project_id", .string("s"), ts: edited + 1, command: "move", in: store)
        #expect(try await prepare(request, store: store) == nil)
    }

    @Test("A creation (no confirmed register, a queued created_at) is refused")
    func creation() async throws {
        let store = InMemoryLocalStore(deviceID: device)
        try await store.write { tx in
            try tx.setSyncMetadata(Data("user-1".utf8), for: StoreScopeEvidence.accountUserIDKey)
            try tx.setSyncMetadata(Data([1]), for: "requires_encrypted_sync")
            try tx.setSyncCheckpoint(SyncCheckpoint(deviceID: device, cursor: 9))
            try SyncMetadata(sharedProjects: []).write(tx)
            try tx.setSyncMetadata(JSONCoding.encode([ProjectMembership]()), for: TeamDirectory.key)
            try tx.upsertTask(TaskItem(id: TaskID("t"), title: oversized, createdAt: Date(timeIntervalSince1970: 1)))
        }
        let created = try await enqueue("created", field: "created_at", .number(Double(edited)), in: store)
        let project = try await enqueue("project", field: "project_id", .null, in: store)
        let big = try await enqueue("big", .string(oversized), in: store)
        let request = try await plan([created, project, big], in: store)
        #expect(try await prepare(request, store: store) == nil)
    }

    @Test("Another queued op of the task is refused")
    func otherTaskOp() async throws {
        let store = try await makeStore()
        let (_, request) = try await oversizedTitle(store)
        try await enqueue("priority", field: "priority", .number(1), ts: edited + 1, command: "other", in: store)
        #expect(try await prepare(request, store: store) == nil)
    }

    @Test("A later correction is refused (retiring handles it)")
    func laterCorrection() async throws {
        let store = try await makeStore()
        let (_, request) = try await oversizedTitle(store)
        try await enqueue("fix", .string("Fixed"), ts: edited + 1, command: "fix", in: store)
        #expect(try await prepare(request, store: store) == nil)
    }

    @Test("Another op of the same command is refused")
    func otherCommandOp() async throws {
        let store = try await makeStore()
        try await store.write { tx in
            try tx.writeFieldRegister(
                FieldRegister(entity: .label("l"), field: "name", value: JSONCoding.encode("L"), ts: 1, device: "d"))
        }
        let (_, request) = try await oversizedTitle(store)
        try await enqueue("label", entity: .label("l"), field: "name", .string("M"), in: store)
        #expect(try await prepare(request, store: store) == nil)
    }

    @Test("An edit from another device is refused")
    func otherDevice() async throws {
        let store = try await makeStore()
        let op = try await enqueue("big", .string(oversized), device: "opentodo-apple:other", in: store)
        let request = try await plan([op], in: store)
        #expect(try await prepare(request, store: store) == nil)
    }

    @Test("A confirmed encrypted placeholder is refused")
    func placeholder() async throws {
        let store = try await makeStore(titleRegister: "enc:v1:opaque")
        let (_, request) = try await oversizedTitle(store)
        #expect(try await prepare(request, store: store) == nil)
    }

    @Test("A confirmation not older than the edit is refused")
    func confirmationNotPrior() async throws {
        let store = try await makeStore(registerTS: edited + 5)
        let (_, request) = try await oversizedTitle(store)
        #expect(try await prepare(request, store: store) == nil)
    }

    @Test("A row that no longer shows the queued value is refused")
    func rowDiffers() async throws {
        let store = try await makeStore(rowTitle: "Something else")
        let (_, request) = try await oversizedTitle(store)
        #expect(try await prepare(request, store: store) == nil)
    }

    @Test("A deleted task is refused")
    func deletedTask() async throws {
        let store = try await makeStore()
        try await store.write { tx in
            var row = try #require(try tx.task(TaskID("t")))
            row.deletedAt = Date(timeIntervalSince1970: 2)
            try tx.upsertTask(row)
        }
        let (_, request) = try await oversizedTitle(store)
        #expect(try await prepare(request, store: store) == nil)
    }

    @Test("Unknown memberships are refused")
    func membershipsUnknown() async throws {
        let store = try await makeStore()
        try await store.write { tx in try tx.setSyncMetadata(nil, for: TeamDirectory.key) }
        let (_, request) = try await oversizedTitle(store)
        #expect(try await prepare(request, store: store) == nil)
    }

    @Test("An edit with a recorded sharing intent is refused")
    func sharingIntent() async throws {
        let store = try await makeStore()
        let big = try await enqueue("big", .string(oversized), in: store)
        let account = SharedIntentAccount(accountID: "home", server: Self.server, user: "user-1")
        try await store.write { tx in
            let previous = try TeamDirectory.read(tx)
            let team = ProjectMembership(
                projectID: ProjectID("p"), role: ProjectRole("editor"), ownerID: UserID("owner-1"))
            try SyncMetadata(sharedProjects: ["s", "p"]).write(tx)
            try tx.setSyncMetadata(JSONCoding.encode(previous + [team]), for: TeamDirectory.key)
            try SharedIntentLedger.record(
                [big], in: "p", origin: .shared, account: account, at: Date().addingTimeInterval(-30), tx: tx)
            try SyncMetadata(sharedProjects: ["s"]).write(tx)
            try tx.setSyncMetadata(JSONCoding.encode(previous), for: TeamDirectory.key)
        }
        let request = try await plan([big], in: store)
        #expect(try await prepare(request, store: store) == nil)
    }

    @Test("An unreadable intent ledger is refused")
    func unreadableLedger() async throws {
        let store = try await makeStore()
        try await store.write { tx in try tx.setSyncMetadata(Data("not json".utf8), for: SharedIntentLedger.key) }
        let (_, request) = try await oversizedTitle(store)
        #expect(try await prepare(request, store: store) == nil)
    }

    @Test("Two oversized edits in one request are ambiguous")
    func twoOversized() async throws {
        let store = try await makeStore(rowNotes: oversized)
        let title = try await enqueue("big.title", .string(oversized), in: store)
        let notes = try await enqueue("big.notes", field: "description", .string(oversized), in: store)
        let request = try await plan([title, notes], in: store)
        #expect(try await prepare(request, store: store) == nil)
    }

    @Test("A request that is not what the outbox holds is refused before anything is offered")
    func obsoleteRequest() async throws {
        let store = try await makeStore()
        let (_, request) = try await oversizedTitle(store)
        var obsolete = request
        obsolete.cursor = 8
        await #expect(throws: EncryptedExchange.Failure.unresolvedScope) {
            _ = try await prepare(obsolete, store: store)
        }
    }
}

/// Counts calls from a `@Sendable` closure.
private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int { lock.withLock { count } }

    /// The number of earlier calls.
    func next() -> Int {
        lock.withLock {
            defer { count += 1 }
            return count
        }
    }
}
#endif
