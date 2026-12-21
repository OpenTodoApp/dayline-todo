import Foundation
import OpenTodoAPI
import OpenTodoPersistence

// Integration notes (issue #81). Nothing in production calls this yet.
//
// - Wiring: `EncryptedAccountTransport`'s `resolve` closure maps its `AccountID` to that
//   account's own `LocalStore` (never the foreground session) and returns
//   `EncryptedScopeResolver.resolve(ops, owner: <the transport's verified user>, in: store)
//   .exchangeScopes`. Where the call site can take a per-op closure, prefer
//   `exchangeScope(for:)`: it also refuses an op that differs from the resolved one.
// - Timing: resolve after `ExchangePlan.prepare` fixed the batch, for exactly that request,
//   and again for every retry. A blocked request leaves the outbox untouched.
// - Open points, all fail closed (they block, never disclose):
//   - `memberships` lag: a project shared elsewhere counts as personal until an answer
//     lists it. A pull-only first exchange per encrypted run would close that window.
//   - A known task without a `project_id` register blocks; confirm upstream whether every
//     client writes `project_id: null` on create before relaxing it to the Inbox.
//   - Labels, saved locations and views are taken as account-owned; time entries,
//     reminders, notes and preferences block. Sub-projects across scopes block.
//   - Copies into a shared project stay refused by the repository (no decryption here).

/// One entity as the wire names it: `entity` and `entityId` of a ``SyncOp``. Kinds stay
/// strings, so an entity this client does not model is still named (and refused).
package struct ScopeEntity: Hashable, Sendable, CustomStringConvertible {
    package var kind: String
    package var id: String

    package init(kind: String, id: String) {
        self.kind = kind
        self.id = id
    }

    package init(_ op: SyncOp) {
        self.init(kind: op.entity, id: op.entityId)
    }

    package var description: String { "\(kind):\(id)" }
}

/// What the account's own store can prove about the scope of an entity (issue #81).
///
/// Every answer comes from one account's database: its recorded server user, the
/// `memberships` its exchanges applied, its server-confirmed registers and its outbox.
/// Nothing here reads the selected workspace, window or account in the UI, and nothing
/// reads a project row's share flag or role.
package protocol ScopeEvidence {
    /// The server user the store was bound to (`sync_meta` `account_user_id`), `nil` when it
    /// records none.
    func storeAccountUserID() throws -> String?
    /// The project IDs the last applied `memberships` listed; `nil` before the first such
    /// answer, or when the stored copies of it disagree.
    func sharedProjectIDs() throws -> Set<String>?
    /// The server-confirmed value of one register; `nil` when there is no register.
    func confirmedValue(of entity: ScopeEntity, field: String) throws -> JSONValue?
    /// Whether the server confirmed any register of `entity` to this store.
    func isConfirmed(_ entity: ScopeEntity) throws -> Bool
    /// Values of the outbox ops outside the request being resolved, in outbox order.
    func queuedValues(of entity: ScopeEntity, field: String) throws -> [JSONValue]
}

/// The scope of every op of one request, as ``EncryptedScopeResolver`` decided it.
package struct ScopeResolution: Sendable, Equatable {
    package enum Decision: Sendable, Hashable {
        /// The Inbox or a project not shared: sealed when the account encrypts.
        case personal
        /// A shared project: plaintext ("Shared projects are never encrypted", upstream
        /// docs/e2ee.md v1.15.0).
        case shared
        case blocked(BlockReason)
    }

    /// Why an op was not given a scope. Never holds values, only the kind of doubt.
    package enum BlockReason: String, Sendable, Hashable, CaseIterable {
        /// The store does not record the expected server user.
        case accountNotProven
        /// Two ops of the request share an ID.
        case duplicateOpID
        /// No `memberships` were applied yet, or the stored copies disagree.
        case membershipsUnknown
        /// Neither confirmed by the server to this store nor created in its outbox.
        case ownershipNotProven
        /// No `project_id` or `task_id` that names where the entity lives.
        case missingRelationship
        /// A relationship value that is not `null` or a well-formed ID.
        case malformedRelationship
        /// Confirmed, queued and sent values point into different scopes (a move across
        /// sharing, which is a copy and tombstone, never a `project_id` op).
        case crossesScopes
        /// A project created in this outbox that `memberships` already list as shared.
        case conflictingEvidence
        /// The parent chain leads back to itself.
        case relationshipCycle
        /// A kind this resolver does not know how to place.
        case unsupportedEntity
        /// Asked about an op that is not the one resolved under that ID.
        case notInRequest
    }

    private struct Entry: Sendable, Equatable {
        let op: SyncOp
        let decision: Decision
    }

    private let entries: [String: Entry]
    private let entities: [ScopeEntity: Decision]
    /// Every reason an op of the request was blocked; empty when all resolved.
    package let blocked: Set<BlockReason>

    init(ops: [SyncOp], decisions: [Decision], entities: [ScopeEntity: Decision]) {
        var entries: [String: Entry] = [:]
        var blocked: Set<BlockReason> = []
        for (op, decision) in zip(ops, decisions) {
            if entries[op.id] == nil { entries[op.id] = Entry(op: op, decision: decision) }
            if case .blocked(let reason) = decision { blocked.insert(reason) }
        }
        self.entries = entries
        self.entities = entities
        self.blocked = blocked
    }

    /// `true` only when every op of the request has a scope.
    package var isResolved: Bool { blocked.isEmpty }

    /// The decision for exactly this op: an op that differs in any field from the one
    /// resolved under its ID is ``BlockReason/notInRequest``.
    package func decision(for op: SyncOp) -> Decision {
        guard let entry = entries[op.id], entry.op == op else { return .blocked(.notInRequest) }
        return entry.decision
    }

    /// The decision for an entity of the request, `nil` for one the request does not touch.
    package func decision(for entity: ScopeEntity) -> Decision? {
        entities[entity]
    }

}

/// Decides, for each op of one outgoing request of an encrypted account, whether its
/// content belongs to the account's personal scope or to a shared project (issue #81).
///
/// Fail closed. An op is ``ScopeResolution/Decision/personal`` or
/// ``ScopeResolution/Decision/shared`` only on positive evidence from the account's own
/// store; any doubt blocks it, all ops of its entity, and through ``ScopeResolution/isResolved``
/// the whole request. The rules (upstream docs/sync.md v1.15.0, "Sharing scopes": "A task
/// never leaves its scope"; docs/e2ee.md: "Shared projects are never encrypted"):
/// - **Account.** The store must record the expected server user (`account_user_id`).
/// - **Proof of the entity.** Every entity of the request and every entity it leads to is
///   confirmed by the server to this store (a register) or created in its outbox (a
///   `created_at` op in the request or queued behind it). A shared project is also proven
///   by being listed in the applied `memberships`.
/// - **Projects.** Shared when the applied `memberships` list it, personal when they were
///   applied and do not. A project created in this outbox that they already list blocks.
///   A project's `parent_id` must lead into the same scope.
/// - **Tasks.** Every confirmed, queued and sent `project_id` and `parent_id` counts: a
///   project leads to its scope, a parent task to its own, `null` project with no parent
///   to the Inbox (personal). All must agree; otherwise the task crosses scopes.
/// - **Sections** follow their `project_id`, **comments** their `task_id`.
/// - **Labels, saved locations and saved views** are the account's own (personal).
/// - Anything else, malformed relationships, cycles and duplicate op IDs block.
package enum EncryptedScopeResolver {
    /// The relationship fields read from the outbox outside the request.
    package static let evidenceFields: Set<String> = ["project_id", "parent_id", "task_id", "created_at"]

    /// - Parameter owner: the server user ID of the account whose request this is, as its
    ///   own sign-in and `GET /api/v1/me` proved it; never the foreground selection.
    package static func resolve(
        _ ops: [SyncOp], owner: String, evidence: some ScopeEvidence
    ) throws -> ScopeResolution {
        let entities = ops.map(ScopeEntity.init)
        guard !owner.isEmpty, try evidence.storeAccountUserID() == owner else {
            let blocked = ScopeResolution.Decision.blocked(.accountNotProven)
            return ScopeResolution(
                ops: ops, decisions: ops.map { _ in blocked },
                entities: Dictionary(entities.map { ($0, blocked) }, uniquingKeysWith: { first, _ in first }))
        }
        var run = Run(evidence: evidence, shared: try evidence.sharedProjectIDs(), ops: ops)
        var counts: [String: Int] = [:]
        for op in ops { counts[op.id, default: 0] += 1 }
        var duplicated: Set<ScopeEntity> = []
        for (op, entity) in zip(ops, entities) where counts[op.id, default: 0] > 1 {
            duplicated.insert(entity)
        }
        var decided: [ScopeEntity: ScopeResolution.Decision] = [:]
        for entity in entities where decided[entity] == nil {
            if duplicated.contains(entity) {
                decided[entity] = .blocked(.duplicateOpID)
            } else {
                decided[entity] = try run.decision(entity)
            }
        }
        let decisions = entities.map { decided[$0] ?? .blocked(.missingRelationship) }
        return ScopeResolution(ops: ops, decisions: decisions, entities: decided)
    }

    /// Reads the evidence from `tx`, which must be a transaction of the account's own store.
    package static func resolve(
        _ ops: [SyncOp], owner: String, in tx: any LocalStoreTransaction
    ) throws -> ScopeResolution {
        try resolve(ops, owner: owner, evidence: StoreScopeEvidence(tx, excluding: ops))
    }

    /// One read transaction of the account's own store.
    package static func resolve(
        _ ops: [SyncOp], owner: String, in store: any LocalStore
    ) async throws -> ScopeResolution {
        try await store.read { tx in try resolve(ops, owner: owner, in: tx) }
    }

    private enum Link: Hashable {
        case none
        case id(String)
        case malformed

        init(_ value: JSONValue) {
            switch value {
            case .null: self = .none
            case .string(let id) where OutboxBatchPlanner.isWellFormedID(id): self = .id(id)
            default: self = .malformed
            }
        }

        var id: String? {
            guard case .id(let id) = self else { return nil }
            return id
        }
    }

    private struct Run<Evidence: ScopeEvidence> {
        typealias Decision = ScopeResolution.Decision

        let evidence: Evidence
        let shared: Set<String>?
        /// The request's values, by entity and field, in request order.
        var sent: [ScopeEntity: [String: [JSONValue]]] = [:]
        var memo: [ScopeEntity: Decision] = [:]
        var visiting: Set<ScopeEntity> = []

        init(evidence: Evidence, shared: Set<String>?, ops: [SyncOp]) {
            self.evidence = evidence
            self.shared = shared
            for op in ops {
                sent[ScopeEntity(op), default: [:]][op.field, default: []].append(op.value)
            }
        }

        mutating func decision(_ entity: ScopeEntity) throws -> Decision {
            if let known = memo[entity] { return known }
            // A cycle is blocked where it closes; every entity on it inherits that.
            guard visiting.insert(entity).inserted else { return .blocked(.relationshipCycle) }
            defer { visiting.remove(entity) }
            let result = try compute(entity)
            memo[entity] = result
            return result
        }

        private mutating func compute(_ entity: ScopeEntity) throws -> Decision {
            if entity.kind == "project" { return try project(entity) }
            guard ["task", "section", "comment", "label", "place", "view"].contains(entity.kind) else {
                return .blocked(.unsupportedEntity)
            }
            guard try isProven(entity) else { return .blocked(.ownershipNotProven) }
            switch entity.kind {
            case "task": return try task(entity)
            case "section": return try follow(entity, field: "project_id", to: "project")
            case "comment": return try follow(entity, field: "task_id", to: "task")
            default: return .personal
            }
        }

        private func candidates(_ entity: ScopeEntity, _ field: String) throws -> [Link] {
            var values: [JSONValue] = []
            if let confirmed = try evidence.confirmedValue(of: entity, field: field) { values.append(confirmed) }
            values.append(contentsOf: try evidence.queuedValues(of: entity, field: field))
            values.append(contentsOf: sent[entity]?[field] ?? [])
            return values.map(Link.init)
        }

        private func isCreatedHere(_ entity: ScopeEntity) throws -> Bool {
            var values = sent[entity]?["created_at"] ?? []
            values.append(contentsOf: try evidence.queuedValues(of: entity, field: "created_at"))
            return values.contains { $0 != .null }
        }

        private func isProven(_ entity: ScopeEntity) throws -> Bool {
            if try evidence.isConfirmed(entity) { return true }
            return try isCreatedHere(entity)
        }

        private mutating func project(_ entity: ScopeEntity) throws -> Decision {
            guard let shared else { return .blocked(.membershipsUnknown) }
            let confirmed = try evidence.isConfirmed(entity)
            let created = try isCreatedHere(entity)
            let own: Decision
            if shared.contains(entity.id) {
                // A new local project cannot already be shared: something else is meant.
                if created && !confirmed { return .blocked(.conflictingEvidence) }
                own = .shared
            } else {
                guard confirmed || created else { return .blocked(.ownershipNotProven) }
                own = .personal
            }
            let parents = try candidates(entity, "parent_id")
            if parents.contains(.malformed) { return .blocked(.malformedRelationship) }
            var sources = [own]
            for parent in parents.compactMap(\.id) {
                sources.append(try decision(ScopeEntity(kind: "project", id: parent)))
            }
            return Self.combine(sources)
        }

        private mutating func task(_ entity: ScopeEntity) throws -> Decision {
            let projects = try candidates(entity, "project_id")
            let parents = try candidates(entity, "parent_id")
            if projects.contains(.malformed) || parents.contains(.malformed) { return .blocked(.malformedRelationship) }
            let parentIDs = parents.compactMap(\.id)
            if projects.isEmpty && parentIDs.isEmpty { return .blocked(.missingRelationship) }
            var sources: [Decision] = []
            for project in projects.compactMap(\.id) {
                sources.append(try decision(ScopeEntity(kind: "project", id: project)))
            }
            for parent in parentIDs {
                sources.append(try decision(ScopeEntity(kind: "task", id: parent)))
            }
            // A subtask follows its parent; only a top-level task without a project is in
            // the Inbox. Any state on the way counts, so a move out of a parent counts too.
            if projects.contains(.none) && (parents.isEmpty || parents.contains(.none)) {
                sources.append(.personal)
            }
            return Self.combine(sources)
        }

        private mutating func follow(_ entity: ScopeEntity, field: String, to kind: String) throws -> Decision {
            let links = try candidates(entity, field)
            if links.contains(.malformed) { return .blocked(.malformedRelationship) }
            if links.isEmpty || links.contains(.none) { return .blocked(.missingRelationship) }
            var sources: [Decision] = []
            for id in links.compactMap(\.id) {
                sources.append(try decision(ScopeEntity(kind: kind, id: id)))
            }
            return Self.combine(sources)
        }

        /// One scope when all sources agree; the first block otherwise.
        private static func combine(_ sources: [Decision]) -> Decision {
            var scopes: Set<Decision> = []
            for source in sources {
                if case .blocked = source { return source }
                scopes.insert(source)
            }
            guard let only = scopes.first else { return .blocked(.missingRelationship) }
            return scopes.count == 1 ? only : .blocked(.crossesScopes)
        }
    }
}

/// ``ScopeEvidence`` from one transaction of an account's store. The outbox ops of the
/// request being resolved are left out of ``queuedValues(of:field:)``; every other op
/// counts, whatever its status (held, failed and refused ones included).
package struct StoreScopeEvidence: ScopeEvidence {
    /// The key `AccountIdentity` (OpenTodoRepository) keeps the server user ID under.
    package static let accountUserIDKey = "account_user_id"

    private let tx: any LocalStoreTransaction
    private let queued: [ScopeEntity: [String: [JSONValue]]]

    package init(_ tx: any LocalStoreTransaction, excluding request: [SyncOp]) throws {
        self.tx = tx
        let sent = Set(request.map(\.id))
        var queued: [ScopeEntity: [String: [JSONValue]]] = [:]
        for op in try tx.pendingOps(.all, limit: nil)
        where !sent.contains(op.id.rawValue) && EncryptedScopeResolver.evidenceFields.contains(op.field) {
            let entity = ScopeEntity(kind: op.entity.kind.rawValue, id: op.entity.id)
            queued[entity, default: [:]][op.field, default: []].append(Self.decode(op.value))
        }
        self.queued = queued
    }

    package func storeAccountUserID() throws -> String? {
        guard let data = try tx.syncMetadata(Self.accountUserIDKey),
            let text = String(data: data, encoding: .utf8), !text.isEmpty
        else { return nil }
        return text
    }

    /// The listed IDs only when the cursor's copy (`shared_projects`) and the team
    /// directory (`memberships`) name the same projects.
    package func sharedProjectIDs() throws -> Set<String>? {
        guard let listed = try SyncMetadata.read(tx).sharedProjects else { return nil }
        let directory = Set(try TeamDirectory.read(tx).map(\.projectID.rawValue))
        return directory == listed ? listed : nil
    }

    package func confirmedValue(of entity: ScopeEntity, field: String) throws -> JSONValue? {
        try tx.fieldRegister(Self.reference(entity), field: field).map { Self.decode($0.value) }
    }

    package func isConfirmed(_ entity: ScopeEntity) throws -> Bool {
        try !tx.fieldRegisters(of: Self.reference(entity)).isEmpty
    }

    package func queuedValues(of entity: ScopeEntity, field: String) throws -> [JSONValue] {
        queued[entity]?[field] ?? []
    }

    private static func reference(_ entity: ScopeEntity) -> EntityRef {
        EntityRef(kind: EntityKind(rawValue: entity.kind), id: entity.id)
    }

    /// A stored value that is not JSON reads as a malformed relationship, never as `null`.
    private static func decode(_ data: Data) -> JSONValue {
        (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .object(["undecodable": .bool(true)])
    }
}

#if canImport(CryptoKit)
extension ScopeResolution {
    /// The scope ``EncryptedExchange/sending(_:scope:)`` takes for `op`: nothing but
    /// `.unresolved` unless every op of the request resolved, so one doubt stops the
    /// whole request before anything is sealed or sent.
    package func exchangeScope(for op: SyncOp) -> EncryptedExchange.Scope {
        guard isResolved else { return .unresolved }
        switch decision(for: op) {
        case .personal: return .personal
        case .shared: return .shared
        case .blocked: return .unresolved
        }
    }

    /// The same by op ID, for a resolver that answers with a dictionary; empty unless
    /// every op resolved.
    package var exchangeScopes: [String: EncryptedExchange.Scope] {
        guard isResolved else { return [:] }
        return entries.compactMapValues { entry -> EncryptedExchange.Scope? in
            switch entry.decision {
            case .personal: return .personal
            case .shared: return .shared
            case .blocked: return nil
            }
        }
    }
}
#endif
