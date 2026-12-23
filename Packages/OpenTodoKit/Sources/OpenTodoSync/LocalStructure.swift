import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence

/// The local side of structure changes (issue #320) and note appends (issue #321): reads
/// what ``StructurePlanner`` needs, queues its writes as ordinary ops and derives the
/// touched rows from the registers and the outbox, as a sync exchange does.
package enum LocalStructure {
    /// The rows a ``StructureIntent`` depends on, read inside the write transaction. The
    /// user's rights come from the memberships the last exchange listed (``TeamDirectory``,
    /// the one source of membership data) and the account's ID.
    package static func snapshot(for intent: StructureIntent, me: UserID?, in tx: any LocalStoreTransaction) throws
        -> StructureSnapshot
    {
        var snapshot = StructureSnapshot(
            projects: try tx.liveProjects(),
            sections: try tx.allSections().filter { $0.deletedAt == nil },
            labels: try tx.allLabels().filter { $0.deletedAt == nil },
            team: Team(me: me, memberships: try TeamDirectory.read(tx)))
        switch intent {
        case let .deleteSection(id):
            snapshot.tasks = try tx.tasks(inSection: id)
        case let .deleteLabel(id):
            snapshot.tasks = try tx.tasks(carryingLabel: id)
        case let .deleteProject(id) where snapshot.team.isShared(id):
            let pending = try tx.pendingOps(.all, limit: nil)
            let project = JSONCoding.encode(id.rawValue)
            snapshot.taskRecords = try records(
                .task, where: "project_id", equals: project, pending: pending, in: tx)
            snapshot.noteRecords = try records(
                "note", where: "project_id", equals: project, pending: pending, in: tx)
        case let .moveTaskAcrossScopes(id, _):
            let pending = try tx.pendingOps(.all, limit: nil)
            let parents = try winningValues(.task, field: "parent_id", pending: pending, in: tx)
            let deleted = try winningValues(.task, field: "deleted_at", pending: pending, in: tx)
            for (task, value) in parents {
                guard let parent = try? JSONDecoder().decode(String?.self, from: value), !isSet(deleted[task]) else {
                    continue
                }
                snapshot.taskParents[task] = parent
            }
            let subtree = [id.rawValue] + StructurePlanner.descendants(of: id.rawValue, parents: snapshot.taskParents)
            snapshot.taskRecords = try subtree.map {
                try record(EntityRef(kind: .task, id: $0), pending: pending, in: tx)
            }
        case let .placeInDayOrder(_, _, shown, _, _):
            snapshot.dayOrder = try UserPreferences.dayOrder(in: tx)
            let onPage = Set(shown.map(\.rawValue))
            for id in snapshot.dayOrder.order where !onPage.contains(id) {
                if let task = try tx.task(TaskID(id)), !task.isDeleted, !task.isCompleted {
                    snapshot.openDayOrderTasks.insert(id)
                }
            }
        default:
            break
        }
        return snapshot
    }

    /// Every entity of `kind` whose winning `field` is `value`, as stored.
    private static func records(
        _ kind: EntityKind, where field: String, equals value: Data, pending: [PendingOp],
        in tx: any LocalStoreTransaction
    ) throws -> [EntityRecord] {
        let matches = try winningValues(kind, field: field, pending: pending, in: tx)
            .filter { sameJSON($0.value, value) }.keys.sorted()
        return try matches.map { try record(EntityRef(kind: kind, id: $0), pending: pending, in: tx) }
    }

    /// The winning value of every field of `entity`, from its registers and its queued ops
    /// (refused ones left out, as ``RowMaterializer`` does).
    private static func record(_ entity: EntityRef, pending: [PendingOp], in tx: any LocalStoreTransaction) throws
        -> EntityRecord
    {
        let winners = RowMaterializer.winners(
            registers: try tx.fieldRegisters(of: entity), pending: pending.filter { $0.entity == entity })
        return EntityRecord(id: entity.id, fields: winners.mapValues(\.value))
    }

    /// The winning value of one field of every entity of `kind`, by entity ID.
    private static func winningValues(
        _ kind: EntityKind, field: String, pending: [PendingOp], in tx: any LocalStoreTransaction
    ) throws -> [String: Data] {
        var registers: [String: [FieldRegister]] = [:]
        for register in try tx.fieldRegisters(kind: kind, field: field) {
            registers[register.entity.id, default: []].append(register)
        }
        var queued: [String: [PendingOp]] = [:]
        for op in pending where op.entity.kind == kind && op.field == field {
            queued[op.entity.id, default: []].append(op)
        }
        var values: [String: Data] = [:]
        for id in Set(registers.keys).union(queued.keys) {
            let winners = RowMaterializer.winners(registers: registers[id] ?? [], pending: queued[id] ?? [])
            if let winner = winners[field] { values[id] = winner.value }
        }
        return values
    }

    /// `true` for a value that is set: not missing and not JSON null.
    private static func isSet(_ value: Data?) -> Bool {
        guard let value else { return false }
        return String(decoding: value, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) != "null"
    }

    /// `true` when two wire values are the same JSON string.
    private static func sameJSON(_ a: Data, _ b: Data) -> Bool {
        guard let left = try? JSONDecoder().decode(String?.self, from: a),
            let right = try? JSONDecoder().decode(String?.self, from: b)
        else { return a == b }
        return left == right
    }

    /// Queues `writes` as one local change of `commandID` (one clock tick, in this order)
    /// and derives the rows they touch. Refuses the whole change first when it would change
    /// a protected name (issue #32, ``refuseProtectedNames(_:in:)``): a change, its undo and
    /// its redo all come here, inside their write transaction.
    package static func apply(
        _ writes: [FieldWrite], commandID: CommandID?, now: Date, in tx: any LocalStoreTransaction
    ) throws {
        try refuseProtectedNames(writes, in: tx)
        let ops = writes.map { write in
            LocalOp(entity: entity(write), field: write.field, value: value(write.value))
        }
        try apply(ops, commandID: commandID, now: now, in: tx)
    }

    /// Withdraw a completely unsent task copy without ever publishing its contents.
    /// The caller has verified the move and its inverse. The planner marks attempts in
    /// this same store, so a claimed batch can never be cancelled as local-only here.
    ///
    /// - Parameter unposted: attempts proven to have ended before anything was posted
    ///   (``SyncEngine/unpostedAttempts``). Without them any attempt counts as sent.
    package static func cancelLocalCopy(
        _ command: CommandID, writes: [FieldWrite], copies: [String: String], unposted: [OpID: Int] = [:],
        in tx: any LocalStoreTransaction
    ) throws -> Bool {
        guard !copies.isEmpty, writes.contains(where: { $0.previous == nil }) else { return false }
        let queued = try tx.pendingOps(.command(command), limit: nil)
        guard queued.count == writes.count, queued.allSatisfy({ isUnsent($0, unposted: unposted) })
        else { return false }
        let copyIDs = Set(copies.values)
        for (op, write) in zip(queued, writes) {
            guard op.entity == .task(TaskID(write.id)), op.field == write.field, op.value == value(write.value),
                copyIDs.contains(write.id) || (copies[write.id] != nil && write.field == "deleted_at")
            else { throw LocalStoreError.commandNotCancellable(command) }
        }
        // Never remove a copy with edits, replies, reminders or subtasks of its own.
        for op in try tx.pendingOps(.all, limit: nil) where op.commandID != command {
            if op.entity.kind == .task && copyIDs.contains(op.entity.id) {
                throw LocalStoreError.commandNotCancellable(command)
            }
            if ["parent_id", "task_id"].contains(op.field),
                let target = try? JSONDecoder().decode(String.self, from: op.value), copyIDs.contains(target)
            {
                throw LocalStoreError.commandNotCancellable(command)
            }
        }
        for id in copyIDs {
            guard try tx.fieldRegisters(of: .task(TaskID(id))).isEmpty else {
                throw LocalStoreError.commandNotCancellable(command)
            }
            try tx.removeTask(TaskID(id))
        }
        // Not `cancelUnsentOps(of:)`, which knows nothing of `unposted`.
        try tx.removePendingOps(queued.map(\.id))
        try tx.cancelIfEmpty([command])
        let originals = Set(copies.keys.map { EntityRef.task(TaskID($0)) })
        let defaults = Dictionary(uniqueKeysWithValues: originals.map { ($0, Set(["deleted_at"])) })
        _ = try ExchangeApplier.materialize(originals, purged: [], refusedFields: defaults, in: tx)
        return true
    }

    /// Drops a completely unsent change of sections, so that nothing of it is ever published:
    /// the rows go back to what the registers and the rest of the outbox say, and a section it
    /// created is gone.
    ///
    /// - Returns: `false`, with nothing changed, when any op of `command` may have been sent or
    ///   refused, when a later op writes the same field, when the value before it is no longer
    ///   known here, or when something else is on a section it created or in it.
    package static func cancelLocalSections(
        _ command: CommandID, writes: [FieldWrite], in tx: any LocalStoreTransaction
    ) throws -> Bool {
        let queued = try tx.pendingOps(.command(command), limit: nil)
        guard !writes.isEmpty, queued.count == writes.count,
            queued.allSatisfy({ $0.attempts == 0 && $0.status == .pending }),
            zip(queued, writes).allSatisfy({ op, write in
                op.entity == entity(write) && op.field == write.field && op.value == value(write.value)
            })
        else { return false }
        let others = try tx.pendingOps(.all, limit: nil).filter { $0.commandID != command }
        let created = Set(writes.filter { $0.previous == nil }.map(entity))
        for section in created {
            guard section.kind == .section, try tx.fieldRegisters(of: section).isEmpty,
                try tx.tasks(inSection: SectionID(section.id)).isEmpty,
                !others.contains(where: { op in
                    op.entity == section
                        || (op.field == "section_id"
                            && (try? JSONDecoder().decode(String.self, from: op.value)) == section.id)
                })
            else { return false }
        }
        for op in queued where !created.contains(op.entity) {
            let same = others.filter { $0.entity == op.entity && $0.field == op.field && !$0.status.isRejected }
            guard same.allSatisfy({ $0.sequence < op.sequence }) else { return false }
            // A missing `deleted_at` stands for null on an entity the server confirmed.
            let registers = try tx.fieldRegisters(of: op.entity)
            let isKnown = op.field == "deleted_at" ? !registers.isEmpty : registers.contains { $0.field == op.field }
            guard isKnown || !same.isEmpty else { return false }
        }
        try tx.cancelUnsentOps(of: command)
        for section in created { try tx.removeSection(SectionID(section.id)) }
        let changed = Set(queued.map(\.entity)).subtracting(created)
        let defaults = Dictionary(uniqueKeysWithValues: changed.map { ($0, Set(["deleted_at"])) })
        _ = try ExchangeApplier.materialize(changed, purged: [], refusedFields: defaults, in: tx)
        return true
    }

    /// Throws ``StructureError/protectedName`` when one of `writes` would change a protected
    /// name (issue #32, ``FieldWrite/changesProtectedName(from:)``), judged against what is
    /// stored now. Check the row and the confirmed register separately. A queued local
    /// edit with a newer timestamp can hide an encrypted register in the visible row.
    package static func refuseProtectedNames(_ writes: [FieldWrite], in tx: any LocalStoreTransaction) throws {
        for write in writes where write.isStructureName {
            let row: String? =
                switch write.entity {
                case .project: try tx.project(ProjectID(write.id))?.name
                case .section: try tx.section(SectionID(write.id))?.name
                case .label: try tx.label(LabelID(write.id))?.name
                case .task, .note, .userPreferences, .comment: nil
                }
            let confirmed = try confirmedName(of: entity(write), in: tx)
            if write.changesProtectedName(from: row ?? confirmed) { throw StructureError.protectedName }
            if let confirmed, write.changesProtectedName(from: confirmed) { throw StructureError.protectedName }
        }
    }

    private static func confirmedName(of ref: EntityRef, in tx: any LocalStoreTransaction) throws -> String? {
        guard let register = try tx.fieldRegister(ref, field: "name") else { return nil }
        return try? JSONDecoder().decode(String.self, from: register.value)
    }

    /// A pull can reveal encryption after a rename was queued, for example while its
    /// upload was held for sign-in. Keep the person's edit available to copy in the
    /// existing conflict sheet. Server restore replays have no command and keep their
    /// original bytes and clock.
    static func protectQueuedNames(_ batch: inout [PendingOp], in tx: any LocalStoreTransaction) throws {
        var blocked: Set<CommandID> = []
        for op in batch where op.field == "name" && RefusedStructureChanges.kinds.contains(op.entity.kind) {
            guard let command = op.commandID, let name = try confirmedName(of: op.entity, in: tx),
                EncryptedValue.isEncrypted(name)
            else { continue }
            blocked.insert(command)
        }
        guard !blocked.isEmpty else { return }
        // A very large entity can span several requests. Include pending fields
        // of this same edit beyond the boundary, in their original outbox order.
        let edits = try blocked.flatMap { try tx.pendingOps(.command($0), limit: nil) }
            .filter { $0.status == .pending }
            .sorted { $0.sequence < $1.sequence }
        let reason = RefusedStructureChange.protectedNameReason
        try RefusedStructureChanges.record(edits.map { (op: $0, reason: reason) }, in: tx)
        try tx.markOpsRejected(edits.map { OpRejection(opID: $0.id, reason: reason) })
        try tx.removePendingOps(edits.map(\.id))
        // A combined edit may have set the first colour. Restore the default even
        // when there is no colour register, just as on a refusal from the server.
        let fields = Dictionary(grouping: edits, by: \.entity).mapValues { Set($0.map(\.field)) }
        _ = try ExchangeApplier.materialize(Set(fields.keys), purged: [], refusedFields: fields, in: tx)
        batch.removeAll { op in op.commandID.map(blocked.contains) == true }
    }

    /// Queues a set of field ops together and materializes their touched rows.
    package static func apply(
        _ ops: [LocalOp], commandID: CommandID?, now: Date, in tx: any LocalStoreTransaction
    ) throws {
        try tx.applyLocalChange(LocalChange(commandID: commandID, ops: ops, now: now))
        _ = try ExchangeApplier.materialize(Set(ops.map(\.entity)), purged: [], in: tx)
    }

    /// `writes` without those on a project, section or label for which the server refused
    /// ops of `command` (issue #26): undoing such a change must not send the refused write
    /// again, and the row already shows the server's value.
    package static func withoutRefused(
        _ writes: [FieldWrite], of command: CommandID, in tx: any LocalStoreTransaction
    ) throws -> [FieldWrite] {
        let refused = try RefusedStructureChanges.refusedEntities(of: command, in: tx)
        if !refused.isEmpty { return writes.filter { !refused.contains(entity($0)) } }
        // The refused items are kept apart from the notice, but not forever. Never infer
        // acceptance from their absence, including when the outcome history has expired too.
        switch try tx.commandRecord(command).syncState {
        case .rejected, .unknown, .cancelled: return []
        case .pending, .sent, .confirmed, .failed: return writes
        }
    }

    /// The wire JSON of a value.
    package static func value(_ value: FieldValue) -> Data {
        switch value {
        case .null: JSONCoding.encode(String?.none)
        case let .bool(bool): JSONCoding.encode(bool)
        case let .milliseconds(milliseconds): JSONCoding.encode(milliseconds)
        case let .number(number): JSONCoding.encode(number)
        case let .string(string): JSONCoding.encode(string)
        case let .strings(strings): JSONCoding.encode(strings)
        case let .json(data): data
        }
    }

    private static func entity(_ write: FieldWrite) -> EntityRef {
        let kind: EntityKind =
            switch write.entity {
            case .project: .project
            case .section: .section
            case .label: .label
            case .task: .task
            case .note: "note"
            case .userPreferences: UserPreferences.entity.kind
            case .comment: .comment
            }
        return EntityRef(kind: kind, id: write.id)
    }

    // MARK: - Note appends

    /// The pending appends of a task's note (``NoteAppend``) in clock order: the winning
    /// value of each `appends.<id>` field that is not empty, from the registers and the
    /// queued ops (refused ones left out).
    package static func noteAppends(of taskID: TaskID, in tx: any LocalStoreTransaction) throws -> [NoteAppend] {
        let entity = EntityRef.task(taskID)
        let registers = try tx.fieldRegisters(of: entity).filter { $0.field.hasPrefix(NoteAppend.fieldPrefix) }
        let pending = try tx.pendingOps(.entity(entity), limit: nil).filter {
            $0.field.hasPrefix(NoteAppend.fieldPrefix)
        }
        let winners = RowMaterializer.winners(registers: registers, pending: pending)
        let unconfirmed = Set(pending.filter { !$0.status.isRejected }.map(\.field))
        return winners.values
            .sorted { $1.wins(over: $0) }
            .compactMap { register in
                guard let text = try? JSONDecoder().decode(String.self, from: register.value), !text.isEmpty else {
                    return nil
                }
                return NoteAppend(
                    id: String(register.field.dropFirst(NoteAppend.fieldPrefix.count)), text: text,
                    isPending: unconfirmed.contains(register.field))
            }
    }

    /// The op that adds `text` to the note of `taskID` under `appendID`.
    package static func appendOp(_ text: String, appendID: String, to taskID: TaskID) -> LocalOp {
        LocalOp(entity: .task(taskID), field: NoteAppend.field(appendID), value: JSONCoding.encode(text))
    }
}
