#if canImport(CryptoKit)
import Foundation
import GRDB
import OpenTodoAPI
import OpenTodoModel
import Synchronization
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// The work the scope and sharing checks do per exchange, and that doing it once changes no
/// answer (issue #81). All data is synthetic and deterministic.
///
/// Opt-in timing: `DAYLINE_SCOPE_TIMING=1 swift test --filter EncryptedOutboxWorkTests`.
@Suite("Work of the encrypted outbox checks (issue #81)")
struct EncryptedOutboxWorkTests {
    private static let server = URL(string: "https://todo.example.test")!
    private let account = SharedIntentAccount(accountID: "home", server: server, user: "user-1")
    private let device = "opentodo-apple:test-device"
    private let edited = Date(timeIntervalSince1970: 1_766_000_000)
    private var observedAt: Date { edited.addingTimeInterval(10) }
    private var now: Date { edited.addingTimeInterval(20) }

    // MARK: - Fixtures

    private func op(
        _ entity: EntityRef, _ field: String, _ value: Data, id: String? = nil, command: String = "command",
        status: PendingOpStatus = .pending
    ) -> PendingOp {
        PendingOp(
            id: OpID(id ?? "\(entity.kind.rawValue).\(entity.id).\(field)"), commandID: CommandID(command),
            entity: entity, field: field, value: value, ts: 1_766_000_000_000, device: device, status: status,
            createdAt: edited)
    }

    private func json(_ value: JSONValue) -> Data { JSONCoding.encode(value) }

    /// Seven ops per block: a new Inbox task, a new task of the shared project `s` and a new
    /// title of the task `old<block>`, which the server confirmed in the personal project `p`.
    private func queue(blocks: Int) -> [PendingOp] {
        (0..<blocks).flatMap { block -> [PendingOp] in
            let inbox = EntityRef.task(TaskID("inbox\(block)"))
            let team = EntityRef.task(TaskID("team\(block)"))
            let created = json(.number(1_766_000_000_000))
            return [
                op(inbox, "created_at", created, command: "a\(block)"),
                op(inbox, "project_id", json(.null), command: "a\(block)"),
                op(inbox, "title", json(.string("Mine \(block)")), command: "a\(block)"),
                op(team, "created_at", created, command: "b\(block)"),
                op(team, "project_id", json(.string("s")), command: "b\(block)"),
                op(team, "title", json(.string("Team \(block)")), command: "b\(block)"),
                op(.task(TaskID("old\(block)")), "title", json(.string("Old \(block)")), command: "c\(block)"),
            ]
        }
    }

    /// Fills `store`: `user-1`, the personal project `p`, the shared project `s` (editor, owned
    /// by `owner-1`), the confirmed tasks of ``queue(blocks:)``, `ops`, and an intent for every
    /// op of a `team` task.
    private func seed(_ store: some LocalStore, blocks: Int, ops: [PendingOp]) async throws {
        let account = account
        let device = device
        let edited = edited
        let shared = ops.filter { $0.entity.id.hasPrefix("team") }.map(\.id)
        try await store.write { tx in
            try tx.setSyncMetadata(Data("user-1".utf8), for: StoreScopeEvidence.accountUserIDKey)
            try tx.setSyncCheckpoint(SyncCheckpoint(deviceID: device, cursor: 9))
            try SyncMetadata(sharedProjects: ["s"]).write(tx)
            try tx.setSyncMetadata(
                JSONCoding.encode([
                    ProjectMembership(projectID: "s", role: ProjectRole("editor"), ownerID: UserID("owner-1"))
                ]), for: TeamDirectory.key)
            var registers: [(EntityRef, String, String)] = [
                (.project("p"), "name", "Home"), (.project("s"), "name", "Team"),
            ]
            for block in 0..<blocks {
                let old = EntityRef.task(TaskID("old\(block)"))
                registers.append((old, "project_id", "p"))
                registers.append((old, "title", "Before"))
            }
            for (entity, field, value) in registers {
                try tx.writeFieldRegister(
                    FieldRegister(entity: entity, field: field, value: JSONCoding.encode(value), ts: 1, device: "d"))
            }
            for op in ops { _ = try tx.insertPendingOp(op) }
            try SharedIntentLedger.record(shared, in: "s", origin: .shared, account: account, at: edited, tx: tx)
        }
    }

    /// The request for the first `count` queued ops (all when `nil`), each marked as sent.
    private func plan(_ store: some LocalStore, first count: Int? = nil) async throws -> SyncRequest {
        try await store.write { tx in
            let pending = try tx.pendingOps(.all, limit: count)
            try tx.markOpsSent(pending.map(\.id))
            let checkpoint = try tx.syncCheckpoint()
            return SyncRequest(
                device: checkpoint.deviceID, cursor: checkpoint.cursor,
                ops: pending.compactMap { OutboxBatchPlanner.wireOp($0, deviceID: checkpoint.deviceID) })
        }
    }

    private func observation(role: String = "editor") -> MembershipObservation {
        MembershipObservation(
            user: "user-1", memberships: [SyncResponse.Membership(projectId: "s", role: role, ownerId: "owner-1")],
            observedAt: observedAt)
    }

    private func authorize(_ request: SyncRequest, store: some LocalStore) async throws -> SharedScopeAuthorization {
        let outbox = EncryptedOutbox(accountID: "home", server: Self.server, store: store)
        return try await outbox.authorizeShared(request, user: "user-1", observation: observation(), now: now)
    }

    private func reconcile(_ store: some LocalStore, role: String = "editor") async throws
        -> SharedIntentLedger.Reconciliation
    {
        let account = account
        let seen = observation(role: role)
        return try await store.write { tx in
            try SharedIntentLedger.reconcile(account: account, observation: seen, in: tx)
        }
    }

    private func ledger(_ store: some LocalStore) async throws -> Data? {
        try await store.read { tx in try tx.syncMetadata(SharedIntentLedger.key) }
    }

    /// The evidence of a store with proof and every relationship read one by one, through the
    /// protocol's own `confirmedLinks(of:)`: the reference for ``StoreScopeEvidence``.
    private struct SeparateReads: ScopeEvidence {
        let store: StoreScopeEvidence

        func storeAccountUserID() throws -> String? { try store.storeAccountUserID() }
        func sharedProjectIDs() throws -> Set<String>? { try store.sharedProjectIDs() }
        func confirmedValue(of entity: ScopeEntity, field: String) throws -> JSONValue? {
            try store.confirmedValue(of: entity, field: field)
        }
        func isConfirmed(_ entity: ScopeEntity) throws -> Bool { try store.isConfirmed(entity) }
        func queuedValues(of entity: ScopeEntity, field: String) throws -> [JSONValue] {
            try store.queuedValues(of: entity, field: field)
        }
    }

    // MARK: - Confirmed registers

    @Test("Authorizing a batch queries the registers of each entity it leads to exactly once")
    func registersReadOnce() async throws {
        let statements = Mutex<[String]>([])
        var configuration = Configuration()
        configuration.prepareDatabase { db in
            db.trace { event in
                guard case .statement(let statement) = event else { return }
                let sql = statement.sql
                if sql.contains("field_registers") { statements.withLock { $0.append(sql) } }
            }
        }
        let store = try SQLiteLocalStore(writer: DatabaseQueue(configuration: configuration), faultInjector: nil)
        try await seed(store, blocks: 30, ops: queue(blocks: 30))
        let request = try await plan(store)
        #expect(request.ops.count == 210)

        statements.withLock { $0.removeAll() }
        #expect(try await authorize(request, store: store).isAuthorized)
        var queries = statements.withLock { $0 }
        // Three tasks per block and the projects `p` and `s`, whatever number of ops each has.
        #expect(queries.count == 30 * 3 + 2)

        // Nothing is kept for the next attempt: it reads everything again.
        statements.withLock { $0.removeAll() }
        #expect(try await authorize(request, store: store).isAuthorized)
        queries = statements.withLock { $0 }
        #expect(queries.count == 30 * 3 + 2)
    }

    @Test("A register changed between two attempts is seen by the second one")
    func registerChangedBetweenAttempts() async throws {
        let store = try SQLiteLocalStore.inMemory()
        try await seed(store, blocks: 3, ops: queue(blocks: 3))
        let request = try await plan(store)
        #expect(try await authorize(request, store: store).isAuthorized)

        // The web moved `old1` into the shared project meanwhile.
        try await store.write { tx in
            try tx.writeFieldRegister(
                FieldRegister(
                    entity: .task("old1"), field: "project_id", value: JSONCoding.encode("s"), ts: 2, device: "web"))
        }
        let authorization = try await authorize(request, store: store)
        #expect(authorization.refusals == ["task.old1.title": .intentMissing])
        #expect(request.ops.allSatisfy { authorization.exchangeScope(for: $0) == .unresolved })
    }

    @Test("Malformed, missing and conflicting confirmed relationships block for the same reasons")
    func untrustedRegisters() async throws {
        typealias Case = (id: String, registers: [String: Data], queued: Data?, expected: ScopeResolution.Decision)
        let personal = json(.string("p"))
        let shared = json(.string("s"))
        let garbage = Data("not json".utf8)
        let malformed = ScopeResolution.Decision.blocked(.malformedRelationship)
        let missing = ScopeResolution.Decision.blocked(.missingRelationship)
        let unproven = ScopeResolution.Decision.blocked(.ownershipNotProven)
        let cases: [Case] = [
            ("fine", ["project_id": personal], nil, .personal),
            ("inbox", ["project_id": json(.null)], nil, .personal),
            ("team", ["project_id": shared], nil, .shared),
            ("raw", ["project_id": garbage], nil, malformed),
            ("number", ["project_id": json(.number(5))], nil, malformed),
            ("blank", ["project_id": json(.string(""))], nil, malformed),
            ("space", ["project_id": json(.string("p s"))], nil, malformed),
            ("parent", ["project_id": personal, "parent_id": garbage], nil, malformed),
            ("titled", ["title": json(.string("x"))], nil, missing),
            // A relationship only a comment has places no task.
            ("foreign", ["task_id": json(.string("fine"))], nil, missing),
            ("ghost", ["project_id": json(.string("nowhere"))], nil, unproven),
            ("unknown", [:], nil, unproven),
            ("moved", ["project_id": personal], shared, .blocked(.crossesScopes)),
            ("garbled", ["project_id": personal], garbage, malformed),
        ]
        let store = InMemoryLocalStore(deviceID: device)
        let queued = cases.compactMap { item in
            item.queued.map { op(.task(TaskID(item.id)), "project_id", $0, id: "queued.\(item.id)") }
        }
        try await seed(store, blocks: 0, ops: [])
        try await store.write { tx in
            for item in cases {
                for (field, value) in item.registers {
                    try tx.writeFieldRegister(
                        FieldRegister(
                            entity: .task(TaskID(item.id)), field: field, value: value, ts: 1, device: "d"))
                }
            }
            for op in queued { _ = try tx.insertPendingOp(op) }
        }
        let ops = cases.map { item in
            SyncOp(
                id: item.id, entity: "task", entityId: item.id, field: "title", value: .string("x"), ts: 2,
                device: device)
        }
        let resolution = try await EncryptedScopeResolver.resolve(ops, owner: "user-1", in: store)
        for (op, item) in zip(ops, cases) {
            #expect(resolution.decision(for: op) == item.expected, "\(item.id)")
        }
    }

    @Test("Reading an entity's registers at once decides like reading each one, on arbitrary evidence")
    func registersEquivalence() async throws {
        var seen: Set<ScopeResolution.BlockReason> = []
        for seed in UInt64(0)..<300 {
            var random = SeededRandom(seed: seed)
            let evidence = arbitraryEvidence(&random)
            let store = InMemoryLocalStore(deviceID: device)
            try await self.seed(store, blocks: 0, ops: [])
            try await store.write { tx in
                for register in evidence.registers { try tx.writeFieldRegister(register) }
                for op in evidence.queued { _ = try tx.insertPendingOp(op) }
            }
            let blocked = try await store.read { tx in
                let stored = try StoreScopeEvidence(tx)
                let once = try EncryptedScopeResolver.resolve(evidence.request, owner: "user-1", evidence: stored)
                let separate = try EncryptedScopeResolver.resolve(
                    evidence.request, owner: "user-1", evidence: SeparateReads(store: stored))
                #expect(once == separate, "seed \(seed)")
                return once.blocked
            }
            seen.formUnion(blocked)
        }
        // The seeds do reach the doubtful cases.
        #expect(
            seen.isSuperset(of: [
                .malformedRelationship, .missingRelationship, .ownershipNotProven, .crossesScopes, .duplicateOpID,
            ]))
    }

    private struct ArbitraryEvidence: Sendable {
        var registers: [FieldRegister] = []
        var queued: [PendingOp] = []
        var request: [SyncOp] = []
    }

    /// Tasks, projects, a section and a comment with random, partly malformed relationships to
    /// each other, confirmed, queued and sent; some requests hold an op ID twice.
    private func arbitraryEvidence(_ random: inout SeededRandom) -> ArbitraryEvidence {
        var entities: [EntityRef] = [.section(SectionID("part")), .comment(CommentID("note"))]
        for index in 0..<6 { entities.append(.task(TaskID("t\(index)"))) }
        for index in 0..<3 { entities.append(.project(ProjectID("q\(index)"))) }
        let targets = ["p", "p", "s", "s", "q0", "q1", "q2", "t0", "t1", "t2", "t3", "nowhere", "has space"]
        var values = targets.map { json(.string($0)) }
        values += [json(.null), json(.null), json(.number(5)), Data("not json".utf8)]
        let fields = ["project_id", "parent_id", "task_id", "title", "created_at"]
        func value(of field: String) -> Data {
            switch field {
            case "title": json(.string("x"))
            case "created_at": json(Int.random(in: 0..<5, using: &random) == 0 ? .null : .number(1_766_000_000_000))
            default: values.randomElement(using: &random)!
            }
        }
        var result = ArbitraryEvidence()
        for entity in entities {
            for field in fields where Int.random(in: 0..<3, using: &random) == 0 {
                result.registers.append(
                    FieldRegister(entity: entity, field: field, value: value(of: field), ts: 1, device: "d"))
            }
            for field in fields where Int.random(in: 0..<4, using: &random) == 0 {
                let queued = op(entity, field, value(of: field))
                result.queued.append(queued)
                if Bool.random(using: &random), let wire = OutboxBatchPlanner.wireOp(queued, deviceID: device) {
                    result.request.append(wire)
                }
            }
            result.request.append(
                SyncOp(
                    id: "sent.\(entity.id)", entity: entity.kind.rawValue, entityId: entity.id, field: "position",
                    value: .number(1), ts: 2, device: device))
        }
        if Int.random(in: 0..<6, using: &random) == 0, var copy = result.request.last {
            copy.entityId = "t0"
            copy.entity = "task"
            result.request.append(copy)
        }
        return result
    }

    // MARK: - The batch and the ops behind it

    @Test("A failed op at the end of a large outbox still holds its entity's batch at the front")
    func heldBehindBatch() async throws {
        let store = InMemoryLocalStore(deviceID: device)
        let late = op(
            .task("inbox0"), "priority", json(.number(2)), command: "late", status: .failed(.offline))
        try await seed(store, blocks: 60, ops: queue(blocks: 60) + [late])
        let request = try await plan(store, first: 14)
        await #expect(throws: EncryptedExchange.Failure.unresolvedScope) {
            try await authorize(request, store: store)
        }
        // Without it the same batch goes.
        try await store.write { tx in try tx.removePendingOps([late.id]) }
        #expect(try await authorize(request, store: store).isAuthorized)
    }

    @Test("Each planned op must be the queued one, wherever it is in the batch", arguments: [0, 7, 13])
    func plannedOpMustBeQueued(index: Int) async throws {
        let store = InMemoryLocalStore(deviceID: device)
        try await seed(store, blocks: 60, ops: queue(blocks: 60))
        let request = try await plan(store, first: 14)
        #expect(try await authorize(request, store: store).isAuthorized)

        var changed = request
        changed.ops[index].value = .string("something else")
        await #expect(throws: EncryptedExchange.Failure.unresolvedScope) {
            try await authorize(changed, store: store)
        }
        var foreign = request
        foreign.ops[index].id = "never-queued"
        await #expect(throws: EncryptedExchange.Failure.unresolvedScope) {
            try await authorize(foreign, store: store)
        }
        let gone = OpID(request.ops[index].id)
        try await store.write { tx in try tx.removePendingOps([gone]) }
        await #expect(throws: EncryptedExchange.Failure.unresolvedScope) {
            try await authorize(request, store: store)
        }
    }

    // MARK: - IDs queued twice

    /// Both stores refuse a second row with one ID, so the outbox is handed over directly.
    @Test("A shared op whose ID is queued twice is refused, however far behind the second row is")
    func duplicatedRow() async throws {
        let store = InMemoryLocalStore(deviceID: device)
        try await seed(store, blocks: 60, ops: queue(blocks: 60))
        let request = try await plan(store, first: 14)
        let account = account
        let seen = observation()
        let now = now
        let refusals = try await store.read { tx in
            var pending = try tx.pendingOps(.all, limit: nil)
            // A copy of a shared op, one of a personal op, and one of an op outside the request.
            for id in ["task.team0.title", "task.inbox0.title", "task.team50.title"] {
                let copy = try #require(pending.first { $0.id.rawValue == id })
                pending.append(copy)
            }
            let resolution = try EncryptedScopeResolver.resolve(
                request.ops, owner: "user-1", evidence: StoreScopeEvidence(tx, pending: pending))
            return try SharedIntentLedger.authorize(
                request.ops, resolution: resolution, pending: pending, account: account, observation: seen, now: now,
                in: tx
            ).refusals
        }
        #expect(refusals == ["task.team0.title": .intentMismatch])
    }

    @Test("An ID queued twice or more names no op; IDs nobody asked for are left out")
    func uniquelyQueued() {
        let ops = queue(blocks: 3)
        let twice = ops[1]
        let often = ops[4]
        let unasked = ops[6]
        let pending = ops + [twice, often, unasked, often]
        let needed = Set([ops[0], twice, often, ops[20]].map(\.id.rawValue) + ["never-queued"])
        let queued = SharedIntentLedger.uniquelyQueued(pending) { needed.contains($0) }
        #expect(queued == [ops[0].id.rawValue: ops[0], ops[20].id.rawValue: ops[20]])
    }

    // MARK: - Reconciling

    @Test("Reconciling among many unrelated ops drops and revokes the same intents, and rewrites only then")
    func reconcileLargeOutbox() async throws {
        let store = InMemoryLocalStore(deviceID: device)
        try await seed(store, blocks: 100, ops: queue(blocks: 100))
        let recorded = try await ledger(store)
        #expect(recorded != nil)
        #expect(try await reconcile(store) == SharedIntentLedger.Reconciliation())
        #expect(try await ledger(store) == recorded)

        // One op was acknowledged, one ID now names other content.
        let reused = op(.task("team1"), "title", json(.string("Other")))
        try await store.write { tx in
            try tx.removePendingOps([OpID("task.team0.title"), reused.id])
            _ = try tx.insertPendingOp(reused)
        }
        let result = try await reconcile(store, role: "viewer")
        #expect(result == SharedIntentLedger.Reconciliation(dropped: 2, revoked: 298, reset: false))
        let account = account
        let intents = try await store.read { tx in try SharedIntentLedger.intents(for: account, in: tx) }
        #expect(intents.count == 298)
        #expect(!intents.contains { ["task.team0.title", "task.team1.title"].contains($0.opID) })
        #expect(intents.allSatisfy { $0.revokedAt == JSONCoding.milliseconds(observedAt) })

        // A later answer changes nothing any more, not even one that grants the role again.
        let revoked = try await ledger(store)
        #expect(try await reconcile(store) == SharedIntentLedger.Reconciliation())
        #expect(try await ledger(store) == revoked)
    }

    // MARK: - Timing (opt-in)

    @Test(
        "Timing: checking a batch at the front of a large SQLite outbox, and reconciling its ledger",
        .enabled(if: ProcessInfo.processInfo.environment["DAYLINE_SCOPE_TIMING"] == "1"))
    func timing() async throws {
        let store = try SQLiteLocalStore.inMemory()
        let ops = queue(blocks: 2_000)
        try await seed(store, blocks: 2_000, ops: ops)
        let request = try await plan(store, first: 490)
        let clock = ContinuousClock()
        let rounds = 15
        func median(_ values: [Duration]) -> Duration { values.sorted()[values.count / 2] }

        var authorizing: [Duration] = []
        var reconciling: [Duration] = []
        for _ in 0..<rounds {
            var start = clock.now
            let authorization = try await authorize(request, store: store)
            authorizing.append(clock.now - start)
            #expect(authorization.isAuthorized)
            start = clock.now
            let result = try await reconcile(store)
            reconciling.append(clock.now - start)
            #expect(result == SharedIntentLedger.Reconciliation())
        }
        let (once, separate) = try await store.read { tx in
            let evidence = try StoreScopeEvidence(tx)
            var once: [Duration] = []
            var separate: [Duration] = []
            for _ in 0..<rounds {
                var start = clock.now
                let current = try EncryptedScopeResolver.resolve(request.ops, owner: "user-1", evidence: evidence)
                once.append(clock.now - start)
                start = clock.now
                let reference = try EncryptedScopeResolver.resolve(
                    request.ops, owner: "user-1", evidence: SeparateReads(store: evidence))
                separate.append(clock.now - start)
                #expect(current == reference)
            }
            return (once, separate)
        }
        print(
            """
            EncryptedOutboxWorkTests timing, \(ops.count) queued ops, \(request.ops.count)-op batch, SQLite:
              authorizeShared median \(median(authorizing)); reconcile without a change median \(median(reconciling))
              resolver, registers at once median \(median(once)); one by one median \(median(separate))
            """)
    }
}
#endif
