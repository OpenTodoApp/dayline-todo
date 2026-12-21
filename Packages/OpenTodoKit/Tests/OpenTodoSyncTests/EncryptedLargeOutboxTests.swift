#if canImport(CryptoKit)
import CryptoKit
import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// Scope resolution and sharing authorization over large, mixed encrypted outboxes (issue #81).
///
/// Every queue here is synthetic and deterministic: block `b` of a queue always holds the same
/// six entities with the same IDs, values and command. The checks are the same as for a
/// small outbox; only the size differs.
///
/// Opt-in timing: `DAYLINE_SCOPE_TIMING=1 swift test --filter EncryptedLargeOutboxTests`.
@Suite("Scope and sharing checks of large encrypted outboxes (issue #81)")
struct EncryptedLargeOutboxTests {
    private static let server = URL(string: "https://todo.example.test")!
    private let account = SharedIntentAccount(accountID: "home", server: server, user: "user-1")
    private let device = "opentodo-apple:test-device"
    private let edited = Date(timeIntervalSince1970: 1_766_000_000)
    private var observedAt: Date { edited.addingTimeInterval(10) }
    private var now: Date { edited.addingTimeInterval(20) }

    // MARK: - Fixtures

    private struct Change {
        var id: String
        var entity: EntityRef
        var field: String
        var value: Data
        var command: String
        /// The scope every op of this entity must resolve to.
        var expected: ScopeResolution.Decision
    }

    /// Six entities per block, one command each: an Inbox task, a task of the personal project
    /// `p`, a task of the shared project `s`, a subtask of the personal task, a comment on the
    /// shared task and a section of `p`.
    private func mixedQueue(blocks: Int) -> [Change] {
        var changes: [Change] = []
        func add(
            _ entity: EntityRef, _ command: String, _ expected: ScopeResolution.Decision,
            _ fields: [(String, JSONValue)]
        ) {
            for (field, value) in [("created_at", JSONValue.number(1_766_000_000_000))] + fields {
                changes.append(
                    Change(
                        id: "\(entity.kind.rawValue).\(entity.id).\(field)", entity: entity, field: field,
                        value: JSONCoding.encode(value), command: command, expected: expected))
            }
        }
        for block in 0..<blocks {
            let own = "own\(block)"
            let team = "team\(block)"
            add(
                .task(TaskID("inbox\(block)")), "c\(block)a", .personal,
                [("project_id", .null), ("title", .string("I\(block)"))])
            add(.task(TaskID(own)), "c\(block)b", .personal, [("project_id", .string("p")), ("title", .string("P"))])
            add(.task(TaskID(team)), "c\(block)c", .shared, [("project_id", .string("s")), ("title", .string("S"))])
            add(
                .task(TaskID("sub\(block)")), "c\(block)d", .personal,
                [("parent_id", .string(own)), ("title", .string("Sub"))])
            add(
                .comment(CommentID("note\(block)")), "c\(block)e", .shared,
                [("task_id", .string(team)), ("body", .string("Team note"))])
            add(.section(SectionID("part\(block)")), "c\(block)f", .personal, [("project_id", .string("p"))])
        }
        return changes
    }

    /// A store proving `user-1`, the personal project `p` and the shared projects `s` and
    /// `s2` (editor, owned by `owner-1`), with `changes` queued and every shared one recorded
    /// as written in `s`.
    private func makeStore(_ changes: [Change]) async throws -> InMemoryLocalStore {
        let store = InMemoryLocalStore(deviceID: device)
        let edited = edited
        let account = account
        try await store.write { tx in
            try tx.setSyncMetadata(Data("user-1".utf8), for: StoreScopeEvidence.accountUserIDKey)
            try tx.setSyncCheckpoint(SyncCheckpoint(deviceID: device, cursor: 9))
            for project in ["p", "s", "s2"] {
                try tx.writeFieldRegister(
                    FieldRegister(
                        entity: .project(ProjectID(project)), field: "name", value: JSONCoding.encode(project), ts: 1,
                        device: "d"))
            }
            try SyncMetadata(sharedProjects: ["s", "s2"]).write(tx)
            try tx.setSyncMetadata(
                JSONCoding.encode(
                    ["s", "s2"].map {
                        ProjectMembership(
                            projectID: ProjectID($0), role: ProjectRole("editor"), ownerID: UserID("owner-1"))
                    }), for: TeamDirectory.key)
            for change in changes {
                _ = try tx.insertPendingOp(
                    PendingOp(
                        id: OpID(change.id), commandID: CommandID(change.command), entity: change.entity,
                        field: change.field, value: change.value, ts: 1_766_000_000_000, device: device,
                        createdAt: edited))
            }
            let shared = changes.filter { $0.expected == .shared }.map { OpID($0.id) }
            try SharedIntentLedger.record(shared, in: "s", origin: .shared, account: account, at: edited, tx: tx)
        }
        return store
    }

    /// The request for the queued ops `ids` (all of them when `nil`), each marked as sent.
    private func plan(_ store: InMemoryLocalStore, only ids: Set<String>? = nil) async throws -> SyncRequest {
        try await store.write { tx in
            let pending = try tx.pendingOps(.all, limit: nil).filter { ids?.contains($0.id.rawValue) ?? true }
            try tx.markOpsSent(pending.map(\.id))
            let checkpoint = try tx.syncCheckpoint()
            return SyncRequest(
                device: checkpoint.deviceID, cursor: checkpoint.cursor,
                ops: pending.compactMap { OutboxBatchPlanner.wireOp($0, deviceID: checkpoint.deviceID) })
        }
    }

    private func observation() -> MembershipObservation {
        MembershipObservation(
            user: "user-1",
            memberships: ["s", "s2"].map { SyncResponse.Membership(projectId: $0, role: "editor", ownerId: "owner-1") },
            observedAt: observedAt)
    }

    private func authorize(_ request: SyncRequest, store: InMemoryLocalStore) async throws
        -> SharedScopeAuthorization
    {
        let outbox = EncryptedOutbox(accountID: "home", server: Self.server, store: store)
        return try await outbox.authorizeShared(request, user: "user-1", observation: observation(), now: now)
    }

    private static func exchangeScope(_ decision: ScopeResolution.Decision) -> EncryptedExchange.Scope {
        switch decision {
        case .personal: .personal
        case .shared: .shared
        case .blocked: .unresolved
        }
    }

    // MARK: - Large mixed queues

    @Test("Every op of a large mixed queue gets its own scope, and shared ones only with their intent")
    func largeMixedQueue() async throws {
        let changes = mixedQueue(blocks: 250)
        let store = try await makeStore(changes)
        let request = try await plan(store)
        #expect(request.ops.count == changes.count)

        let authorization = try await authorize(request, store: store)
        #expect(authorization.isAuthorized)
        #expect(authorization.refusals.isEmpty)
        let expected = Dictionary(uniqueKeysWithValues: changes.map { ($0.id, $0.expected) })
        var mismatches = 0
        for op in request.ops where authorization.exchangeScope(for: op) != Self.exchangeScope(expected[op.id]!) {
            mismatches += 1
        }
        #expect(mismatches == 0)
        // Each shared entity leads to exactly the intended project.
        for op in request.ops where expected[op.id] == .shared {
            #expect(authorization.resolution.sharedProjects(for: ScopeEntity(op)) == ["s"])
        }
    }

    @Test("A batch of a large queue still sees a queued move far behind it, outside the batch")
    func moveOutsideBatch() async throws {
        var changes = mixedQueue(blocks: 200)
        // At the very end of the outbox: the personal task of block 3 moves into `s`.
        changes.append(
            Change(
                id: "late-move", entity: .task(TaskID("own3")), field: "project_id",
                value: JSONCoding.encode(JSONValue.string("s")), command: "late", expected: .blocked(.crossesScopes)))
        let store = try await makeStore(changes)
        // Blocks 0 to 4, 17 ops each.
        let batch = Set(changes.prefix(85).map(\.id))
        let request = try await plan(store, only: batch)
        #expect(request.ops.count == 85)

        let authorization = try await authorize(request, store: store)
        #expect(!authorization.isAuthorized)
        let resolution = authorization.resolution
        #expect(resolution.decision(for: ScopeEntity(kind: "task", id: "own3")) == .blocked(.crossesScopes))
        // The subtask of the moved task follows it; the other blocks are unaffected.
        #expect(resolution.decision(for: ScopeEntity(kind: "task", id: "sub3")) == .blocked(.crossesScopes))
        #expect(resolution.decision(for: ScopeEntity(kind: "task", id: "own4")) == .personal)
        #expect(resolution.decision(for: ScopeEntity(kind: "comment", id: "note4")) == .shared)
        #expect(authorization.refused == [.scopeUnresolved])
        #expect(request.ops.allSatisfy { authorization.exchangeScope(for: $0) == .unresolved })
    }

    // MARK: - A blocked edit

    @Test("One changed shared edit deep in a large queue refuses only itself, and stops the whole request")
    func blockedEdit() async throws {
        let changes = mixedQueue(blocks: 250)
        let store = try await makeStore(changes)
        // The title op of block 177's shared task is acknowledged, and another title arrives
        // under the same ID before the ledger was reconciled.
        let reused = "task.team177.title"
        try await store.write { tx in
            try tx.removePendingOps([OpID(reused)])
            _ = try tx.insertPendingOp(
                PendingOp(
                    id: OpID(reused), commandID: CommandID("again"), entity: .task(TaskID("team177")),
                    field: "title", value: JSONCoding.encode("Changed"), ts: 1_766_000_000_001, device: device,
                    createdAt: edited))
        }
        let request = try await plan(store)
        #expect(request.ops.count == changes.count)

        let authorization = try await authorize(request, store: store)
        #expect(authorization.resolution.isResolved)
        #expect(!authorization.isAuthorized)
        #expect(authorization.refusals == [reused: .intentMismatch])
        #expect(request.ops.allSatisfy { authorization.exchangeScope(for: $0) == .unresolved })
        let exchange = EncryptedExchange(cipher: try EncryptedContent(key: SymmetricKey(size: .bits256)))
        #expect(throws: EncryptedExchange.Failure.unresolvedScope) {
            try exchange.sending(request, scope: authorization.exchangeScope(for:))
        }
    }

    // MARK: - Evidence and digests

    @Test("Queued evidence read on demand equals every value decoded up front, in local order")
    func evidenceEquivalence() async throws {
        var changes = mixedQueue(blocks: 40)
        let odd: [(String, EntityRef, String, Data)] = [
            ("raw", .task(TaskID("inbox1")), "project_id", Data("not json".utf8)),
            ("again", .task(TaskID("inbox1")), "project_id", JSONCoding.encode(JSONValue.string("p"))),
            ("number", .task(TaskID("own2")), "parent_id", JSONCoding.encode(JSONValue.number(5))),
            ("blank", .comment(CommentID("note4")), "task_id", JSONCoding.encode(JSONValue.string(""))),
        ]
        for (id, entity, field, value) in odd {
            changes.append(
                Change(id: id, entity: entity, field: field, value: value, command: "odd", expected: .personal))
        }
        let store = InMemoryLocalStore(deviceID: device)
        let queue = changes
        try await store.write { tx in
            for change in queue {
                _ = try tx.insertPendingOp(
                    PendingOp(
                        id: OpID(change.id), commandID: CommandID(change.command), entity: change.entity,
                        field: change.field, value: change.value, ts: 1, device: "d",
                        createdAt: Date(timeIntervalSince1970: 1)))
            }
        }
        try await store.read { tx in
            let pending = try tx.pendingOps(.all, limit: nil)
            let evidence = try StoreScopeEvidence(tx, pending: pending)
            let relevant = pending.filter { EncryptedScopeResolver.evidenceFields.contains($0.field) }
            #expect(evidence.indexedValueCount == relevant.count)
            var reference: [ScopeEntity: [String: [JSONValue]]] = [:]
            for op in relevant {
                let value =
                    (try? JSONDecoder().decode(JSONValue.self, from: op.value)) ?? .object(["undecodable": .bool(true)])
                reference[ScopeEntity(kind: op.entity.kind.rawValue, id: op.entity.id), default: [:]][
                    op.field, default: []
                ].append(value)
            }
            for (entity, fields) in reference {
                for field in EncryptedScopeResolver.evidenceFields {
                    #expect(try evidence.queuedValues(of: entity, field: field) == (fields[field] ?? []))
                }
            }
            #expect(
                try evidence.queuedValues(of: ScopeEntity(kind: "task", id: "inbox1"), field: "project_id")
                    == [.null, .object(["undecodable": .bool(true)]), .string("p")])
            // Fields outside the evidence set are never indexed.
            #expect(try evidence.queuedValues(of: ScopeEntity(kind: "task", id: "inbox1"), field: "title").isEmpty)
            #expect(
                try evidence.queuedValues(of: ScopeEntity(kind: "task", id: "unknown"), field: "project_id").isEmpty)
        }
    }

    @Test("Intent digests stay the lowercase hex SHA-256 the ledger has always stored")
    func digestFormat() {
        #expect(SharedIntent.digest(Data()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(
            SharedIntent.digest(Data("abc".utf8))
                == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        for length in 0..<300 {
            let data = Data((0..<length).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ length) })
            let reference = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            #expect(SharedIntent.digest(data) == reference)
        }
    }

    // MARK: - Timing (opt-in)

    @Test(
        "Timing: authorizing a 200-op batch of a large outbox",
        .enabled(if: ProcessInfo.processInfo.environment["DAYLINE_SCOPE_TIMING"] == "1"))
    func timing() async throws {
        let changes = mixedQueue(blocks: 1_000)
        let store = try await makeStore(changes)
        // A planner-sized batch from the middle of the outbox: shared and personal ops.
        let batch = Set(changes[9_000..<9_200].map(\.id))
        let request = try await plan(store, only: batch)
        #expect(try await authorize(request, store: store).isAuthorized)

        let clock = ContinuousClock()
        var authorizing: [Duration] = []
        for _ in 0..<15 {
            let start = clock.now
            let authorization = try await authorize(request, store: store)
            authorizing.append(clock.now - start)
            #expect(authorization.isAuthorized)
        }
        let (indexing, eager) = try await store.read { tx in
            let pending = try tx.pendingOps(.all, limit: nil)
            var indexing: [Duration] = []
            var eager: [Duration] = []
            for _ in 0..<15 {
                var start = clock.now
                let evidence = try StoreScopeEvidence(tx, pending: pending)
                indexing.append(clock.now - start)
                #expect(evidence.indexedValueCount > 0)
                // The former construction: every relationship value decoded up front.
                start = clock.now
                var decoded = 0
                for op in pending where EncryptedScopeResolver.evidenceFields.contains(op.field) {
                    if (try? JSONDecoder().decode(JSONValue.self, from: op.value)) != nil { decoded += 1 }
                }
                eager.append(clock.now - start)
                #expect(decoded > 0)
            }
            return (indexing, eager)
        }
        func median(_ values: [Duration]) -> Duration { values.sorted()[values.count / 2] }
        print(
            """
            EncryptedLargeOutboxTests timing, \(changes.count) queued ops, \(request.ops.count)-op batch:
              authorizeShared median \(median(authorizing)), min \(authorizing.min()!)
              evidence index median \(median(indexing)); eager decode of the same values median \(median(eager))
            """)
    }
}
#endif
