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
    /// Where the store was. The answer says what follows there and nowhere else.
    var position: UnfiledTasks.Position
    /// The answer the store had last (``SyncMetadata/lastAnswer``).
    var lastAnswer: UUID?
    var unsendable: [SyncDiagnostic]
    /// Values skipped while deriving rows of kinds this version added (``ExchangeApplier/catchUpRows(in:)``).
    var caughtUp: [SyncDiagnostic] = []
    var guardedDeletion = false
    /// Some of its moves were never sent before (``UnsentMoves``).
    var hasUnsentMoves = false
    /// The request is empty although changes wait: it only asks for the server's generation.
    var isProbe = false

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

    /// Why the answer to this request must not be stored any more (``SyncEngine``, "An overtaken
    /// answer").
    enum Overtaken: Hashable, Sendable {
        /// The store is somewhere else in the log.
        case moved
        /// The store is at the same place, but another answer was stored there, and the two list other
        /// shared projects. Nothing says which of them is newer.
        case relisted
    }

    /// Ask in the transaction that would store the answer. Answers that crossed without a difference
    /// between their lists don't disturb each other.
    func overtaken(by response: SyncResponse, in tx: any LocalStoreTransaction) throws -> Overtaken? {
        guard try position == .current(in: tx) else { return .moved }
        guard let memberships = response.memberships, try SyncMetadata.read(tx).lastAnswer != lastAnswer,
            try TeamDirectory.memberships(memberships) != TeamDirectory.read(tx)
        else { return nil }
        return .relisted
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
    ///
    /// - Parameter isFirst: no answer of this run named the server's generation yet, and the
    ///   transport does not check the access to shared projects by itself. The request
    ///   is then empty when the account has shared projects: one with changes could reach a server
    ///   that was just restored, and that puts an item it doesn't know into the account of whoever
    ///   sends it first (docs/shared-project-restore-warning.md).
    /// - Parameter isSubmitted: the transport submits the request before it leaves (``UnsentMoves``).
    static func prepare(
        in tx: any LocalStoreTransaction, opLimit: Int, byteLimit: Int, timeZone: TimeZone, now: Date,
        pullOnly: Bool = false, pulled: Bool = false, isFirst: Bool = false, isSubmitted: Bool = false
    ) throws -> ExchangePlan {
        let caughtUp = try ExchangeApplier.catchUpRows(in: tx)
        let checkpoint = try tx.syncCheckpoint()
        let position = try UnfiledTasks.Position.current(in: tx)
        let metadata = try SyncMetadata.read(tx)
        var unsendable: [SyncDiagnostic] = []
        var batch: [PendingOp] = []
        var wire: [SyncOp] = []
        let closed = try closedEntities(in: tx)
        // Issue #81: deletions that were checked after the last pull go before everything else.
        #if canImport(CryptoKit)
        let deletions = try GuardedDeletions.plan(
            in: tx, now: now, pullOnly: pullOnly, pulled: pulled, excluding: closed)
        // Copies of a shared move that can be neither sent nor reviewed hold nothing else back.
        let isolated = try RevokedMoveCopies.isolate(in: tx)
        #else
        let deletions: (ready: [PendingOp], waiting: Set<EntityRef>) = ([], [])
        let isolated: Set<EntityRef> = []
        #endif
        var checked = deletions.ready
        let held = try heldEntities(in: tx).union(closed).union(deletions.waiting).union(isolated)
        let mustProbe = try !pullOnly && isFirst && RestoredProjects.needsGenerationFirst(metadata, in: tx)
        let isEmpty = pullOnly || mustProbe
        let isProbe =
            try mustProbe
            && !OutboxBatchPlanner.nextBatch(in: tx, limit: 1, byteLimit: .max, excluding: held).isEmpty
        while !isEmpty && wire.isEmpty {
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
        #if canImport(CryptoKit)
        let unsent = try UnsentMoves.plan(batch, isSubmitted: isSubmitted, in: tx)
        #else
        let unsent: Set<OpID> = []
        #endif
        try UnfiledTasks.noteMoves(batch.filter { !unsent.contains($0.id) }, in: tx)
        var features = features
        if !metadata.firstCopyComplete { features.append("latest_docs") }
        let offset = timeZone.secondsFromGMT(for: now) / 60
        let request = SyncRequest(
            device: checkpoint.deviceID, cursor: checkpoint.cursor, ops: wire, features: features,
            backfillAck: metadata.backfillAck, tzOffset: min(840, max(-840, offset)))
        return ExchangePlan(
            request: request, sent: batch, cursor: checkpoint.cursor, position: position,
            lastAnswer: metadata.lastAnswer, unsendable: unsendable, caughtUp: caughtUp,
            guardedDeletion: !deletions.ready.isEmpty, hasUnsentMoves: !unsent.isEmpty, isProbe: isProbe)
    }

    /// Entities with an op that waits for a release (``HeldOps``); their later ops wait too.
    private static func heldEntities(in tx: any LocalStoreTransaction) throws -> Set<EntityRef> {
        Set(try HeldOps.current(in: tx).map(\.entity))
    }

    /// Entities whose changes no request may carry, however they were queued (issue #81):
    /// everything in, or on its way into,
    /// - a project whose ownership a server restore left open (``RestoredProjects``), also while the
    ///   server lists it as the account's own but it is not back yet;
    /// - what is protected since a restore (``RestoreProtection``), by its ID. The store has
    ///   nothing else of it, so an old Undo step for one field doesn't show where it belongs;
    /// - what has no known place since a restore cut a pull off (``UnplacedItems``).
    ///
    /// The changes stay in the outbox. They are sent once the protection ends.
    static func closedEntities(in tx: any LocalStoreTransaction) throws -> Set<EntityRef> {
        let listed = try SyncMetadata.read(tx).sharedProjects ?? []
        let restored = try RestoredProjects.read(tx)
        let open = restored.unsendable(listed: listed).union(restored.awaitingReturn)
        let protected = try RestoreProtection.protectedEntities(in: tx)
        let unplaced = try UnplacedItems.read(tx)
        // The protection can last for good, but the outbox is empty most of the time.
        guard !open.isEmpty || !protected.isEmpty || !unplaced.protected.isEmpty,
            try !tx.pendingOps(.all, limit: 1).isEmpty
        else { return [] }
        return try ProjectContents(of: open, including: protected, in: tx).affected.union(unplaced.held(in: tx))
    }

    /// `true` when a request planned now would carry ops. Deletions that still wait for a
    /// complete pull (``GuardedDeletions``) don't count, and neither does what is left out with
    /// the copies of a shared move (``RevokedMoveCopies``) or after a restore
    /// (``closedEntities(in:)``).
    static func hasOpsToSend(in tx: any LocalStoreTransaction) throws -> Bool {
        let closed = try closedEntities(in: tx)
        #if canImport(CryptoKit)
        let deletions = try GuardedDeletions.state(in: tx, excluding: closed)
        let isolated = try RevokedMoveCopies.isolate(in: tx)
        #else
        let deletions: (isReady: Bool, waiting: Set<EntityRef>) = (false, [])
        let isolated: Set<EntityRef> = []
        #endif
        if deletions.isReady { return true }
        let held = try heldEntities(in: tx).union(closed).union(deletions.waiting).union(isolated)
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
    /// Projects were withheld with this answer (``RestoredProjects``).
    var withheld = false
    /// It brought withheld projects back, or stored anchors (``ProjectAnchors``).
    var settledOwnership = false
    /// Changes others made that may be worth a notification (issue #159, ``TeamSignals``).
    var signals: [TeamSignal] = []
}

/// Applies one answer of `POST /api/v1/sync` in one ``LocalStore`` transaction, so that
/// the outbox, the registers, the rows, the cursor, the clock and the engine's metadata
/// change together or not at all (docs/sync.md v1.15.0, "Exchange", client loop step 2:
/// "on success delete those outbox rows, apply the returned ops with the winner rule,
/// store the new cursor"; architecture.md, "Data flow").
enum ExchangeApplier {
    /// Only for an answer that was not overtaken (``ExchangePlan/overtaken(by:in:)``).
    ///
    /// - Parameters:
    ///   - proven: projects proven to be the account's own since the answer before this one
    ///     (``ProjectOwnership``). They count only if this answer names the same generation.
    ///   - anchors: read since the answer before this one, stored on the same condition.
    static func apply(
        _ response: SyncResponse, sent: [PendingOp], receivedAt: Date, proven: ProvenProjects? = nil,
        anchors: ProjectAnchors? = nil, in tx: any LocalStoreTransaction
    ) throws -> ExchangeResult {
        var result = ExchangeResult()
        let checkpoint = try tx.syncCheckpoint()
        let position = try UnfiledTasks.Position.current(in: tx)
        var metadata = try SyncMetadata.read(tx)
        metadata.lastAnswer = UUID()
        let storedAccess = try RestoreAccessGuard.read(tx)
        var access = storedAccess
        let storedRestored = try RestoredProjects.read(tx)
        var restored = storedRestored
        let storedUnplaced = try UnplacedItems.read(tx)
        var unplaced = storedUnplaced
        let hiddenBefore = try storedUnplaced.hidden(in: tx)
        let storedShares = try FormerShares.read(tx)
        var shares = storedShares
        let answer = Classification(response, sent: sent)
        result.acknowledged = answer.acknowledged.count
        result.refused = answer.final

        // "The only stale-cursor case is a changed generation" (docs/sync.md, "Log generation").
        let generation = response.generation.isEmpty ? nil : response.generation
        let isRestored = generation != nil && checkpoint.generation != nil && generation != checkpoint.generation
        // Read before this answer's memberships replace it (``EncryptedRestoreReplay``, ``FormerShares``).
        let storedDirectory = try tx.syncMetadata(TeamDirectory.key)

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
            let unfiled = try UnfiledTasks.proven(in: tx)
            let earlierDirectory = TeamDirectory.decode(storedDirectory)
            let reemitted = try tx.resetForNewGeneration(generation, now: receivedAt)
            try tx.acknowledgeOps(answer.acknowledged)
            try settleRefusals(answer, in: tx)
            try EncryptedRestoreReplay.withhold(
                reemitted, known: metadata.sharedProjects, directory: earlierDirectory,
                answered: response.memberships, unfiled: unfiled, in: tx)
            // The account's own projects that are missing are kept aside before anything of them is
            // sent again; which others the pull from zero may remove is noted (issue #81).
            let decision = restored.restart(
                known: metadata.sharedProjects, directory: earlierDirectory,
                anchors: try ProjectAnchors.read(tx).flatMap { $0.generation == checkpoint.generation ? $0 : nil },
                account: try tx.syncMetadata(StoreScopeEvidence.accountUserIDKey)
                    .flatMap { String(data: $0, encoding: .utf8) },
                memberships: response.memberships)
            try ProjectAnchors.restart(generation, confirmed: decision.confirmed, in: tx)
            access.restart()
            let kept = try keepAside(
                decision.withhold, before: storedAccess, placements: [:], at: receivedAt, restored: &restored,
                access: &access, in: tx)
            // An item of any of them can be here without its project: the restore cut a pull off.
            let hidden = try unplaced.restart(
                isShared: hasSharedProjects(metadata, restored: storedRestored, access: storedAccess),
                reemitted: reemitted, in: tx)
            metadata.sharedProjects?.subtract(decision.withhold)
            try RestoreAccessLoss.expect(
                known: restored.awaitingRemoval, withheld: decision.withhold, answered: response.memberships, in: tx)
            let touched = try access.placed(
                answer.touched().union(kept.detached.keys), purged: [], hasMore: true, in: tx
            ).subtracting(hidden)
            try access.write(replacing: storedAccess, in: tx)
            try restored.write(replacing: storedRestored, in: tx)
            try unplaced.write(replacing: storedUnplaced, in: tx)
            shares.restart()
            try shares.write(replacing: storedShares, in: tx)
            metadata.backfillAck = 0
            metadata.firstCopyComplete = false
            try metadata.write(tx)
            try UnfiledTasks.restart(keeping: unfiled, in: tx)
            try adjustClock(serverTime: response.serverTime, receivedAt: receivedAt, restamping: answer, in: tx)
            result.diagnostics = try materialize(
                touched, purged: kept.entities, refusedFields: answer.refusedFields, detached: kept.detached, in: tx)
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
        let deletedProjects = Set(purged.filter { $0.kind == .project }.map(\.id))
        var purgedProjects = deletedProjects
        // The server deleted these for good, whatever else is open about them.
        var lost = deletedProjects.intersection(storedRestored.awaitingRemoval)
        // But no marker deletes a project of the account's own that a restore left unconfirmed.
        let unconfirmed = try unconfirmedProjects(
            hitBy: Set(purged), hasMemberships: response.memberships != nil, restored: restored, in: tx)
        restored.withhold(unconfirmed)
        restored.didPurge(deletedProjects)
        metadata.sharedProjects?.subtract(unconfirmed)
        let listedBefore = metadata.sharedProjects ?? []
        var left: Set<String> = []
        var decision = RestoredProjects.Decision()
        var replaced: Set<String> = []
        if let memberships = response.memberships {
            let listed = Set(memberships.compactMap(\.projectId))
            let isCurrent = proven?.generation == generation && generation == checkpoint.generation
            // Of a project that was guarded all the time nothing is here yet, although it was listed.
            let shown = listedBefore.filter { storedAccess.projects[$0] == nil }
            decision = restored.settle(
                memberships, known: shown, proven: isCurrent ? proven?.projects ?? [] : [],
                isComplete: !response.hasMore)
            // A withheld project stays guarded until it is back. Only another one with its ID is let in.
            let hidden = restored.hiddenWhileListed.union(restored.awaitingReturn)
            left = listedBefore.subtracting(listed)
            // Before the last restore the ID stood for another project. Now the account's own one is
            // listed, so what the store has of the other one goes, before anything is brought back.
            left.formUnion(shown.intersection(listed).intersection(hidden))
            left.subtract(decision.withhold)
            // Somebody else's under another owner is another project too, let in from the next page on.
            left.formUnion(decision.replaced)
            replaced = decision.replaced.subtracting(hidden)
            lost.formUnion(decision.lost.union(decision.replaced))
            for project in left {
                purged.append(EntityRef(kind: .project, id: project))
                purgedProjects.insert(project)
            }
            metadata.sharedProjects = listed
            access.judge(listed: listed.subtracting(hidden), left: left)
            for (project, entry) in restored.withheld where hidden.contains(project) || !listed.contains(project) {
                // The guard forgot the project's items when another one was let in under its ID. One that
                // the server has somewhere else by now is not of the project any more.
                let forgotten: Set<EntityRef> =
                    try storedAccess.projects[project] == nil
                    ? WithheldProjects.entities(entry.parts, in: tx).filter { try tx.fieldRegisters(of: $0).isEmpty }
                    : []
                access.withhold(project, contents: forgotten)
            }
        }
        // Not all of `purgedProjects`: one that is the account's own again can be among them, because
        // the copy of another one that had its ID goes. The memberships say which ones have left.
        try ProjectAnchors.review(
            response.memberships, purged: deletedProjects, confirmed: decision.confirmed, in: tx)
        decision.withhold.formUnion(unconfirmed)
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
        if let memberships = response.memberships {
            try review(
                &shares, listed: RestoredProjects.entries(memberships), left: left, before: storedRestored,
                hidden: restored.hiddenWhileListed.union(restored.awaitingReturn), directory: storedDirectory,
                placements: placements, generation: generation, in: tx)
        }
        let joined = try withheldProjects(
            joinedBy: placements, touching: Set(purged).union(received.map(\.entity)), restored: restored,
            before: storedAccess, access: access, in: tx)
        var kept = try keepAside(
            decision.withhold.union(joined), separate: decision.separate, before: storedAccess,
            placements: placements, at: receivedAt, restored: &restored, access: &access, in: tx)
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
        // Nothing of these projects was sent since the restore. What only this device has of them
        // goes too, or it would be sent now, into this account (issue #81).
        for project in lost.sorted() {
            let contents = try ProjectContents(of: [project], placements: placements, in: tx)
            // Reminders are the account's own, whatever they are on.
            let gone = contents.entities.filter { $0.kind != .reminder }
            access.remember(gone, of: project)
            purged += gone.subtracting(purged).sorted()
            try tx.removePendingOps(contents.strays.map(\.id))
            for op in contents.strays { kept.detached[op.entity, default: []].insert(op.field) }
        }
        // Another project that had the ID of a withheld one ended. Whatever the server had of it
        // goes, sections and notes too, or it would mix with the account's own later.
        for project in purgedProjects.sorted() where restored.withheld[project] != nil {
            let contents = try ProjectContents(of: [project], placements: placements, in: tx).entities
            let gone = try contents.filter { try $0.kind != .reminder && !tx.fieldRegisters(of: $0).isEmpty }
            access.remember(gone, of: project)
            purged += gone.subtracting(purged).sorted()
        }
        let purgedSet = Set(purged)
        #if canImport(CryptoKit)
        try GuardedDeletions.beforePurge(purgedSet, at: receivedAt, in: tx)
        #endif

        // Before the purge removes them: purged tasks with changes not sent yet get a
        // one-time notice (issue #299).
        try PurgedUnsentChanges.record(purged: purged, members: members, accepted: accepted, in: tx)

        try unplaced.note(
            received, isShared: hasSharedProjects(metadata, restored: restored, access: access),
            hasMore: response.hasMore, in: tx)

        // The server's cursor never moves the stored one back; LWW is idempotent.
        try tx.applyServerChanges(
            ServerChanges(
                acknowledged: answer.acknowledged, rejected: [], ops: received, purged: purged,
                cursor: max(checkpoint.cursor, response.cursor), generation: generation, syncedAt: receivedAt))
        try settleRefusals(answer, returned: Set(restored.personal.keys), in: tx)

        let released = try bringBack(
            decision.release, listed: Set((response.memberships ?? []).compactMap(\.projectId)), at: receivedAt,
            restored: &restored, access: &access, in: tx)
        let returned = Set(released.touched.filter { $0.kind == .task }.map(\.id))
        for project in released.projects { shares.release(project, tasks: returned) }
        // The pages before this one were applied without a project that is back, or into one that
        // is aside or gone now while the server lists another under its ID, or without that other one
        // because its ID was listed as the account's own: the pull starts over.
        let startsOver =
            !released.projects.isEmpty || !replaced.isEmpty
            || !decision.separate.isDisjoint(with: decision.withhold.union(listedBefore))
        let hasMore = response.hasMore || startsOver
        // An account that encrypts sends no shared field again.
        let isEncrypted = try tx.syncMetadata(EncryptedRestoreReplay.encryptionMarkerKey) != nil
        let placed = try unplaced.settle(
            received, isComplete: !response.hasMore, requeue: !isEncrypted, hidden: hiddenBefore, at: receivedAt,
            in: tx
        ) { access.projects[$0] == nil && restored.withheld[$0] == nil }
        var touched = answer.touched().union(kept.detached.keys).union(placed)
        touched.formUnion(received.map(\.entity))
        touched = try access.placed(touched, purged: purgedSet, hasMore: hasMore, in: tx)
        touched = touched.subtracting(kept.entities).union(released.touched).subtracting(try unplaced.hidden(in: tx))
        result.diagnostics = try materialize(
            touched, purged: purgedSet.subtracting(released.touched), refusedFields: answer.refusedFields,
            detached: kept.detached, in: tx)
        #if canImport(CryptoKit)
        // Issue #81: what this answer brought can be a reason not to delete a moved task.
        try GuardedDeletions.settle(sent: sent, complete: !hasMore, at: receivedAt, in: tx)
        #endif
        // Issue #26: what the user entered for an item that just left the account goes too.
        try RefusedStructureChanges.changes(in: tx)
        try ConcurrentNoteEdits.settle(noteEdits, purged: purgedSet, complete: !hasMore, in: tx)
        // Shared projects that a server restore took get a one-time notice (issue #81).
        try RestoreAccessLoss.settle(response, withheld: decision.withhold, released: released.projects, in: tx)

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
        if !hasMore {
            metadata.firstCopyComplete = true
            access.completePull()
        }
        if startsOver { try startOver(&metadata, in: tx) }
        for project in replaced { access.release(project) }
        try metadata.write(tx)
        // Tasks without a project need a log that was read whole (issue #81).
        let needsStart = try UnfiledTasks.note(
            received, of: response, refused: answer.final.compactMap { answer.sentByID[$0.opID] },
            purged: purgedSet, from: position, isRestart: startsOver, in: tx)
        if needsStart {
            try startOver(&metadata, in: tx)
            try metadata.write(tx)
        }
        try access.write(replacing: storedAccess, in: tx)
        try restored.write(replacing: storedRestored, in: tx)
        try unplaced.write(replacing: storedUnplaced, in: tx)
        try shares.write(replacing: storedShares, in: tx)
        if response.memberships != nil { try dropClosedRepeats(in: tx) }
        if let anchors, anchors.generation == generation, generation == checkpoint.generation {
            try anchors.store(in: tx)
            result.settledOwnership = true
        }
        if !released.projects.isEmpty { result.settledOwnership = true }

        result.withheld = !decision.withhold.isEmpty
        result.hasMore = hasMore || needsStart
        if !answer.rateLimited.isEmpty { result.temporary = .rateLimited(retryAfter: nil) }
        return result
    }

    /// The next request pulls from zero.
    private static func startOver(_ metadata: inout SyncMetadata, in tx: any LocalStoreTransaction) throws {
        var checkpoint = try tx.syncCheckpoint()
        checkpoint.cursor = 0
        try tx.setSyncCheckpoint(checkpoint)
        metadata.backfillAck = 0
        metadata.firstCopyComplete = false
    }

    /// Whether an answer takes something away: a purge marker, or a shared project it no longer
    /// lists. Which tasks go with a project depends on changes the server may have taken already
    /// without an answer that arrived. Only the answer to a request with these changes says so.
    /// Projects a restore left undecided don't count: nothing of them was sent since.
    static func takesAway(_ response: SyncResponse, in tx: any LocalStoreTransaction) throws -> Bool {
        guard response.purged.isEmpty else { return true }
        guard let memberships = response.memberships else { return false }
        let known = try SyncMetadata.read(tx).sharedProjects ?? []
        return try !known.subtracting(memberships.compactMap(\.projectId))
            .isSubset(of: RestoredProjects.read(tx).undecided.keys)
    }

    /// Whether an item that names no project yet can belong to somebody else's: the account has
    /// shared projects, or had some before a restore.
    private static func hasSharedProjects(
        _ metadata: SyncMetadata, restored: RestoredProjects, access: RestoreAccessGuard
    ) -> Bool {
        metadata.sharedProjects?.isEmpty == false || restored != RestoredProjects() || !access.projects.isEmpty
    }

    // MARK: - Projects of somebody else that may come back under another owner

    /// Notes which tasks go with a project of somebody else, and marks those that another owner's
    /// project has the IDs of (``FormerShares``). Call it before anything of the answer is applied
    /// or removed.
    ///
    /// - Parameters:
    ///   - left: the projects whose copy goes with this answer.
    ///   - before: what was undecided before this answer.
    ///   - hidden: projects that stay out of sight although they are listed.
    ///   - directory: the stored team directory from before this answer.
    private static func review(
        _ shares: inout FormerShares, listed: [String: SyncResponse.Membership], left: Set<String>,
        before: RestoredProjects, hidden: Set<String>, directory: Data?, placements: [EntityRef: FieldRegister],
        generation: String?, in tx: any LocalStoreTransaction
    ) throws {
        // One that stays, though nobody can tell whether it is the same, is a new one for its tasks.
        let unclear = before.undecided.filter { project, entry in
            entry.former == nil && listed[project] != nil && !entry.isSame(project, as: listed[project])
        }
        let gone = left.union(unclear.keys)
        if !gone.isEmpty {
            let owners = Dictionary(
                TeamDirectory.decode(directory).map { ($0.projectID.rawValue, $0.ownerID?.rawValue) },
                uniquingKeysWith: { first, _ in first })
            for project in gone {
                let undecided = before.undecided[project]
                let contents = try ProjectContents(of: [project], placements: placements, in: tx).entities
                shares.leave(
                    project,
                    FormerShares.Share(
                        owner: undecided.map(\.owner) ?? FormerShares.owner(owners[project] ?? nil, of: project),
                        tasks: Set(contents.filter { $0.kind == .task }.map(\.id)), isRestored: undecided != nil))
            }
        }
        for (project, membership) in listed where !hidden.contains(project) {
            shares.enter(project, as: membership, generation: generation)
        }
    }

    // MARK: - Projects a restore left without a confirmed owner

    /// The account's own projects that purge `markers` are about before the restored server said
    /// whose they are. While it lists no memberships, a marker for anything in a project counts:
    /// the project is kept whole or not at all.
    private static func unconfirmedProjects(
        hitBy markers: Set<EntityRef>, hasMemberships: Bool, restored: RestoredProjects,
        in tx: any LocalStoreTransaction
    ) throws -> Set<String> {
        guard !markers.isEmpty else { return [] }
        return try restored.awaitingConfirmation.filter { project in
            if markers.contains(EntityRef(kind: .project, id: project)) { return true }
            guard !hasMemberships else { return false }
            return try !ProjectContents(of: [project], in: tx).entities.isDisjoint(with: markers)
        }
    }

    /// The withheld projects of which an answer would remove something that only this device has:
    /// the guard drops an item with the changes that wait for it. They go aside with the project
    /// instead. That is
    /// - an item this device has, which the answer moves into the project;
    /// - a change that waits for an item of the project, by its ID, when the answer brings something
    ///   of that item or a purge marker for it (`touched`).
    ///
    /// - Parameter before: the guard before this answer. What the store has of a project that was
    ///   not guarded then is another one's with the same ID, and never goes aside as the account's own.
    private static func withheldProjects(
        joinedBy placements: [EntityRef: FieldRegister], touching touched: Set<EntityRef>, restored: RestoredProjects,
        before: RestoreAccessGuard, access: RestoreAccessGuard, in tx: any LocalStoreTransaction
    ) throws -> Set<String> {
        var projects: Set<String> = []
        let guarded = Set(restored.withheld.keys.filter { before.projects[$0] != nil && access.projects[$0] != nil })
        guard !guarded.isEmpty else { return projects }
        for entity in placements.keys {
            guard let project = try RestoreAccessGuard.project(of: entity, placements: placements, in: tx),
                guarded.contains(project)
            else { continue }
            let isKnown =
                try !tx.fieldRegisters(of: entity).isEmpty || !tx.pendingOps(.entity(entity), limit: 1).isEmpty
            if isKnown { projects.insert(project) }
        }
        let waiting = Set(try tx.pendingOps(.all, limit: nil).map(\.entity))
        guard !waiting.isEmpty else { return projects }
        for project in guarded.subtracting(projects) {
            var removed = departed(project, by: before)
            removed.insert(EntityRef(kind: .project, id: project))
            removed.formIntersection(touched)
            // A marker for a task takes its comments too.
            let tasks = Set(removed.filter { $0.kind == .task }.map(\.id))
            removed.formUnion(try comments(ofTasks: tasks, pulled: [], in: tx))
            if !removed.isDisjoint(with: waiting) { projects.insert(project) }
        }
        return projects
    }

    /// The items of `project` that left the store, as the guard remembers them.
    private static func departed(_ project: String, by access: RestoreAccessGuard) -> Set<EntityRef> {
        var entities: Set<EntityRef> = []
        for (kind, ids) in access.projects[project] ?? [:] {
            entities.formUnion(ids.map { EntityRef(kind: EntityKind(rawValue: kind), id: $0) })
        }
        return entities
    }

    /// Moves `projects` out of the store (``WithheldProjects``) and guards them, so that this
    /// answer and later ones put nothing of them back.
    ///
    /// - Parameters:
    ///   - separate: projects under whose ID the server lists another one now. What the store has
    ///     for them goes aside likewise, but they are not guarded, and what this answer brings of
    ///     them is no part of what is kept.
    ///   - before: the guard before this answer. It alone knows which waiting changes are about an
    ///     item of the project when they don't name one. Once the ID stands for another project
    ///     they would be sent to that.
    private static func keepAside(
        _ projects: Set<String>, separate: Set<String> = [], before: RestoreAccessGuard,
        placements: [EntityRef: FieldRegister], at now: Date, restored: inout RestoredProjects,
        access: inout RestoreAccessGuard, in tx: any LocalStoreTransaction
    ) throws -> WithheldProjects.Kept {
        var all = WithheldProjects.Kept()
        for project in projects.union(separate).sorted() {
            let isSeparate = separate.contains(project)
            let kept = try WithheldProjects.keepAside(
                project, departed: departed(project, by: before), placements: isSeparate ? [:] : placements,
                at: now, in: tx)
            restored.didKeepAside(project, part: kept.part, changes: kept.changes)
            all.detached.merge(kept.detached) { $0.union($1) }
            if isSeparate { continue }
            access.withhold(project, contents: kept.entities)
            all.entities.formUnion(kept.entities)
        }
        return all
    }

    /// Takes out of the outbox what a restore queued again although it names something protected
    /// (``RestoreProtection``), such as the account's own reminder on a task of a lost project. It
    /// is never sent (``ExchangePlan/closedEntities(in:)``) and would count as an unsent change for
    /// good. It only repeats stored fields, which stay. The user's own changes stay queued.
    private static func dropClosedRepeats(in tx: any LocalStoreTransaction) throws {
        let protected = try RestoreProtection.protectedEntities(in: tx)
        guard !protected.isEmpty else { return }
        let queued = try tx.pendingOps(.all, limit: nil).filter { $0.commandID == nil && $0.status.isSendable }
        guard !queued.isEmpty else { return }
        let contents = try ProjectContents(of: [], including: protected, in: tx)
        let strays = Set(contents.strays.map(\.id))
        let repeats = try queued.filter { op in
            guard contents.entities.contains(op.entity) || strays.contains(op.id) else { return false }
            return try tx.fieldRegister(op.entity, field: op.field) == op.register
        }
        try tx.removePendingOps(repeats.map(\.id))
    }

    /// Puts `projects` back into the store. One whose content cannot be read stays withheld.
    private static func bringBack(
        _ projects: Set<String>, listed: Set<String>, at now: Date, restored: inout RestoredProjects,
        access: inout RestoreAccessGuard, in tx: any LocalStoreTransaction
    ) throws -> (projects: Set<String>, touched: Set<EntityRef>) {
        var released: Set<String> = []
        var touched: Set<EntityRef> = []
        guard !projects.isEmpty else { return (released, touched) }
        // An account that encrypts sends nothing again that it wrote in clear text.
        let isEncrypted = try tx.syncMetadata(EncryptedRestoreReplay.encryptionMarkerKey) != nil
        for project in projects.sorted() {
            guard !isEncrypted || listed.contains(project), let keys = restored.withheld[project]?.parts,
                let contents = try WithheldProjects.contents(keys, in: tx)
            else { continue }
            touched.formUnion(
                try WithheldProjects.bringBack(contents, keys: keys, requeue: !isEncrypted, at: now, in: tx))
            restored.didRelease(project, isListed: listed.contains(project))
            access.release(project)
            released.insert(project)
        }
        return (released, touched)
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
    ///
    /// What the server refuses of a project that came back after a restore stays as rejected,
    /// although nobody typed it: only this device has it now (a comment of a former member, for
    /// example, or a task that landed in another account), so its refusal is not dropped.
    ///
    /// - Parameter returned: those projects.
    private static func settleRefusals(
        _ answer: Classification, returned: Set<String> = [], in tx: any LocalStoreTransaction
    ) throws {
        try RefusedStructureChanges.record(
            answer.final.compactMap { refusal in
                answer.sentByID[refusal.opID].map { (op: $0, reason: refusal.reason) }
            }, in: tx)
        try tx.markOpsRejected(answer.final)
        let structureKinds: Set<EntityKind> = [.project, .section, .label, "note"]
        let isReplayRefused = answer.final.contains { answer.sentByID[$0.opID]?.commandID == nil }
        let kept = try isReplayRefused ? ProjectContents(of: returned, in: tx).entities : []
        let reemitted = answer.final.map(\.opID).filter { id in
            guard let op = answer.sentByID[id] else { return false }
            if op.commandID == nil { return !kept.contains(op.entity) }
            return structureKinds.contains(op.entity.kind)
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
    ///
    /// - Parameter detached: fields whose waiting change left the outbox without an answer. One
    ///   the server has no value for is empty again.
    static func materialize(
        _ touched: Set<EntityRef>, purged: Set<EntityRef>, refusedFields: [EntityRef: Set<String>] = [:],
        detached: [EntityRef: Set<String>] = [:], in tx: any LocalStoreTransaction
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
            for field in detached[entity] ?? [] where winners[field] == nil && !registers.isEmpty {
                winners[field] = FieldRegister(
                    entity: entity, field: field, value: Data("null".utf8), ts: 0, device: "")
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

extension RestoredProjects {
    /// The withheld projects that a listing as the account's own can still bring back, with the last
    /// page of the pull. Until then such a project is as closed as an unlisted one.
    ///
    /// After a restore these are all withheld ones. The next answer says of which the server has
    /// another project under the ID (``Withheld/isReplaced``).
    fileprivate var awaitingReturn: Set<String> {
        Set(withheld.filter { $0.value.isReplaced != true }.keys)
    }
}
