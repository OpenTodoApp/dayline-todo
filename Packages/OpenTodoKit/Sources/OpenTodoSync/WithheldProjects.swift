import Foundation
import OpenTodoModel
import OpenTodoPersistence

/// Keeps a project aside that a server restore left without a confirmed owner (issue #81,
/// ``RestoredProjects``): everything in it (``ProjectContents``) with its fields and clocks, its
/// rows, and the changes that wait to be sent or were refused.
///
/// It moves out of the tables every list, search, reminder, export and request reads, so nothing
/// has to leave it out. It stays in the account's own store (`sync_meta`) and goes with it: no
/// purge marker and no change of the memberships reaches it there.
/// Each time a project is withheld adds a part of its own, so nothing kept earlier is replaced.
enum WithheldProjects {
    /// The start of every part's `sync_meta` key.
    static let keyPrefix = "withheld_project."

    /// One waiting or refused op, with its ID.
    fileprivate struct Change: Codable {
        enum Status: Codable {
            case pending
            case failed(AppError)
            case rejected(reason: String)
        }

        var id: OpID
        var command: CommandID?
        var register: FieldRegister
        var status: Status
        var attempts: Int
        var createdAt: Date

        /// - Parameter isHeld: it waits for the next answer only (``HeldOps``), which came.
        init(_ op: PendingOp, isHeld: Bool) {
            id = op.id
            command = op.commandID
            register = op.register
            status =
                switch op.status {
                case .pending: .pending
                case .failed(let error): isHeld ? .pending : .failed(error)
                case .rejected(let reason): .rejected(reason: reason)
                }
            attempts = op.attempts
            createdAt = op.createdAt
        }

        var op: PendingOp {
            let status: PendingOpStatus =
                switch status {
                case .pending: .pending
                case .failed(let error): .failed(error)
                case .rejected(let reason): .rejected(reason: reason)
                }
            return PendingOp(
                id: id, commandID: command, entity: register.entity, field: register.field, value: register.value,
                ts: register.ts, device: register.device, status: status, attempts: attempts,
                createdAt: createdAt)
        }
    }

    fileprivate struct ProjectRow: Codable {
        var project: Project
        var deletedAt: Date?
    }

    /// The rows are kept for what no field says, such as an item whose creation was refused.
    fileprivate struct Part: Codable {
        var registers: [FieldRegister] = []
        /// In outbox order.
        var changes: [Change] = []
        var projects: [ProjectRow] = []
        var sections: [ProjectSection] = []
        var tasks: [TaskItem] = []
        var comments: [TaskComment] = []
        var reminders: [Reminder] = []
        /// Who created a task, by its ID.
        var authors: [String: String] = [:]
        /// ``RecoveredNote`` texts under their `sync_meta` keys.
        var recoveredNotes: [String: Data] = [:]
        var refusedStructure: [RefusedStructureChanges.Record] = []
    }

    // MARK: - Keeping aside

    struct Kept {
        /// The part's key; `nil` when there was nothing to keep.
        var part: String?
        /// The changes of the user among it, counted by command.
        var changes = 0
        /// What left the store, the project itself included.
        var entities: Set<EntityRef> = []
        /// Fields of items that stay, whose waiting change was kept aside.
        var detached: [EntityRef: Set<String>] = [:]
    }

    /// Moves everything of `project` out of the store.
    ///
    /// - Parameter departed: what left the store with it before. A change that waits for one of
    ///   these items goes too, although it doesn't say where the item belongs.
    static func keepAside(
        _ project: String, departed: Set<EntityRef>, placements: [EntityRef: FieldRegister], at now: Date,
        in tx: any LocalStoreTransaction
    ) throws -> Kept {
        let contents = try ProjectContents(of: [project], departed: departed, placements: placements, in: tx)
        #if canImport(CryptoKit)
        try GuardedDeletions.beforePurge(contents.entities, at: now, in: tx)
        #endif
        let held = Set(try HeldOps.current(in: tx).map(\.id))
        let ordered = contents.entities.sorted()
        var part = Part()
        for entity in ordered {
            let registers = try tx.fieldRegisters(of: entity)
            part.registers += registers
            try keepRow(entity, in: &part, tx)
        }
        let confirmed = Set(part.registers)
        let strays = Set(contents.strays.map(\.id))
        for op in try tx.pendingOps(.all, limit: nil)
        where strays.contains(op.id) || contents.entities.contains(op.entity) {
            // What the restore queued again only repeats the fields.
            if op.commandID == nil, op.status.isSendable, confirmed.contains(op.register) { continue }
            part.changes.append(Change(op, isHeld: held.contains(op.id)))
        }
        part.refusedStructure = try RefusedStructureChanges.read(tx).filter {
            contents.entities.contains(EntityRef(kind: EntityKind(rawValue: $0.kind), id: $0.entity))
        }

        var kept = Kept(entities: contents.entities)
        for op in contents.strays { kept.detached[op.entity, default: []].insert(op.field) }
        if try !part.registers.isEmpty || !part.changes.isEmpty || tx.project(ProjectID(project)) != nil {
            let key = keyPrefix + UUID().uuidString.lowercased()
            // A failure here ends the transaction: nothing may leave the store unkept.
            try tx.setSyncMetadata(encoder.encode(part), for: key)
            kept.part = key
            let commands = Set(part.changes.compactMap(\.command))
            kept.changes = commands.count + part.changes.filter { $0.command == nil }.count
        }
        try tx.removePendingOps(contents.strays.map(\.id))
        for entity in ordered { try tx.purge(entity) }
        return kept
    }

    private static func keepRow(_ entity: EntityRef, in part: inout Part, _ tx: any LocalStoreTransaction) throws {
        do {
            switch entity.kind {
            case .project:
                let id = ProjectID(entity.id)
                guard let row = try tx.project(id) else { return }
                part.projects.append(ProjectRow(project: row, deletedAt: try tx.projectDeletedAt(id)))
            case .section:
                if let row = try tx.section(SectionID(entity.id)) { part.sections.append(row) }
            case .task:
                let id = TaskID(entity.id)
                part.authors[entity.id] = try tx.taskAuthor(id)
                let key = RecoveredNote.keyPrefix + entity.id
                part.recoveredNotes[key] = try tx.syncMetadata(key)
                if let row = try tx.task(id) { part.tasks.append(row) }
            case .comment:
                if let row = try tx.comment(CommentID(entity.id)) { part.comments.append(row) }
            case .reminder:
                if let row = try tx.reminder(ReminderID(entity.id)) { part.reminders.append(row) }
            default: break
            }
        } catch LocalStoreError.corruptValue {
            // A damaged row is derived again from the fields.
        }
    }

    /// The IDs of what is kept aside. Changes alone don't count: they can be about an item that
    /// stayed in the store.
    ///
    /// - Throws: ``LocalStoreError/corruptValue(_:)`` when a part is missing or cannot be read. Going
    ///   on without its IDs could send what waits for one of them.
    static func entities(_ keys: [String], in tx: any LocalStoreTransaction) throws -> Set<EntityRef> {
        guard let aside = try Self.contents(keys, in: tx) else {
            throw LocalStoreError.corruptValue("sync_meta.\(keyPrefix)")
        }
        var entities: Set<EntityRef> = []
        for part in aside.parts {
            entities.formUnion(part.registers.map(\.entity))
            entities.formUnion(part.projects.map { EntityRef.project($0.project.id) })
            entities.formUnion(part.sections.map { EntityRef.section($0.id) })
            entities.formUnion(part.tasks.map { EntityRef.task($0.id) })
            entities.formUnion(part.comments.map { EntityRef.comment($0.id) })
            entities.formUnion(part.reminders.map { EntityRef.reminder($0.id) })
        }
        return entities
    }

    // MARK: - Bringing back

    /// What was kept aside, read before anything is changed.
    struct Contents {
        fileprivate var parts: [Part] = []
    }

    /// `nil` when a part is missing or cannot be read. The project stays withheld then.
    static func contents(_ keys: [String], in tx: any LocalStoreTransaction) throws -> Contents? {
        var contents = Contents()
        for key in keys {
            guard let data = try tx.syncMetadata(key), let part = try? decoder.decode(Part.self, from: data)
            else { return nil }
            contents.parts.append(part)
        }
        return contents
    }

    /// Puts everything back. A field that changed on the server meanwhile keeps the winner. As
    /// after every restore each field is queued again with its old clock, then the user's changes
    /// with their own IDs.
    ///
    /// - Parameter requeue: `false` for an account that encrypts, whose shared fields are never
    ///   sent again (``EncryptedRestoreReplay``).
    /// - Returns: the entities whose rows have to be derived again.
    static func bringBack(
        _ contents: Contents, keys: [String], requeue: Bool, at now: Date, in tx: any LocalStoreTransaction
    ) throws -> Set<EntityRef> {
        var touched: Set<EntityRef> = []
        for part in contents.parts {
            try restoreRows(part, in: tx)
            for register in part.registers {
                touched.insert(register.entity)
                try tx.recordFieldRegister(register)
                guard requeue, try tx.fieldRegister(register.entity, field: register.field) == register else {
                    continue
                }
                try tx.insertPendingOp(
                    PendingOp(
                        id: .generate(), entity: register.entity, field: register.field, value: register.value,
                        ts: register.ts, device: register.device, createdAt: now))
            }
        }
        for change in contents.parts.flatMap(\.changes) where try tx.pendingOp(change.id) == nil {
            touched.insert(change.register.entity)
            try tx.insertPendingOp(change.op)
        }
        let refused = contents.parts.flatMap(\.refusedStructure)
        if !refused.isEmpty { try RefusedStructureChanges.write(refused + RefusedStructureChanges.read(tx), in: tx) }
        // Everything is back: nothing else ever removes a part.
        for key in keys { try tx.setSyncMetadata(nil, for: key) }
        return touched
    }

    private static func restoreRows(_ part: Part, in tx: any LocalStoreTransaction) throws {
        for row in part.projects where try tx.project(row.project.id) == nil {
            try tx.upsertProject(row.project)
            try tx.setProjectDeletedAt(row.project.id, row.deletedAt)
        }
        for row in part.sections where try tx.section(row.id) == nil { try tx.upsertSection(row) }
        for row in part.tasks where try tx.task(row.id) == nil { try tx.upsertTask(row) }
        for row in part.comments where try tx.comment(row.id) == nil { try tx.upsertComment(row) }
        for row in part.reminders where try tx.reminder(row.id) == nil { try tx.upsertReminder(row) }
        for (id, author) in part.authors where try tx.taskAuthor(TaskID(id)) == nil {
            try tx.setTaskAuthor(TaskID(id), author)
        }
        for (key, texts) in part.recoveredNotes where try tx.syncMetadata(key) == nil {
            try tx.setSyncMetadata(texts, for: key)
        }
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.nonConformingFloatEncodingStrategy = .convertToString(
            positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return decoder
    }
}
