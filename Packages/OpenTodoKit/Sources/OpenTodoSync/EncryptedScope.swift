import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence
import Synchronization

// Encrypted accounts only (issue #81). The transport checks the planned request
// against the same account's outbox on every exchange. Memberships are a local snapshot,
// not consent to disclose a queued edit. The transport requires separate intent evidence.

/// One entity as the wire names it: `entity` and `entityId` of a ``SyncOp``. Kinds stay
/// strings, so an entity this client does not model is still named (and refused).
package struct ScopeEntity: Hashable, Sendable, Codable, CustomStringConvertible {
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
    /// Both of the above for the relationships of `entity`: `nil` when the server confirmed no
    /// register of it, otherwise its confirmed ``EncryptedScopeResolver/linkFields`` by field
    /// (empty when none of its registers is one).
    func confirmedLinks(of entity: ScopeEntity) throws -> [String: JSONValue]?
    /// Values from the outbox in local order.
    func queuedValues(of entity: ScopeEntity, field: String) throws -> [JSONValue]
    /// Whether the server's whole log is known and names no project of this task, and no series
    /// (``UnfiledTasks``). Never from a missing value alone.
    func isKnownWithoutProject(_ entity: ScopeEntity) throws -> Bool
}

extension ScopeEvidence {
    package func isKnownWithoutProject(_ entity: ScopeEntity) throws -> Bool { false }

    package func confirmedLinks(of entity: ScopeEntity) throws -> [String: JSONValue]? {
        guard try isConfirmed(entity) else { return nil }
        var links: [String: JSONValue] = [:]
        for field in EncryptedScopeResolver.linkFields {
            if let value = try confirmedValue(of: entity, field: field) { links[field] = value }
        }
        return links
    }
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
        case relationshipTooDeep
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
    private let projects: [ScopeEntity: Set<String>]
    /// Every reason an op of the request was blocked; empty when all resolved.
    package let blocked: Set<BlockReason>

    init(
        ops: [SyncOp], decisions: [Decision], entities: [ScopeEntity: Decision],
        projects: [ScopeEntity: Set<String>] = [:]
    ) {
        var entries: [String: Entry] = [:]
        var blocked: Set<BlockReason> = []
        for (op, decision) in zip(ops, decisions) {
            if entries[op.id] == nil { entries[op.id] = Entry(op: op, decision: decision) }
            if case .blocked(let reason) = decision { blocked.insert(reason) }
        }
        self.entries = entries
        self.entities = entities
        self.projects = projects.filter { entities[$0.key] == .shared }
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

    /// Every shared project a ``Decision/shared`` entity of the request leads to through
    /// any confirmed, queued or sent relationship: its own project and, for a project,
    /// each shared ancestor. Empty for any other entity. Two or more IDs mean the content
    /// could reach more than one audience (``SharedIntentLedger`` refuses that).
    package func sharedProjects(for entity: ScopeEntity) -> Set<String> {
        projects[entity] ?? []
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
///   to the Inbox (personal). All must agree; otherwise the task crosses scopes. One with
///   none of them blocks, unless the server's whole log is known and names no project of it:
///   OpenTodo logs none for some tasks in the Inbox (``UnfiledTasks``).
/// - **Sections** follow their `project_id`, **comments** their `task_id`.
/// - **Labels, saved locations and saved views** are the account's own (personal).
/// - Anything else, malformed relationships, cycles and duplicate op IDs block.
package enum EncryptedScopeResolver {
    /// The fields that name where an entity lives.
    package static let linkFields: Set<String> = ["project_id", "parent_id", "task_id"]
    /// The relationship fields read from the outbox.
    package static let evidenceFields: Set<String> = linkFields.union(["created_at"])
    /// The kinds ``Run`` places by relationship or as the account's own.
    private static let placedKinds: Set<String> = ["task", "section", "comment", "label", "place", "view"]

    /// The write guard checks the entity kind before queuing. Actual scope still
    /// requires the resolver's full relationship and membership evidence on every send.
    package static func supportsEntity(_ kind: String) -> Bool {
        kind == "project" || kind == "user_prefs" || kind == "reminder" || placedKinds.contains(kind)
    }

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
        return ScopeResolution(ops: ops, decisions: decisions, entities: decided, projects: run.projects)
    }

    /// Reads the evidence from `tx`, which must be a transaction of the account's own store.
    package static func resolve(
        _ ops: [SyncOp], owner: String, in tx: any LocalStoreTransaction
    ) throws -> ScopeResolution {
        try resolve(ops, owner: owner, evidence: StoreScopeEvidence(tx))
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
        /// The shared projects each decided entity leads to (``ScopeResolution/sharedProjects(for:)``).
        var projects: [ScopeEntity: Set<String>] = [:]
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
            // A malformed or unbounded server hierarchy must not exhaust the stack.
            guard visiting.count < 64 else { return .blocked(.relationshipTooDeep) }
            // A cycle is blocked where it closes; every entity on it inherits that.
            guard visiting.insert(entity).inserted else { return .blocked(.relationshipCycle) }
            defer { visiting.remove(entity) }
            let result = try compute(entity)
            memo[entity] = result
            return result
        }

        private mutating func compute(_ entity: ScopeEntity) throws -> Decision {
            guard EncryptedScopeResolver.supportsEntity(entity.kind) else {
                return .blocked(.unsupportedEntity)
            }
            // The account owns its singleton preferences and all reminders, including
            // reminders attached to tasks in shared projects (OpenTodo sync, Reminders).
            // Neither inherits task scope. Preferences have no created_at register.
            if entity.kind == "user_prefs" {
                return entity.id == "me" ? .personal : .blocked(.unsupportedEntity)
            }
            if entity.kind == "reminder" { return .personal }
            if entity.kind == "project" { return try project(entity) }
            // One read of the entity's registers proves it and names its confirmed
            // relationships. It is passed on, never kept: each entity is computed once per run.
            let confirmed = try evidence.confirmedLinks(of: entity)
            guard try confirmed != nil || isCreatedHere(entity) else { return .blocked(.ownershipNotProven) }
            switch entity.kind {
            case "task": return try task(entity, confirmed: confirmed)
            case "section": return try follow(entity, confirmed: confirmed, field: "project_id", to: "project")
            case "comment": return try follow(entity, confirmed: confirmed, field: "task_id", to: "task")
            default: return .personal
            }
        }

        private func candidates(
            _ entity: ScopeEntity, _ field: String, confirmed: [String: JSONValue]?
        ) throws -> [Link] {
            // Any other field is in neither the confirmed nor the queued evidence.
            assert(EncryptedScopeResolver.linkFields.contains(field))
            var values: [JSONValue] = []
            if let value = confirmed?[field] { values.append(value) }
            values.append(contentsOf: try evidence.queuedValues(of: entity, field: field))
            values.append(contentsOf: sent[entity]?[field] ?? [])
            return values.map(Link.init)
        }

        private func isCreatedHere(_ entity: ScopeEntity) throws -> Bool {
            var values = sent[entity]?["created_at"] ?? []
            values.append(contentsOf: try evidence.queuedValues(of: entity, field: "created_at"))
            return !values.isEmpty
                && values.allSatisfy {
                    guard case .number(let ms) = $0 else { return false }
                    return Int64(exactly: ms) != nil && ms > 0
                }
        }

        private mutating func project(_ entity: ScopeEntity) throws -> Decision {
            guard let shared else { return .blocked(.membershipsUnknown) }
            let confirmed = try evidence.confirmedLinks(of: entity)
            let created = try isCreatedHere(entity)
            let own: Decision
            if shared.contains(entity.id) {
                // A new local project cannot already be shared: something else is meant.
                if created && confirmed == nil { return .blocked(.conflictingEvidence) }
                own = .shared
            } else {
                guard confirmed != nil || created else { return .blocked(.ownershipNotProven) }
                own = .personal
            }
            let parents = try candidates(entity, "parent_id", confirmed: confirmed)
            if parents.contains(.malformed) { return .blocked(.malformedRelationship) }
            var sources = [own]
            var reached: Set<String> = own == .shared ? [entity.id] : []
            for parent in parents.compactMap(\.id) {
                sources.append(try lead(to: ScopeEntity(kind: "project", id: parent), reaching: &reached))
            }
            projects[entity] = reached
            return Self.combine(sources)
        }

        private mutating func task(_ entity: ScopeEntity, confirmed: [String: JSONValue]?) throws -> Decision {
            let projects = try candidates(entity, "project_id", confirmed: confirmed)
            let parents = try candidates(entity, "parent_id", confirmed: confirmed)
            if projects.contains(.malformed) || parents.contains(.malformed) { return .blocked(.malformedRelationship) }
            let parentIDs = parents.compactMap(\.id)
            if projects.isEmpty && parentIDs.isEmpty {
                return try evidence.isKnownWithoutProject(entity) ? .personal : .blocked(.missingRelationship)
            }
            var sources: [Decision] = []
            var reached: Set<String> = []
            for project in projects.compactMap(\.id) {
                sources.append(try lead(to: ScopeEntity(kind: "project", id: project), reaching: &reached))
            }
            for parent in parentIDs {
                sources.append(try lead(to: ScopeEntity(kind: "task", id: parent), reaching: &reached))
            }
            self.projects[entity] = reached
            // A subtask follows its parent; only a top-level task without a project is in
            // the Inbox. Any state on the way counts, so a move out of a parent counts too.
            if projects.contains(.none) && (parents.isEmpty || parents.contains(.none)) {
                sources.append(.personal)
            }
            return Self.combine(sources)
        }

        private mutating func follow(
            _ entity: ScopeEntity, confirmed: [String: JSONValue]?, field: String, to kind: String
        ) throws -> Decision {
            let links = try candidates(entity, field, confirmed: confirmed)
            if links.contains(.malformed) { return .blocked(.malformedRelationship) }
            if links.isEmpty || links.contains(.none) { return .blocked(.missingRelationship) }
            var sources: [Decision] = []
            var reached: Set<String> = []
            for id in links.compactMap(\.id) {
                sources.append(try lead(to: ScopeEntity(kind: kind, id: id), reaching: &reached))
            }
            projects[entity] = reached
            return Self.combine(sources)
        }

        /// The decision of a related entity, adding the shared projects it leads to.
        private mutating func lead(to related: ScopeEntity, reaching reached: inout Set<String>) throws -> Decision {
            let result = try decision(related)
            reached.formUnion(projects[related] ?? [])
            return result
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

/// Include every queued relationship, even held, failed or refused ones. A submitted
/// value can also occur in the outbox. Identical links agree and conflicting ones block.
///
/// Built on every exchange from the whole outbox, so it only indexes the raw values of the
/// relationship fields there (no copies: `Data` is shared with the ``PendingOp``). A value is
/// decoded when the resolver asks for its entity, which is the request's entities and the
/// ones they lead to, not the thousands of unrelated entities a large outbox may hold. The
/// decoded values, their order and the reading of undecodable values are unchanged.
package struct StoreScopeEvidence: ScopeEvidence {
    /// The key `AccountIdentity` (OpenTodoRepository) keeps the server user ID under.
    package static let accountUserIDKey = "account_user_id"

    private struct Key: Hashable {
        let entity: ScopeEntity
        let field: String
    }

    private let tx: any LocalStoreTransaction
    /// Raw queued values by entity and relationship field, in local order.
    private let queued: [Key: [Data]]
    private let unfiled: Unfiled

    /// ``UnfiledTasks/proven(in:)``, read when the resolver first asks: it rarely does.
    private final class Unfiled {
        private var tasks: Set<String>?

        init(_ tasks: Set<String>?) { self.tasks = tasks }

        func contains(_ task: String, in tx: any LocalStoreTransaction) throws -> Bool {
            let known = try tasks ?? UnfiledTasks.proven(in: tx)
            tasks = known
            return known.contains(task)
        }
    }

    /// - Parameter unfiled: the tasks known to be in no project, `nil` for what the store proves now.
    package init(
        _ tx: any LocalStoreTransaction, pending: [PendingOp]? = nil, unfiled: Set<String>? = nil
    ) throws {
        self.tx = tx
        self.unfiled = Unfiled(unfiled)
        var queued: [Key: [Data]] = [:]
        for op in try pending ?? tx.pendingOps(.all, limit: nil)
        where EncryptedScopeResolver.evidenceFields.contains(op.field) {
            let entity = ScopeEntity(kind: op.entity.kind.rawValue, id: op.entity.id)
            queued[Key(entity: entity, field: op.field), default: []].append(op.value)
        }
        self.queued = queued
    }

    /// The number of queued relationship values indexed (for tests).
    var indexedValueCount: Int { queued.values.reduce(0) { $0 + $1.count } }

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
        try tx.fieldRegister(Self.reference(entity), field: field).map { Self.decode($0.value, with: JSONDecoder()) }
    }

    package func isConfirmed(_ entity: ScopeEntity) throws -> Bool {
        try !tx.fieldRegisters(of: Self.reference(entity)).isEmpty
    }

    /// One query instead of one for ``isConfirmed(_:)`` and one per link field: the store
    /// holds each field of an entity at most once, so the rows and values are the same.
    package func confirmedLinks(of entity: ScopeEntity) throws -> [String: JSONValue]? {
        let registers = try tx.fieldRegisters(of: Self.reference(entity))
        guard !registers.isEmpty else { return nil }
        let decoder = JSONDecoder()
        var links: [String: JSONValue] = [:]
        for register in registers where EncryptedScopeResolver.linkFields.contains(register.field) {
            links[register.field] = Self.decode(register.value, with: decoder)
        }
        return links
    }

    package func queuedValues(of entity: ScopeEntity, field: String) throws -> [JSONValue] {
        guard let raw = queued[Key(entity: entity, field: field)] else { return [] }
        let decoder = JSONDecoder()
        return raw.map { Self.decode($0, with: decoder) }
    }

    /// The server names the project of every record of a series, so one without is not understood.
    package func isKnownWithoutProject(_ entity: ScopeEntity) throws -> Bool {
        guard entity.kind == "task", try unfiled.contains(entity.id, in: tx) else { return false }
        let series = try confirmedValue(of: entity, field: "series_id")
        return series == nil || series == .null
    }

    private static func reference(_ entity: ScopeEntity) -> EntityRef {
        EntityRef(kind: EntityKind(rawValue: entity.kind), id: entity.id)
    }

    /// A stored value that is not JSON reads as a malformed relationship, never as `null`.
    private static func decode(_ data: Data, with decoder: JSONDecoder) -> JSONValue {
        (try? decoder.decode(JSONValue.self, from: data)) ?? .object(["undecodable": .bool(true)])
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
}

/// Bound once when opening an account. No foreground selection or subsequent lookup
/// can redirect a prepared request to another database.
package struct EncryptedOutbox: Sendable {
    package let accountID: String
    package let server: URL
    let store: any LocalStore

    package init(accountID: String, server: URL, store: any LocalStore) {
        self.accountID = accountID
        self.server = server
        self.store = store
    }

    /// Upgrade cached 1.0 values once, without replaying older server history over
    /// local edits. Failed authentication rolls back the rows, search and marker.
    package func openPlaceholders(user: String, exchange: EncryptedExchange) async throws {
        let marker = "open_encrypted_registers"
        guard try await store.read({ tx in try tx.syncMetadata(marker) != nil }) else { return }
        try await store.write { tx in
            guard try tx.syncMetadata(marker) == Data([1]),
                try tx.syncMetadata("requires_encrypted_sync") == Data([1]),
                try tx.syncMetadata("account_user_id") == Data(user.utf8)
            else { throw EncryptedExchange.Failure.invalidResponse }
            let decoder = JSONDecoder()
            var changed = Set<EntityRef>()
            for var register in try tx.fieldRegisters() {
                try Task.checkCancellation()
                guard let text = try? decoder.decode(String.self, from: register.value), text.hasPrefix("enc:") else {
                    continue
                }
                let op = SyncOp(
                    id: "", entity: register.entity.kind.rawValue, entityId: register.entity.id,
                    field: register.field, value: .string(text), ts: register.ts, device: register.device)
                let local = try exchange.openValue(op)
                guard local.value != op.value else { continue }
                register.value = JSONCoding.encode(local.value)
                try tx.writeFieldRegister(register)
                changed.insert(register.entity)
            }
            _ = try ExchangeApplier.materialize(changed, purged: [], in: tx)
            try Task.checkCancellation()
            try tx.setSyncMetadata(nil, for: marker)
        }
    }

    /// Check the exact pending ops and scope evidence in one read transaction, after
    /// profile validation. An obsolete plan must not borrow a newer operation's scope.
    package func resolve(_ request: SyncRequest, user: String) async throws -> ScopeResolution {
        try await store.read { tx in try Self.verify(request, user: user, in: tx).resolution }
    }

    /// ``resolve(_:user:)`` and, in the same read transaction, the recorded sharing intent of
    /// every shared op (``SharedIntentLedger/authorize(_:resolution:pending:account:observation:now:maximumAge:in:)``).
    ///
    /// The encrypted account transport passes
    /// ``SharedScopeAuthorization/exchangeScope(for:)`` to ``EncryptedExchange/sending(_:scope:)``
    /// and sends nothing unless ``SharedScopeAuthorization/isAuthorized``.
    ///
    /// - Parameters:
    ///   - observation: the `memberships` of an answer this session received for this account,
    ///     after the intents were recorded; `nil` refuses every shared op.
    ///   - now: the time the observation's age is measured against.
    package func authorizeShared(
        _ request: SyncRequest, user: String, observation: MembershipObservation?, now: Date = Date()
    ) async throws -> SharedScopeAuthorization {
        let account = SharedIntentAccount(accountID: accountID, server: server, user: user)
        return try await store.read { tx in
            let verified = try Self.verify(request, user: user, in: tx)
            return try SharedIntentLedger.authorize(
                request.ops, resolution: verified.resolution, pending: verified.pending, account: account,
                observation: observation, now: now, in: tx)
        }
    }

    /// Replan only when a later local edit has already replaced an unsendable
    /// private value. Recheck a correction outside the batch independently.
    /// No operation is acknowledged, rewritten or transferred here.
    package func retireOversizedText(
        _ request: SyncRequest, user: String, exchange: EncryptedExchange, observation: MembershipObservation?
    ) async throws -> Bool {
        let account = SharedIntentAccount(accountID: accountID, server: server, user: user)
        return try await store.write { tx in
            try Task.checkCancellation()
            let verified = try Self.verify(request, user: user, in: tx)
            let approval = try SharedIntentLedger.authorize(
                request.ops, resolution: verified.resolution, pending: verified.pending, account: account,
                observation: observation, now: Date(), in: tx)
            guard approval.isAuthorized else { return false }
            let planned = Set(request.ops.map(\.id))
            var obsolete: [OpID] = []
            var commands = Set<CommandID>()
            for op in request.ops where op.entity == "task" && (op.field == "title" || op.field == "description") {
                guard approval.exchangeScope(for: op) == .personal, case .string(let text) = op.value,
                    text.utf8.count > SyncValueSize.maximumBytes / 2
                else { continue }
                var single = request
                single.ops = [op]
                do {
                    _ = try exchange.sending(single, scope: approval.exchangeScope(for:))
                    continue
                } catch EncryptedExchange.Failure.valueTooLarge {
                    // Confirmed by the actual writer, independent of the planner estimate.
                }
                let entity = EntityRef.task(TaskID(op.entityId))
                let edits = verified.pending.filter { $0.entity == entity && $0.field == op.field }
                guard let old = edits.first(where: { $0.id.rawValue == op.id }),
                    let latest = edits.max(by: { $0.sequence < $1.sequence }),
                    latest.sequence > old.sequence, latest.ts > old.ts,
                    latest.device == request.device, old.device == request.device,
                    old.status == .pending, latest.status == .pending,
                    let replacement = OutboxBatchPlanner.wireOp(latest, deviceID: request.device),
                    let task = try tx.task(TaskID(op.entityId)), !task.isDeleted,
                    TaskField(rawValue: op.field)?.value(of: task) == latest.value
                else { return false }
                if let confirmed = try tx.fieldRegister(entity, field: op.field),
                    !latest.register.wins(over: confirmed)
                {
                    return false
                }
                single.ops = [replacement]
                if planned.contains(latest.id.rawValue) {
                    guard approval.exchangeScope(for: replacement) == .personal else { return false }
                    _ = try exchange.sending(single, scope: approval.exchangeScope(for:))
                } else {
                    // The correction waits for a later batch: it is sealed here only to
                    // prove it fits, and stays queued, unsent and unacknowledged.
                    guard
                        try Self.isLaterCorrectionSafe(
                            old: old, latest: latest, edits: edits, op: op, replacement: replacement,
                            request: request, account: account, verified: verified, in: tx)
                    else { return false }
                    do {
                        _ = try exchange.sending(single) { $0 == replacement ? .personal : .unresolved }
                    } catch EncryptedExchange.Failure.valueTooLarge {
                        return false
                    }
                }
                obsolete.append(old.id)
                if let command = old.commandID { commands.insert(command) }
            }
            guard !obsolete.isEmpty else { return false }
            try Task.checkCancellation()
            try tx.removePendingOps(obsolete)
            try tx.cancelIfEmpty(commands)
            return true
        }
    }

    /// Keep only command IDs for the lifetime of the account's undo history. SQLite
    /// keeps just the last 1,000 outcomes, and a later edit can change the row again.
    private final class Discards: Sendable {
        let ids = Mutex<Set<CommandID>>([])
    }

    private let discards = Discards()

    package func wasDiscarded(_ id: CommandID) -> Bool {
        discards.ids.withLock { $0.contains(id) }
    }

    /// The commands of a discarded ``BlockedUploadGroup``.
    func recordDiscarded(_ commands: Set<CommandID>) {
        discards.ids.withLock { $0.formUnion(commands) }
    }

    /// Offers to drop the single private title or description edit of `request` that the
    /// actual writer refused as too large once sealed, when nothing could replace it: call it
    /// after `exchange.sending` threw ``EncryptedExchange/Failure/valueTooLarge`` and
    /// ``retireOversizedText(_:user:exchange:observation:)`` found no later correction.
    ///
    /// Reads only. `nil` unless exactly one op of the request is refused that way and it is
    /// the sole queued edit of a confirmed, live, personal task with a confirmed prior
    /// plaintext value (``BlockedTextDiscard``). Throws like ``resolve(_:user:)`` when the
    /// request is not exactly what the outbox holds.
    package func prepareDiscard(
        _ request: SyncRequest, user: String, exchange: EncryptedExchange
    ) async throws -> BlockedTextDiscard? {
        let account = SharedIntentAccount(accountID: accountID, server: server, user: user)
        return try await store.read { tx in
            try Task.checkCancellation()
            _ = try Self.verify(request, user: user, in: tx)
            var refused: [SyncOp] = []
            for op in request.ops where op.entity == "task" && (op.field == "title" || op.field == "description") {
                guard case .string(let text) = op.value, !text.hasPrefix("enc:") else { continue }
                var single = request
                single.ops = [op]
                do {
                    // Measured only: the sealed copy is dropped, nothing is sent.
                    _ = try exchange.sending(single) { $0 == op ? .personal : .unresolved }
                } catch EncryptedExchange.Failure.valueTooLarge {
                    refused.append(op)
                } catch {
                    continue
                }
            }
            guard refused.count == 1, let op = refused.first else { return nil }
            return try BlockedTextDiscardCheck.inspect(
                OpID(op.id), account: account, purpose: .oversized(exchange), in: tx)
        }
    }

    /// Offers to drop the single shared title or description edit of `request` whose sharing
    /// intent was revoked once a fresh observation showed this account's role could no longer
    /// write it, while the project and its owner stayed the same (the role may since have
    /// been granted again: a revoked intent never authorizes anew).
    ///
    /// Consider one direct title or note at a time, in request order. All refusals must be
    /// revocations. Skip projects for which the owner no longer matches. The full check
    /// still requires a fresh observation applied to this store and an independent command.
    /// No upload or approval follows from a review. Replan after each explicit discard.
    package func prepareRevokedDiscard(
        _ request: SyncRequest, user: String, observation: MembershipObservation
    ) async throws -> BlockedTextDiscard? {
        let account = SharedIntentAccount(accountID: accountID, server: server, user: user)
        return try await store.read { tx in
            try Task.checkCancellation()
            let verified = try Self.verify(request, user: user, in: tx)
            let approval = try SharedIntentLedger.authorize(
                request.ops, resolution: verified.resolution, pending: verified.pending, account: account,
                observation: observation, now: Date(), in: tx)
            guard approval.resolution.isResolved, approval.refused == [.projectRevoked],
                let projects = observation.projects
            else { return nil }

            // Inspect the outbox and seal a ticket at most once per attempt, even if a
            // restore revoked hundreds of edits. An invalid ticket keeps the batch paused.
            let intents = try SharedIntentLedger.intents(for: account, in: tx)
            let eligible = Set(
                intents.compactMap { intent -> String? in
                    guard intent.origin == .shared, intent.revokedAt != nil,
                        projects[intent.projectID]?.ownerID == intent.ownerID
                    else { return nil }
                    return intent.opID
                })
            guard
                let op = request.ops.first(where: {
                    $0.entity == "task" && ($0.field == "title" || $0.field == "description")
                        && approval.refusal(for: $0) == .projectRevoked && eligible.contains($0.id)
                })
            else { return nil }
            return try BlockedTextDiscardCheck.inspect(
                OpID(op.id), account: account, purpose: .revokedShared(observation), in: tx)
        }
    }

    /// Drops the edit `ticket` names, after the user explicitly chose to, and shows the
    /// server-confirmed value again. Never sends, acknowledges, approves, unrevokes or
    /// advances the cursor.
    ///
    /// In one write transaction: every condition of ``prepareDiscard(_:user:exchange:)``, or
    /// for a revoked shared edit of
    /// ``prepareRevokedDiscard(_:user:observation:)`` with the observation the ticket
    /// was found with (no longer fresh makes it stale), is checked anew and the ticket must
    /// match the store exactly (any change of the op, register, row, outbox of the task,
    /// checkpoint, memberships, ledger, marker or account makes it stale). Then only this op
    /// is removed, its command recorded cancelled if nothing else of it waits, the row (and
    /// search index) rebuilt from the confirmed register and, for a revoked shared edit, its
    /// intent alone dropped from the ledger. Cancellation and `isCurrent` are polled just
    /// before the commit.
    ///
    /// - Returns: `false`, with nothing changed, when the ticket is stale, belongs to another
    ///   account or `isCurrent` turned `false`.
    /// - Throws: `CancellationError` when cancelled, with nothing changed.
    package func discard(
        _ ticket: BlockedTextDiscard, user: String, exchange: EncryptedExchange,
        isCurrent: @Sendable @escaping () -> Bool
    ) async throws -> Bool {
        let account = SharedIntentAccount(accountID: accountID, server: server, user: user)
        do {
            let command: CommandID? = try await store.write { tx in
                try Task.checkCancellation()
                guard isCurrent(),
                    let fresh = try BlockedTextDiscardCheck.inspect(
                        ticket, account: account, exchange: exchange, in: tx),
                    fresh == ticket
                else { return nil }
                let id = try BlockedTextDiscardCheck.apply(ticket, account: account, in: tx)
                guard isCurrent() else { throw DiscardSuperseded() }
                try Task.checkCancellation()
                return id
            }
            guard let command else { return false }
            _ = discards.ids.withLock { $0.insert(command) }
            return true
        } catch is DiscardSuperseded {
            return false
        }
    }

    /// Rolls a discard back when it stopped being current mid-transaction.
    private struct DiscardSuperseded: Error {}

    /// For a correction outside the planned batch only: both edits come from this device,
    /// are pending and individually personal; the request holds no shared op; nothing of the
    /// task is held or refused; and the correction is the sole winner of every other queued
    /// edit of the field. Any doubt keeps the original queued.
    private static func isLaterCorrectionSafe(
        old: PendingOp, latest: PendingOp, edits: [PendingOp], op: SyncOp, replacement: SyncOp,
        request: SyncRequest, account: SharedIntentAccount,
        verified: Verified, in tx: any LocalStoreTransaction
    ) throws -> Bool {
        let entity = old.entity
        guard old.status.isSendable, latest.status.isSendable, latest.attempts == 0,
            !verified.pending.contains(where: { $0.entity == entity && !$0.status.isSendable }),
            verified.resolution.sharedProjects(for: ScopeEntity(op)).isEmpty,
            !request.ops.contains(where: { verified.resolution.decision(for: $0) == .shared })
        else { return false }
        for other in edits where other.id != latest.id {
            guard other.device == request.device, latest.ts > other.ts, latest.register.wins(over: other.register)
            else { return false }
        }
        // The same transaction and outbox as `verify`: its evidence still holds.
        for single in [op, replacement] {
            let alone = try EncryptedScopeResolver.resolve([single], owner: account.user, evidence: verified.evidence)
            guard alone.isResolved, alone.decision(for: single) == .personal,
                alone.sharedProjects(for: ScopeEntity(single)).isEmpty
            else { return false }
            // A previously shared edit can look personal after revocation. Check
            // the ledger even though this value is only being measured locally.
            if single.id == replacement.id {
                let checked = try SharedIntentLedger.authorize(
                    [single], resolution: alone, pending: verified.pending, account: account,
                    observation: nil, now: Date(), in: tx)
                guard checked.isAuthorized else { return false }
            }
        }
        return true
    }

    typealias Verified = (resolution: ScopeResolution, pending: [PendingOp], evidence: StoreScopeEvidence)

    static func verify(
        _ request: SyncRequest, user: String, in tx: any LocalStoreTransaction
    ) throws -> Verified {
        let checkpoint = try tx.syncCheckpoint()
        guard request.device == checkpoint.deviceID, request.cursor == checkpoint.cursor else {
            throw EncryptedExchange.Failure.unresolvedScope
        }
        let pending = try tx.pendingOps(.all, limit: nil)
        let evidence = try StoreScopeEvidence(tx, pending: pending)
        guard !user.isEmpty, try evidence.storeAccountUserID() == user else {
            throw EncryptedExchange.Failure.unresolvedScope
        }
        var expected: [String: SyncOp] = [:]
        for op in request.ops {
            guard expected.updateValue(op, forKey: op.id) == nil else {
                throw EncryptedExchange.Failure.unresolvedScope
            }
        }
        // HeldOps.current may migrate old rows and cannot run in a read transaction.
        // Conservatively block an entity with any failed operation.
        let held = Set(pending.lazy.filter { $0.status.isFailed }.map(\.entity))
        for op in pending {
            // Each planned op is compared once and then gone: with none left, no later row of
            // a large outbox can match (`SharedIntentLedger` finds IDs queued twice).
            if expected.isEmpty { break }
            guard let planned = expected.removeValue(forKey: op.id.rawValue) else { continue }
            guard op.status.isSendable, op.attempts > 0, !held.contains(op.entity),
                OutboxBatchPlanner.wireOp(op, deviceID: checkpoint.deviceID) == planned
            else { throw EncryptedExchange.Failure.unresolvedScope }
        }
        guard expected.isEmpty else { throw EncryptedExchange.Failure.unresolvedScope }
        let resolution = try EncryptedScopeResolver.resolve(request.ops, owner: user, evidence: evidence)
        return (resolution, pending, evidence)
    }
}
#endif
