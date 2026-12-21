#if DEBUG && canImport(CryptoKit)
import CryptoKit
import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence

/// The user's explicit choice to drop one queued private title or description edit that can
/// never be sent once sealed (issue #81), as ``EncryptedOutbox/prepareDiscard(_:user:exchange:)``
/// found it.
///
/// Opaque: it holds no text, no key and no plain digest of either. Everything it binds (the
/// account, server and user; the op; the confirmed register; the checkpoint; the task's
/// registers, row and outbox; the encryption marker; the intent ledger) is sealed into one
/// HMAC under a key that lives only in this process, so a ticket is worthless outside it and
/// stale as soon as any bound state changes. ``EncryptedOutbox/discard(_:user:exchange:isCurrent:)``
/// recomputes it from the store and acts only on an exact match.
package struct OversizedTextDiscard: Sendable, Equatable {
    /// `true` for the title, `false` for the description.
    package let isTitle: Bool
    package let taskID: TaskID
    let opID: OpID
    private let seal: Data

    fileprivate init(isTitle: Bool, taskID: TaskID, opID: OpID, seal: Data) {
        self.isTitle = isTitle
        self.taskID = taskID
        self.opID = opID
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

    /// The ticket for exactly `opID`, or `nil` unless every condition holds:
    /// - the store is marked encrypted, records `account.user` and its applied memberships;
    /// - `opID` is the one and only queued op of its task and of its command: a pending
    ///   title or description edit from this device, a JSON string that is no envelope;
    /// - the task is a live row, confirmed by the server, personal on every confirmed and
    ///   queued relationship, reaching no shared project, with no recorded sharing intent;
    /// - the server confirmed a prior plaintext value or explicitly absent notes,
    ///   and no register of the task's text is an encrypted placeholder;
    /// - the row still shows the queued value;
    /// - the actual writer refuses the value as too large once sealed.
    static func inspect(
        _ opID: OpID, account: SharedIntentAccount, exchange: EncryptedExchange, in tx: any LocalStoreTransaction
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

        // Personal on every relationship, alone and reaching no shared project, with no
        // sharing intent for the op or the task, whatever its state.
        let single = SyncRequest(device: checkpoint.deviceID, cursor: checkpoint.cursor, ops: [wire])
        let alone = try EncryptedScopeResolver.resolve([wire], owner: account.user, evidence: evidence)
        guard alone.isResolved, alone.decision(for: wire) == .personal,
            alone.sharedProjects(for: ScopeEntity(wire)).isEmpty,
            row.projectID.map({ !shared.contains($0.rawValue) }) ?? true,
            try evidence.isConfirmed(ScopeEntity(wire))
        else { return nil }
        let ledger = try tx.syncMetadata(SharedIntentLedger.key)
        if let ledger {
            guard let stored = try? JSONDecoder().decode(SharedIntentLedger.Stored.self, from: ledger),
                stored.version == 1, stored.account == account,
                !stored.intents.contains(where: { $0.key == op.id.rawValue || $0.value.opID == op.id.rawValue }),
                !stored.intents.values.contains(where: { $0.entity == ScopeEntity(wire) })
            else { return nil }
        }
        let checked = try SharedIntentLedger.authorize(
            [wire], resolution: alone, pending: pending, account: account, observation: nil, now: Date(), in: tx)
        guard checked.isAuthorized, checked.exchangeScope(for: wire) == .personal else { return nil }

        // The writer that would send it, not an estimate, proves it can never fit.
        do {
            _ = try exchange.sending(single) { $0 == wire ? .personal : .unresolved }
            return nil
        } catch EncryptedExchange.Failure.valueTooLarge {
            // The only outcome a discard is offered for.
        } catch {
            return nil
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
        add("dayline.discard-oversized-text.v1", [])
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
        return OversizedTextDiscard(
            isTitle: field == .title, taskID: taskID, opID: op.id, seal: Data(mac.finalize()))
    }

    /// Removes the ticket's op, records its command cancelled once empty and puts the
    /// confirmed value back into the row (and so the search index), in `tx`. Throws, so the
    /// caller's transaction rolls back, if the confirmed register is not then the winner.
    static func apply(_ ticket: OversizedTextDiscard, in tx: any LocalStoreTransaction) throws {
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
