import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence

/// One planned request and the outbox ops it carries.
struct ExchangePlan: Sendable {
    var request: SyncRequest
    /// The outbox ops in `request.ops`, in the same order.
    var sent: [PendingOp]
    var cursor: Int64
    var unsendable: [SyncDiagnostic]
    /// Values skipped while deriving rows of kinds this version added (``ExchangeApplier/catchUpRows(in:)``).
    var caughtUp: [SyncDiagnostic] = []
    var guardedDeletion = false

    /// A response only identifies rejected operations. Check all available evidence before
    /// treating the remaining sent IDs as acknowledged, including when a proxy replays a
    /// pull-only response to a push. Equal-sized batches cannot be distinguished by counts.
    func accountsForBatch(_ response: SyncResponse) -> Bool {
        guard (0...sent.count).contains(response.applied),
            (0...(sent.count - response.applied)).contains(response.duplicates),
            response.rejected.count == sent.count - response.applied - response.duplicates
        else { return false }
        guard !response.rejected.isEmpty else { return true }
        var remaining = Set(sent.map(\.id))
        return response.rejected.allSatisfy { remaining.remove(OpID($0.id)) != nil }
    }

    /// The features every request names (docs/sync.md v1.15.0, "Exchange"; docs/
    /// build-a-client.md, "Send the right features"): `clock_skew` (refused instead of
    /// clamped, then restamped), `invalid_ops` (one bad op refused alone), `backfill_ack`
    /// (catch-up pages resent until acknowledged). `latest_docs` is added during a first copy.
    static let features = ["clock_skew", "invalid_ops", "backfill_ack"]

    /// Plans the next request in its own transaction: picks the batch, marks ops that
    /// cannot be sent as failed, and marks the batch as sent (no longer cancellable by
    /// undo) before it leaves (docs/build-a-client.md, "Retry without losing or
    /// duplicating": "Remove an entry only after the answer is in").
    static func prepare(
        in tx: any LocalStoreTransaction, opLimit: Int, byteLimit: Int, timeZone: TimeZone, now: Date,
        pullOnly: Bool = false, pulled: Bool = false
    ) throws -> ExchangePlan {
        let caughtUp = try ExchangeApplier.catchUpRows(in: tx)
        let checkpoint = try tx.syncCheckpoint()
        let metadata = try SyncMetadata.read(tx)
        var unsendable: [SyncDiagnostic] = []
        var batch: [PendingOp] = []
        var wire: [SyncOp] = []
        // Issue #81: deletions that were checked after the last pull go before everything else.
        #if canImport(CryptoKit)
        let deletions = try GuardedDeletions.plan(in: tx, now: now, pullOnly: pullOnly, pulled: pulled)
        // Copies of a shared move that can be neither sent nor reviewed hold nothing else back.
        let isolated = try RevokedMoveCopies.isolate(in: tx)
        #else
        let deletions: (ready: [PendingOp], waiting: Set<EntityRef>) = ([], [])
        let isolated: Set<EntityRef> = []
        #endif
        var checked = deletions.ready
        let held = try heldEntities(in: tx).union(deletions.waiting).union(isolated)
        while !pullOnly && wire.isEmpty {
            if checked.isEmpty {
                batch = try OutboxBatchPlanner.nextBatch(in: tx, limit: opLimit, byteLimit: byteLimit, excluding: held)
            } else {
                batch = checked
                checked = []
            }
            if batch.isEmpty { break }
            try LocalStructure.protectQueuedNames(&batch, in: tx)
            var bad: [OpID] = []
            for op in batch {
                if let sync = OutboxBatchPlanner.wireOp(op, deviceID: checkpoint.deviceID) {
                    wire.append(sync)
                } else {
                    bad.append(op.id)
                    unsendable.append(.unsendableOp(entity: op.entity, field: op.field))
                }
            }
            if !bad.isEmpty {
                try tx.markOpsFailed(bad, error: .contract())
                let badSet = Set(bad)
                batch.removeAll { badSet.contains($0.id) }
            }
        }
        try tx.markOpsSent(batch.map(\.id))
        var features = features
        if !metadata.firstCopyComplete { features.append("latest_docs") }
        let offset = timeZone.secondsFromGMT(for: now) / 60
        let request = SyncRequest(
            device: checkpoint.deviceID, cursor: checkpoint.cursor, ops: wire, features: features,
            backfillAck: metadata.backfillAck, tzOffset: min(840, max(-840, offset)))
        return ExchangePlan(
            request: request, sent: batch, cursor: checkpoint.cursor, unsendable: unsendable, caughtUp: caughtUp,
            guardedDeletion: !deletions.ready.isEmpty)
    }

    /// Entities with an op that waits for a release (``HeldOps``); their later ops wait too.
    static func heldEntities(in tx: any LocalStoreTransaction) throws -> Set<EntityRef> {
        Set(try HeldOps.current(in: tx).map(\.entity))
    }

    /// `true` when a request planned now would carry ops. Deletions that still wait for a
    /// complete pull (``GuardedDeletions``) don't count, and neither does what is left out with
    /// the copies of a shared move (``RevokedMoveCopies``).
    static func hasOpsToSend(in tx: any LocalStoreTransaction) throws -> Bool {
        #if canImport(CryptoKit)
        let deletions = try GuardedDeletions.state(in: tx)
        let isolated = try RevokedMoveCopies.isolate(in: tx)
        #else
        let deletions: (isReady: Bool, waiting: Set<EntityRef>) = (false, [])
        let isolated: Set<EntityRef> = []
        #endif
        if deletions.isReady { return true }
        let held = try heldEntities(in: tx).union(deletions.waiting).union(isolated)
        return try !OutboxBatchPlanner.nextBatch(in: tx, limit: 1, byteLimit: .max, excluding: held).isEmpty
    }
}

/// What applying one answer did.
struct ExchangeResult: Sendable {
    var hasMore = false
    /// The server was restored from a backup: everything was re-emitted, cursor 0.
    var regenerated = false
    /// A temporary refusal (`rate_limited`): the ops stay pending, the run stops.
    var temporary: AppError?
    /// Ops refused with `clock_skew` and restamped, to be resent in this run.
    var restamped = 0
    var acknowledged = 0
    var pulled = 0
    var refused: [OpRejection] = []
    var diagnostics: [SyncDiagnostic] = []
    /// Changes others made that may be worth a notification (issue #159, ``TeamSignals``).
    var signals: [TeamSignal] = []
}

/// Applies one answer of `POST /api/v1/sync` in one ``LocalStore`` transaction, so that
/// the outbox, the registers, the rows, the cursor, the clock and the engine's metadata
/// change together or not at all (docs/sync.md v1.15.0, "Exchange", client loop step 2:
/// "on success delete those outbox rows, apply the returned ops with the winner rule,
/// store the new cursor"; architecture.md, "Data flow").
enum ExchangeApplier {
    static func apply(
        _ response: SyncResponse, sent: [PendingOp], receivedAt: Date, in tx: any LocalStoreTransaction
    ) throws -> ExchangeResult {
        var result = ExchangeResult()
        let checkpoint = try tx.syncCheckpoint()
        var metadata = try SyncMetadata.read(tx)
        let storedAccess = try RestoreAccessGuard.read(tx)
        var access = storedAccess
        let answer = Classification(response, sent: sent)
        result.acknowledged = answer.acknowledged.count
        result.refused = answer.final

        // "The only stale-cursor case is a changed generation" (docs/sync.md, "Log generation").
        let generation = response.generation.isEmpty ? nil : response.generation
        let isRestored = generation != nil && checkpoint.generation != nil && generation != checkpoint.generation
        // Read before this answer's memberships replace it (``EncryptedRestoreReplay``).
        let earlierDirectory = try isRestored ? TeamDirectory.read(tx) : []

        // The workspace directory (issue #196): replaced by every answer that lists it.
        if let workspaces = response.workspaces {
            try WorkspaceDirectory.store(workspaces, in: tx)
        }
        // The shared projects with roles and members (issue #159): replaced likewise.
        if let memberships = response.memberships {
            try TeamDirectory.store(memberships, in: tx)
        }

        // Before the acknowledged ops leave the outbox: note edits that may turn out to have
        // lost to the note's new document (issues #81, #49).
        let noteEdits = try ConcurrentNoteEdits.collect(answer.acknowledged, sent: answer.sentByID, in: tx)

        // Re-emit every stored field with its stored clock, keep the outbox, cursor 0, pull
        // from zero (Log generation). An encrypted account leaves out what it cannot send.
        if let generation, isRestored {
            let reemitted = try tx.resetForNewGeneration(generation, now: receivedAt)
            try tx.acknowledgeOps(answer.acknowledged)
            try settleRefusals(answer, in: tx)
            try EncryptedRestoreReplay.withhold(
                reemitted, known: metadata.sharedProjects, directory: earlierDirectory,
                answered: response.memberships, in: tx)
            // Which projects the pull from zero may remove because of the restore (issue #81).
            try RestoreAccessLoss.expect(known: metadata.sharedProjects, answered: response.memberships, in: tx)
            access.restart()
            let touched = try access.placed(answer.touched(), purged: [], hasMore: true, in: tx)
            try access.write(replacing: storedAccess, in: tx)
            metadata.backfillAck = 0
            metadata.firstCopyComplete = false
            try metadata.write(tx)
            try adjustClock(serverTime: response.serverTime, receivedAt: receivedAt, restamping: answer, in: tx)
            result.diagnostics = try materialize(touched, purged: [], refusedFields: answer.refusedFields, in: tx)
            #if canImport(CryptoKit)
            try GuardedDeletions.settle(sent: sent, complete: false, restored: true, at: receivedAt, in: tx)
            #endif
            try RefusedStructureChanges.changes(in: tx)
            // Judged once the pull from zero is complete.
            try ConcurrentNoteEdits.settle(noteEdits, purged: [], complete: false, in: tx)
            result.regenerated = true
            result.restamped = answer.clockSkew.count
            return result
        }

        // Purges: the markers, plus what the server purges with them, plus projects that
        // left `memberships`. Ops of such a project in this answer go too: after a restore
        // they can be what a device of this account sent back, and they lack what this device
        // wrote, so they neither prove access nor make the project whole
        // (docs/shared-project-restore-warning.md, "When the account owns the project").
        var purged = response.purged.map { EntityRef(kind: EntityKind(rawValue: $0.entity), id: $0.entityId) }
        var purgedProjects = Set(purged.filter { $0.kind == .project }.map(\.id))
        var left: Set<String> = []
        if let memberships = response.memberships {
            let listed = Set(memberships.compactMap(\.projectId))
            left = (metadata.sharedProjects ?? []).subtracting(listed)
            for project in left {
                purged.append(EntityRef(kind: .project, id: project))
                purgedProjects.insert(project)
            }
            metadata.sharedProjects = listed
            access.judge(listed: listed, left: left)
        }
        let received = response.ops.map { op in
            ReceivedOp(
                id: OpID(op.id), entity: EntityRef(kind: EntityKind(rawValue: op.entity), id: op.entityId),
                field: op.field, value: JSONCoding.encode(op.value), ts: op.ts, device: op.device)
        }
        result.pulled = received.count

        // The server does not echo this device's writes, and none of this answer is stored yet.
        // So where a task is now depends on the accepted ops too: a new one can get its first
        // confirmed project in the answer that removes the project, and a move can have left the
        // removed project again. Refused ops place nothing.
        let accepted = answer.acknowledged.compactMap { answer.sentByID[$0] }
        let placements = RestoreAccessGuard.placements(accepted: accepted, received: received)
        let members = try tasks(inProjects: purgedProjects, placements: placements, in: tx)
        purged += members
        // "Purging a task purges its comments" (docs/sync.md, "Comments"), here also for the
        // tasks of a shared project this account left (issue #159).
        let markedComments = Set(purged.filter { $0.kind == .comment })
        purged += try comments(
            ofTasks: Set(purged.filter { $0.kind == .task }.map(\.id)), pulled: response.ops, in: tx
        ).filter { !markedComments.contains($0) }

        // What this answer, a later page of the pull from zero for example, still holds of a
        // project whose access ended in a restore (issue #81).
        purged += try access.removals(
            pulled: response.ops, received: received, left: left, placements: placements, in: tx
        ).subtracting(purged).sorted()
        let purgedSet = Set(purged)
        #if canImport(CryptoKit)
        try GuardedDeletions.beforePurge(purgedSet, at: receivedAt, in: tx)
        #endif

        // Before the purge removes them: purged tasks with changes not sent yet get a
        // one-time notice (issue #299).
        try PurgedUnsentChanges.record(purged: purged, members: members, accepted: accepted, in: tx)

        // A stale answer (another request on the same store got further) never moves the
        // cursor back; its ops are a subset of what is applied, and LWW is idempotent.
        try tx.applyServerChanges(
            ServerChanges(
                acknowledged: answer.acknowledged, rejected: [], ops: received, purged: purged,
                cursor: max(checkpoint.cursor, response.cursor), generation: generation, syncedAt: receivedAt))
        try settleRefusals(answer, in: tx)

        var touched = answer.touched()
        touched.formUnion(received.map(\.entity))
        touched = try access.placed(touched, purged: purgedSet, hasMore: response.hasMore, in: tx)
        result.diagnostics = try materialize(touched, purged: purgedSet, refusedFields: answer.refusedFields, in: tx)
        #if canImport(CryptoKit)
        // Issue #81: what this answer brought can be a reason not to delete a moved task.
        try GuardedDeletions.settle(sent: sent, complete: !response.hasMore, at: receivedAt, in: tx)
        #endif
        // Issue #26: what the user entered for an item that just left the account goes too.
        try RefusedStructureChanges.changes(in: tx)
        try ConcurrentNoteEdits.settle(noteEdits, purged: purgedSet, complete: !response.hasMore, in: tx)
        // Shared projects that a server restore took get a one-time warning (issue #81).
        try RestoreAccessLoss.settle(response, in: tx)

        // Issue #159: who created which task, and what others changed. Not from a first
        // copy or a new member's catch-up pages: those replay history, not news. Nothing is
        // recorded about a task that just left.
        try TeamSignals.recordAuthors(
            response.ops.filter { op in
                !purgedSet.contains(EntityRef(kind: EntityKind(rawValue: op.entity), id: op.entityId))
            }, in: tx)
        if metadata.firstCopyComplete, response.backfillSeq == nil {
            result.signals = try TeamSignals.collect(response.ops, deviceID: checkpoint.deviceID, in: tx)
        }

        try adjustClock(serverTime: response.serverTime, receivedAt: receivedAt, restamping: answer, in: tx)
        result.restamped = answer.clockSkew.count

        if let backfill = response.backfillSeq { metadata.backfillAck = backfill }
        if !response.hasMore {
            metadata.firstCopyComplete = true
            access.completePull()
        }
        try metadata.write(tx)
        try access.write(replacing: storedAccess, in: tx)

        result.hasMore = response.hasMore
        if !answer.rateLimited.isEmpty { result.temporary = .rateLimited(retryAfter: nil) }
        return result
    }

    /// The answer, op by op (docs/build-a-client.md, "Classify what came back"): every
    /// sent op not in `rejected` was stored or already stored.
    struct Classification {
        var acknowledged: [OpID] = []
        /// "A final verdict on that op": `forbidden`, `scope_change`, `not_a_member`,
        /// `cycle`, `not_in_scope`, `invalid_reminder`, `invalid_planned_end`,
        /// `invalid_day`, `append_taken`, `invalid`, and any reason not known ("Treat it as
        /// final and surface it").
        var final: [OpRejection] = []
        /// `unknown_field`: "keep an `unknown_field` op and offer it again".
        var unknownField: [OpID] = []
        /// `clock_skew`: "Correct the clock, restamp the op (same id, new `ts`), and resend
        /// in the same run".
        var clockSkew: [PendingOp] = []
        /// `rate_limited`: "Keep the op and retry after a backoff".
        var rateLimited: [OpID] = []
        var sentByID: [OpID: PendingOp] = [:]

        init(_ response: SyncResponse, sent: [PendingOp]) {
            sentByID = Dictionary(sent.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var rejected = Set<OpID>()
            for rejection in response.rejected {
                let id = OpID(rejection.id)
                guard let op = sentByID[id], rejected.insert(id).inserted else { continue }
                switch rejection.reason {
                case "clock_skew": clockSkew.append(op)
                case "rate_limited": rateLimited.append(id)
                case "unknown_field": unknownField.append(id)
                default: final.append(OpRejection(opID: id, reason: rejection.reason))
                }
            }
            acknowledged = sent.map(\.id).filter { !rejected.contains($0) }
        }

        var refusedFields: [EntityRef: Set<String>] {
            var fields: [EntityRef: Set<String>] = [:]
            for rejection in final {
                guard let op = sentByID[rejection.opID], RefusedStructureChanges.kinds.contains(op.entity.kind)
                else { continue }
                fields[op.entity, default: []].insert(op.field)
            }
            return fields
        }

        /// Entities whose rows may change: everything sent.
        func touched() -> Set<EntityRef> {
            Set(sentByID.values.map(\.entity))
        }
    }

    /// Final refusals are kept as rejected for the UI ("Drop it, keep a record, and tell
    /// the user"); ops without a command (re-emitted after a restore, not user input) are
    /// dropped, and so are those of projects, sections and labels (issue #320) and of
    /// notes (copied when a shared project is deleted, issue #334), which no task's refused
    /// changes list: their command's outcome records the refusal and the rows go back to
    /// the server's values. What the user entered for a project, section or label is kept
    /// first (``RefusedStructureChanges``, issue #26). `unknown_field` ops are kept as
    /// failed and offered again on Retry.
    private static func settleRefusals(_ answer: Classification, in tx: any LocalStoreTransaction) throws {
        try RefusedStructureChanges.record(
            answer.final.compactMap { refusal in
                answer.sentByID[refusal.opID].map { (op: $0, reason: refusal.reason) }
            }, in: tx)
        try tx.markOpsRejected(answer.final)
        let structureKinds: Set<EntityKind> = [.project, .section, .label, "note"]
        let reemitted = answer.final.map(\.opID).filter { id in
            guard let op = answer.sentByID[id] else { return false }
            return op.commandID == nil || structureKinds.contains(op.entity.kind)
        }
        try tx.removePendingOps(reemitted)
        try tx.markOpsFailed(answer.unknownField, error: .contract())
    }

    /// Tasks the server purges with a purged project: "Purging a project purges every
    /// task … that references it in the same scope" (docs/sync.md, "Purge"); and "a device
    /// purges a project (and its tasks) that it knew as shared and that is no longer
    /// listed" (docs/sync.md, "Sharing scopes").
    ///
    /// Only the project a task is in once the answer is applied counts, by the winner rule. One
    /// that an accepted or pulled op moved on, or that a refused or older op names, does not.
    ///
    /// - Parameter placements: the answer's winners (``RestoreAccessGuard/placements(accepted:received:)``).
    static func tasks(
        inProjects projects: Set<String>, placements: [EntityRef: FieldRegister], in tx: any LocalStoreTransaction
    ) throws -> [EntityRef] {
        guard !projects.isEmpty else { return [] }
        let stored = try tx.fieldRegisters(kind: .task, field: TaskField.projectID.rawValue)
        let naming = (stored + placements.values).filter { register in
            guard register.entity.kind == .task, let project = RestoreAccessGuard.string(register.value)
            else { return false }
            return projects.contains(project)
        }
        return try Set(naming.map(\.entity)).filter { task in
            guard let project = try RestoreAccessGuard.project(of: task, placements: placements, in: tx)
            else { return false }
            return projects.contains(project)
        }.sorted()
    }

    /// Comment ownership is immutable. A local edit made during the exchange may have
    /// only a row or queued association, and the reply may introduce a new comment.
    static func comments(
        ofTasks tasks: Set<String>, pulled: [SyncOp], in tx: any LocalStoreTransaction
    ) throws -> [EntityRef] {
        guard !tasks.isEmpty else { return [] }
        var comments = Set<EntityRef>()
        for task in tasks {
            for row in try tx.comments(ofTask: TaskID(task)) {
                comments.insert(.comment(row.id))
            }
        }
        let field = CommentField.taskID.rawValue
        let decoder = JSONDecoder()
        func collect(_ entity: EntityRef, _ value: Data) {
            if let task = try? decoder.decode(String.self, from: value), tasks.contains(task) {
                comments.insert(entity)
            }
        }
        for register in try tx.fieldRegisters(kind: .comment, field: field) {
            collect(register.entity, register.value)
        }
        for op in try tx.pendingOps(.all, limit: nil) where op.entity.kind == .comment && op.field == field {
            collect(op.entity, op.value)
        }
        for op in pulled where op.entity == EntityKind.comment.rawValue && op.field == field {
            if case let .string(task) = op.value, tasks.contains(task) {
                comments.insert(.comment(CommentID(op.entityId)))
            }
        }
        return comments.sorted()
    }

    /// Entity kinds whose rows this version materializes but an earlier one only kept as
    /// registers (sections and labels, WP-27).
    static let catchUpKinds: [EntityKind] = [.section, .label]
    private static let caughtUpKey = "materialized_kinds"

    /// Once per store: derives the rows of ``catchUpKinds`` entities whose registers were
    /// stored before this version materialized them; their tables start empty (migration
    /// v4) and the server does not send those ops again. Runs in the planning transaction.
    static func catchUpRows(in tx: any LocalStoreTransaction) throws -> [SyncDiagnostic] {
        let done = try tx.syncMetadata(caughtUpKey)
            .flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        let missing = Set(catchUpKinds.map(\.rawValue)).subtracting(done)
        guard !missing.isEmpty else { return [] }
        let entities = Set(try tx.fieldRegisters().map(\.entity).filter { missing.contains($0.kind.rawValue) })
        let diagnostics = try materialize(entities, purged: [], in: tx)
        try tx.setSyncMetadata(JSONCoding.encode((Set(done).union(missing)).sorted()), for: caughtUpKey)
        return diagnostics
    }

    /// Re-derives the rows of touched tasks, projects, sections, labels, saved locations,
    /// reminders and comments (``RowMaterializer``). Saved locations and reminders stored before
    /// this version are derived by the store's migration v7, not by ``catchUpRows(in:)``.
    static func materialize(
        _ touched: Set<EntityRef>, purged: Set<EntityRef>, refusedFields: [EntityRef: Set<String>] = [:],
        in tx: any LocalStoreTransaction
    ) throws -> [SyncDiagnostic] {
        var diagnostics: [SyncDiagnostic] = []
        for entity in touched.sorted() where !purged.contains(entity) {
            let pending = try tx.pendingOps(.entity(entity), limit: nil)
            let registers = try tx.fieldRegisters(of: entity)
            var winners = RowMaterializer.winners(registers: registers, pending: pending)
            // An optional field can be absent on a confirmed item. After a refusal
            // restore its default only if neither a register nor a queued edit wins.
            // These defaults are for the row only and never enter the sync store.
            if let fields = refusedFields[entity], !registers.isEmpty {
                for field in ["deleted_at", "color"] where fields.contains(field) && winners[field] == nil {
                    winners[field] = FieldRegister(
                        entity: entity, field: field, value: Data("null".utf8), ts: 0, device: "")
                }
            }
            switch entity.kind {
            case .task:
                let id = TaskID(entity.id)
                let current: TaskItem?
                do {
                    current = try tx.task(id)
                } catch LocalStoreError.corruptValue where winners[TaskField.title.rawValue] != nil {
                    // The row is damaged, the registers it is derived from are not: derive it
                    // anew. Otherwise this one row would fail every exchange that touches it.
                    current = nil
                }
                let (row, skipped) = RowMaterializer.task(id, current: current, winners: winners)
                diagnostics += skipped.map { .skippedValue(entity: entity, field: $0) }
                guard let row else { continue }
                if let current, RowMaterializer.sameStoredValues(current, row) { continue }
                try tx.upsertTask(row)
            case .project:
                let id = ProjectID(entity.id)
                let current = try tx.project(id)
                let currentDeletedAt = try tx.projectDeletedAt(id)
                var (row, deletedAt, skipped) = RowMaterializer.project(
                    id, current: current, currentDeletedAt: currentDeletedAt, winners: winners)
                // `archived` is optional: a project the server never had a value for is
                // active. Without this, an archive the server refused would stay in the row
                // once its op is gone (issue #418). A project without any register exists on
                // this device only and keeps its row.
                if row?.isArchived == true, winners[ProjectField.archived.rawValue] == nil,
                    try !tx.fieldRegisters(of: entity).isEmpty
                {
                    row?.isArchived = false
                }
                diagnostics += skipped.map { .skippedValue(entity: entity, field: $0) }
                guard let row else { continue }
                if row != current { try tx.upsertProject(row) }
                if deletedAt != currentDeletedAt || current == nil { try tx.setProjectDeletedAt(id, deletedAt) }
            case .section:
                let id = SectionID(entity.id)
                let current = try tx.section(id)
                let (row, skipped) = RowMaterializer.section(id, current: current, winners: winners)
                diagnostics += skipped.map { .skippedValue(entity: entity, field: $0) }
                if let row, row != current { try tx.upsertSection(row) }
            case .label:
                let id = LabelID(entity.id)
                let current = try tx.label(id)
                let (row, skipped) = RowMaterializer.label(id, current: current, winners: winners)
                diagnostics += skipped.map { .skippedValue(entity: entity, field: $0) }
                if let row, row != current { try tx.upsertLabel(row) }
            case .place:
                let id = PlaceID(entity.id)
                let current = try tx.place(id)
                let (row, skipped) = RowMaterializer.place(id, current: current, winners: winners)
                diagnostics += skipped.map { .skippedValue(entity: entity, field: $0) }
                if let row, row != current { try tx.upsertPlace(row) }
            case .reminder:
                let id = ReminderID(entity.id)
                let current = try tx.reminder(id)
                let (row, skipped) = RowMaterializer.reminder(id, current: current, winners: winners)
                diagnostics += skipped.map { .skippedValue(entity: entity, field: $0) }
                if let row, row != current { try tx.upsertReminder(row) }
            case .comment:
                let id = CommentID(entity.id)
                let current = try tx.comment(id)
                if winners.isEmpty {
                    // A new comment the server refused for good (no register, only refused
                    // ops): it exists nowhere, so the thread stops showing it.
                    if current != nil { try tx.removeComment(id) }
                    continue
                }
                let (row, skipped) = RowMaterializer.comment(id, current: current, winners: winners)
                diagnostics += skipped.map { .skippedValue(entity: entity, field: $0) }
                if let row, row != current { try tx.upsertComment(row) }
            default:
                continue
            }
        }
        return diagnostics
    }

    /// The clock rules after an exchange (docs/sync.md v1.15.0, "Clocks"): adopt
    /// `serverTime − now` as offset when the skew is over two seconds, else zero; bring a
    /// `last` more than five minutes ahead of `serverTime` back to it. Ops refused with
    /// `clock_skew` are stamped again: `last` restarts from `serverTime` when it is more
    /// than 2.5 minutes ahead, "ops that shared a timestamp share the new one, their order
    /// is kept".
    private static func adjustClock(
        serverTime: Int64, receivedAt: Date, restamping answer: Classification, in tx: any LocalStoreTransaction
    ) throws {
        var checkpoint = try tx.syncCheckpoint()
        let skew = serverTime - JSONCoding.milliseconds(receivedAt)
        checkpoint.clock.offset = abs(skew) > 2_000 ? skew : 0
        if checkpoint.clock.last > serverTime + 5 * 60_000 { checkpoint.clock.last = serverTime }
        if !answer.clockSkew.isEmpty {
            if checkpoint.clock.last > serverTime + 150_000 { checkpoint.clock.last = serverTime }
            var groups: [(ts: Int64, ids: [OpID])] = []
            for op in answer.clockSkew.sorted(by: { $0.sequence < $1.sequence }) {
                if let last = groups.last, last.ts == op.ts {
                    groups[groups.count - 1].ids.append(op.id)
                } else {
                    groups.append((op.ts, [op.id]))
                }
            }
            for group in groups {
                try tx.setTimestamp(checkpoint.clock.tick(now: receivedAt), ofOps: group.ids)
            }
        }
        try tx.setSyncCheckpoint(checkpoint)
    }
}
