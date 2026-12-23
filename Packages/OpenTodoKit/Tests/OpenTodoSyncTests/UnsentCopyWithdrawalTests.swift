#if canImport(CryptoKit)
import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// Issue #81: which attempts to send an op are proven to have ended before anything was posted,
/// and what may be taken back on that proof.
@Suite("Unposted attempts and unsent copies (issue #81)")
struct UnsentCopyWithdrawalTests {
    // MARK: - The proof

    /// Fails every exchange that carries ops the way the script says, then goes to `server`.
    private actor Script: SyncTransport {
        private let server = FakeSyncServer()
        private var failures: [any Error]

        init(_ failures: [any Error]) { self.failures = failures }

        func exchange(_ request: SyncRequest) async throws -> SyncResponse {
            if !request.ops.isEmpty, !failures.isEmpty { throw failures.removeFirst() }
            return try await server.exchange(request)
        }
    }

    /// The stored attempts of every waiting op, and the ones `engine` proves unposted.
    private func counts(_ device: Device, _ engine: SyncEngine) async throws -> (stored: Set<Int>, proven: Bool) {
        let ops = try await device.store.pendingOps(.all, limit: nil)
        try #require(!ops.isEmpty)
        let unposted = await engine.unpostedAttempts
        return (Set(ops.map(\.attempts)), ops.allSatisfy { unposted[$0.id] == $0.attempts })
    }

    @Test(
        "A refusal before the request is posted proves it, and the stored count still rises",
        arguments: [.unresolvedScope, .invalidContent, .valueTooLarge] as [EncryptedExchange.Failure])
    func refusedBeforePosting(failure: EncryptedExchange.Failure) async throws {
        let device = Device("opentodo-apple:device-a")
        try await device.createTask("t", title: "Paint")
        let engine = device.engine(Script([failure, failure]))
        for attempt in 1...2 {
            #expect(await engine.sync().outcome == .transferPaused)
            let (stored, proven) = try await counts(device, engine)
            // The reviews of blocked changes are bound to this count.
            #expect(stored == [attempt])
            #expect(proven)
        }
        // Once everything was sent, no proof is left.
        #expect(await engine.sync().outcome == .completed)
        #expect(await engine.unpostedAttempts.isEmpty)
    }

    @Test("Reading the memberships first proves it too")
    func membershipRefresh() async throws {
        let device = Device("opentodo-apple:device-a")
        try await device.createTask("t", title: "Paint")
        let engine = device.engine(
            Script([SyncPreflightError.refreshMemberships, EncryptedExchange.Failure.unresolvedScope]))
        #expect(await engine.sync().outcome == .transferPaused)
        let (stored, proven) = try await counts(device, engine)
        #expect(stored == [2])
        #expect(proven)
    }

    @Test("An unreadable answer, a lost one and unknown errors prove nothing")
    func maybePosted() async throws {
        struct Unknown: Error {}
        let failures: [any Error] = [
            EncryptedExchange.Failure.invalidResponse, AppError.timeout(), CancellationError(), Unknown(),
        ]
        for failure in failures {
            let device = Device("opentodo-apple:device-a")
            try await device.createTask("t", title: "Paint")
            let engine = device.engine(Script([failure]))
            _ = await engine.sync()
            #expect(await engine.unpostedAttempts.isEmpty)
            let (stored, proven) = try await counts(device, engine)
            #expect(stored == [1])
            #expect(!proven)
        }
    }

    @Test("One attempt that may have been posted is never forgotten", arguments: [false, true])
    func ambiguousAttemptStays(refusedFirst: Bool) async throws {
        let device = Device("opentodo-apple:device-a")
        try await device.createTask("t", title: "Paint")
        let refused = EncryptedExchange.Failure.unresolvedScope
        let ambiguous = EncryptedExchange.Failure.invalidResponse
        let failures = refusedFirst ? [refused, ambiguous, refused] : [ambiguous, refused, refused]
        let engine = device.engine(Script(failures))
        for attempt in 1...3 {
            #expect(await engine.sync().outcome == .transferPaused)
            let (stored, proven) = try await counts(device, engine)
            #expect(stored == [attempt])
            #expect(proven == (refusedFirst && attempt == 1))
        }
    }

    // MARK: - Taking copies back

    private static let account = SharedIntentAccount(
        accountID: "home", server: URL(string: "https://todo.example.test")!, user: "user-1")
    private static let now = Date(timeIntervalSince1970: 1_766_000_000)
    private static let move: CommandID = "move"
    private static let copies = ["root": "root-copy", "child": "child-copy"]

    private static let writes: [FieldWrite] = {
        let created = JSONCoding.milliseconds(now)
        func copy(_ id: String, _ title: String, parent: FieldValue) -> [FieldWrite] {
            [
                FieldWrite(.task, id, "title", .string(title), previous: nil),
                FieldWrite(.task, id, "project_id", .string("s"), previous: nil),
                FieldWrite(.task, id, "parent_id", parent, previous: nil),
                FieldWrite(.task, id, "created_at", .milliseconds(created), previous: nil),
            ]
        }
        return copy("root-copy", "Paint", parent: .null) + copy("child-copy", "Primer", parent: .string("root-copy"))
    }()

    /// The approved copies of a move into the shared project `s`, every op planned once, and a
    /// private edit behind them.
    private func queued() async throws -> any LocalStore {
        let store: any LocalStore = InMemoryLocalStore(deviceID: "opentodo-apple:test-device")
        try await store.write { tx in
            try tx.setSyncMetadata(Data([1]), for: BlockedTextDiscardCheck.encryptionMarkerKey)
            try tx.setSyncMetadata(Data("user-1".utf8), for: StoreScopeEvidence.accountUserIDKey)
            try SyncMetadata(sharedProjects: ["s"]).write(tx)
            let membership = ProjectMembership(projectID: "s", role: .editor, ownerID: "owner-1")
            try tx.setSyncMetadata(JSONCoding.encode([membership]), for: TeamDirectory.key)
            try LocalStructure.apply(Self.writes, commandID: Self.move, now: Self.now, in: tx)
            let ops = try tx.pendingOps(.command(Self.move), limit: nil).map(\.id)
            let consent = DisclosureConsent(
                user: "user-1", projectID: "s", source: ScopeEntity(kind: "task", id: "root"), grantedAt: Self.now)
            try SharedIntentLedger.record(
                ops, in: "s", origin: .disclosedPersonal(consent), account: Self.account, at: Self.now, tx: tx)
            try tx.markOpsSent(ops)
            let title = LocalOp(entity: .task("mine"), field: "title", value: JSONCoding.encode("Call"))
            _ = try tx.enqueue([title], commandID: "private", now: Self.now)
        }
        return store
    }

    private func revoke(_ store: any LocalStore) async throws {
        try await store.write { tx in
            let seen = MembershipObservation(user: "user-1", memberships: [], observedAt: Self.now)
            let result = try SharedIntentLedger.reconcile(account: Self.account, observation: seen, in: tx)
            #expect(result.revoked > 0)
        }
    }

    /// Every op of the move as proven after its one attempt, without those of `sent`.
    private func proof(_ store: any LocalStore, without sent: EntityRef? = nil) async throws -> [OpID: Int] {
        let ops = try await store.pendingOps(.command(Self.move), limit: nil).filter { $0.entity != sent }
        return Dictionary(uniqueKeysWithValues: ops.map { ($0.id, 1) })
    }

    private func withdraw(
        _ store: any LocalStore, _ unposted: [OpID: Int]
    ) async throws -> LocalStructure.CopyWithdrawal {
        try await store.write { tx in
            try LocalStructure.withdrawUnsentCopies(
                Self.move, writes: Self.writes, copies: Self.copies, unposted: unposted, account: Self.account, in: tx)
        }
    }

    /// The server took the root copy.
    private func acknowledgeRoot(_ store: any LocalStore) async throws {
        try await store.write { tx in
            try tx.acknowledgeOps(tx.pendingOps(.entity(.task("root-copy")), limit: nil).map(\.id))
        }
    }

    @Test("All copies go when every attempt is proven unposted")
    func complete() async throws {
        let store = try await queued()
        #expect(try await withdraw(store, proof(store)) == .complete)
        #expect(try await store.pendingOps(.all, limit: nil).map(\.entity) == [.task("mine")])
        #expect(try await store.task("root-copy") == nil)
        #expect(try await store.task("child-copy") == nil)
        let (state, intents) = try await store.read { tx in
            (
                try tx.commandRecord(Self.move).syncState,
                try SharedIntentLedger.intents(for: Self.account, in: tx)
            )
        }
        #expect(state == .cancelled)
        #expect(intents.isEmpty)
    }

    @Test("Nothing goes without a proof for exactly the stored count")
    func unproven() async throws {
        let store = try await queued()
        try await revoke(store)
        let before = try await store.pendingOps(.all, limit: nil)
        let unposted = try await proof(store)
        #expect(try await withdraw(store, [:]) == .kept)
        #expect(try await store.pendingOps(.all, limit: nil) == before)
        // Another run, or another process, planned them again meanwhile.
        try await store.write { tx in try tx.markOpsSent(before.map(\.id)) }
        #expect(try await withdraw(store, unposted) == .kept)
        #expect(try await store.pendingOps(.all, limit: nil).map(\.id) == before.map(\.id))
        #expect(try await store.task("root-copy") != nil)
    }

    @Test("Of a split move only copies that lost their approval go, and the command stays used")
    func remainder() async throws {
        let store = try await queued()
        try await acknowledgeRoot(store)
        let unposted = try await proof(store)
        // The rest can still be sent.
        #expect(try await withdraw(store, unposted) == .kept)
        try await revoke(store)
        #expect(try await withdraw(store, unposted) == .remainder)
        #expect(try await store.pendingOps(.all, limit: nil).map(\.entity) == [.task("mine")])
        #expect(try await store.task("root-copy") != nil)
        #expect(try await store.task("child-copy") == nil)
        let state = try await store.read { tx in try tx.commandRecord(Self.move).syncState }
        #expect(state == .rejected(reason: "forbidden"))
    }

    @Test("A copy that may have been posted keeps its place next to one that never was")
    func ambiguousCopy() async throws {
        let store = try await queued()
        try await revoke(store)
        // The child refers to nothing that goes, but the root is needed by the child.
        #expect(try await withdraw(store, proof(store, without: .task("child-copy"))) == .kept)
        #expect(try await withdraw(store, proof(store, without: .task("root-copy"))) == .remainder)
        let left = try await store.pendingOps(.all, limit: nil).map(\.entity)
        #expect(Set(left) == [.task("root-copy"), .task("mine")])
    }

    /// What the user can add to a copy while the move is on its way.
    enum Addition: CaseIterable { case edit, subtask, reminder }

    @Test("Work the user added to a copy is never dropped", arguments: Addition.allCases, [false, true])
    func keepsAdditions(addition: Addition, isSplit: Bool) async throws {
        let store = try await queued()
        if isSplit { try await acknowledgeRoot(store) }
        try await revoke(store)
        let op =
            switch addition {
            case .edit: LocalOp(entity: .task("child-copy"), field: "title", value: JSONCoding.encode("Two coats"))
            case .subtask: LocalOp(entity: .task("new"), field: "parent_id", value: JSONCoding.encode("child-copy"))
            case .reminder:
                LocalOp(
                    entity: EntityRef(kind: .reminder, id: "r"), field: "task_id",
                    value: JSONCoding.encode("child-copy"))
            }
        try await store.write { tx in _ = try tx.enqueue([op], commandID: "added", now: Self.now) }
        let before = try await store.pendingOps(.all, limit: nil)
        let result = try? await withdraw(store, proof(store))
        // Unsplit, it throws and the transaction is rolled back.
        let expected: LocalStructure.CopyWithdrawal? = isSplit ? .kept : nil
        #expect(result == expected)
        #expect(try await store.pendingOps(.all, limit: nil) == before)
        #expect(try await store.task("child-copy") != nil)
    }
}
#endif
