#if canImport(CryptoKit)
import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence

/// Queued changes that hold back every upload of an encrypted account and can only leave the
/// outbox together (issue #81; docs/blocked-upload-recovery.md): an older edit the transport
/// cannot write, several edits of one field, a date changed with its reminder, shared
/// edits whose approval was revoked, or a move that would now cross a sharing boundary
/// (``UnsentMoves``). ``BlockedTextDiscard`` covers a single title or note.
///
/// Opaque like that ticket: it names ops and counts them, and holds no content. Everything it
/// depends on is sealed (``DiscardSeal``), so any change of a member, of the rows and
/// registers it touches, of the checkpoint, the sharing records or the account makes it
/// stale. Nothing is sent, approved or removed by finding or reviewing a group.
package struct BlockedUploadGroup: Sendable, Equatable {
    /// Why the change the group was found by can never be sent.
    package enum Reason: Sendable, Hashable {
        /// The encrypted transport does not write its entity, field or value.
        case unsupported
        /// Its value is too large once sealed.
        case tooLarge
        /// It belongs to a shared project and its approval was revoked or never recorded, or it
        /// moves a task into or out of a project that was shared while the move waited.
        case sharingNotApproved
    }

    package let reason: Reason
    /// `true` when a member belongs to a shared project. Others may have received it before.
    package let isShared: Bool
    /// The members in outbox order.
    let opIDs: [OpID]
    /// The change the group was found by, and is found by again before anything happens.
    fileprivate let seed: OpID
    /// Only for a group with shared members. Checked again, and too old after
    /// ``SharedIntentLedger/maximumObservationAge``.
    fileprivate let observation: MembershipObservation?
    fileprivate let seal: Data
}

/// What a ``BlockedUploadGroup`` holds, read for one review and never stored. Nothing is
/// shortened or left out.
package struct BlockedUploadContent: Sendable, CustomReflectable, CustomStringConvertible {
    /// What was written together: one command of the user or, for changes without one, the
    /// fields of one entity written at the same moment.
    package struct Edit: Sendable {
        package let createdAt: Date
        package fileprivate(set) var changes: [Change]

        package init(createdAt: Date, changes: [Change]) {
            self.createdAt = createdAt
            self.changes = changes
        }
    }

    package struct Change: Sendable {
        /// The op's ID.
        package let id: String
        /// The kind and ID of the entity, as in the sync protocol.
        package let kind: String
        package let itemID: String
        /// The task, project or other item the change belongs to; a reminder's or comment's
        /// task. `nil` when it has no readable name here.
        package let itemName: String?
        package let field: String
        package let value: JSONValue
        /// The names of the items `value` refers to by ID, in its order.
        package let names: [String]
        /// What the field holds once the group is discarded: a newer edit that stays queued,
        /// else the last synced value. `nil` when nothing is known.
        package let restored: JSONValue?
        package let restoredNames: [String]
        /// The item was created by this group and goes with it.
        package let removesItem: Bool

        package init(
            id: String, kind: String, itemID: String, itemName: String?, field: String, value: JSONValue,
            names: [String] = [], restored: JSONValue?, restoredNames: [String] = [], removesItem: Bool = false
        ) {
            self.id = id
            self.kind = kind
            self.itemID = itemID
            self.itemName = itemName
            self.field = field
            self.value = value
            self.names = names
            self.restored = restored
            self.restoredNames = restoredNames
            self.removesItem = removesItem
        }
    }

    /// In outbox order of their first change.
    package let edits: [Edit]

    package init(edits: [Edit]) {
        self.edits = edits
    }

    package var description: String { "BlockedUploadContent(redacted)" }
    package var customMirror: Mirror { Mirror(self, children: [:]) }
}

extension EncryptedOutbox {
    /// The first group of `request` that can be reviewed and discarded, when no
    /// ``BlockedTextDiscard`` covers it.
    ///
    /// Reads only. A group starts at a change that is proven unsendable by the parts that
    /// decide on sending, and grows to the smallest set that can leave the outbox alone
    /// (``BlockedUploadGroupCheck/members(of:)``). `nil` when none qualifies. Throws like
    /// ``resolve(_:user:)`` when the request is not exactly what the outbox holds.
    ///
    /// - Parameter observation: fresh memberships. Without them no group with a shared member
    ///   is found.
    package func prepareGroupDiscard(
        _ request: SyncRequest, user: String, exchange: EncryptedExchange, observation: MembershipObservation?
    ) async throws -> BlockedUploadGroup? {
        let account = SharedIntentAccount(accountID: accountID, server: server, user: user)
        return try await store.read { tx in
            try Task.checkCancellation()
            _ = try Self.verify(request, user: user, in: tx)
            let check = try BlockedUploadGroupCheck(
                account: account, exchange: exchange, observation: observation, in: tx)
            return try check?.first(in: request)?.ticket
        }
    }

    /// The complete content of `ticket`, or `nil` when the ticket is stale.
    package func reviewGroup(
        _ ticket: BlockedUploadGroup, user: String, exchange: EncryptedExchange
    ) async throws -> BlockedUploadContent? {
        let account = SharedIntentAccount(accountID: accountID, server: server, user: user)
        return try await store.read { tx in
            try Task.checkCancellation()
            guard
                let check = try BlockedUploadGroupCheck(
                    account: account, exchange: exchange, observation: ticket.observation, in: tx),
                let current = try check.inspect(ticket)
            else { return nil }
            return try check.content(of: current)
        }
    }

    /// Drops every member of `ticket`, after the user explicitly chose to. Never sends,
    /// acknowledges, approves or unrevokes anything and never moves the cursor.
    ///
    /// In one write transaction: the group is found anew and must match the ticket exactly.
    /// Then its ops leave the outbox, its commands are recorded as cancelled, the rows show a
    /// newer edit that stays queued or the confirmed value, items created by the group go,
    /// and its sharing records are dropped. Every other op and record stays as it is. Copies
    /// that may have been posted are recorded as refused instead, so that the same command
    /// never copies again.
    ///
    /// - Returns: `false`, with nothing changed, when the ticket is stale, belongs to another
    ///   account or `isCurrent` turned `false`.
    /// - Throws: `CancellationError` when cancelled, with nothing changed.
    package func discardGroup(
        _ ticket: BlockedUploadGroup, user: String, exchange: EncryptedExchange,
        isCurrent: @Sendable @escaping () -> Bool
    ) async throws -> Bool {
        let account = SharedIntentAccount(accountID: accountID, server: server, user: user)
        do {
            let commands: Set<CommandID>? = try await store.write { tx in
                try Task.checkCancellation()
                guard isCurrent(),
                    let check = try BlockedUploadGroupCheck(
                        account: account, exchange: exchange, observation: ticket.observation, in: tx),
                    let current = try check.inspect(ticket)
                else { return nil }
                let commands = try check.apply(current)
                guard isCurrent() else { throw GroupDiscardSuperseded() }
                try Task.checkCancellation()
                return commands
            }
            guard let commands else { return false }
            recordDiscarded(commands)
            return true
        } catch is GroupDiscardSuperseded {
            return false
        }
    }
}

/// Rolls a discard back when it stopped being current mid-transaction.
private struct GroupDiscardSuperseded: Error {}

/// The checks every step of a group's recovery runs, always on one transaction of the
/// account's store. Any doubt means no group, and everything stays queued.
struct BlockedUploadGroupCheck {
    /// How many groups of one request are tried. A restore can revoke hundreds of edits, and
    /// the first group that qualifies is all a review needs.
    static let maximumCandidates = 16
    /// Every kind this client creates writes it, and the resolver takes it as proof of that.
    private static let creationField = "created_at"

    /// A group found in the store as it is now, and what discarding it leaves.
    struct Inspection {
        let ticket: BlockedUploadGroup
        fileprivate let ops: [PendingOp]
        fileprivate let rows: [RestoredRow]
        /// What each member's field holds afterwards.
        fileprivate let values: [RegisterKey: Data]
        fileprivate let removed: Set<EntityRef>
    }

    fileprivate enum RestoredRow {
        case task(TaskItem)
        case project(Project, deletedAt: Date?)
        case section(ProjectSection)
        case label(TaskLabel)
        case reminder(Reminder)
        case comment(TaskComment)
        /// The entity was created by the group.
        case removed(EntityRef)
        /// No row shows the entity.
        case unchanged
    }

    fileprivate struct RegisterKey: Hashable {
        let entity: EntityRef
        let field: String
    }

    /// Ops that were written together and are never split.
    private enum EditKey: Hashable {
        case command(CommandID)
        /// Without a command (a preference, or a register queued again after a restore): the
        /// fields of one entity with the same clock.
        case moment(EntityRef, ts: Int64, device: String, createdAt: Date)

        init(_ op: PendingOp) {
            if let command = op.commandID {
                self = .command(command)
            } else {
                self = .moment(op.entity, ts: op.ts, device: op.device, createdAt: op.createdAt)
            }
        }
    }

    private let tx: any LocalStoreTransaction
    private let account: SharedIntentAccount
    private let exchange: EncryptedExchange
    private let observation: MembershipObservation?
    private let checkpoint: SyncCheckpoint
    private let evidence: StoreScopeEvidence
    private let now: Date
    /// The shared projects of `observation`; `nil` unless it is fresh and the store applied it.
    private let projects: [String: MembershipObservation.Entry]?
    private let ledger: Data?
    private let intents: [String: SharedIntent]
    /// The whole outbox, in its order.
    private let pending: [PendingOp]
    private let byEdit: [EditKey: [PendingOp]]
    private let byEntity: [EntityRef: [PendingOp]]
    /// The ops whose value names an entity.
    private let references: [EntityRef: [PendingOp]]
    private let unsentMoves: UnsentMoves
    /// Where the server has the tasks: ``evidence`` without any queued move.
    private let confirmedPlaces: StoreScopeEvidence

    /// `nil` unless the store is the encrypted account's own and its sharing records are readable.
    init?(
        account: SharedIntentAccount, exchange: EncryptedExchange, observation: MembershipObservation?,
        in tx: any LocalStoreTransaction
    ) throws {
        guard account.isComplete,
            try tx.syncMetadata(BlockedTextDiscardCheck.encryptionMarkerKey)
                == BlockedTextDiscardCheck.encryptionMarkerValue
        else { return nil }
        let checkpoint = try tx.syncCheckpoint()
        let pending = try tx.pendingOps(.all, limit: nil)
        let evidence = try StoreScopeEvidence(tx, pending: pending)
        guard OutboxBatchPlanner.isClientDevice(checkpoint.deviceID),
            try evidence.storeAccountUserID() == account.user
        else { return nil }
        let ledger = try tx.syncMetadata(SharedIntentLedger.key)
        var intents: [String: SharedIntent] = [:]
        if let ledger {
            guard let stored = try? JSONDecoder().decode(SharedIntentLedger.Stored.self, from: ledger),
                stored.version == 1, stored.account == account
            else { return nil }
            intents = stored.intents
        }
        var references: [EntityRef: [PendingOp]] = [:]
        for op in pending {
            for entity in Self.entities(namedBy: op) { references[entity, default: []].append(op) }
        }
        let now = Date()
        let membership = try SharedIntentLedger.MembershipCheck(
            observation: observation, account: account, now: now,
            maximumAge: SharedIntentLedger.maximumObservationAge, tx: tx)
        self.tx = tx
        self.account = account
        self.exchange = exchange
        self.observation = observation
        self.checkpoint = checkpoint
        self.evidence = evidence
        self.now = now
        projects = membership.appliedProjects
        self.ledger = ledger
        self.intents = intents
        self.pending = pending
        byEdit = Dictionary(grouping: pending, by: EditKey.init)
        byEntity = Dictionary(grouping: pending, by: \.entity)
        self.references = references
        unsentMoves = try UnsentMoves.read(tx)
        confirmedPlaces = try StoreScopeEvidence(tx, pending: pending.filter { !UnsentMoves.isMove($0) })
    }

    // MARK: - Finding a group

    func first(in request: SyncRequest) throws -> Inspection? {
        let wanted = Set(request.ops.map(\.id))
        let planned = pending.filter { wanted.contains($0.id.rawValue) }
        let blocked = try reasons(for: planned)
        var tried: Set<OpID> = []
        var candidates = 0
        for op in planned {
            guard blocked[op.id] != nil, !tried.contains(op.id) else { continue }
            guard candidates < Self.maximumCandidates else { return nil }
            candidates += 1
            try Task.checkCancellation()
            let ops = try members(of: op)
            tried.formUnion(ops.map(\.id))
            // Judged alone, as every later step judges it.
            guard let reason = try reasons(for: [op])[op.id] else { continue }
            if let found = try inspect(ops, seed: op, reason: reason) { return found }
        }
        return nil
    }

    /// The group of `ticket` as the store holds it now, only if nothing it depends on changed.
    func inspect(_ ticket: BlockedUploadGroup) throws -> Inspection? {
        guard let seed = pending.first(where: { $0.id == ticket.seed }),
            let reason = try reasons(for: [seed])[seed.id],
            let found = try inspect(members(of: seed), seed: seed, reason: reason), found.ticket == ticket
        else { return nil }
        return found
    }

    /// Why each of `ops` can never be sent, by ID. The resolver, the ledger and the writer
    /// decide, as they do on sending. An op that is missing here is not proven blocked: it can
    /// be sent, or waits for evidence that may still arrive.
    private func reasons(for ops: [PendingOp]) throws -> [OpID: BlockedUploadGroup.Reason] {
        var wires: [(id: OpID, op: SyncOp)] = []
        for op in ops {
            guard let wire = OutboxBatchPlanner.wireOp(op, deviceID: checkpoint.deviceID) else { continue }
            wires.append((op.id, wire))
        }
        var reasons: [OpID: BlockedUploadGroup.Reason] = [:]
        let resolution = try resolve(wires.map { $0.op })
        var placed: [(id: OpID, op: SyncOp)] = []
        var crossing: Set<OpID> = []
        for wire in wires {
            switch resolution.decision(for: wire.op) {
            case .personal, .shared: placed.append(wire)
            case .blocked(.unsupportedEntity): reasons[wire.id] = .unsupported
            case .blocked(.crossesScopes): crossing.insert(wire.id)
            case .blocked: continue
            }
        }
        for op in ops where try crossing.contains(op.id) && isStray(op) { reasons[op.id] = .sharingNotApproved }
        // The ledger answers for a request that resolves as a whole.
        let scopes = try resolve(placed.map { $0.op })
        guard scopes.isResolved else { return reasons }
        let approval = try SharedIntentLedger.authorize(
            placed.map { $0.op }, resolution: scopes, pending: pending, account: account, observation: observation,
            now: now, in: tx)
        for (id, op) in placed {
            let isShared = scopes.decision(for: op) == .shared
            // Written for a shared project, personal now: a changed scope is not a verdict.
            guard isShared || intents[id.rawValue] == nil else { continue }
            if let refusal = refusal(of: op, scope: isShared ? .shared : .personal) {
                reasons[id] = refusal
                continue
            }
            switch approval.refusal(for: op) {
            case .projectRevoked? where intents[id.rawValue]?.revokedAt != nil, .intentMissing?:
                reasons[id] = .sharingNotApproved
            default:
                continue
            }
        }
        return reasons
    }

    private func resolve(_ ops: [SyncOp]) throws -> ScopeResolution {
        try EncryptedScopeResolver.resolve(ops, owner: account.user, evidence: evidence)
    }

    // MARK: Moves across a sharing boundary

    /// Whether `op` takes its task out of the scope the server has it in: the project it names, or
    /// the one the task is in, was shared while the move waited. The server accepts no such move,
    /// and the resolver never lets it leave. Only for a fresh observation, for two proven scopes and
    /// for a move that never left this device. A task that was made here has no confirmed place:
    /// it strays when the places it was given don't agree.
    private func isStray(_ op: PendingOp) throws -> Bool {
        guard projects != nil, UnsentMoves.isMove(op), op.status == .pending, intents[op.id.rawValue] == nil,
            unsentMoves.contains(op), let target = try scope(namedBy: op)
        else { return false }
        if try !tx.fieldRegisters(of: op.entity).isEmpty {
            guard let place = try scope(of: op.entity, confirmedPlaces) else { return false }
            return place.isShared != target.isShared
        }
        for other in byEntity[op.entity] ?? [] where UnsentMoves.isMove(other) && other.id != op.id {
            if Self.decode(other.value) == .null { continue }
            guard let place = try scope(namedBy: other) else { return false }
            if place.isShared != target.isShared { return true }
        }
        return false
    }

    /// Whether `op` puts its task in a section of the project that `move` took it to before.
    private func isSection(_ op: PendingOp, reachedBy move: PendingOp) throws -> Bool {
        guard op.field == TaskField.sectionID.rawValue, move.field == TaskField.projectID.rawValue,
            op.register.wins(over: move.register), let section = Self.entities(namedBy: op).first,
            let project = Self.entities(namedBy: move).first
        else { return false }
        return try tx.section(SectionID(section.id))?.projectID == ProjectID(project.id)
    }

    /// The scope `op`'s value leads to by itself, `nil` when it leads nowhere or is in doubt.
    private func scope(namedBy op: PendingOp) throws -> Place? {
        if let place = Self.entities(namedBy: op).first { return try scope(of: place, evidence) }
        // No project is the Inbox. No parent says nothing.
        guard op.field == TaskField.projectID.rawValue, Self.decode(op.value) == .null else { return nil }
        return Place(isShared: false, projects: [])
    }

    private struct Place {
        let isShared: Bool
        /// The shared projects it leads to.
        let projects: Set<String>
    }

    private func scope(of entity: EntityRef, _ evidence: StoreScopeEvidence) throws -> Place? {
        // Asks for the entity alone. The field decides nothing, and nothing is sent.
        let question = SyncOp(
            id: "scope", entity: entity.kind.rawValue, entityId: entity.id, field: "scope", value: .null, ts: 0,
            device: "")
        let resolution = try EncryptedScopeResolver.resolve([question], owner: account.user, evidence: evidence)
        switch resolution.decision(for: question) {
        case .personal: return Place(isShared: false, projects: [])
        case .shared:
            return Place(isShared: true, projects: resolution.sharedProjects(for: ScopeEntity(question)))
        case .blocked: return nil
        }
    }

    /// Whether taking `ops` out leaves each of `tasks` in one proven scope, or gone if `ops` made
    /// it. Not when a move among them may have been sent, a shared project is not understood, or a
    /// restore left one of the places open.
    private func canStay(_ tasks: Set<EntityRef>, without ops: [PendingOp]) throws -> Bool {
        guard let projects else { return false }
        let ids = Set(ops.map(\.id))
        let left = try StoreScopeEvidence(tx, pending: pending.filter { !ids.contains($0.id) })
        var places = tasks
        var reached: Set<String> = []
        for op in ops where UnsentMoves.isMove(op) {
            guard unsentMoves.contains(op) else { return false }
            places.formUnion(Self.entities(namedBy: op))
            if let place = try scope(namedBy: op) { reached.formUnion(place.projects) }
        }
        for task in tasks {
            if try tx.fieldRegisters(of: task).isEmpty, (byEntity[task] ?? []).allSatisfy({ ids.contains($0.id) }) {
                continue
            }
            guard let place = try scope(of: task, left) else { return false }
            reached.formUnion(place.projects)
        }
        places.formUnion(reached.map { EntityRef(kind: .project, id: $0) })
        let open = try RestoreProtection.unplacedEntities(in: tx)
            .union(RestoreProtection.protectedEntities(in: tx)).union(RestoreProtection.undecidedProjects(in: tx))
        return places.isDisjoint(with: open)
            && reached.allSatisfy { id in
                guard let entry = projects[id], entry.ownerID != nil, let role = entry.role else { return false }
                return SharedIntentLedger.knownRoles.contains(ProjectRole(role))
            }
    }

    /// Asks the writer itself. The copy it seals is dropped, nothing is sent.
    private func refusal(of op: SyncOp, scope: EncryptedExchange.Scope) -> BlockedUploadGroup.Reason? {
        let single = SyncRequest(device: checkpoint.deviceID, cursor: checkpoint.cursor, ops: [op])
        do {
            _ = try exchange.sending(single) { $0 == op ? scope : .unresolved }
            return nil
        } catch EncryptedExchange.Failure.valueTooLarge {
            return .tooLarge
        } catch EncryptedExchange.Failure.unsupportedWrite, EncryptedExchange.Failure.invalidContent {
            return .unsupported
        } catch {
            return nil
        }
    }

    /// The smallest set of queued ops that holds `seed` and can leave the outbox alone:
    /// - a command goes whole, and so does what was written together without one;
    /// - an earlier edit of the same field goes too: it would come back in place of the one
    ///   removed, and be sent;
    /// - a later edit of the same field goes only when it can never be sent either. One that
    ///   can be sent stays queued and keeps showing;
    /// - with the creation of an item the server never confirmed goes every other change of
    ///   that item, and every change that refers to it;
    /// - with a move across a sharing boundary go the other ones of that task, and the sections
    ///   it was put in there afterwards.
    private func members(of seed: PendingOp) throws -> [PendingOp] {
        var scheduled: Set<OpID> = [seed.id]
        var expanded: Set<EditKey> = []
        var isBlocked: [OpID: Bool] = [:]
        var members: [PendingOp] = []
        var open = [seed]
        // A large command can contain repeated edits and reference its own creations.
        // Keep only one copy of each operation on the work list.
        func enqueue(_ ops: [PendingOp]) {
            for op in ops where scheduled.insert(op.id).inserted { open.append(op) }
        }
        while let op = open.popLast() {
            try Task.checkCancellation()
            members.append(op)
            let edit = EditKey(op)
            if expanded.insert(edit).inserted { enqueue(byEdit[edit] ?? []) }
            // A refused op never shows and is never sent again.
            let others = (byEntity[op.entity] ?? []).filter {
                $0.field == op.field && $0.id != op.id && !$0.status.isRejected
            }
            if !others.isEmpty {
                let confirmed = try tx.fieldRegister(op.entity, field: op.field)
                enqueue(
                    others.filter { other in
                        op.register.wins(over: other.register)
                            && (confirmed.map { other.register.wins(over: $0) } ?? true)
                    })
                let later = others.filter { $0.register.wins(over: op.register) }
                let unjudged = later.filter { isBlocked[$0.id] == nil }
                let blocked = try reasons(for: unjudged)
                for other in unjudged { isBlocked[other.id] = blocked[other.id] != nil }
                enqueue(later.filter { isBlocked[$0.id] == true })
            }
            if op.field == Self.creationField, try tx.fieldRegisters(of: op.entity).isEmpty {
                enqueue(byEntity[op.entity] ?? [])
                enqueue(references[op.entity] ?? [])
            }
            if try isStray(op) {
                enqueue(try (byEntity[op.entity] ?? []).filter { try isStray($0) || isSection($0, reachedBy: op) })
            }
        }
        return members.sorted { $0.sequence < $1.sequence }
    }

    /// The entities `op`'s value names by ID.
    static func entities(namedBy op: PendingOp) -> [EntityRef] {
        entities(in: decode(op.value), field: op.field, of: op.entity.kind)
    }

    private static func entities(in value: JSONValue?, field: String, of kind: EntityKind) -> [EntityRef] {
        let target: EntityKind
        switch field {
        case "project_id": target = .project
        case "section_id": target = .section
        case "task_id", "series_id": target = .task
        case "today_manual_order" where kind == UserPreferences.entity.kind: target = .task
        case "parent_id": target = kind
        case "labels": target = .label
        default: return []
        }
        switch value {
        case .string(let id)?:
            return [EntityRef(kind: target, id: id)]
        case .array(let items)?:
            return items.compactMap {
                guard case .string(let id) = $0 else { return nil }
                return EntityRef(kind: target, id: id)
            }
        default:
            return []
        }
    }

    // MARK: - Checking a group

    /// The ticket for exactly `ops`, or `nil` unless every condition holds:
    /// - every member is pending (a failed one needs Retry first, a refused one has its own
    ///   notice), readable and from this device, or an exact copy of a confirmed register;
    /// - every member is personal, of a kind the transport does not write, or in the one
    ///   shared project it leads to. For that project a fresh observation the store applied
    ///   names an owner and a known role, and a recorded approval has to be for this op, this
    ///   project and this owner. A task that two scopes claim has to be in one of them once the
    ///   group is gone (``canStay(_:without:)``);
    /// - every row can be derived again from what the server confirmed and what stays queued,
    ///   and no value that comes back is an unreadable placeholder.
    private func inspect(
        _ ops: [PendingOp], seed: PendingOp, reason: BlockedUploadGroup.Reason
    ) throws -> Inspection? {
        guard let isShared = try sharing(of: ops), let restored = try restoration(without: ops) else { return nil }
        let observation = isShared ? self.observation : nil

        var seal = DiscardSeal()
        func utf8(_ text: String) -> Data { Data(text.utf8) }
        func number(_ value: Int64) -> Data { utf8(String(value)) }
        func fields(_ op: PendingOp) -> [Data] {
            [
                utf8(op.id.rawValue), utf8(op.commandID.map { "c:" + $0.rawValue } ?? "-"),
                utf8(op.entity.kind.rawValue), utf8(op.entity.id), utf8(op.field), op.value, number(op.ts),
                utf8(op.device), number(op.sequence), number(JSONCoding.milliseconds(op.createdAt)),
                number(Int64(op.attempts)), utf8(String(describing: op.status)),
            ]
        }
        seal.add("dayline.discard-blocked-group.v1", [utf8(String(describing: reason)), utf8(seed.id.rawValue)])
        seal.add("account", [utf8(account.accountID), utf8(account.server.absoluteString), utf8(account.user)])
        seal.add(
            "checkpoint",
            [
                utf8(checkpoint.deviceID), number(checkpoint.cursor),
                utf8(checkpoint.generation.map { "g:" + $0 } ?? "-"),
            ])
        for op in ops { seal.add("op", fields(op)) }
        let ids = Set(ops.map(\.id))
        for entity in Set(ops.map(\.entity)).sorted() {
            seal.add("entity", [utf8(entity.kind.rawValue), utf8(entity.id), try storedRow(entity)])
            for register in try tx.fieldRegisters(of: entity).sorted(by: { $0.field < $1.field }) {
                let parts = [utf8(register.field), register.value, number(register.ts), utf8(register.device)]
                seal.add("register", parts)
            }
            for op in byEntity[entity] ?? [] where !ids.contains(op.id) { seal.add("stays", fields(op)) }
        }
        let shared = try evidence.sharedProjectIDs()
        seal.add("shared", shared.map { [Data([1])] + $0.sorted().map(utf8) } ?? [Data([0])])
        seal.add("ledger", [ledger.map { Data([1]) + $0 } ?? Data([0])])
        if let observation, let projects = observation.projects {
            seal.add("observation", [utf8(observation.user), number(observation.observedAt)])
            for (id, entry) in projects.sorted(by: { $0.key < $1.key }) {
                let role = entry.role.map { "r:" + $0 } ?? "-"
                let owner = entry.ownerID.map { "o:" + $0 } ?? "-"
                seal.add("membership", [utf8(id), utf8(role), utf8(owner)])
            }
        }
        let ticket = BlockedUploadGroup(
            reason: reason, isShared: isShared, opIDs: ops.map(\.id), seed: seed.id, observation: observation,
            seal: seal.finalize())
        return Inspection(
            ticket: ticket, ops: ops, rows: restored.rows, values: restored.values, removed: restored.removed)
    }

    /// Whether a member is shared, or `nil` when one of them is in doubt.
    private func sharing(of ops: [PendingOp]) throws -> Bool? {
        var wires: [SyncOp] = []
        for op in ops {
            guard op.status == .pending, let wire = OutboxBatchPlanner.wireOp(op, deviceID: checkpoint.deviceID)
            else { return nil }
            if op.device != checkpoint.deviceID {
                // Queued again after a server restore. The register keeps the same value.
                guard try tx.fieldRegister(op.entity, field: op.field) == op.register else { return nil }
            }
            wires.append(wire)
        }
        let resolution = try resolve(wires)
        var sharedProject: String?
        var hasIntent = false
        var crossing: Set<EntityRef> = []
        for (op, wire) in zip(ops, wires) {
            let intent = intents[op.id.rawValue]
            switch resolution.decision(for: wire) {
            case .personal, .blocked(.unsupportedEntity):
                guard intent == nil else { return nil }
            case .shared:
                let reached = resolution.sharedProjects(for: ScopeEntity(wire))
                guard reached.count == 1, let project = reached.first, let observation,
                    sharedProject == nil || sharedProject == project,
                    let entry = projects?[project], let owner = entry.ownerID,
                    let role = entry.role.map({ ProjectRole($0) }), SharedIntentLedger.knownRoles.contains(role)
                else { return nil }
                sharedProject = project
                // The server's log can name no project of a task (``UnfiledTasks``). Then nothing
                // but the waiting move leads to the shared one, and the resolver sees no conflict.
                if UnsentMoves.isMove(op), try !tx.fieldRegisters(of: op.entity).isEmpty,
                    try scope(of: op.entity, confirmedPlaces)?.isShared != true
                {
                    crossing.insert(op.entity)
                }
                guard let intent else { continue }
                hasIntent = true
                guard intent.matches(op), intent.projectID == project, intent.ownerID == owner,
                    intent.recordedAt > 0
                else { return nil }
                if let revokedAt = intent.revokedAt {
                    guard revokedAt >= intent.recordedAt, revokedAt <= observation.observedAt else { return nil }
                }
            case .blocked(.crossesScopes) where op.entity.kind == .task:
                guard intent == nil else { return nil }
                crossing.insert(op.entity)
            case .blocked:
                return nil
            }
        }
        if !crossing.isEmpty {
            guard try canStay(crossing, without: ops) else { return nil }
        }
        let isShared = sharedProject != nil || !crossing.isEmpty
        guard hasIntent else { return isShared }
        // Reconciliation after the discard must not drop any unrelated record.
        var queued: [String: PendingOp] = [:]
        for op in pending {
            guard queued.updateValue(op, forKey: op.id.rawValue) == nil else { return nil }
        }
        for (id, intent) in intents {
            guard intent.opID == id, let op = queued[id], intent.matches(op) else { return nil }
        }
        return isShared
    }

    // MARK: - What is left

    /// Every row as it follows from the registers and the ops that stay, or `nil` when one
    /// cannot be derived. Writes nothing.
    private func restoration(
        without ops: [PendingOp]
    ) throws -> (rows: [RestoredRow], values: [RegisterKey: Data], removed: Set<EntityRef>)? {
        let ids = Set(ops.map(\.id))
        let members = Dictionary(grouping: ops, by: \.entity)
        var rows: [RestoredRow] = []
        var values: [RegisterKey: Data] = [:]
        var removed: Set<EntityRef> = []
        for entity in members.keys.sorted() {
            let fields = Set((members[entity] ?? []).map(\.field))
            let registers = try tx.fieldRegisters(of: entity)
            let left = (byEntity[entity] ?? []).filter { !ids.contains($0.id) }
            if registers.isEmpty, left.isEmpty {
                if fields.contains(Self.creationField) {
                    rows.append(.removed(entity))
                    removed.insert(entity)
                } else if try storedRow(entity) != Self.noRow {
                    // Nothing says where this row came from, so nothing says what it was.
                    return nil
                }
                continue
            }
            var winners = RowMaterializer.winners(registers: registers, pending: left)
            // The row's defaults follow the oldest clock. A filled-in value must not move it.
            let oldest = winners.values.map(\.ts).min() ?? 0
            for field in fields where winners[field] == nil {
                switch Self.absentValue(of: field, kind: entity.kind) {
                case .value(let json):
                    winners[field] = FieldRegister(
                        entity: entity, field: field, value: Data(json.utf8), ts: oldest, device: "")
                case .derived:
                    continue
                case .unknown:
                    // The server's log can prove the Inbox (``UnfiledTasks``).
                    guard entity.kind == .task, field == TaskField.projectID.rawValue,
                        try evidence.isKnownWithoutProject(
                            ScopeEntity(kind: entity.kind.rawValue, id: entity.id))
                    else { return nil }
                    winners[field] = FieldRegister(
                        entity: entity, field: field, value: Data("null".utf8), ts: oldest, device: "")
                }
            }
            for field in fields {
                guard let value = winners[field]?.value else { continue }
                if case .string(let text)? = Self.decode(value), text.hasPrefix("enc:") { return nil }
                values[RegisterKey(entity: entity, field: field)] = value
            }
            guard let row = try restoredRow(entity, winners: winners, fields: fields) else { return nil }
            rows.append(row)
        }
        return (rows, values, removed)
    }

    /// What a field without a register and without a queued edit reads as.
    private enum Absent {
        /// Its default, as wire JSON.
        case value(String)
        /// It has no column of its own, or its default follows from the other fields.
        case derived
        /// It is required: without a confirmed value there is nothing to go back to.
        case unknown
    }

    /// The defaults of upstream docs/sync.md v1.15.0, "Schema (v1)".
    private static func absentValue(of field: String, kind: EntityKind) -> Absent {
        switch kind {
        case .task:
            guard let field = TaskField(rawValue: field) else { return .derived }
            switch field {
            case .title, .projectID: return .unknown
            case .description, .sector: return .value(#""""#)
            case .labels: return .value("[]")
            case .priority: return .value(String(TaskItem.defaultPriority))
            case .evening: return .value("false")
            case .due, .completedAt, .deletedAt, .sectionID, .parentID, .deadline, .start, .location, .dayPart,
                .workspaceID, .assigneeID, .estimateMinutes:
                return .value("null")
            case .createdAt, .position: return .derived
            }
        case .project:
            guard let field = ProjectField(rawValue: field) else { return .derived }
            switch field {
            case .name, .position: return .unknown
            case .archived: return .value("false")
            case .color, .parentID, .deletedAt, .workspaceID: return .value("null")
            }
        case .section:
            guard let field = SectionField(rawValue: field) else { return .derived }
            switch field {
            case .name, .projectID: return .unknown
            case .color, .deletedAt: return .value("null")
            case .position, .createdAt: return .derived
            }
        case .label:
            guard let field = LabelField(rawValue: field) else { return .derived }
            switch field {
            case .name: return .unknown
            case .color, .deletedAt, .workspaceID: return .value("null")
            case .position, .createdAt: return .derived
            }
        case .reminder:
            guard let field = ReminderField(rawValue: field) else { return .derived }
            switch field {
            case .taskID, .kind: return .unknown
            case .offsetMinutes, .fireAt, .radiusMeters, .deliveredAt, .dismissedAt, .createdAt, .deletedAt:
                return .value("null")
            }
        case .comment:
            guard let field = CommentField(rawValue: field) else { return .derived }
            switch field {
            case .taskID, .authorID, .body: return .unknown
            case .parentID, .createdAt, .editedAt, .deletedAt, .guestName: return .value("null")
            case .mentions: return .derived
            }
        case .place:
            // This client never writes one.
            return .unknown
        default:
            return .derived
        }
    }

    private func restoredRow(
        _ entity: EntityRef, winners: [String: FieldRegister], fields: Set<String>
    ) throws -> RestoredRow? {
        switch entity.kind {
        case .task:
            let id = TaskID(entity.id)
            guard let current = try tx.task(id) else { return .unchanged }
            let (row, skipped) = RowMaterializer.task(id, current: current, winners: winners)
            guard let row, fields.isDisjoint(with: skipped) else { return nil }
            return .task(row)
        case .project:
            let id = ProjectID(entity.id)
            guard let current = try tx.project(id) else { return .unchanged }
            let (row, deletedAt, skipped) = RowMaterializer.project(
                id, current: current, currentDeletedAt: try tx.projectDeletedAt(id), winners: winners)
            guard let row, fields.isDisjoint(with: skipped) else { return nil }
            return .project(row, deletedAt: deletedAt)
        case .section:
            let id = SectionID(entity.id)
            guard let current = try tx.section(id) else { return .unchanged }
            let (row, skipped) = RowMaterializer.section(id, current: current, winners: winners)
            guard let row, fields.isDisjoint(with: skipped) else { return nil }
            return .section(row)
        case .label:
            let id = LabelID(entity.id)
            guard let current = try tx.label(id) else { return .unchanged }
            let (row, skipped) = RowMaterializer.label(id, current: current, winners: winners)
            guard let row, fields.isDisjoint(with: skipped) else { return nil }
            return .label(row)
        case .reminder:
            let id = ReminderID(entity.id)
            guard let current = try tx.reminder(id) else { return .unchanged }
            let (row, skipped) = RowMaterializer.reminder(id, current: current, winners: winners)
            guard let row, fields.isDisjoint(with: skipped) else { return nil }
            return .reminder(row)
        case .comment:
            let id = CommentID(entity.id)
            guard let current = try tx.comment(id) else { return .unchanged }
            let (row, skipped) = RowMaterializer.comment(id, current: current, winners: winners)
            guard let row, fields.isDisjoint(with: skipped) else { return nil }
            return .comment(row)
        case .place:
            return try tx.place(PlaceID(entity.id)) == nil ? .unchanged : nil
        default:
            return .unchanged
        }
    }

    private static let noRow = Data()

    /// The entity's row as stored, or ``noRow``.
    private func storedRow(_ entity: EntityRef) throws -> Data {
        switch entity.kind {
        case .task: return try tx.task(TaskID(entity.id)).map { JSONCoding.encode($0) } ?? Self.noRow
        case .project:
            let id = ProjectID(entity.id)
            guard let row = try tx.project(id) else { return Self.noRow }
            let deletedAt = try tx.projectDeletedAt(id).map(JSONCoding.milliseconds)
            return JSONCoding.encode(row) + JSONCoding.encode(deletedAt)
        case .section: return try tx.section(SectionID(entity.id)).map { JSONCoding.encode($0) } ?? Self.noRow
        case .label: return try tx.label(LabelID(entity.id)).map { JSONCoding.encode($0) } ?? Self.noRow
        case .place: return try tx.place(PlaceID(entity.id)).map { JSONCoding.encode($0) } ?? Self.noRow
        case .reminder:
            return try tx.reminder(ReminderID(entity.id)).map { JSONCoding.encode($0) } ?? Self.noRow
        case .comment: return try tx.comment(CommentID(entity.id)).map { JSONCoding.encode($0) } ?? Self.noRow
        default: return Self.noRow
        }
    }

    // MARK: - Review

    func content(of inspection: Inspection) throws -> BlockedUploadContent {
        var edits: [BlockedUploadContent.Edit] = []
        var positions: [EditKey: Int] = [:]
        for op in inspection.ops {
            let value = Self.decode(op.value) ?? .null
            let restored = inspection.values[RegisterKey(entity: op.entity, field: op.field)].flatMap(Self.decode)
            let change = BlockedUploadContent.Change(
                id: op.id.rawValue, kind: op.entity.kind.rawValue, itemID: op.entity.id,
                itemName: try name(of: op.entity), field: op.field, value: value,
                names: try names(in: value, field: op.field, of: op.entity.kind), restored: restored,
                restoredNames: try names(in: restored, field: op.field, of: op.entity.kind),
                removesItem: inspection.removed.contains(op.entity))
            let key = EditKey(op)
            if let position = positions[key] {
                edits[position].changes.append(change)
            } else {
                positions[key] = edits.count
                edits.append(BlockedUploadContent.Edit(createdAt: op.createdAt, changes: [change]))
            }
        }
        return BlockedUploadContent(edits: edits)
    }

    /// An item without a readable name shows its ID, so that nothing is left out.
    private func names(in value: JSONValue?, field: String, of kind: EntityKind) throws -> [String] {
        try Self.entities(in: value, field: field, of: kind).map { try name(of: $0) ?? $0.id }
    }

    private func name(of entity: EntityRef) throws -> String? {
        let name: String?
        switch entity.kind {
        case .task: name = try tx.task(TaskID(entity.id))?.title
        case .project: name = try tx.project(ProjectID(entity.id))?.name
        case .section: name = try tx.section(SectionID(entity.id))?.name
        case .label: name = try tx.label(LabelID(entity.id))?.name
        case .place: name = try tx.place(PlaceID(entity.id))?.name
        case .reminder, .comment:
            let queued = (byEntity[entity] ?? []).last { $0.field == "task_id" }?.value
            guard let link = try queued ?? tx.fieldRegister(entity, field: "task_id")?.value,
                case .string(let task)? = Self.decode(link)
            else { return nil }
            name = try tx.task(TaskID(task))?.title
        default: name = nil
        }
        guard let name, !name.isEmpty, !name.hasPrefix("enc:") else { return nil }
        return name
    }

    // MARK: - Discarding

    /// Removes the members and writes what is left. Throws, so the caller's transaction rolls
    /// back, if a command would be split or an unrelated sharing record would change.
    func apply(_ inspection: Inspection) throws -> Set<CommandID> {
        let ids = Set(inspection.ops.map(\.id))
        let records = try SharedIntentLedger.intents(for: account, in: tx)
        let commands = Set(inspection.ops.compactMap(\.commandID))
        // Refused, not cancelled: a cancelled command may be performed again.
        let copies = try possiblyPostedCopies(in: inspection.ops, records: records)
        try tx.markOpsRejected(copies.map { OpRejection(opID: $0.id, reason: "forbidden") })
        try tx.removePendingOps(inspection.ops.map(\.id))
        for command in commands {
            guard try tx.pendingOps(.command(command), limit: 1).isEmpty else {
                throw EncryptedExchange.Failure.unresolvedScope
            }
        }
        try tx.cancelIfEmpty(commands.subtracting(copies.compactMap(\.commandID)))
        for row in inspection.rows {
            switch row {
            case .task(let task): try tx.upsertTask(task)
            case .project(let project, let deletedAt):
                try tx.upsertProject(project)
                try tx.setProjectDeletedAt(project.id, deletedAt)
            case .section(let section): try tx.upsertSection(section)
            case .label(let label): try tx.upsertLabel(label)
            case .reminder(let reminder): try tx.upsertReminder(reminder)
            case .comment(let comment): try tx.upsertComment(comment)
            case .removed(let entity): try tx.purge(entity)
            case .unchanged: continue
            }
        }
        let kept = records.filter { !ids.contains(OpID($0.opID)) }
        guard kept.count < records.count else { return commands }
        let reconciled = try SharedIntentLedger.reconcile(account: account, observation: nil, in: tx)
        let expected = SharedIntentLedger.Reconciliation(
            dropped: records.count - kept.count, revoked: 0, reset: false)
        guard reconciled == expected, try SharedIntentLedger.intents(for: account, in: tx) == kept else {
            throw EncryptedExchange.Failure.unresolvedScope
        }
        return commands
    }

    /// The ops of every command that copied content into a shared project with the user's
    /// consent and may have been posted. Its answer can be lost, and a pull leaves out what
    /// this device sent, so nothing here would ever show a copy that arrived.
    ///
    /// One attempted op is enough for the whole command: an earlier part of it may be gone
    /// from the outbox because the server has it. So is a refusal recorded before. Attempts
    /// also count requests that ended before they were posted, and the store cannot tell.
    private func possiblyPostedCopies(in ops: [PendingOp], records: [SharedIntent]) throws -> [PendingOp] {
        let copied = Set(
            records.compactMap { record -> String? in
                guard case .disclosedPersonal = record.origin else { return nil }
                return record.opID
            })
        var result: [PendingOp] = []
        for (command, members) in Dictionary(grouping: ops, by: \.commandID) {
            guard let command, members.contains(where: { copied.contains($0.id.rawValue) }) else { continue }
            var mayBePosted = members.contains { $0.attempts > 0 }
            if case .rejected? = try tx.commandRecord(command).outcome { mayBePosted = true }
            if mayBePosted { result += members }
        }
        return result
    }

    private static func decode(_ data: Data) -> JSONValue? {
        try? JSONDecoder().decode(JSONValue.self, from: data)
    }
}
#endif
