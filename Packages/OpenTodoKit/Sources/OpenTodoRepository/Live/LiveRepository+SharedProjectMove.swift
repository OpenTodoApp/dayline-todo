#if canImport(CryptoKit)
import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

/// One of the two projects of a move between shared projects, with the owner the cached
/// memberships named when the user was asked.
struct SharedMoveEnd: Sendable, Hashable {
    var projectID: ProjectID
    var ownerID: String
}

/// A finished move between two shared projects of an encrypted session (issue #81), or its
/// undo. Kept with the step, so only the session that made the move can take it back.
struct SharedMove: Sendable {
    var account: SharedIntentAccount
    /// The task moved (the root of the copied subtree) and where it went.
    var taskID: TaskID
    var placement: TaskPlacement
    var source: SharedMoveEnd
    var destination: SharedMoveEnd
    /// The originals right before they were deleted, the root first.
    var originals: [WithdrawalSnapshot.Original]
    /// The `deleted_at` the move gave each of ``originals``.
    var tombstones: [Data]
    /// The copy of each of ``originals`` as the server accepted it.
    var copies: [WithdrawalSnapshot.Original]
    /// Set on the undo step: the originals are back and the copies are in the Trash.
    var isReversed = false
}

/// Moving a task between two shared projects of an encrypted account (issue #81).
///
/// An ordinary account queues the copies and the originals' deletions together. Here the
/// encrypted transport checks every op against its own project, so a deletion could be sent
/// although its copy was refused. The two are therefore separate steps, and the second one is
/// not written anywhere before the first has succeeded:
/// 1. **Ask** once for both projects, then sync, so that the answer is compared with the
///    current memberships and content and no older edit of the originals is left.
/// 2. **Copy.** Queue only the copies and sync.
/// 3. **Check** that the server accepted every field of every copy and that nothing else
///    changed. Only then queue the deletions, as a command of their own.
///
/// No deletion exists before step 3, so none can be sent early: not after a restart, in
/// another batch, after a refused field or once access changed. Any doubt leaves the originals
/// alone and ends the move (``SharedDisclosureError/incompleteMove``). It is never resumed
/// by itself. The undo runs the same steps the other way round: the originals come back
/// before a copy is deleted.
///
/// However long the deletions then wait, also across a restart, they are sent only right after
/// a pull that changed nothing about the originals. A stale unsent deletion is withdrawn.
/// If an earlier submission may have succeeded, the stale deletion stays queued without
/// approval (``GuardedDeletions``).
///
/// Copies, deletions and restored originals whose upload got no answer stay queued. If their project
/// is then lost or gets another owner, they wait there alone and everything else syncs
/// (``RevokedMoveCopies``).
extension LiveRepository {
    /// Whether `command` moves a task from one shared project to another.
    static func isMoveBetweenSharedProjects(
        _ command: StructureCommand, in tx: any LocalStoreTransaction
    ) throws -> Bool {
        guard case let .moveTaskAcrossScopes(taskID, placement) = command.intent, let target = placement.projectID,
            let origin = try WriteSafety.current(taskID, in: tx)?.projectID, origin != target
        else { return false }
        let shared = Set(try TeamDirectory.read(tx).map(\.projectID))
        return shared.contains(origin) && shared.contains(target)
    }

    // MARK: - Move

    /// Performs `command`, a move between two shared projects, in the unlocked `session`.
    ///
    /// - Parameters:
    ///   - redoing: the undone move this one repeats, which binds it to the same projects and
    ///     owners.
    ///   - protection: of the step that a redo repeats.
    /// - Throws: ``SharedDisclosureError/incompleteMove`` when copies may have reached the
    ///   server and the originals were kept. After any other error nothing was changed.
    func performSharedMove(
        _ command: StructureCommand, gate: SharedDisclosureGate, session: UUID, redoing: SharedMove? = nil,
        protection: UndoProtection? = nil
    ) async throws -> Bool {
        // One at a time: two moves of overlapping tasks would each copy them.
        guard case let .moveTaskAcrossScopes(taskID, placement) = command.intent, !isMovingBetweenSharedProjects
        else { throw SharedDisclosureError.changed }
        isMovingBetweenSharedProjects = true
        defer { isMovingBetweenSharedProjects = false }

        let me = identity.current
        let asked = try await store.read { tx in
            try protection?.check(beforeRequest: true, in: tx)
            let plan = try SharedMovePlan(command, gate: gate, me: me, in: tx)
            try Self.requireUnused(command.id, in: tx)
            return plan
        }
        if let redoing {
            guard asked.source == redoing.source, asked.destination == redoing.destination else {
                throw SharedDisclosureError.changed
            }
        }
        try await approve(asked.request, gate: gate, session: session)

        let account = SharedIntentAccount(accountID: gate.accountID, server: gate.server, user: gate.user)
        // Until this returns, copies that can't be sent pause the sync, which keeps the proof that
        // they never left this device. After that they no longer hold anything else back.
        RevokedMoveCopies.beginMove(command.id)
        defer { RevokedMoveCopies.endMove(command.id) }
        let copiedAt = clock.now()
        let copied = try await store.write { tx in
            try protection?.check(beforeRequest: true, in: tx)
            guard try SharedMovePlan(command, gate: gate, me: me, in: tx) == asked else {
                throw SharedDisclosureError.changed
            }
            try Self.requireUnused(command.id, in: tx)
            try Self.requireSettled(asked.originals, in: tx)
            return try Self.writeCopies(of: asked, command: command, me: me, account: account, at: copiedAt, in: tx)
        }

        let deletionID = CommandID.generate()
        let step: StructureStep
        do {
            try await exchangeCompletely()
            guard await gate.sessionID?() == session else { throw SharedDisclosureError.changed }
            try Task.checkCancellation()
            let deletedAt = clock.now()
            step = try await store.write { tx in
                guard try tx.syncCheckpoint().generation == copied.generation,
                    try SharedMovePlan(command, gate: gate, me: me, in: tx) == asked,
                    try asked.originals.map({ try WithdrawalSnapshot.Original($0, in: tx) }) == copied.originals
                else { throw SharedDisclosureError.changed }
                try Self.requireSettled(asked.originals + copied.copies, in: tx)
                for id in copied.copies {
                    guard let row = try WriteSafety.current(id, in: tx), !row.isDeleted,
                        row.projectID == asked.destination.projectID
                    else { throw SharedDisclosureError.changed }
                }
                try Self.requireAccepted(copied.writes, of: command.id, in: tx)
                let deletions = try Self.delete(
                    asked.originals, from: asked.source, command: deletionID, keeping: copied.copies,
                    account: account, at: deletedAt, in: tx)
                let move = SharedMove(
                    account: account, taskID: taskID, placement: placement, source: asked.source,
                    destination: asked.destination, originals: copied.originals,
                    tombstones: try asked.originals.map { try Self.deletedAt(of: $0, in: tx) },
                    copies: try copied.copies.map { try WithdrawalSnapshot.Original($0, in: tx) })
                return StructureStep(
                    writes: copied.writes + deletions, scope: protection?.scope ?? UndoScope(), sharedMove: move)
            }
        } catch {
            // Copies that never left this device go again, and nothing happened.
            guard await removeUnsentCopies(copied, command: command.id, account: account) else {
                throw SharedDisclosureError.incompleteMove
            }
            // The transport also holds copies back when access changed. That is no connection
            // problem, and trying again would not help.
            switch error as? SharedDisclosureError {
            case .unreachable, .transferPaused:
                let current = try? await store.read { tx in try SharedMovePlan(command, gate: gate, me: me, in: tx) }
                guard current == asked else { throw SharedDisclosureError.changed }
            default:
                break
            }
            throw error
        }
        structureSteps[command.id] = step
        await syncEngine.trigger(.localChange)
        return true
    }

    /// The copies of one move as they were queued.
    struct SharedMoveCopies: Sendable {
        var writes: [FieldWrite]
        /// The copy of each original, in the order of ``originals``.
        var copies: [TaskID]
        var originals: [WithdrawalSnapshot.Original]
        /// The server's generation: after a restore from a backup, an accepted copy may be gone.
        var generation: String?
    }

    /// Queues the copies of `plan`, and nothing else, as `command`, with the user's consent for
    /// the destination.
    private static func writeCopies(
        of plan: SharedMovePlan, command: StructureCommand, me: UserID?, account: SharedIntentAccount, at now: Date,
        in tx: any LocalStoreTransaction
    ) throws -> SharedMoveCopies {
        let snapshot = try LocalStructure.snapshot(for: command.intent, me: me, in: tx)
        let planned = try StructurePlanner.plan(command.intent, in: snapshot, now: now)
        let copyOf = StructurePlanner.taskCopies(in: planned)
        let copies = plan.originals.compactMap { copyOf[$0.rawValue].map { TaskID($0) } }
        let writes = planned.filter { $0.previous == nil }
        guard copies.count == plan.originals.count, Set(writes.map(\.id)) == Set(copies.map(\.rawValue)) else {
            throw SharedDisclosureError.changed
        }
        let originals = try plan.originals.map { try WithdrawalSnapshot.Original($0, in: tx) }
        try EncryptedWriteGuard.check(
            writes, approved: Set(copies.map { EntityRef.task($0) }), otherwise: .cannotMoveTask, in: tx)
        try LocalStructure.apply(writes, commandID: command.id, now: now, in: tx)
        let ops = try tx.pendingOps(.command(command.id), limit: nil)
        guard ops.count == writes.count else { throw SharedDisclosureError.changed }
        let project = plan.destination.projectID.rawValue
        let consent = DisclosureConsent(
            user: account.user, projectID: project,
            source: ScopeEntity(kind: EntityKind.task.rawValue, id: plan.request.taskID.rawValue), grantedAt: now)
        try SharedIntentLedger.record(
            ops.map(\.id), in: project, origin: .disclosedPersonal(consent), account: account, at: now, tx: tx)
        return SharedMoveCopies(
            writes: writes, copies: copies, originals: originals, generation: try tx.syncCheckpoint().generation)
    }

    /// Removes copies that were never posted, with their ops and approvals. `false` when the
    /// server may have one, or one was edited since: then they stay, except for those that can
    /// never be sent any more and would hold back every later upload.
    ///
    /// The encrypted transport refuses a batch before it posts anything, for example to read the
    /// memberships first. The engine tells such attempts from those that may have arrived.
    private func removeUnsentCopies(
        _ copied: SharedMoveCopies, command: CommandID, account: SharedIntentAccount
    ) async -> Bool {
        let store = store
        let copyOf = Dictionary(
            zip(copied.originals.map(\.id.rawValue), copied.copies.map(\.rawValue)), uniquingKeysWith: { a, _ in a })
        for isSecondTry in [false, true] {
            // Another edit may have started a run that is checking the copies right now.
            if isSecondTry { await syncEngine.waitForCurrentRuns() }
            let unposted = await syncEngine.unpostedAttempts
            // Its own task: the move's may be cancelled, and a cancelled write is rolled back.
            let removal = Task {
                try await store.write { tx in
                    try LocalStructure.withdrawUnsentCopies(
                        command, writes: copied.writes, copies: copyOf, unposted: unposted, account: account, in: tx)
                }
            }
            let result = (try? await removal.value) ?? .kept
            guard result != .kept else { continue }
            // Whatever waited behind the copies can go now.
            await syncEngine.trigger(.localChange)
            return result == .complete
        }
        return false
    }

    // MARK: - Undo and redo

    /// Undo of a move between shared projects, or its redo. Both ask again.
    ///
    /// The undo restores the originals first. It deletes the copies only after the server
    /// accepted that, and only if nobody changed them since the move. A redo is a new move. A
    /// step whose undo or redo stopped halfway stays used: repeating it could copy twice.
    func undoSharedMove(_ commandID: CommandID, step: StructureStep, _ move: SharedMove) async throws -> CommandID {
        let session = await disclosureGate?.sessionID?()
        guard structureSteps[commandID]?.isUndone == false else { throw CommandError.alreadyUndone(commandID) }
        guard let gate = disclosureGate, let session,
            move.account == SharedIntentAccount(accountID: gate.accountID, server: gate.server, user: gate.user)
        else { throw SharedDisclosureError.changed }
        structureSteps[commandID]?.isUndone = true
        let protection = UndoProtection(step)
        do {
            guard move.isReversed else {
                return try await reverseSharedMove(move, gate: gate, session: session, protection: protection)
            }
            let redo = StructureCommand(.moveTaskAcrossScopes(move.taskID, to: move.placement))
            _ = try await performSharedMove(
                redo, gate: gate, session: session, redoing: move, protection: protection)
            return redo.id
        } catch {
            if error as? SharedDisclosureError != .incompleteMove { structureSteps[commandID]?.isUndone = false }
            throw error
        }
    }

    private func reverseSharedMove(
        _ move: SharedMove, gate: SharedDisclosureGate, session: UUID, protection: UndoProtection
    ) async throws -> CommandID {
        guard !isMovingBetweenSharedProjects else { throw SharedDisclosureError.changed }
        isMovingBetweenSharedProjects = true
        defer { isMovingBetweenSharedProjects = false }

        let undo = SharedMoveUndo(move: move, gate: gate, restoreID: .generate())
        let asked = try await store.read { tx in
            try protection.check(beforeRequest: true, in: tx)
            return try undo.request(in: tx)
        }
        try await approve(asked, gate: gate, session: session)

        let originals = move.originals.map(\.id)
        let copies = move.copies.map(\.id)
        let restoredAt = clock.now()
        let generation = try await store.write { tx in
            try protection.check(beforeRequest: true, in: tx)
            guard try undo.request(in: tx) == asked else { throw SharedDisclosureError.changed }
            try Self.requireSettled(originals + copies, in: tx)
            try EncryptedWriteGuard.check(
                undo.restores, approved: Set(originals.map { EntityRef.task($0) }), otherwise: .cannotMoveTask, in: tx)
            try LocalStructure.apply(undo.restores, commandID: undo.restoreID, now: restoredAt, in: tx)
            let ops = try tx.pendingOps(.command(undo.restoreID), limit: nil)
            guard ops.count == undo.restores.count else { throw SharedDisclosureError.changed }
            try SharedIntentLedger.record(
                ops.map(\.id), in: move.source.projectID.rawValue, origin: .shared, account: move.account,
                at: restoredAt, tx: tx)
            try RevokedMoveCopies.recordStep(undo.restoreID, in: tx)
            return try tx.syncCheckpoint().generation
        }

        let deletionID = CommandID.generate()
        let deletions: [FieldWrite]
        do {
            try await exchangeCompletely()
            guard await gate.sessionID?() == session else { throw SharedDisclosureError.changed }
            try Task.checkCancellation()
            let deletedAt = clock.now()
            deletions = try await store.write { tx in
                guard try tx.syncCheckpoint().generation == generation else { throw SharedDisclosureError.changed }
                try protection.check(in: tx)
                try undo.requireProjects(in: tx)
                try undo.requireUnchangedCopies(in: tx)
                try Self.requireSettled(originals + copies, in: tx)
                try Self.requireAccepted(undo.restores, of: undo.restoreID, in: tx)
                return try Self.delete(
                    copies, from: move.destination, command: deletionID, keeping: originals,
                    account: move.account, at: deletedAt, in: tx)
            }
        } catch {
            // The originals are back or will be. The copies stay too.
            throw SharedDisclosureError.incompleteMove
        }
        var reversed = move
        reversed.isReversed = true
        structureSteps[undo.restoreID] = StructureStep(
            writes: undo.restores + deletions, scope: protection.scope, sharedMove: reversed)
        await syncEngine.trigger(.localChange)
        return undo.restoreID
    }

    // MARK: - Steps both share

    /// Asks the user, then syncs completely. Throws unless the session is still the one the
    /// user was asked in. Nothing of the move is written yet.
    private func approve(
        _ request: SharedDisclosureRequest, gate: SharedDisclosureGate, session: UUID
    ) async throws {
        guard await gate.presenter.confirm(request) else { throw SharedDisclosureError.declined }
        try await exchangeCompletely()
        guard await gate.sessionID?() == session else { throw SharedDisclosureError.changed }
        try Task.checkCancellation()
    }

    /// Sends everything that waits and pulls everything new, or throws.
    private func exchangeCompletely() async throws {
        do {
            switch try await syncEngine.syncForOccurrence() {
            case .completed: return
            case .transferPaused: throw SharedDisclosureError.transferPaused
            default: throw syncEngine.currentActivity.lastError ?? AppError.offline
            }
        } catch let error as AppError {
            throw SharedDisclosureError.unreachable(error)
        }
    }

    /// Throws unless `command` was never performed or was taken back unsent. A command that is
    /// delivered again after its copies were queued must not copy again.
    private static func requireUnused(_ command: CommandID, in tx: any LocalStoreTransaction) throws {
        switch try tx.commandRecord(command).syncState {
        case .unknown, .cancelled: return
        case .pending, .sent, .confirmed, .failed, .rejected: throw SharedDisclosureError.incompleteMove
        }
    }

    /// Throws when a change of one of `tasks`, or one that attaches something to it, still
    /// waits, whether or not it was sent before. A refused change is over: the row shows the
    /// server's value.
    private static func requireSettled(_ tasks: [TaskID], in tx: any LocalStoreTransaction) throws {
        let ids = Set(tasks.map(\.rawValue))
        for op in try tx.pendingOps(.all, limit: nil) where !op.status.isRejected {
            if op.entity.kind == .task, ids.contains(op.entity.id) { throw SharedDisclosureError.changed }
            if ["parent_id", "task_id"].contains(op.field),
                let target = try? JSONDecoder().decode(String.self, from: op.value), ids.contains(target)
            {
                throw SharedDisclosureError.changed
            }
        }
    }

    /// Throws unless the server accepted all of `command`, and the confirmed value of every
    /// field in `writes` is still the one written. A refused, unanswered or overwritten field
    /// fails this.
    private static func requireAccepted(
        _ writes: [FieldWrite], of command: CommandID, in tx: any LocalStoreTransaction
    ) throws {
        guard !writes.isEmpty, try tx.commandRecord(command).syncState == .confirmed,
            try tx.pendingOps(.command(command), limit: 1).isEmpty
        else { throw SharedDisclosureError.changed }
        for write in writes {
            guard let confirmed = try tx.fieldRegister(.task(TaskID(write.id)), field: write.field),
                let value = try? JSONDecoder().decode(JSONValue.self, from: confirmed.value),
                value == (try? JSONDecoder().decode(JSONValue.self, from: LocalStructure.value(write.value)))
            else { throw SharedDisclosureError.changed }
        }
    }

    /// Queues the deletion of `tasks` from the shared project `end` as `command`, which holds
    /// nothing else, and records it for that project and owner. It is dropped again if `tasks`
    /// change, or the `kept` tasks are gone, before it is sent (``GuardedDeletions``).
    private static func delete(
        _ tasks: [TaskID], from end: SharedMoveEnd, command: CommandID, keeping kept: [TaskID],
        account: SharedIntentAccount, at now: Date, in tx: any LocalStoreTransaction
    ) throws -> [FieldWrite] {
        let writes = tasks.map {
            FieldWrite(.task, $0.rawValue, TaskField.deletedAt.rawValue, .date(now), previous: .null)
        }
        try EncryptedWriteGuard.check(
            writes, approved: Set(tasks.map { EntityRef.task($0) }), otherwise: .cannotMoveTask, in: tx)
        try LocalStructure.apply(writes, commandID: command, now: now, in: tx)
        try recordTombstones(
            of: writes, command: command, from: WithdrawalSource(projectID: end.projectID, ownerID: end.ownerID),
            account: account, at: now, in: tx)
        try GuardedDeletions.record(command, keeping: kept, in: tx)
        try RevokedMoveCopies.recordStep(command, in: tx)
        return writes
    }

    private static func deletedAt(of id: TaskID, in tx: any LocalStoreTransaction) throws -> Data {
        guard let row = try WriteSafety.current(id, in: tx), row.isDeleted else { throw SharedDisclosureError.changed }
        return TaskField.deletedAt.value(of: row)
    }
}

/// What a move between two shared projects asks the user, with everything it was built from.
/// It is built again before each write, and any difference refuses the write.
struct SharedMovePlan: Sendable, Equatable {
    var request: SharedDisclosureRequest
    var source: SharedMoveEnd
    var destination: SharedMoveEnd
    /// The task and every live subtask below it, the root first.
    var originals: [TaskID]

    init(
        _ command: StructureCommand, gate: SharedDisclosureGate, me: UserID?, in tx: any LocalStoreTransaction
    ) throws {
        try Self.requireAccount(gate, in: tx)
        guard case let .moveTaskAcrossScopes(taskID, placement) = command.intent, let target = placement.projectID,
            let root = try WriteSafety.current(taskID, in: tx), let origin = root.projectID
        else { throw SharedDisclosureError.changed }
        // Planned with fixed IDs and time: the same content gives the same revision.
        let snapshot = try LocalStructure.snapshot(for: command.intent, me: me, in: tx)
        var counter = 0
        let writes = try StructurePlanner.plan(
            command.intent, in: snapshot, now: Date(timeIntervalSince1970: 0),
            newID: {
                counter += 1
                return "copy-\(counter)"
            })
        let (source, sourceName) = try Self.end(origin, in: tx)
        let (destination, destinationName) = try Self.end(target, in: tx)
        let originals = writes.filter { $0.previous != nil }.map { TaskID($0.id) }
        guard originals.first == taskID, StructurePlanner.taskCopies(in: writes).count == originals.count else {
            throw SharedDisclosureError.changed
        }
        // The entire deletion must fit a single guarded request, including on Undo.
        guard originals.count <= OutboxBatchPlanner.serverMaximumOps else { throw StructureError.cannotMoveTask }
        if let section = placement.sectionID {
            guard let placed = try tx.section(section), placed.deletedAt == nil, placed.projectID == target else {
                throw SharedDisclosureError.changed
            }
        }
        // Nobody is asked about a move that is then refused.
        try EncryptedWriteGuard.check(
            writes, approved: Set(writes.map { EntityRef.task(TaskID($0.id)) }), otherwise: .cannotMoveTask, in: tx)
        let contents = try originals.map { id in
            guard let row = try WriteSafety.current(id, in: tx), !row.isDeleted, row.projectID == origin else {
                throw SharedDisclosureError.changed
            }
            // ScopeCopy includes the notes field but not separate appends awaiting a merge.
            guard try LocalStructure.noteAppends(of: id, in: tx).isEmpty else {
                throw SharedDisclosureError.unmergedNote
            }
            return SharedDisclosureRequest.Contents(row)
        }
        self.source = source
        self.destination = destination
        self.originals = originals
        request = SharedDisclosureRequest(
            operation: .moveTaskBetweenSharedProjects(
                from: .init(projectID: origin, ownerID: source.ownerID, name: sourceName)),
            accountID: gate.accountID, server: gate.server, user: gate.user, commandID: command.id, taskID: taskID,
            sourceProjectID: origin, destinationProjectID: target, ownerID: destination.ownerID, title: root.title,
            taskCount: originals.count, destinationName: destinationName, contentRevision: writes, contents: contents)
    }

    /// Throws unless the store is the encrypted one of the account `gate` asks for.
    static func requireAccount(_ gate: SharedDisclosureGate, in tx: any LocalStoreTransaction) throws {
        guard try tx.syncMetadata(AccountBoundDatabase.encryptionMarker) != nil,
            try tx.syncMetadata(AccountIdentity.key) == Data(gate.user.utf8)
        else { throw SharedDisclosureError.changed }
    }

    /// The shared project `id` with its owner and name. Throws unless the project is live, the
    /// user may write its tasks and its name can be shown.
    static func end(_ id: ProjectID, in tx: any LocalStoreTransaction) throws -> (SharedMoveEnd, name: String) {
        let directory = try TeamDirectory.read(tx)
        guard let owner = directory.first(where: { $0.projectID == id })?.ownerID?.rawValue, !owner.isEmpty,
            Team(me: nil, memberships: directory).canWriteTasks(in: id), try tx.projectDeletedAt(id) == nil,
            let project = try tx.project(id), !project.isArchived, !project.name.isEmpty,
            !EncryptedValue.isEncrypted(project.name)
        else { throw SharedDisclosureError.changed }
        return (SharedMoveEnd(projectID: id, ownerID: owner), project.name)
    }
}

/// The undo of a move between two shared projects, bound to the state the move left.
struct SharedMoveUndo: Sendable {
    let move: SharedMove
    let gate: SharedDisclosureGate
    let restoreID: CommandID

    /// The originals' `deleted_at` back to `null`.
    var restores: [FieldWrite] {
        zip(move.originals, move.tombstones).map { original, tombstone in
            FieldWrite(
                .task, original.id.rawValue, TaskField.deletedAt.rawValue, .null, previous: .json(tombstone))
        }
    }

    /// What the user is asked: the same move the other way round. Throws unless the originals
    /// are as the move deleted them, with a live place to return to, and the copies are as the
    /// server accepted them.
    func request(in tx: any LocalStoreTransaction) throws -> SharedDisclosureRequest {
        try SharedMovePlan.requireAccount(gate, in: tx)
        let names = try requireProjects(in: tx)
        let project = move.source.projectID
        var rows: [TaskItem] = []
        for (original, tombstone) in zip(move.originals, move.tombstones) {
            guard let row = try WriteSafety.current(original.id, in: tx), row.isDeleted, row.projectID == project,
                TaskField.deletedAt.value(of: row) == tombstone,
                try WithdrawalSnapshot.Original(original.id, in: tx) == original
            else { throw SharedDisclosureError.changed }
            if let section = row.sectionID {
                guard let placed = try tx.section(section), placed.deletedAt == nil, placed.projectID == project
                else { throw SharedDisclosureError.changed }
            }
            rows.append(row)
        }
        // The root can be a subtask of a task that stayed.
        guard let root = rows.first, root.id == move.taskID,
            try SharedTextApproval.hasSharedParents(root, in: project, tx: tx)
        else { throw SharedDisclosureError.changed }
        try requireUnchangedCopies(in: tx)
        return SharedDisclosureRequest(
            operation: .moveTaskBetweenSharedProjects(
                from: .init(
                    projectID: move.destination.projectID, ownerID: move.destination.ownerID,
                    name: names.destination)),
            accountID: gate.accountID, server: gate.server, user: gate.user, commandID: restoreID, taskID: root.id,
            sourceProjectID: move.destination.projectID, destinationProjectID: project,
            ownerID: move.source.ownerID, title: root.title, taskCount: rows.count, destinationName: names.source,
            contentRevision: restores, contents: rows.map { SharedDisclosureRequest.Contents($0) })
    }

    /// Throws unless both projects still have the owners of the move and can be written.
    @discardableResult
    func requireProjects(in tx: any LocalStoreTransaction) throws -> (source: String, destination: String) {
        let source = try SharedMovePlan.end(move.source.projectID, in: tx)
        let destination = try SharedMovePlan.end(move.destination.projectID, in: tx)
        guard source.0 == move.source, destination.0 == move.destination else { throw SharedDisclosureError.changed }
        return (source.name, destination.name)
    }

    /// Throws when a copy was edited, deleted, commented on or given a subtask since the move:
    /// deleting it would take that away.
    func requireUnchangedCopies(in tx: any LocalStoreTransaction) throws {
        for copy in move.copies {
            guard try WriteSafety.current(copy.id, in: tx)?.isDeleted == false,
                try WithdrawalSnapshot.Original(copy.id, in: tx) == copy
            else { throw SharedDisclosureError.changed }
        }
        guard let root = move.copies.first?.id else { throw SharedDisclosureError.changed }
        let tree = try LocalStructure.snapshot(
            for: .moveTaskAcrossScopes(root, to: move.placement), me: nil, in: tx)
        guard Set(tree.taskRecords.map(\.id)) == Set(move.copies.map(\.id.rawValue)) else {
            throw SharedDisclosureError.changed
        }
    }
}
#endif
