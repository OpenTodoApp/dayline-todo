import Foundation
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

/// What the user is asked to confirm before disclosing task content in plaintext to the
/// members of a shared project (issue #81, opt-in encrypted Debug sessions only).
///
/// Every field binds the answer: the repository rebuilds the request in the write
/// transaction that commits the move and refuses the move when anything differs (another
/// account, owner, destination, source, or content). A confirmation is never inferred from
/// the destination alone.
package struct SharedDisclosureRequest: Hashable, Sendable {
    /// The operation being confirmed. Edits show only the notes being sent.
    package enum Operation: Hashable, Sendable {
        case moveTaskAcrossScopes
        case redoMoveTaskAcrossScopes
        case editTaskText(notes: String?)
        case createSharedTask(notes: String?)
    }

    package var operation: Operation
    /// The local account, its server and the server user its own sign-in proved.
    package var accountID: String
    package var server: URL
    package var user: String
    /// The command the move (or its redo) is performed as.
    package var commandID: CommandID
    package var taskID: TaskID
    /// The task's project before the move; `nil` for the Inbox.
    package var sourceProjectID: ProjectID?
    package var destinationProjectID: ProjectID
    /// The owner the cached memberships name for the destination; empty when unknown (the
    /// move is then refused at commit time).
    package var ownerID: String
    /// The task's title, for the dialog. Part of the content the revision covers. For a
    /// redo, the title of the copy that comes back.
    package var title: String
    /// How many tasks the move copies (the task and its subtasks).
    package var taskCount: Int
    package var destinationName: String
    /// Keep the typed plan in memory for the lifetime of the prompt. No text serialization
    /// or logging of field values. Generated IDs and times are fixed for both plans.
    package var contentRevision: [FieldWrite]
}

/// Shows ``SharedDisclosureRequest`` to the user and returns `true` only for an explicit
/// confirmation of that request. Dismissal, cancellation or any doubt returns `false`.
package protocol SharedDisclosureConfirming: Sendable {
    func confirm(_ request: SharedDisclosureRequest) async -> Bool
}

/// Why a move to a shared project of an encrypted session was not written. Nothing was
/// queued in either case.
package enum SharedDisclosureError: Error, Hashable, Sendable {
    /// The user did not confirm.
    case declined
    /// The account, destination, owner or content changed after the user confirmed, or an
    /// undo or redo of a confirmed move no longer matches what was disclosed.
    case changed
}

/// The confirmation an encrypted Debug session uses, with the account it confirms for.
/// Only ``LiveRepository/accountBound(store:accountID:client:userID:avatarFolder:options:clock:confirmDisclosure:transport:)``
/// makes one, from the account its transport proved.
package struct SharedDisclosureGate: Sendable {
    let accountID: String
    let server: URL
    let user: String
    let presenter: any SharedDisclosureConfirming
}

#if canImport(CryptoKit)
extension LiveRepository {
    /// Performs a move across sharing scopes in an encrypted session. A move into a
    /// shared project is written only after the user confirms it, and only when the
    /// request built again in the write transaction equals the confirmed one. Its copy
    /// ops are recorded in ``SharedIntentLedger`` with a ``DisclosureConsent`` in the same
    /// transaction: all of it or nothing is written. A move to a personal destination
    /// discloses nothing and is performed as before.
    func performDisclosingMove(
        _ command: StructureCommand, gate: SharedDisclosureGate, replaying: StructureDisclosure? = nil
    ) async throws -> Bool {
        let me = identity.current
        let asked = try await store.read { tx in try Self.disclosureRequest(command, gate: gate, me: me, in: tx) }
        if let replaying {
            guard let asked, asked.ownerID == replaying.ownerID, asked.destinationProjectID == replaying.projectID
            else { throw SharedDisclosureError.changed }
        }
        if let asked, !(await gate.presenter.confirm(asked)) { throw SharedDisclosureError.declined }
        try Task.checkCancellation()
        let now = clock.now()
        let account = SharedIntentAccount(accountID: gate.accountID, server: gate.server, user: gate.user)
        let (writes, consent) = try await store.write { tx -> ([FieldWrite], DisclosureConsent?) in
            guard try Self.disclosureRequest(command, gate: gate, me: me, in: tx) == asked else {
                throw SharedDisclosureError.changed
            }
            let snapshot = try LocalStructure.snapshot(for: command.intent, me: me, in: tx)
            let writes = try StructurePlanner.plan(command.intent, in: snapshot, now: now)
            guard !writes.isEmpty else { throw SharedDisclosureError.changed }
            try LocalStructure.apply(writes, commandID: command.id, now: now, in: tx)
            guard let asked else { return (writes, nil) }
            // The copies' ops; the originals' tombstones stay personal and unrecorded.
            let created = Set(writes.filter { $0.previous == nil }.map(\.id))
            let ops = try tx.pendingOps(.command(command.id), limit: nil)
                .filter { created.contains($0.entity.id) }.map(\.id)
            guard !ops.isEmpty else { throw SharedDisclosureError.changed }
            let consent = DisclosureConsent(
                user: account.user, projectID: asked.destinationProjectID.rawValue,
                source: ScopeEntity(kind: EntityKind.task.rawValue, id: asked.taskID.rawValue), grantedAt: now)
            try SharedIntentLedger.record(
                ops, in: asked.destinationProjectID.rawValue, origin: .disclosedPersonal(consent),
                account: account, at: now, tx: tx)
            return (writes, consent)
        }
        var step = StructureStep(writes: writes)
        if let asked, let consent, case .moveTaskAcrossScopes(_, let placement) = command.intent {
            step.disclosure = StructureDisclosure(
                account: account, projectID: asked.destinationProjectID, ownerID: asked.ownerID,
                taskID: asked.taskID, copies: StructurePlanner.taskCopies(in: writes), consent: consent,
                discloses: true, placement: placement)
        }
        structureSteps[command.id] = step
        await syncEngine.trigger(.localChange)
        return true
    }

    /// The request a move across scopes asks the user to confirm; `nil` when its
    /// destination is not a shared project (the Inbox or a personal project).
    static func disclosureRequest(
        _ command: StructureCommand, gate: SharedDisclosureGate, me: UserID?, in tx: any LocalStoreTransaction
    ) throws -> SharedDisclosureRequest? {
        guard case let .moveTaskAcrossScopes(taskID, placement) = command.intent,
            let destination = placement.projectID,
            let membership = try TeamDirectory.read(tx).first(where: { $0.projectID == destination })
        else { return nil }
        let current = try WriteSafety.current(taskID, in: tx)
        let snapshot = try LocalStructure.snapshot(for: command.intent, me: me, in: tx)
        // Planned with fixed IDs and time: the same content gives the same revision.
        var counter = 0
        let writes = try StructurePlanner.plan(
            command.intent, in: snapshot, now: Date(timeIntervalSince1970: 0),
            newID: {
                counter += 1
                return "copy-\(counter)"
            })
        guard let destinationName = snapshot.projects.first(where: { $0.id == destination })?.name,
            !destinationName.isEmpty, membership.ownerID != nil
        else { throw SharedDisclosureError.changed }
        return SharedDisclosureRequest(
            operation: .moveTaskAcrossScopes, accountID: gate.accountID, server: gate.server, user: gate.user,
            commandID: command.id, taskID: taskID, sourceProjectID: current?.projectID,
            destinationProjectID: destination, ownerID: membership.ownerID?.rawValue ?? "",
            title: current?.title ?? "", taskCount: StructurePlanner.taskCopies(in: writes).count,
            destinationName: destinationName, contentRevision: writes)
    }
}

/// What a structure step of an encrypted session disclosed to a shared project, or took
/// back from it (issue #81). Kept with the step so that its undo, and the redo after that,
/// go through the same checks as the confirmed move: the inverse is recorded in the
/// sharing-intent ledger in its write transaction, and a redo that brings the copies back
/// asks the user again.
struct StructureDisclosure: Sendable, Equatable {
    /// The account the move was confirmed for.
    var account: SharedIntentAccount
    var projectID: ProjectID
    /// The owner the cached memberships named when the user confirmed.
    var ownerID: String
    /// The personal task the user confirmed (the root of the copied subtree).
    var taskID: TaskID
    /// The copies in the shared project, by personal original.
    var copies: [String: String]
    /// The consent the step's copy ops were recorded with.
    var consent: DisclosureConsent
    /// `true` while the step leaves the copies live in the project (the move or a redo);
    /// `false` for an undo that put them in the trash and restored the originals.
    var discloses: Bool
    var placement: TaskPlacement
    var cancelledLocally = false

    /// `true` when `writes` touch only the copies and originals of this disclosure, each
    /// once and only its `deleted_at`: the copies go to the trash and the originals come
    /// back when `copiesLive` is `false`, and the other way round when it is `true`.
    /// Anything else, a write on another entity or field included, is not covered.
    func covers(_ writes: [FieldWrite], copiesLive: Bool) -> Bool {
        let copyIDs = Set(copies.values)
        let originalIDs = Set(copies.keys)
        guard !copies.isEmpty, copyIDs.count == copies.count, copyIDs.isDisjoint(with: originalIDs),
            writes.count == copies.count * 2, Set(writes.map(\.id)) == copyIDs.union(originalIDs)
        else { return false }
        return writes.allSatisfy { write in
            guard write.entity == .task, write.field == "deleted_at" else { return false }
            let trashed = write.value != .null
            return copyIDs.contains(write.id) ? trashed != copiesLive : trashed == copiesLive
        }
    }
}

extension LiveRepository {
    /// Undo or redo of a step that disclosed tasks to a shared project, or took them back.
    func undoDisclosure(_ commandID: CommandID, step: StructureStep, _ disclosure: StructureDisclosure) async throws
        -> CommandID
    {
        guard !step.isUndone else { throw CommandError.alreadyUndone(commandID) }
        // Only the session the move was confirmed in may undo it: never another account.
        guard let gate = disclosureGate,
            disclosure.account == SharedIntentAccount(accountID: gate.accountID, server: gate.server, user: gate.user)
        else { throw SharedDisclosureError.changed }
        if disclosure.cancelledLocally {
            // The copies never left this device and were removed. Build a fresh move
            // from the originals and ask again, including any edits made since undo.
            structureSteps[commandID]?.isUndone = true
            let redo = StructureCommand(.moveTaskAcrossScopes(disclosure.taskID, to: disclosure.placement))
            do {
                _ = try await performDisclosingMove(redo, gate: gate, replaying: disclosure)
                return redo.id
            } catch {
                structureSteps[commandID]?.isUndone = false
                throw error
            }
        }
        return disclosure.discloses
            ? try await withdrawDisclosure(commandID, step: step, disclosure)
            : try await redisclose(commandID, step: step, disclosure, gate: gate)
    }

    /// Takes a confirmed move back: the copies go to the trash, the originals come back.
    ///
    /// The copies' `deleted_at` ops reach the shared project in plaintext like any of its
    /// ops, so they are recorded in ``SharedIntentLedger`` in the same transaction, under the
    /// consent of the move they take back. They carry no personal content: only the moment
    /// the copies, which the user agreed to disclose, were trashed. The originals' ops stay
    /// personal and unrecorded. A write the disclosure does not cover, a changed owner or
    /// a ledger refusal (the project no longer shared, the copies moved elsewhere) writes
    /// nothing, and the step stays available for undo.
    private func withdrawDisclosure(_ commandID: CommandID, step: StructureStep, _ disclosure: StructureDisclosure)
        async throws -> CommandID
    {
        let inverse = StructurePlanner.inverse(of: step.writes, now: clock.now())
        guard !inverse.isEmpty else { throw StructureError.nothingToUndo }
        structureSteps[commandID]?.isUndone = true
        let inverseID = CommandID.generate()
        let now = clock.now()
        let allowed: [FieldWrite]
        let cancelled: Bool
        do {
            (allowed, cancelled) = try await store.write { tx in
                let allowed = try LocalStructure.withoutRefused(inverse, of: commandID, in: tx)
                guard !allowed.isEmpty else { throw CommandError.alreadyUndone(commandID) }
                guard disclosure.covers(allowed, copiesLive: false) else { throw SharedDisclosureError.changed }
                guard try tx.syncMetadata(AccountIdentity.key) == Data(disclosure.account.user.utf8) else {
                    throw SharedDisclosureError.changed
                }
                if try LocalStructure.cancelLocalCopy(
                    commandID, writes: step.writes, copies: disclosure.copies, in: tx)
                {
                    _ = try SharedIntentLedger.reconcile(account: disclosure.account, observation: nil, in: tx)
                    try tx.applyLocalChange(LocalChange(commandID: inverseID, ops: [], now: now))
                    return (allowed, true)
                }
                try Self.requireDestination(of: disclosure, in: tx)
                try LocalStructure.apply(allowed, commandID: inverseID, now: now, in: tx)
                try Self.recordCopies(
                    of: disclosure, command: inverseID, consent: disclosure.consent, at: now, in: tx)
                return (allowed, false)
            }
        } catch {
            structureSteps[commandID]?.isUndone = false
            throw error
        }
        var withdrawn = disclosure
        withdrawn.discloses = false
        withdrawn.cancelledLocally = cancelled
        structureSteps[inverseID] = StructureStep(writes: allowed, disclosure: withdrawn)
        await syncEngine.trigger(.localChange)
        return inverseID
    }

    /// Redo of a confirmed move after its undo: brings the copies back into the shared
    /// project and trashes the originals again. That discloses the copies anew, so the user
    /// is asked again, and the request built again in the write transaction (account,
    /// owner, destination, the rows of copies and originals, the writes) must equal the one
    /// they confirmed. The copies' ops are recorded with that new consent in the same
    /// transaction. A refusal, a change or a ledger failure writes nothing and the undo
    /// stays available for redo.
    private func redisclose(
        _ commandID: CommandID, step: StructureStep, _ disclosure: StructureDisclosure, gate: SharedDisclosureGate
    ) async throws -> CommandID {
        let redo = StructurePlanner.inverse(of: step.writes, now: clock.now())
        guard !redo.isEmpty else { throw StructureError.nothingToUndo }
        guard disclosure.covers(redo, copiesLive: true) else { throw SharedDisclosureError.changed }
        // Taken before the first suspension: a second redo of the same step is refused
        // while the user is asked.
        structureSteps[commandID]?.isUndone = true
        let redoID = CommandID.generate()
        let written: (writes: [FieldWrite], consent: DisclosureConsent)
        do {
            let asked = try await store.read { tx in
                try Self.redisclosure(of: disclosure, writes: redo, commandID: redoID, gate: gate, in: tx)
            }
            guard await gate.presenter.confirm(asked.request) else { throw SharedDisclosureError.declined }
            try Task.checkCancellation()
            let now = clock.now()
            written = try await store.write { tx -> (writes: [FieldWrite], consent: DisclosureConsent) in
                let current = try Self.redisclosure(
                    of: disclosure, writes: redo, commandID: redoID, gate: gate, in: tx)
                guard current == asked else { throw SharedDisclosureError.changed }
                let allowed = try LocalStructure.withoutRefused(redo, of: commandID, in: tx)
                guard !allowed.isEmpty else { throw CommandError.alreadyUndone(commandID) }
                // All of the redo or nothing: never the copies without the originals' trash.
                guard allowed == redo else { throw SharedDisclosureError.changed }
                try LocalStructure.apply(allowed, commandID: redoID, now: now, in: tx)
                let consent = DisclosureConsent(
                    user: disclosure.account.user, projectID: disclosure.projectID.rawValue,
                    source: ScopeEntity(kind: EntityKind.task.rawValue, id: disclosure.taskID.rawValue),
                    grantedAt: now)
                try Self.recordCopies(of: disclosure, command: redoID, consent: consent, at: now, in: tx)
                return (allowed, consent)
            }
        } catch {
            structureSteps[commandID]?.isUndone = false
            throw error
        }
        var disclosed = disclosure
        disclosed.consent = written.consent
        disclosed.discloses = true
        structureSteps[redoID] = StructureStep(writes: written.writes, disclosure: disclosed)
        await syncEngine.trigger(.localChange)
        return redoID
    }

    /// The request a redo asks the user to confirm, with the rows it was built from.
    struct Redisclosure: Equatable, Sendable {
        var request: SharedDisclosureRequest
        /// The originals and their copies as stored, in a fixed order: any change of them
        /// while the user is asked refuses the redo.
        var rows: [TaskItem?]
    }

    static func redisclosure(
        of disclosure: StructureDisclosure, writes: [FieldWrite], commandID: CommandID, gate: SharedDisclosureGate,
        in tx: any LocalStoreTransaction
    ) throws -> Redisclosure {
        try requireDestination(of: disclosure, in: tx)
        guard let project = try tx.project(disclosure.projectID), !project.name.isEmpty,
            !EncryptedValue.isEncrypted(project.name)
        else { throw SharedDisclosureError.changed }
        let shared = Set(try TeamDirectory.read(tx).map(\.projectID))
        let originals = disclosure.copies.keys.sorted()
        var rows: [TaskItem?] = []
        for original in originals {
            guard let copy = disclosure.copies[original],
                let originalRow = try WriteSafety.current(TaskID(original), in: tx),
                let copyRow = try WriteSafety.current(TaskID(copy), in: tx),
                // The copies are still in the project, the originals still personal.
                copyRow.projectID == disclosure.projectID,
                originalRow.projectID.map({ !shared.contains($0) }) ?? true
            else { throw SharedDisclosureError.changed }
            rows += [originalRow, copyRow]
        }
        guard let rootCopy = disclosure.copies[disclosure.taskID.rawValue],
            let root = try WriteSafety.current(TaskID(rootCopy), in: tx),
            let original = try WriteSafety.current(disclosure.taskID, in: tx)
        else { throw SharedDisclosureError.changed }
        let request = SharedDisclosureRequest(
            operation: .redoMoveTaskAcrossScopes, accountID: gate.accountID, server: gate.server, user: gate.user,
            commandID: commandID, taskID: disclosure.taskID, sourceProjectID: original.projectID,
            destinationProjectID: disclosure.projectID, ownerID: disclosure.ownerID, title: root.title,
            taskCount: disclosure.copies.count, destinationName: project.name, contentRevision: writes)
        return Redisclosure(request: request, rows: rows)
    }

    /// Throws ``SharedDisclosureError/changed`` unless the cached memberships still list the
    /// project with the owner named when the user confirmed.
    static func requireDestination(of disclosure: StructureDisclosure, in tx: any LocalStoreTransaction) throws {
        guard let membership = try TeamDirectory.read(tx).first(where: { $0.projectID == disclosure.projectID }),
            let owner = membership.ownerID?.rawValue, !owner.isEmpty, owner == disclosure.ownerID
        else { throw SharedDisclosureError.changed }
    }

    /// Records the ops of `command` on the copies of `disclosure` in the ledger. The
    /// command must consist of exactly the copies' and the originals' `deleted_at` ops, one
    /// each: nothing else it queued is ever authorized for the project.
    static func recordCopies(
        of disclosure: StructureDisclosure, command: CommandID, consent: DisclosureConsent, at now: Date,
        in tx: any LocalStoreTransaction
    ) throws {
        let copyIDs = Set(disclosure.copies.values)
        let originalIDs = Set(disclosure.copies.keys)
        let ops = try tx.pendingOps(.command(command), limit: nil)
        guard ops.count == disclosure.copies.count * 2,
            ops.allSatisfy({ $0.entity.kind == .task && $0.field == "deleted_at" }),
            Set(ops.map(\.entity.id)) == copyIDs.union(originalIDs)
        else { throw SharedDisclosureError.changed }
        let copyOps = ops.filter { copyIDs.contains($0.entity.id) }.map(\.id)
        try SharedIntentLedger.record(
            copyOps, in: disclosure.projectID.rawValue, origin: .disclosedPersonal(consent),
            account: disclosure.account, at: now, tx: tx)
    }
}
#endif
