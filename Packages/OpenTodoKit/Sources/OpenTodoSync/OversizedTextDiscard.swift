#if DEBUG && canImport(CryptoKit)
import CryptoKit
import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence

/// The user's explicit choice to drop one queued title or description edit (issue #81) that
/// can never be sent: either a private edit too large once sealed, as
/// ``EncryptedOutbox/prepareDiscard(_:user:exchange:)`` found it, or a shared edit whose
/// intent a fresh observation revoked, as
/// ``EncryptedOutbox/prepareRevokedDiscard(_:user:observation:exchange:)`` found it.
///
/// Opaque: it holds no text, no key and no plain digest of either. Everything it binds (the
/// account, server and user; the op; the confirmed register; the checkpoint; the task's
/// registers, row and outbox; the encryption marker; the intent ledger; for a revoked
/// shared edit the observation's IDs, roles, owners and time) is sealed into one HMAC under
/// a key that lives only in this process, so a ticket is worthless outside it and stale as
/// soon as any bound state changes. ``EncryptedOutbox/discard(_:user:exchange:isCurrent:)``
/// recomputes it from the store and acts only on an exact match.
package struct OversizedTextDiscard: Sendable, Equatable {
    /// `true` for the title, `false` for the description.
    package let isTitle: Bool
    package let taskID: TaskID
    /// `true` for a shared edit whose intent was revoked, `false` for an oversized private one.
    package let isRevokedShared: Bool
    let opID: OpID
    /// The observation a revoked shared edit was found with, checked again on discarding.
    /// Project IDs, roles, owner IDs and a time only: no names, no content.
    fileprivate let observation: MembershipObservation?
    private let seal: Data

    fileprivate init(isTitle: Bool, taskID: TaskID, opID: OpID, observation: MembershipObservation?, seal: Data) {
        self.isTitle = isTitle
        self.taskID = taskID
        self.isRevokedShared = observation != nil
        self.opID = opID
        self.observation = observation
        self.seal = seal
    }
}

/// The checks both steps of a discard run, always in one transaction of the account's store.
enum OversizedTextDiscardCheck {
    /// `sync_meta` key of the encrypted-account marker (`AccountBoundDatabase.encryptionMarker`
    /// in OpenTodoRepository), and the only value it is ever written with.
    static let encryptionMarkerKey = "requires_encrypted_sync"
    static let encryptionMarkerValue = Data([1])

    /// Lives only as long as the process: a ticket never outlives it.
    private static let sealKey = SymmetricKey(size: .bits256)

    /// Which edit a ticket is for. The two never share a check that decides the scope.
    enum Purpose {
        /// Private only: the writer refuses the sealed value as too large.
        case oversized(EncryptedExchange)
        /// Shared only: the edit's intent was revoked and `observation` proves it.
        case revokedShared(MembershipObservation)
    }

    /// The roles whose permissions this client knows (as ``SharedIntentLedger`` revokes).
    private static let knownRoles: Set<ProjectRole> = [.owner, .admin, .editor, .viewer]

    /// The ticket for the ticket's own purpose, recomputed from the store.
    static func inspect(
        _ ticket: OversizedTextDiscard, account: SharedIntentAccount, exchange: EncryptedExchange,
        in tx: any LocalStoreTransaction
    ) throws -> OversizedTextDiscard? {
        let purpose: Purpose
        switch (ticket.isRevokedShared, ticket.observation) {
        case (false, nil): purpose = .oversized(exchange)
        case (true, let observation?): purpose = .revokedShared(observation)
        default: return nil
        }
        return try inspect(ticket.opID, account: account, purpose: purpose, in: tx)
    }

    /// The ticket for exactly `opID`, or `nil` unless every condition holds:
    /// - the store is marked encrypted, records `account.user` and its applied memberships;
    /// - `opID` is the one and only queued op of its task and of its command: a pending
    ///   title or description edit from this device, a JSON string that is no envelope;
    /// - the task is a live row the server confirmed;
    /// - the server confirmed a prior plaintext value or explicitly absent notes,
    ///   and no register of the task's text is an encrypted placeholder;
    /// - the row still shows the queued value;
    /// - for ``Purpose/oversized(_:)``: the task is personal on every confirmed and queued
    ///   relationship, reaching no shared project, with no recorded sharing intent, and the
    ///   actual writer refuses the value as too large once sealed;
    /// - for ``Purpose/revokedShared(_:)``: see ``revokedSharedScope(_:op:wire:row:account:observation:evidence:pending:in:)``.
    static func inspect(
        _ opID: OpID, account: SharedIntentAccount, purpose: Purpose, in tx: any LocalStoreTransaction
    ) throws -> OversizedTextDiscard? {
        guard account.isComplete, try tx.syncMetadata(encryptionMarkerKey) == encryptionMarkerValue else {
            return nil
        }
        let checkpoint = try tx.syncCheckpoint()
        let pending = try tx.pendingOps(.all, limit: nil)
        let evidence = try StoreScopeEvidence(tx, pending: pending)
        guard try evidence.storeAccountUserID() == account.user, let shared = try evidence.sharedProjectIDs() else {
            return nil
        }

        // The op: unique, pending, from this device, a simple text edit.
        let matching = pending.filter { $0.id == opID }
        guard matching.count == 1, let op = matching.first, op.entity.kind == .task,
            let field = TaskField(rawValue: op.field), field == .title || field == .description,
            op.status == .pending, op.attempts > 0, op.commandID != nil, op.device == checkpoint.deviceID,
            OutboxBatchPlanner.isClientDevice(op.device),
            case .string(let text)? = decode(op.value), !text.hasPrefix("enc:"),
            let wire = OutboxBatchPlanner.wireOp(op, deviceID: checkpoint.deviceID), wire.device == op.device
        else { return nil }
        let entity = op.entity
        let taskID = TaskID(entity.id)

        // Nothing else waits for the task or the command: no creation, correction, move,
        // held, failed or refused op.
        guard pending.allSatisfy({ $0.id == op.id || ($0.entity != entity && !sameCommand($0, op)) }) else {
            return nil
        }

        // A live task the server confirmed, its row still showing the queued value.
        guard let row = try tx.task(taskID), !row.isDeleted, row.id == taskID,
            decode(field.value(of: row)) == .string(text)
        else { return nil }
        let registers = try tx.fieldRegisters(of: entity).sorted { $0.field < $1.field }
        guard !registers.isEmpty, registers.allSatisfy({ $0.entity == entity }) else { return nil }
        for textField in [TaskField.title, .description] {
            if let register = registers.first(where: { $0.field == textField.rawValue }) {
                switch decode(register.value) {
                case .string(let value)?:
                    guard !value.hasPrefix("enc:"), textField != .title || !value.isEmpty else { return nil }
                case .null? where textField == .description:
                    break
                default:
                    return nil
                }
            }
        }
        // The prior plaintext the server confirmed, beaten only by this edit.
        guard let confirmed = registers.first(where: { $0.field == op.field }),
            confirmed.ts < op.ts, op.register.wins(over: confirmed)
        else { return nil }

        let single = SyncRequest(device: checkpoint.deviceID, cursor: checkpoint.cursor, ops: [wire])
        let ledger = try tx.syncMetadata(SharedIntentLedger.key)
        let observation: MembershipObservation?
        switch purpose {
        case .oversized(let exchange):
            guard
                try personalScope(
                    op, wire: wire, single: single, row: row, shared: shared, ledger: ledger, account: account,
                    evidence: evidence, pending: pending, exchange: exchange, in: tx)
            else { return nil }
            observation = nil
        case .revokedShared(let seen):
            guard
                try revokedSharedScope(
                    op, wire: wire, row: row, account: account, observation: seen, evidence: evidence,
                    pending: pending, in: tx)
            else { return nil }
            observation = seen
        }

        var mac = HMAC<SHA256>(key: sealKey)
        func add(_ tag: String, _ parts: [Data]) {
            for part in [Data(tag.utf8)] + parts {
                withUnsafeBytes(of: UInt64(part.count).bigEndian) { mac.update(data: Data($0)) }
                mac.update(data: part)
            }
        }
        func utf8(_ text: String) -> Data { Data(text.utf8) }
        func number(_ value: Int64) -> Data { utf8(String(value)) }
        add(observation == nil ? "dayline.discard-oversized-text.v1" : "dayline.discard-revoked-shared-text.v1", [])
        add("account", [utf8(account.accountID), utf8(account.server.absoluteString), utf8(account.user)])
        add("marker", [encryptionMarkerValue])
        add(
            "checkpoint",
            [
                utf8(checkpoint.deviceID), number(checkpoint.cursor),
                utf8(checkpoint.generation.map { "g:" + $0 } ?? "-"),
            ])
        add(
            "op",
            [
                utf8(op.id.rawValue), utf8(op.commandID.map { "c:" + $0.rawValue } ?? "-"), utf8(entity.kind.rawValue),
                utf8(entity.id), utf8(op.field), op.value, number(op.ts), utf8(op.device), number(op.sequence),
                number(JSONCoding.milliseconds(op.createdAt)),
            ])
        add("confirmed", [confirmed.value, number(confirmed.ts), utf8(confirmed.device)])
        for register in registers {
            add("register", [utf8(register.field), register.value, number(register.ts), utf8(register.device)])
        }
        add("row", TaskField.allCases.map { utf8($0.rawValue) + Data([0]) + $0.value(of: row) })
        add("shared", shared.sorted().map(utf8))
        add("ledger", [ledger.map { Data([1]) + $0 } ?? Data([0])])
        if let observation, let projects = observation.projects {
            add("observation", [utf8(observation.user), number(observation.observedAt)])
            for (id, entry) in projects.sorted(by: { $0.key < $1.key }) {
                add(
                    "membership",
                    [utf8(id), utf8(entry.role.map { "r:" + $0 } ?? "-"), utf8(entry.ownerID.map { "o:" + $0 } ?? "-")])
            }
        }
        return OversizedTextDiscard(
            isTitle: field == .title, taskID: taskID, opID: op.id, observation: observation, seal: Data(mac.finalize()))
    }

    /// Personal on every relationship, alone and reaching no shared project, with no sharing
    /// intent for the op or the task, whatever its state; and the writer that would send it,
    /// not an estimate, proves it can never fit.
    private static func personalScope(
        _ op: PendingOp, wire: SyncOp, single: SyncRequest, row: TaskItem, shared: Set<String>, ledger: Data?,
        account: SharedIntentAccount, evidence: StoreScopeEvidence, pending: [PendingOp], exchange: EncryptedExchange,
        in tx: any LocalStoreTransaction
    ) throws -> Bool {
        let alone = try EncryptedScopeResolver.resolve([wire], owner: account.user, evidence: evidence)
        guard alone.isResolved, alone.decision(for: wire) == .personal,
            alone.sharedProjects(for: ScopeEntity(wire)).isEmpty,
            row.projectID.map({ !shared.contains($0.rawValue) }) ?? true,
            try evidence.isConfirmed(ScopeEntity(wire))
        else { return false }
        if let ledger {
            guard let stored = try? JSONDecoder().decode(SharedIntentLedger.Stored.self, from: ledger),
                stored.version == 1, stored.account == account,
                !stored.intents.contains(where: { $0.key == op.id.rawValue || $0.value.opID == op.id.rawValue }),
                !stored.intents.values.contains(where: { $0.entity == ScopeEntity(wire) })
            else { return false }
        }
        let checked = try SharedIntentLedger.authorize(
            [wire], resolution: alone, pending: pending, account: account, observation: nil, now: Date(), in: tx)
        guard checked.isAuthorized, checked.exchangeScope(for: wire) == .personal else { return false }
        do {
            _ = try exchange.sending(single) { $0 == wire ? .personal : .unresolved }
            return false
        } catch EncryptedExchange.Failure.valueTooLarge {
            // The only outcome a discard is offered for.
            return true
        } catch {
            return false
        }
    }

    /// A shared edit whose intent a definite role downgrade revoked, in the same project with
    /// the same owner, `observation` now proving it, when:
    /// - `observation` is of `account.user`, well formed, made in the last
    ///   ``SharedIntentLedger/maximumObservationAge`` and exactly what the store applied;
    /// - it still lists the intent's project with the intent's owner and a known role
    ///   (still downgraded, or granted again: a revoked intent never authorizes anew);
    /// - the ledger is this account's and holds, for exactly this op, an intent of origin
    ///   ``SharingOrigin/shared`` matching the op, revoked no earlier than it was recorded and
    ///   no later than `observation`; no other intent names the op or the task, and every
    ///   other intent still matches its own queued op, so reconciling drops nothing else;
    /// - the task resolves alone into that project only, which its row and confirmed
    ///   `project_id` name;
    /// - the ledger check of every attempt refuses the op as revoked and for nothing else.
    private static func revokedSharedScope(
        _ op: PendingOp, wire: SyncOp, row: TaskItem, account: SharedIntentAccount,
        observation: MembershipObservation, evidence: StoreScopeEvidence, pending: [PendingOp],
        in tx: any LocalStoreTransaction
    ) throws -> Bool {
        let now = JSONCoding.milliseconds(Date())
        guard observation.user == account.user, let projects = observation.projects,
            observation.observedAt > 0, observation.observedAt <= now,
            Double(now - observation.observedAt) <= SharedIntentLedger.maximumObservationAge * 1_000
        else { return false }
        // Fully applied: the resolver placed the task with the memberships checked here.
        let directory = try TeamDirectory.read(tx)
        let applied = Dictionary(
            directory.map {
                (
                    $0.projectID.rawValue,
                    MembershipObservation.Entry(role: $0.role?.rawValue, ownerID: $0.ownerID?.rawValue)
                )
            }, uniquingKeysWith: { first, _ in first })
        guard try SyncMetadata.read(tx).sharedProjects == Set(projects.keys),
            try evidence.sharedProjectIDs() == Set(projects.keys),
            applied.count == directory.count, applied == projects
        else { return false }

        guard let data = try tx.syncMetadata(SharedIntentLedger.key),
            let stored = try? JSONDecoder().decode(SharedIntentLedger.Stored.self, from: data),
            stored.version == 1, stored.account == account,
            let intent = stored.intents[op.id.rawValue], intent.opID == op.id.rawValue, intent.matches(op),
            intent.entity == ScopeEntity(wire), intent.field == op.field, intent.origin == .shared,
            intent.device == op.device, let revokedAt = intent.revokedAt,
            intent.recordedAt > 0, revokedAt >= intent.recordedAt, revokedAt <= observation.observedAt
        else { return false }
        var queued: [String: PendingOp] = [:]
        for queuedOp in pending {
            guard queued.updateValue(queuedOp, forKey: queuedOp.id.rawValue) == nil else { return false }
        }
        for (id, other) in stored.intents where id != op.id.rawValue {
            guard other.opID == id, other.opID != op.id.rawValue, other.entity != intent.entity,
                let otherOp = queued[id], other.matches(otherOp), otherOp.commandID != op.commandID
            else { return false }
        }

        guard let entry = projects[intent.projectID], let owner = entry.ownerID, owner == intent.ownerID,
            let role = entry.role.map({ ProjectRole($0) }), knownRoles.contains(role),
            row.projectID?.rawValue == intent.projectID,
            try evidence.confirmedValue(of: intent.entity, field: TaskField.projectID.rawValue)
                == .string(intent.projectID),
            try evidence.isConfirmed(ScopeEntity(wire))
        else { return false }
        let alone = try EncryptedScopeResolver.resolve([wire], owner: account.user, evidence: evidence)
        guard alone.isResolved, alone.decision(for: wire) == .shared,
            alone.sharedProjects(for: ScopeEntity(wire)) == [intent.projectID]
        else { return false }
        let checked = try SharedIntentLedger.authorize(
            [wire], resolution: alone, pending: pending, account: account, observation: observation,
            now: Date(timeIntervalSince1970: TimeInterval(now) / 1_000), in: tx)
        return checked.refusals == [wire.id: .projectRevoked]
    }

    /// Removes the ticket's op, records its command cancelled once empty and puts the
    /// confirmed value back into the row (and so the search index), in `tx`. For a revoked
    /// shared edit it then drops that edit's intent, and only that one, from the ledger.
    /// Throws, so the caller's transaction rolls back, if the confirmed register is not then
    /// the winner or reconciling would change anything else.
    static func apply(
        _ ticket: OversizedTextDiscard, account: SharedIntentAccount, in tx: any LocalStoreTransaction
    ) throws {
        let intents = try SharedIntentLedger.intents(for: account, in: tx)
        guard let op = try tx.pendingOp(ticket.opID), let field = TaskField(rawValue: op.field),
            var row = try tx.task(ticket.taskID)
        else { throw EncryptedExchange.Failure.unresolvedScope }
        try tx.removePendingOps([op.id])
        if let command = op.commandID { try tx.cancelIfEmpty([command]) }
        let winners = RowMaterializer.winners(
            registers: try tx.fieldRegisters(of: op.entity), pending: try tx.pendingOps(.entity(op.entity), limit: nil))
        guard let winner = winners[op.field], let confirmed = try tx.fieldRegister(op.entity, field: op.field),
            winner == confirmed
        else { throw EncryptedExchange.Failure.unresolvedScope }
        try field.apply(winner.value, to: &row)
        // The wire accepts null for absent notes. TaskField encodes the same state as "".
        let emptyNotes = field == .description && decode(confirmed.value) == .null && row.notes == nil
        guard emptyNotes || decode(field.value(of: row)) == decode(confirmed.value) else {
            throw EncryptedExchange.Failure.unresolvedScope
        }
        try tx.upsertTask(row)
        guard ticket.isRevokedShared else { return }
        let reconciled = try SharedIntentLedger.reconcile(account: account, observation: nil, in: tx)
        guard reconciled == SharedIntentLedger.Reconciliation(dropped: 1, revoked: 0, reset: false),
            try SharedIntentLedger.intents(for: account, in: tx) == intents.filter({ $0.opID != op.id.rawValue })
        else { throw EncryptedExchange.Failure.unresolvedScope }
    }

    private static func sameCommand(_ a: PendingOp, _ b: PendingOp) -> Bool {
        guard let command = b.commandID else { return false }
        return a.commandID == command
    }

    private static func decode(_ data: Data) -> JSONValue? {
        try? JSONDecoder().decode(JSONValue.self, from: data)
    }
}
#endif
