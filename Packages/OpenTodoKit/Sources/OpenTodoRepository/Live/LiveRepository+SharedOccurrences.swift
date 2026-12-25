import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

/// The shared project an approved occurrence action was for, and its owner then. An undo is
/// asked about only for the same two (``OccurrenceUndo/destination``).
struct SharedOccurrenceDestination: Hashable, Sendable {
    var projectID: ProjectID
    var ownerID: String
}

/// The user's approval of one completion or skip of one date in a shared project of an
/// encrypted account (issue #81). It never covers another action, date, retry, undo or redo:
/// each of those asks again.
///
/// The request itself carries no content, only the task ID, the date and the completion time
/// (``SessionOccurrences``). But the server changes a task of other people for it, and it
/// writes a record whose text this device may have to supply in plaintext. That text is all
/// the approval covers after the request (``LiveRepository/fillSharedOccurrencesAfterPull()``).
struct SharedOccurrenceApproval: Sendable {
    let action: OccurrenceAction
    let confirmed: SharedDisclosureRequest
    /// The unlocked session the user answered in (``SharedDisclosureGate/sessionID``).
    let session: UUID
    /// The record may still arrive without its text.
    var fillsRecord = true

    var destination: SharedOccurrenceDestination {
        SharedOccurrenceDestination(projectID: confirmed.destinationProjectID, ownerID: confirmed.ownerID)
    }
}

#if canImport(CryptoKit)
/// Completing and skipping an occurrence in a shared project of an encrypted account, and
/// taking that back (issue #81).
///
/// An occurrence action is no op of the outbox, so ``SharedIntentLedger`` cannot check it when
/// it is sent. The same questions are answered here instead, right before the request leaves:
/// 1. **Ask.** What the user could not do anyway is refused first: a viewer, a rule that can't be
///    shown, a date that is recorded already, a session that is locked, a server that is too old.
/// 2. **Read again.** The answer may come late. A complete exchange brings the current
///    memberships and the current series.
/// 3. **Compare.** The request built from them must equal the confirmed one (account, owner,
///    project, series, date, rule, text and everything else the server plans from), in the same
///    unlocked session. ``SessionOccurrences`` does that after its own checks.
///
/// The record's text and the undo are ordinary ops. They are recorded in the ledger in the
/// transaction that queues them.
extension LiveRepository {
    // MARK: - Complete and skip

    /// Asks before `action` when its series is in a shared project of an encrypted account;
    /// `nil` when nobody has to be asked.
    ///
    /// - Throws: ``SharedDisclosureError/declined`` without a confirmation;
    ///   ``SharedDisclosureError/changed`` when the account, project, owner or series changed, or
    ///   the session was locked, while the user was asked; ``CommandError/occurrenceMoved(_:)``
    ///   when the series no longer stands on the date; ``CommandError/unsupported(_:_:)`` for a
    ///   viewer and for a series that can't be shown; the ``AppError`` of the session or of the
    ///   sync run. Nothing was sent in any of these cases.
    func confirmSharedOccurrence(
        _ action: OccurrenceAction, through occurrences: any OccurrenceTransport
    ) async throws -> SharedOccurrenceApproval? {
        let seriesID = action.seriesID
        switch try await store.read({ tx in try EncryptedOccurrences.eligibility(of: seriesID, in: tx) }) {
        case .allowed: return nil
        case .shared: break
        case .unproven: throw syncEngine.currentActivity.lastError ?? AppError.offline
        case .refused: throw CommandError.unsupported(seriesID, .recurringCompletion)
        }
        guard let gate = disclosureGate, let sessionID = gate.sessionID,
            let route = occurrences as? SessionOccurrences
        else { throw CommandError.unsupported(seriesID, .recurringCompletion) }
        // Before anything is read or shown: a lock from here on ends this approval.
        let session = await sessionID()
        let request = try await store.read { tx in try Self.occurrenceRequest(action, gate: gate, in: tx) }
        try await route.requireOpen()
        guard await gate.presenter.confirm(request) else { throw SharedDisclosureError.declined }
        try Task.checkCancellation()
        // A run queued now exchanges after the answer, so its memberships are newer than it.
        guard case .completed = try await syncEngine.syncForOccurrence() else {
            throw syncEngine.currentActivity.lastError ?? AppError.offline
        }
        let approval = SharedOccurrenceApproval(action: action, confirmed: request, session: session)
        try await Self.check(approval, gate: gate, in: store)
        return approval
    }

    /// Sends the approved action. The approval is checked once more inside the session.
    func sendShared(
        _ approval: SharedOccurrenceApproval, through occurrences: any OccurrenceTransport
    ) async throws -> OccurrenceAnswer {
        guard let gate = disclosureGate, let route = occurrences as? SessionOccurrences else {
            throw CommandError.unsupported(approval.action.seriesID, .recurringCompletion)
        }
        let store = store
        return try await route.actOnOccurrence(approval.action) {
            try await Self.check(approval, gate: gate, in: store)
        }
    }

    /// Whether the user would be asked the same now, in the session they answered in.
    private static func check(
        _ approval: SharedOccurrenceApproval, gate: SharedDisclosureGate, in store: any LocalStore
    ) async throws {
        let request = try await store.read { tx in try Self.occurrenceRequest(approval.action, gate: gate, in: tx) }
        guard request == approval.confirmed, await gate.sessionID?() == approval.session else {
            throw SharedDisclosureError.changed
        }
    }

    /// The fields the server plans an action from or copies to the record. A difference in any
    /// of them, readable here or not, is another action than the one confirmed.
    private static let plannedFields = [
        "title", "description", "due", "deadline", "start", "recurrence", "assignee_id", "rotation", "habit",
    ]

    /// What the user is asked about `action`, from the series as stored.
    private static func occurrenceRequest(
        _ action: OccurrenceAction, gate: SharedDisclosureGate, in tx: any LocalStoreTransaction
    ) throws -> SharedDisclosureRequest {
        let id = action.seriesID
        guard let series = try WriteSafety.current(id, in: tx), !series.isDeleted else {
            throw CommandError.taskNotFound(id)
        }
        guard series.isRecurring, !series.isOccurrence else {
            throw CommandError.unsupported(id, .recurringCompletion)
        }
        // Completed, skipped, moved or ended since, by another member or here.
        guard series.currentOccurrence == action.date, let due = series.due else {
            throw CommandError.occurrenceMoved(id)
        }
        let target = try sharedTarget(of: series, gate: gate, in: tx)
        // A rule nobody can read can't be shown. On a recorded date the server counts from the
        // next free one, which the user was not asked about.
        guard SharedTextApproval.canShow(series.serverFacts.recurrence),
            try WriteSafety.hasReadableRule(id, rule: series.serverFacts.recurrence, in: tx),
            try !WriteSafety.isException(of: series, on: action.date, in: tx)
        else { throw CommandError.unsupported(id, .recurringCompletion) }
        // The server plans from its own copy, so an unsent change would not be in it.
        guard try tx.pendingOps(.entity(.task(id)), limit: nil).allSatisfy(\.status.isRejected) else {
            throw SharedDisclosureError.changed
        }
        let stored = try EncryptedOccurrences.winners(of: id, in: tx)
        var planned: [String: Data] = [:]
        for field in plannedFields { planned[field] = stored[field]?.value }
        let occurrence = SharedDisclosureRequest.Occurrence(
            kind: action.kind == .complete ? .complete : .skip, due: due, at: action.at, notes: series.notes,
            passesOn: isSet(planned["rotation"]), planned: planned)
        return SharedDisclosureRequest(
            operation: .occurrence(occurrence), accountID: gate.accountID, server: gate.server, user: gate.user,
            commandID: action.id, taskID: id, sourceProjectID: target.project, destinationProjectID: target.project,
            ownerID: target.owner, title: series.title, taskCount: 1, destinationName: target.name,
            contentRevision: [], keptRule: series.serverFacts.recurrence)
    }

    /// The shared project `series` is in, for an account that may change its tasks.
    private static func sharedTarget(
        of series: TaskItem, gate: SharedDisclosureGate, in tx: any LocalStoreTransaction
    ) throws -> (project: ProjectID, owner: String, name: String, membership: ProjectMembership) {
        guard try tx.syncMetadata(AccountIdentity.key) == Data(gate.user.utf8),
            try EncryptedOccurrences.eligibility(of: series.id, in: tx) == .shared,
            let project = series.projectID,
            try EncryptedOccurrences.sharedProject(of: [series.id], in: tx) == project,
            let membership = try TeamDirectory.read(tx).first(where: { $0.projectID == project }),
            let owner = membership.ownerID?.rawValue, !owner.isEmpty,
            let name = try tx.project(project)?.name, !name.isEmpty, try tx.projectDeletedAt(project) == nil
        else { throw SharedDisclosureError.changed }
        // The server refuses a viewer, so they are not asked. It decides about every other role.
        guard !membership.isReadOnly else { throw CommandError.unsupported(series.id, .readOnlyProject) }
        return (project, owner, name, membership)
    }

    /// Whether a raw value says anything.
    private static func isSet(_ value: Data?) -> Bool {
        guard let value else { return false }
        let empty: [JSONValue] = [.null, .bool(false), .string(""), .array([]), .object([:])]
        return !empty.contains(EncryptedOccurrences.json(value))
    }

    // MARK: - Text of the record

    private enum RecordText {
        /// The pull did not bring the record yet.
        case waiting
        case queued
        /// It has its text, or this approval no longer covers it.
        case settled
    }

    /// Gives the record of an approved action the title and note the user confirmed, when the
    /// server left them out (``SyncEngine``'s `afterPull` hook).
    ///
    /// Upstream documents that for encrypted accounts, and not whether a shared project is
    /// different ("The records the server writes … carry no title or notes", docs/e2ee.md
    /// v1.25.1). So the record decides: one that has a title is left alone. No other record of a
    /// shared project is ever written to, because nobody was asked about it.
    func fillSharedOccurrencesAfterPull() async {
        guard let gate = disclosureGate, let sessionID = gate.sessionID else { return }
        let waiting = sharedOccurrences.values.filter(\.fillsRecord)
        guard !waiting.isEmpty else { return }
        let session = await sessionID()
        let now = clock.now()
        var isQueued = false
        for approval in waiting {
            let id = approval.action.id
            guard approval.session == session else {
                sharedOccurrences[id]?.fillsRecord = false
                continue
            }
            guard
                let result = try? await store.write({ tx in
                    try Self.fillRecord(of: approval, gate: gate, now: now, in: tx)
                }), result != .waiting
            else { continue }
            sharedOccurrences[id]?.fillsRecord = false
            if result == .queued { isQueued = true }
        }
        if isQueued, !Task.isCancelled { await syncEngine.trigger(.localChange) }
    }

    private static func fillRecord(
        of approval: SharedOccurrenceApproval, gate: SharedDisclosureGate, now: Date,
        in tx: any LocalStoreTransaction
    ) throws -> RecordText {
        let action = approval.action
        let recordID = TaskID.occurrenceRecord(of: action.seriesID, on: action.date)
        // Only the record this action wrote: another member's has another completion time.
        guard let record = try WriteSafety.current(recordID, in: tx),
            record.completedAt.map(JSONCoding.milliseconds) == JSONCoding.milliseconds(action.at)
        else { return .waiting }
        let project = approval.destination.projectID
        guard case let .occurrence(confirmed) = approval.confirmed.operation,
            try EncryptedOccurrences.untitledRecord(recordID, of: action.seriesID, in: tx) != nil,
            let series = try WriteSafety.current(action.seriesID, in: tx), !series.isDeleted, !series.title.isEmpty,
            let target = try? sharedTarget(of: series, gate: gate, in: tx),
            target.project == project, target.owner == approval.destination.ownerID,
            try EncryptedOccurrences.sharedProject(of: [action.seriesID, recordID], in: tx) == project
        else { return .settled }
        // The text shown in the question, which is still the series'.
        let stored = try EncryptedOccurrences.winners(of: action.seriesID, in: tx)
        guard
            [TaskField.title, .description].allSatisfy({
                stored[$0.rawValue]?.value == confirmed.planned[$0.rawValue]
            })
        else { return .settled }
        let filled = try EncryptedOccurrences.fill(
            record, title: series.title, note: series.notes.flatMap { $0.isEmpty ? nil : $0 })
        guard try EncryptedWriteGuard.refusal(of: filled.ops, approved: [.task(recordID)], in: tx) == nil else {
            return .settled
        }
        try tx.applyLocalChange(LocalChange(tasks: [filled.row], ops: filled.ops, now: now))
        try SharedIntentLedger.record(
            filled.ops.map(\.id), in: project.rawValue, origin: .shared, account: account(of: gate), at: now, tx: tx)
        return .queued
    }

    private static func account(of gate: SharedDisclosureGate) -> SharedIntentAccount {
        SharedIntentAccount(accountID: gate.accountID, server: gate.server, user: gate.user)
    }

    // MARK: - Undo

    /// Takes back an approved action after asking again, and returns the undo's ID. `nil` when
    /// nobody has to be asked: the action was not approved for a shared project, its series is no
    /// longer in one, or there is nothing left to write. The ordinary undo then decides.
    ///
    /// - Throws: ``SharedDisclosureError``. Nothing was written then, and the undo stays available.
    func undoSharedOccurrence(_ undo: OccurrenceUndo, protection: UndoProtection) async throws -> CommandID? {
        guard let destination = undo.destination, let gate = disclosureGate else { return nil }
        let undoID = CommandID.generate()
        // One time for both plans, so that the same state gives the same request.
        let asked = clock.now()
        let calendar = calendar
        let request = try await store.read { tx -> SharedDisclosureRequest? in
            try protection.check(in: tx)
            guard try EncryptedOccurrences.eligibility(of: undo.seriesID, in: tx) == .shared else { return nil }
            let ops = try Self.sharedUndoOps(undo, at: asked, calendar: calendar, in: tx)
            guard ops.contains(where: { $0.entity.kind == .task }) else { return nil }
            return try Self.undoRequest(undo, ops: ops, id: undoID, to: destination, at: asked, gate: gate, in: tx)
        }
        guard let request else { return nil }
        guard await gate.presenter.confirm(request) else { throw SharedDisclosureError.declined }
        try Task.checkCancellation()
        let now = clock.now()
        try await store.write { tx in
            try protection.check(in: tx)
            let ops = try Self.sharedUndoOps(undo, at: asked, calendar: calendar, in: tx)
            guard
                try Self.undoRequest(undo, ops: ops, id: undoID, to: destination, at: asked, gate: gate, in: tx)
                    == request
            else { throw SharedDisclosureError.changed }
            try Self.applyUndo(ops, as: undoID, now: now, in: tx)
            // The user's own reminders move along. They are never sent to the project.
            try SharedIntentLedger.record(
                ops.filter { $0.entity.kind == .task }.map(\.id), in: destination.projectID.rawValue,
                origin: .shared, account: Self.account(of: gate), at: now, tx: tx)
        }
        return undoID
    }

    private static func sharedUndoOps(
        _ undo: OccurrenceUndo, at date: Date, calendar: Calendar, in tx: any LocalStoreTransaction
    ) throws -> [LocalOp] {
        let ops = try undoOps(undo, now: date, calendar: calendar, in: tx)
        let tasks = Set(ops.map(\.entity).filter { $0.kind == .task })
        return try EncryptedOccurrences.sendable(ops, of: undo.seriesID, approved: tasks, in: tx)
    }

    /// What the user is asked about an undo: every field it puts back, on the series and on the
    /// record of the date.
    private static func undoRequest(
        _ undo: OccurrenceUndo, ops: [LocalOp], id: CommandID, to destination: SharedOccurrenceDestination,
        at date: Date, gate: SharedDisclosureGate, in tx: any LocalStoreTransaction
    ) throws -> SharedDisclosureRequest {
        guard let series = try WriteSafety.current(undo.seriesID, in: tx), !series.isDeleted else {
            throw CommandError.taskNotFound(undo.seriesID)
        }
        let target = try sharedTarget(of: series, gate: gate, in: tx)
        let written = ops.filter { $0.entity.kind == .task }
        let own = EntityRef.task(undo.seriesID)
        let record = undo.recordID.map(EntityRef.task)
        guard target.project == destination.projectID, target.owner == destination.ownerID,
            try EncryptedOccurrences.sharedProject(
                of: Set(written.map { TaskID($0.entity.id) }).union([undo.seriesID]), in: tx) == target.project
        else { throw SharedDisclosureError.changed }
        // What the undo can't put back as the user saw it: a date or rule nobody can read, someone
        // else's attribution, or an assignee who left the project.
        var restored = series
        var names = SharedDisclosureRequest.Names()
        for op in written {
            guard op.entity == own ? seriesFields.contains(op.field) : op.entity == record,
                op.field != "completed_by" || EncryptedOccurrences.json(op.value) == .null
            else { throw SharedDisclosureError.inverseUnsupported }
            guard op.entity == own else { continue }
            try TaskField(rawValue: op.field)?.apply(op.value, to: &restored)
            guard op.field == TaskField.assigneeID.rawValue, let assignee = restored.assigneeID else { continue }
            let member = target.membership.members.first { $0.id == assignee }
            guard member != nil || assignee.rawValue == gate.user else {
                throw SharedDisclosureError.inverseUnsupported
            }
            names.assignee = member?.name
        }
        let rule = series.serverFacts.recurrence
        guard let due = restored.due, series.isRecurring, SharedTextApproval.canShow(rule),
            try WriteSafety.hasReadableRule(undo.seriesID, rule: rule, in: tx)
        else { throw SharedDisclosureError.inverseUnsupported }
        let writes = try written.map { op in
            FieldWrite(
                .task, op.entity.id, op.field, .json(op.value),
                previous: try EncryptedOccurrences.winners(of: TaskID(op.entity.id), in: tx)[op.field]
                    .map { .json($0.value) })
        }
        return SharedDisclosureRequest(
            operation: .occurrence(.init(kind: .undo, due: due, at: date)), accountID: gate.accountID,
            server: gate.server, user: gate.user, commandID: id, taskID: undo.seriesID,
            sourceProjectID: target.project, destinationProjectID: target.project, ownerID: target.owner,
            title: series.title, taskCount: 1, destinationName: target.name, contentRevision: writes, names: names,
            keptRule: rule)
    }
}
#endif
