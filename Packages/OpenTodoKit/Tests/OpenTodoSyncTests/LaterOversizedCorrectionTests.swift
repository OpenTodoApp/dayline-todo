#if canImport(CryptoKit)
import CryptoKit
import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// A private title too large once sealed, corrected by a newer local edit that the planner
/// left for a later batch (issue #81). Only the original may be retired; the correction
/// stays queued, unsent and unacknowledged. Synthetic data only.
@Suite("Retiring oversized private text when the correction waits for a later batch (issue #81)")
struct LaterOversizedCorrectionTests {
    private static let server = URL(string: "https://todo.example.test")!
    private let device = "opentodo-apple:test-device"
    private let task: EntityRef = .task("t")
    private let oversized = String(repeating: "a", count: 52_000)
    private let corrected = "Short private title"

    // MARK: - Fixtures

    /// A personal project `p` and a shared project `s`; task `t` confirmed in `p`, its row
    /// already showing `rowTitle`.
    private func makeStore(rowTitle: String? = nil) async throws -> InMemoryLocalStore {
        let store = InMemoryLocalStore(deviceID: device)
        let title = rowTitle ?? corrected
        try await store.write { tx in
            try tx.setSyncMetadata(Data("user-1".utf8), for: StoreScopeEvidence.accountUserIDKey)
            try tx.setSyncCheckpoint(SyncCheckpoint(deviceID: device, cursor: 9))
            for project in ["p", "s"] {
                try tx.writeFieldRegister(
                    FieldRegister(
                        entity: .project(ProjectID(project)), field: "name", value: JSONCoding.encode(project), ts: 1,
                        device: "d"))
            }
            try tx.writeFieldRegister(
                FieldRegister(entity: task, field: "project_id", value: JSONCoding.encode("p"), ts: 1, device: "d"))
            try SyncMetadata(sharedProjects: ["s"]).write(tx)
            try tx.setSyncMetadata(
                JSONCoding.encode([
                    ProjectMembership(
                        projectID: ProjectID("s"), role: ProjectRole("editor"), ownerID: UserID("owner-1"))
                ]), for: TeamDirectory.key)
            try tx.upsertTask(
                TaskItem(
                    id: TaskID("t"), title: title, projectID: ProjectID("p"), createdAt: Date(timeIntervalSince1970: 1))
            )
        }
        return store
    }

    @discardableResult
    private func enqueue(
        _ id: String, entity: EntityRef? = nil, field: String = "title", _ value: JSONValue, ts: Int64,
        device: String? = nil, command: String = "command", in store: InMemoryLocalStore
    ) async throws -> OpID {
        let entity = entity ?? task
        let device = device ?? self.device
        return try await store.write { tx in
            try tx.insertPendingOp(
                PendingOp(
                    id: OpID(id), commandID: CommandID(command), entity: entity, field: field,
                    value: JSONCoding.encode(value), ts: ts, device: device, createdAt: Date().addingTimeInterval(-60))
            ).id
        }
    }

    /// The request for exactly `ids`, marked as sent as planning does; every other op stays
    /// unplanned and unattempted.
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

    private func retire(
        _ request: SyncRequest, store: InMemoryLocalStore, observation: MembershipObservation? = nil
    ) async throws -> Bool {
        let outbox = EncryptedOutbox(accountID: "home", server: Self.server, store: store)
        let exchange = EncryptedExchange(cipher: try EncryptedContent(key: SymmetricKey(size: .bits256)))
        return try await outbox.retireOversizedText(
            request, user: "user-1", exchange: exchange, observation: observation)
    }

    private func pending(_ store: InMemoryLocalStore) async -> [PendingOp] {
        await store.pendingOps(.all, limit: nil)
    }

    /// The oversized original, planned, and its correction, queued behind it.
    private func originalAndCorrection(
        _ store: InMemoryLocalStore, correction: String? = nil, device: String? = nil
    ) async throws -> (old: OpID, latest: OpID, request: SyncRequest) {
        let old = try await enqueue("old", .string(oversized), ts: 1_766_000_000_000, in: store)
        let latest = try await enqueue(
            "latest", .string(correction ?? corrected), ts: 1_766_000_000_100, device: device, command: "later",
            in: store)
        return (old, latest, try await plan([old], in: store))
    }

    // MARK: - Positive

    @Test("A same-device personal correction outside the batch retires only the original")
    func retiresOriginal() async throws {
        let store = try await makeStore()
        let (old, latest, request) = try await originalAndCorrection(store)
        #expect(try await retire(request, store: store))
        let left = await pending(store)
        #expect(left.map(\.id) == [latest])
        #expect(!left.contains { $0.id == old })
        // Neither sent nor acknowledged: still pending and never attempted.
        #expect(left.first?.status == .pending)
        #expect(left.first?.attempts == 0)
        #expect(await store.syncCheckpoint().cursor == 9)
    }

    @Test("A description correction outside the batch is retired the same way")
    func retiresDescription() async throws {
        let seeded = try await makeStore()
        try await seeded.write { tx in
            var row = try #require(try tx.task(TaskID("t")))
            row.notes = "Fixed notes"
            try tx.upsertTask(row)
        }
        let old = try await enqueue(
            "old", field: "description", .string(oversized), ts: 1_766_000_000_000, in: seeded)
        let latest = try await enqueue(
            "latest", field: "description", .string("Fixed notes"), ts: 1_766_000_000_100, command: "later",
            in: seeded)
        let request = try await plan([old], in: seeded)
        #expect(try await retire(request, store: seeded))
        #expect(await pending(seeded).map(\.id) == [latest])
    }

    // MARK: - Negative

    @Test("A correction still too large once sealed keeps the original queued")
    func correctionStillTooLarge() async throws {
        let big = String(repeating: "b", count: 52_000)
        let store = try await makeStore(rowTitle: big)
        let (old, latest, request) = try await originalAndCorrection(store, correction: big)
        #expect(try await !retire(request, store: store))
        #expect(Set(await pending(store).map(\.id)) == [old, latest])
    }

    @Test("A row that no longer shows the correction keeps the original queued")
    func rowDiffers() async throws {
        let store = try await makeStore(rowTitle: "Something else")
        let (old, latest, request) = try await originalAndCorrection(store)
        #expect(try await !retire(request, store: store))
        #expect(Set(await pending(store).map(\.id)) == [old, latest])
    }

    @Test("A correction from another device is not used")
    func otherDevice() async throws {
        let store = try await makeStore()
        let (old, latest, request) = try await originalAndCorrection(store, device: "opentodo-apple:other")
        #expect(try await !retire(request, store: store))
        #expect(Set(await pending(store).map(\.id)) == [old, latest])
    }

    @Test("A refused correction is not used")
    func refusedCorrection() async throws {
        let store = try await makeStore()
        let (old, latest, request) = try await originalAndCorrection(store)
        try await store.markOpsRejected([OpRejection(opID: latest, reason: "forbidden")])
        #expect(try await !retire(request, store: store))
        #expect(Set(await pending(store).map(\.id)) == [old, latest])
    }

    @Test("A held change of the task refuses the request before anything is retired")
    func heldTask() async throws {
        let store = try await makeStore()
        let held = try await enqueue("held", field: "priority", .number(2), ts: 1_766_000_000_050, in: store)
        try await store.markOpsFailed([held], error: .offline)
        let (old, latest, request) = try await originalAndCorrection(store)
        await #expect(throws: EncryptedExchange.Failure.unresolvedScope) {
            _ = try await retire(request, store: store)
        }
        #expect(Set(await pending(store).map(\.id)) == [held, old, latest])
    }

    @Test("A queued move of the task into a shared project keeps the original queued")
    func movedToShared() async throws {
        let store = try await makeStore()
        let (old, latest, request) = try await originalAndCorrection(store)
        let move = try await enqueue(
            "move", field: "project_id", .string("s"), ts: 1_766_000_000_200, command: "move", in: store)
        #expect(try await !retire(request, store: store))
        #expect(Set(await pending(store).map(\.id)) == [old, latest, move])
    }

    @Test("A correction recorded while shared cannot supersede a private original after revocation")
    func formerlySharedCorrection() async throws {
        let store = try await makeStore()
        let (old, latest, request) = try await originalAndCorrection(store)
        let account = SharedIntentAccount(accountID: "home", server: Self.server, user: "user-1")
        try await store.write { tx in
            let previous = try TeamDirectory.read(tx)
            let team = ProjectMembership(
                projectID: ProjectID("p"), role: ProjectRole("editor"), ownerID: UserID("owner-1"))
            try SyncMetadata(sharedProjects: ["s", "p"]).write(tx)
            try tx.setSyncMetadata(JSONCoding.encode(previous + [team]), for: TeamDirectory.key)
            try SharedIntentLedger.record(
                [latest], in: "p", origin: .shared, account: account, at: Date().addingTimeInterval(-30), tx: tx)
            try SyncMetadata(sharedProjects: ["s"]).write(tx)
            try tx.setSyncMetadata(JSONCoding.encode(previous), for: TeamDirectory.key)
        }
        let outbox = EncryptedOutbox(accountID: "home", server: Self.server, store: store)
        let original = try await outbox.authorizeShared(request, user: account.user, observation: nil)
        try #require(original.isAuthorized)
        #expect(try await !retire(request, store: store))
        #expect(await pending(store).map(\.id) == [old, latest])
    }

    @Test("An intermediate edit that ties with the correction is ambiguous")
    func ambiguousWinner() async throws {
        let store = try await makeStore()
        let old = try await enqueue("old", .string(oversized), ts: 1_766_000_000_000, in: store)
        let tie = try await enqueue("tie", .string("Other title"), ts: 1_766_000_000_100, command: "tie", in: store)
        let latest = try await enqueue(
            "latest", .string(corrected), ts: 1_766_000_000_100, command: "later", in: store)
        let request = try await plan([old], in: store)
        #expect(try await !retire(request, store: store))
        #expect(Set(await pending(store).map(\.id)) == [old, tie, latest])
    }

    @Test("A request that also carries shared content is not replanned around a later correction")
    func mixedSharedRequest() async throws {
        let store = try await makeStore()
        let other: EntityRef = .task("team")
        let edited = Date().addingTimeInterval(-60)
        let shared = [
            try await enqueue(
                "team.created", entity: other, field: "created_at", .number(1_766_000_000_000), ts: 1_766_000_000_000,
                command: "team", in: store),
            try await enqueue(
                "team.project", entity: other, field: "project_id", .string("s"), ts: 1_766_000_000_000,
                command: "team", in: store),
            try await enqueue(
                "team.title", entity: other, field: "title", .string("For the team"), ts: 1_766_000_000_000,
                command: "team", in: store),
        ]
        let account = SharedIntentAccount(accountID: "home", server: Self.server, user: "user-1")
        try await store.write { tx in
            try SharedIntentLedger.record(shared, in: "s", origin: .shared, account: account, at: edited, tx: tx)
        }
        let old = try await enqueue("old", .string(oversized), ts: 1_766_000_000_000, in: store)
        let latest = try await enqueue(
            "latest", .string(corrected), ts: 1_766_000_000_100, command: "later", in: store)
        let request = try await plan(shared + [old], in: store)
        let observation = MembershipObservation(
            user: "user-1",
            memberships: [SyncResponse.Membership(projectId: "s", role: "editor", ownerId: "owner-1")],
            observedAt: Date().addingTimeInterval(-5))
        let outbox = EncryptedOutbox(accountID: "home", server: Self.server, store: store)
        let approval = try await outbox.authorizeShared(request, user: account.user, observation: observation)
        try #require(approval.isAuthorized)
        #expect(try await !retire(request, store: store, observation: observation))
        #expect(Set(await pending(store).map(\.id)) == Set(shared + [old, latest]))
    }
}
#endif
