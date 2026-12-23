#if canImport(CryptoKit)
import CryptoKit
import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence

/// The user's explicit choice to drop one queued title or description edit (issue #81) that
/// can never be sent: either a private edit too large once sealed, as
/// ``EncryptedOutbox/prepareDiscard(_:user:exchange:)`` found it, or a shared edit whose
/// intent a fresh observation revoked, as
/// ``EncryptedOutbox/prepareRevokedDiscard(_:user:observation:)`` found it.
///
/// Opaque: it holds no text, no key and no plain digest of either. Everything it binds (the
/// account, server and user; the op; the confirmed register; the checkpoint; the task's
/// registers, row and outbox; the encryption marker; the intent ledger; for a revoked
/// shared edit the observation's IDs, roles, owners and time) is sealed into one HMAC under
/// a key that lives only in this process, so a ticket is worthless outside it and stale as
/// soon as any bound state changes. ``EncryptedOutbox/discard(_:user:exchange:isCurrent:)``
/// recomputes it from the store and acts only on an exact match.
package struct BlockedTextDiscard: Sendable, Equatable {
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

/// A keyed digest of everything a discard ticket was found with. The key lives only as long
/// as the process, so a ticket never outlives it and reveals nothing about the content.
struct DiscardSeal {
    private static let key = SymmetricKey(size: .bits256)
    private var mac = HMAC<SHA256>(key: Self.key)

    /// Every part carries its length, so that no two lists of parts read the same.
    mutating func add(_ tag: String, _ parts: [Data]) {
        for part in [Data(tag.utf8)] + parts {
            withUnsafeBytes(of: UInt64(part.count).bigEndian) { mac.update(data: Data($0)) }
            mac.update(data: part)
        }
    }

    func finalize() -> Data { Data(mac.finalize()) }
}

/// The checks both steps of a discard run, always in one transaction of the account's store.
enum BlockedTextDiscardCheck {
    /// `sync_meta` key of the encrypted-account marker (`AccountBoundDatabase.encryptionMarker`
    /// in OpenTodoRepository), and the only value it is ever written with.
    static let encryptionMarkerKey = "requires_encrypted_sync"
    static let encryptionMarkerValue = Data([1])

    /// Which edit a ticket is for. The two never share a check that decides the scope.
    enum Purpose {
        /// Private only: the writer refuses the sealed value as too large.
        case oversized(EncryptedExchange)
        /// Shared only: the edit's intent was revoked and `observation` proves it.
        case revokedShared(MembershipObservation)
    }

    /// The ticket for the ticket's own purpose, recomputed from the store.
    static func inspect(
        _ ticket: BlockedTextDiscard, account: SharedIntentAccount, exchange: EncryptedExchange,
        in tx: any LocalStoreTransaction
    ) throws -> BlockedTextDiscard? {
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
    /// - each edit is an independent, pending title or description command from this device.
    ///   A revoked shared title and note may coexist. No other edit may touch the task.
    /// - the task is a live row the server confirmed;
    /// - the server confirmed a prior plaintext value or explicitly absent notes,
    ///   and no register of the task's text is an encrypted placeholder;
    /// - the row still shows the queued value;
    /// - for ``Purpose/oversized(_:)``: the task is personal on every confirmed and queued
    ///   relationship, reaching no shared project, with no recorded sharing intent, and the
    ///   actual writer refuses the value as too large once sealed;
    /// - for ``Purpose/revokedShared(_:)``: see ``revokedSharedScope(_:row:account:observation:evidence:pending:in:)``.
    static func inspect(
        _ opID: OpID, account: SharedIntentAccount, purpose: Purpose, in tx: any LocalStoreTransaction
    ) throws -> BlockedTextDiscard? {
        guard account.isComplete, try tx.syncMetadata(encryptionMarkerKey) == encryptionMarkerValue else {
            return nil
        }
        let checkpoint = try tx.syncCheckpoint()
        let pending = try tx.pendingOps(.all, limit: nil)
        let evidence = try StoreScopeEvidence(tx, pending: pending)
        guard try evidence.storeAccountUserID() == account.user, let shared = try evidence.sharedProjectIDs() else {
            return nil
        }

        let matching = pending.filter { $0.id == opID }
        guard matching.count == 1, let op = matching.first, op.entity.kind == .task,
            let field = TaskField(rawValue: op.field), OutboxBatchPlanner.isClientDevice(checkpoint.deviceID)
        else { return nil }
        let entity = op.entity
        let taskID = TaskID(entity.id)
        guard let row = try tx.task(taskID), !row.isDeleted, row.id == taskID else { return nil }

        // Two different fields may be reviewed separately only if each command can
        // stand on its own. Never split one command or expose an earlier correction.
        let others = pending.filter { $0.entity == entity && $0.id != op.id }
        if !others.isEmpty {
            guard case .revokedShared = purpose, others.count == 1, others.first?.field != op.field else {
                return nil
            }
        }
        let edits = [op] + others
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
        for edit in edits {
            guard let property = TaskField(rawValue: edit.field), property == .title || property == .description,
                edit.status == .pending, edit.attempts > 0, edit.device == checkpoint.deviceID,
                edit.commandID != nil, !pending.contains(where: { $0.id != edit.id && sameCommand($0, edit) }),
                case .string(let text)? = decode(edit.value), !text.hasPrefix("enc:"),
                decode(property.value(of: row)) == .string(text),
                let prior = registers.first(where: { $0.field == edit.field }),
                prior.ts < edit.ts, edit.register.wins(over: prior)
            else { return nil }
        }
        guard let confirmed = registers.first(where: { $0.field == op.field }) else { return nil }
        let ledger = try tx.syncMetadata(SharedIntentLedger.key)
        let observation: MembershipObservation?
        switch purpose {
        case .oversized(let exchange):
            guard let wire = OutboxBatchPlanner.wireOp(op, deviceID: checkpoint.deviceID), wire.device == op.device
            else { return nil }
            let single = SyncRequest(device: checkpoint.deviceID, cursor: checkpoint.cursor, ops: [wire])
            guard
                try personalScope(
                    op, wire: wire, single: single, row: row, shared: shared, ledger: ledger, account: account,
                    evidence: evidence, pending: pending, exchange: exchange, in: tx)
            else { return nil }
            observation = nil
        case .revokedShared(let seen):
            guard
                try revokedSharedScope(
                    edits, row: row, account: account, observation: seen, evidence: evidence, pending: pending, in: tx)
            else { return nil }
            observation = seen
        }

        var seal = DiscardSeal()
        func add(_ tag: String, _ parts: [Data]) { seal.add(tag, parts) }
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
        // The selected field is always first. Any change to its companion invalidates
        // the review, even if its visible text has not changed.
        for edit in edits {
            add(
                "op",
                [
                    utf8(edit.id.rawValue), utf8(edit.commandID.map { "c:" + $0.rawValue } ?? "-"),
                    utf8(entity.kind.rawValue), utf8(entity.id), utf8(edit.field), edit.value, number(edit.ts),
                    utf8(edit.device), number(edit.sequence), number(JSONCoding.milliseconds(edit.createdAt)),
                    number(Int64(edit.attempts)),
                ])
        }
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
        return BlockedTextDiscard(
            isTitle: field == .title, taskID: taskID, opID: op.id, observation: observation, seal: seal.finalize())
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

    /// Every edit must be a revoked direct edit in the same confirmed project. Recheck
    /// ownership, scope and the applied observation for both fields before offering either.
    private static func revokedSharedScope(
        _ edits: [PendingOp], row: TaskItem, account: SharedIntentAccount,
        observation: MembershipObservation, evidence: StoreScopeEvidence, pending: [PendingOp],
        in tx: any LocalStoreTransaction
    ) throws -> Bool {
        let now = Date()
        let membership = try SharedIntentLedger.MembershipCheck(
            observation: observation, account: account, now: now,
            maximumAge: SharedIntentLedger.maximumObservationAge, tx: tx)
        guard let projects = membership.appliedProjects else { return false }

        guard let data = try tx.syncMetadata(SharedIntentLedger.key),
            let stored = try? JSONDecoder().decode(SharedIntentLedger.Stored.self, from: data),
            stored.version == 1, stored.account == account, let project = row.projectID?.rawValue,
            let entry = projects[project], let owner = entry.ownerID,
            let role = entry.role.map({ ProjectRole($0) }), SharedIntentLedger.knownRoles.contains(role)
        else { return false }
        var queued: [String: PendingOp] = [:]
        for queuedOp in pending {
            guard queued.updateValue(queuedOp, forKey: queuedOp.id.rawValue) == nil else { return false }
        }
        // Reconciliation after a discard must not drop any unrelated intent.
        for (id, intent) in stored.intents {
            guard intent.opID == id, let other = queued[id], intent.matches(other) else { return false }
        }
        for op in edits {
            guard let wire = OutboxBatchPlanner.wireOp(op, deviceID: op.device), wire.device == op.device,
                let intent = stored.intents[op.id.rawValue], intent.entity == ScopeEntity(wire),
                intent.projectID == project, intent.ownerID == owner, intent.origin == .shared,
                let revokedAt = intent.revokedAt, intent.recordedAt > 0,
                revokedAt >= intent.recordedAt, revokedAt <= observation.observedAt,
                try evidence.confirmedValue(of: intent.entity, field: TaskField.projectID.rawValue) == .string(project),
                try evidence.isConfirmed(intent.entity)
            else { return false }
            let alone = try EncryptedScopeResolver.resolve([wire], owner: account.user, evidence: evidence)
            guard alone.isResolved, alone.decision(for: wire) == .shared,
                alone.sharedProjects(for: intent.entity) == [project]
            else { return false }
            let checked = try SharedIntentLedger.authorize(
                [wire], resolution: alone, pending: pending, account: account, observation: observation,
                now: now, in: tx)
            guard checked.refusals == [wire.id: .projectRevoked] else { return false }
        }
        return true
    }

    /// Removes the ticket's op, records its command cancelled once empty and puts the
    /// confirmed value back into the row (and so the search index), in `tx`. For a revoked
    /// shared edit it then drops that edit's intent, and only that one, from the ledger.
    /// Throws, so the caller's transaction rolls back, if the confirmed register is not then
    /// the winner or reconciling would change anything else.
    static func apply(
        _ ticket: BlockedTextDiscard, account: SharedIntentAccount, in tx: any LocalStoreTransaction
    ) throws -> CommandID {
        let intents = try SharedIntentLedger.intents(for: account, in: tx)
        guard let op = try tx.pendingOp(ticket.opID), let command = op.commandID,
            let field = TaskField(rawValue: op.field),
            var row = try tx.task(ticket.taskID)
        else { throw EncryptedExchange.Failure.unresolvedScope }
        try tx.removePendingOps([op.id])
        try tx.cancelIfEmpty([command])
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
        guard ticket.isRevokedShared else { return command }
        let reconciled = try SharedIntentLedger.reconcile(account: account, observation: nil, in: tx)
        guard reconciled == SharedIntentLedger.Reconciliation(dropped: 1, revoked: 0, reset: false),
            try SharedIntentLedger.intents(for: account, in: tx) == intents.filter({ $0.opID != op.id.rawValue })
        else { throw EncryptedExchange.Failure.unresolvedScope }
        return command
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
