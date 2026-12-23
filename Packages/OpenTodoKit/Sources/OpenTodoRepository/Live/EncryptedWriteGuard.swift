import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

/// Refuses a change an encrypted account could never send, before any of it is written
/// (issue #81).
///
/// The encrypted transport sends a request whole or not at all. One queued op it cannot
/// place, authorize or write therefore holds back every change after it, on every sync,
/// until the op is gone. Such an op must never reach the outbox. Every local write of the
/// repository asks here inside its write transaction, with the ops it is about to queue.
/// A refusal is for the whole change: no op is left out, and nothing already queued is
/// touched.
///
/// An op is refused when
/// - its entity is of a kind ``EncryptedScopeResolver`` does not place (for example `note`),
/// - ``EncryptedExchange`` does not write its field or value (for example a malformed repeat rule), or
/// - it writes to a shared project and the caller records no approval for its entity in
///   ``SharedIntentLedger`` with this change.
///
/// Missing evidence is no reason to refuse: an account whose memberships are not known yet,
/// or a project the server has not confirmed, can still become sendable. Neither is a value
/// that is too large, which has its own recovery. The checks on sending stay as they are and
/// decide about every op again.
///
/// Accounts without the encryption marker are never affected.
enum EncryptedWriteGuard {
    /// The first op of a change that keeps it from being sent.
    enum Refusal: Hashable, Sendable {
        /// An entity of a shared project, without an approval recorded for it.
        case shared(EntityRef)
        /// A kind of entity, a field or a value the encrypted transport does not write.
        case unsupported(EntityRef)
    }

    /// Why `ops` cannot be queued, or `nil` when they can.
    ///
    /// - Parameter approved: the entities whose ops the caller records in
    ///   ``SharedIntentLedger`` in this same transaction, or it rolls back.
    static func refusal(
        of ops: [LocalOp], approved: Set<EntityRef> = [], in tx: any LocalStoreTransaction
    ) throws -> Refusal? {
        guard !ops.isEmpty, try tx.syncMetadata(AccountIdentity.encryptionMarker) != nil else { return nil }
        var sharing = try Sharing(ops, in: tx)
        for op in ops {
            let isShared = try sharing.reachesSharedProject(op.entity)
            if isShared, !approved.contains(op.entity) { return .shared(op.entity) }
            if !Transport.writes(op, shared: isShared) { return .unsupported(op.entity) }
        }
        return nil
    }

    /// Throws ``CommandError/unsupported(_:_:)`` when the `ops` of `command` cannot be queued.
    static func check(
        _ command: Command, ops: [LocalOp], approved: Set<EntityRef> = [], in tx: any LocalStoreTransaction
    ) throws {
        guard let refusal = try refusal(of: ops, approved: approved, in: tx) else { return }
        throw CommandError.unsupported(command.taskID, reason(for: refusal, of: command))
    }

    /// Throws `error` when `writes` cannot be queued. A protected name keeps its own error
    /// (``LocalStructure/refuseProtectedNames(_:in:)``).
    static func check(
        _ writes: [FieldWrite], approved: Set<EntityRef> = [], otherwise error: StructureError = .notAllowed,
        in tx: any LocalStoreTransaction
    ) throws {
        guard try refusal(of: ops(writes), approved: approved, in: tx) != nil else { return }
        try LocalStructure.refuseProtectedNames(writes, in: tx)
        throw error
    }

    /// Throws when `writes`, the whole plan of `intent`, cannot be queued: exactly the changes
    /// ``check(_:approved:otherwise:in:)`` refuses. ``StructureError/unsupported`` replaces
    /// ``StructureError/notAllowed`` for a change of projects that spans several of them, because
    /// ``StructurePlanner`` has checked the user's role for it already.
    static func check(
        _ writes: [FieldWrite], of intent: StructureIntent, in tx: any LocalStoreTransaction
    ) throws {
        do {
            try check(writes, in: tx)
        } catch StructureError.notAllowed {
            guard isRoleChecked(intent), try spansProjects(ops(writes), in: tx) else { throw StructureError.notAllowed }
            throw StructureError.unsupported
        }
    }

    /// Whether the plan of `intent` holds only writes on projects the user's role allows. Not so
    /// for a deletion, which also moves up sub-projects whatever the role in them is.
    private static func isRoleChecked(_ intent: StructureIntent) -> Bool {
        switch intent {
        case .createProject, .editProject, .moveProject, .archiveProject, .unarchiveProject: true
        default: false
        }
    }

    /// Whether `ops` write more than one project, or one that lies under another.
    private static func spansProjects(_ ops: [LocalOp], in tx: any LocalStoreTransaction) throws -> Bool {
        let projects = Set(ops.map(\.entity).filter { $0.kind == .project })
        guard projects.count == 1, let project = projects.first else { return projects.count > 1 }
        return try !Sharing(ops, in: tx).targets(of: project).isEmpty
    }

    private static func ops(_ writes: [FieldWrite]) -> [LocalOp] {
        writes.map { write in
            LocalOp(
                entity: EntityRef(kind: EntityKind(rawValue: write.entity.rawValue), id: write.id),
                field: write.field, value: LocalStructure.value(write.value))
        }
    }

    /// The existing reason that fits best. ``UnsupportedWrite/readOnlyProject`` is what an
    /// encrypted session already answers for a subtask of a shared project.
    private static func reason(for refusal: Refusal, of command: Command) -> UnsupportedWrite {
        guard case let .unsupported(entity) = refusal else { return .readOnlyProject }
        guard entity.kind == .reminder, command.reminderID == nil else { return .encryptedValue }
        // A date change that would have to move a reminder with it (``WriteSafety``).
        if case let .update(_, _, changes) = command, changes.due == nil, changes.deadline != nil {
            return .deadlineReminder
        }
        return .reminderNotRecomputable
    }
}

// MARK: - What the transport writes

extension EncryptedWriteGuard {
    /// Asks the parts that decide on sending, so that the answer here never differs from
    /// theirs.
    private enum Transport {
        static func writes(_ op: LocalOp, shared: Bool) -> Bool {
            guard let value = try? JSONDecoder().decode(JSONValue.self, from: op.value) else { return false }
            let wire = SyncOp(
                id: op.id.rawValue, entity: op.entity.kind.rawValue, entityId: op.entity.id, field: op.field,
                value: value, ts: 1, device: "")
            guard EncryptedScopeResolver.supportsEntity(wire.entity) else { return false }
            #if canImport(CryptoKit)
            let scope: EncryptedExchange.Scope = shared ? .shared : .personal
            do {
                _ = try EncryptedExchange.outboundText(wire, destination: scope)
                return true
            } catch {
                return false
            }
            #else
            // Without CryptoKit there is no encrypted transport, so nothing is sent at all.
            return true
            #endif
        }
    }
}

// MARK: - Sharing

extension EncryptedWriteGuard {
    /// Which entities belong to a shared project, by every link known here: the row, the
    /// confirmed registers, the outbox and the change itself. As for the resolver, one link
    /// into a shared project is enough.
    private struct Sharing {
        /// The kind of entity each link field names, by the kind that carries it.
        private static let links: [EntityKind: [String: EntityKind]] = [
            .task: ["project_id": .project, "parent_id": .task],
            .section: ["project_id": .project],
            .project: ["parent_id": .project],
            .comment: ["task_id": .task],
        ]

        private let tx: any LocalStoreTransaction
        private let shared: Set<String>
        /// The links the change itself writes.
        private var written: [EntityRef: Set<EntityRef>] = [:]
        private var answers: [EntityRef: Bool] = [:]

        init(_ ops: [LocalOp], in tx: any LocalStoreTransaction) throws {
            self.tx = tx
            shared = Set(try TeamDirectory.read(tx).map(\.projectID.rawValue))
            for op in ops {
                guard let target = Self.target(of: op.entity, field: op.field, value: op.value) else { continue }
                written[op.entity, default: []].insert(target)
            }
        }

        mutating func reachesSharedProject(_ start: EntityRef) throws -> Bool {
            guard !shared.isEmpty else { return false }
            if let answer = answers[start] { return answer }
            var seen: Set<EntityRef> = []
            var open = [start]
            // Every entity once, so a cycle in the stored hierarchy ends too.
            while let entity = open.popLast() {
                guard seen.insert(entity).inserted, answers[entity] != false else { continue }
                if answers[entity] == true || (entity.kind == .project && shared.contains(entity.id)) {
                    answers[start] = true
                    return true
                }
                open.append(contentsOf: try targets(of: entity))
            }
            for entity in seen { answers[entity] = false }
            return false
        }

        func targets(of entity: EntityRef) throws -> Set<EntityRef> {
            guard Self.links[entity.kind] != nil else { return [] }
            var targets = written[entity] ?? []
            for register in try tx.fieldRegisters(of: entity) {
                if let target = Self.target(of: entity, field: register.field, value: register.value) {
                    targets.insert(target)
                }
            }
            for op in try tx.pendingOps(.entity(entity), limit: nil) {
                if let target = Self.target(of: entity, field: op.field, value: op.value) { targets.insert(target) }
            }
            do {
                targets.formUnion(try rowTargets(of: entity))
            } catch LocalStoreError.corruptValue {
                // A row that cannot be decoded: its registers name the same links.
            }
            return targets
        }

        private func rowTargets(of entity: EntityRef) throws -> [EntityRef] {
            if entity.kind == .task {
                guard let row = try tx.task(TaskID(entity.id)) else { return [] }
                return [row.projectID.map(EntityRef.project), row.parentID.map(EntityRef.task)].compactMap { $0 }
            }
            if entity.kind == .project {
                guard let parent = try tx.project(ProjectID(entity.id))?.parentID else { return [] }
                return [.project(parent)]
            }
            if entity.kind == .section {
                guard let row = try tx.section(SectionID(entity.id)) else { return [] }
                return [.project(row.projectID)]
            }
            if entity.kind == .comment {
                guard let row = try tx.comment(CommentID(entity.id)) else { return [] }
                return [.task(row.taskID)]
            }
            return []
        }

        private static func target(of entity: EntityRef, field: String, value: Data) -> EntityRef? {
            guard let kind = links[entity.kind]?[field],
                let id = try? JSONDecoder().decode(String.self, from: value)
            else { return nil }
            return EntityRef(kind: kind, id: id)
        }
    }
}
