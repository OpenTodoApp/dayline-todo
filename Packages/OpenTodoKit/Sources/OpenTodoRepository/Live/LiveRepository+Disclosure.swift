#if canImport(CryptoKit)
import CryptoKit
#endif
import Foundation
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

/// What the user is asked to confirm before a move discloses a task, in plaintext, to the
/// members of a shared project (issue #81, opt-in encrypted Debug sessions only).
///
/// Every field binds the answer: the repository rebuilds the request in the write
/// transaction that commits the move and refuses the move when anything differs (another
/// account, owner, destination, source, or content). A confirmation is never inferred from
/// the destination alone.
package struct SharedDisclosureRequest: Hashable, Sendable {
    /// The operation being confirmed. Only moves across sharing scopes ask for now.
    package enum Operation: String, Hashable, Sendable {
        case moveTaskAcrossScopes
    }

    package var operation: Operation
    /// The local account, its server and the server user its own sign-in proved.
    package var accountID: String
    package var server: URL
    package var user: String
    /// The command the move is performed as.
    package var commandID: CommandID
    package var taskID: TaskID
    /// The task's project before the move; `nil` for the Inbox.
    package var sourceProjectID: ProjectID?
    package var destinationProjectID: ProjectID
    /// The owner the cached memberships name for the destination; empty when unknown (the
    /// move is then refused at commit time).
    package var ownerID: String
    /// The task's title, for the dialog. Part of the content the revision covers.
    package var title: String
    /// How many tasks the move copies (the task and its subtasks).
    package var taskCount: Int
    /// SHA-256 of every value the move writes, with generated IDs and times replaced.
    package var contentRevision: String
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
    /// The account, destination, owner or content changed after the user confirmed.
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
    func performDisclosingMove(_ command: StructureCommand, gate: SharedDisclosureGate) async throws -> Bool {
        let me = identity.current
        let asked = try await store.read { tx in try Self.disclosureRequest(command, gate: gate, me: me, in: tx) }
        guard let asked else { return try await performStructureWrite(command) }
        guard await gate.presenter.confirm(asked) else { throw SharedDisclosureError.declined }
        let granted = clock.now()
        let now = clock.now()
        let account = SharedIntentAccount(accountID: gate.accountID, server: gate.server, user: gate.user)
        let writes = try await store.write { tx in
            guard try Self.disclosureRequest(command, gate: gate, me: me, in: tx) == asked else {
                throw SharedDisclosureError.changed
            }
            let snapshot = try LocalStructure.snapshot(for: command.intent, me: me, in: tx)
            let writes = try StructurePlanner.plan(command.intent, in: snapshot, now: now)
            guard !writes.isEmpty else { throw SharedDisclosureError.changed }
            try LocalStructure.apply(writes, commandID: command.id, now: now, in: tx)
            // The copies' ops; the originals' tombstones stay personal and unrecorded.
            let created = Set(writes.filter { $0.previous == nil }.map(\.id))
            let ops = try tx.pendingOps(.command(command.id), limit: nil)
                .filter { created.contains($0.entity.id) }.map(\.id)
            guard !ops.isEmpty else { throw SharedDisclosureError.changed }
            let consent = DisclosureConsent(
                user: account.user, projectID: asked.destinationProjectID.rawValue,
                source: ScopeEntity(kind: EntityKind.task.rawValue, id: asked.taskID.rawValue), grantedAt: granted)
            try SharedIntentLedger.record(
                ops, in: asked.destinationProjectID.rawValue, origin: .disclosedPersonal(consent),
                account: account, at: now, tx: tx)
            return writes
        }
        structureSteps[command.id] = StructureStep(writes: writes)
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
        let described = writes.map { write in
            "\(write.entity)\u{1F}\(write.id)\u{1F}\(write.field)\u{1F}\(write.value)\u{1F}"
                + String(describing: write.previous)
        }.joined(separator: "\u{1E}")
        let revision = SHA256.hash(data: Data(described.utf8)).map { String(format: "%02x", $0) }.joined()
        return SharedDisclosureRequest(
            operation: .moveTaskAcrossScopes, accountID: gate.accountID, server: gate.server, user: gate.user,
            commandID: command.id, taskID: taskID, sourceProjectID: current?.projectID,
            destinationProjectID: destination, ownerID: membership.ownerID?.rawValue ?? "",
            title: current?.title ?? "", taskCount: StructurePlanner.taskCopies(in: writes).count,
            contentRevision: revision)
    }
}
#endif
