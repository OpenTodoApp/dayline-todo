import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

/// The open session of one account, for the requests that are not a sync exchange (issue
/// #81): completing or skipping an occurrence, and reading a series' dates. A sync transport
/// given to ``LiveRepository/accountBound(store:accountID:client:userID:avatarFolder:options:clock:confirmDisclosure:transport:)``
/// that is one, too, lets the repository act on repeating tasks; without it they stay refused.
package protocol OccurrenceSession: Sendable {
    /// Runs `request` with the session's own client while the session is open: the account
    /// is still the one it was opened for and, when the account encrypts, this device holds
    /// its current key. Both are checked before the request and again before its answer is
    /// returned, so an answer that arrives after a lock, a sign-out or a change of account
    /// is thrown away.
    ///
    /// `request` must carry no content of the account: nothing here encrypts it.
    ///
    /// - Parameter minimumServer: the oldest server that gets the request from an encrypted
    ///   account; `nil` asks for none. An ordinary account sends it to every server.
    /// - Throws: whatever `request` throws, `AppError.contract(serverVersion:minimumVersion:)`
    ///   for an older server or one of unknown version, or the reason why the session is not
    ///   open. An error after the request was sent does not say that the server refused it.
    func whileOpen<Answer: Sendable>(
        minimumServer: ServerVersion?, _ request: @Sendable (OpenTodoClient) async throws -> Answer
    ) async throws -> Answer
}

/// The occurrence routes of an account-bound repository. A request names a task ID, a date,
/// the action and a completion time, which are no content ("Everything else stays
/// plaintext", upstream docs/e2ee.md v1.25.1), and goes only through the account's
/// ``OccurrenceSession``.
struct SessionOccurrences: OccurrenceTransport {
    /// The first version known to leave title and notes out of the records it writes for an
    /// encrypted account (upstream docs/e2ee.md v1.25.1, "Occurrences of repeating tasks").
    /// An older server was not checked. If it copied the series' ciphertext, the record could
    /// never be opened, and the account would stop syncing.
    static let minimumServer = ServerVersion(1, 25, 1)

    let session: any OccurrenceSession

    func actOnOccurrence(
        _ kind: OccurrenceAction.Kind, taskID: TaskID, date: CalendarDay, completedAt: Date
    ) async throws -> OccurrenceAnswer {
        try await send(to: Self.minimumServer) { client in
            try await client.actOnOccurrence(kind, taskID: taskID, date: date, completedAt: completedAt)
        }
    }

    func actOnWatchOccurrence(_ action: OccurrenceAction) async throws -> OccurrenceAnswer {
        try await send(to: Self.minimumServer) { client in try await client.actOnWatchOccurrence(action) }
    }

    func seriesOccurrences(of taskID: TaskID, from: CalendarDay, to: CalendarDay) async throws -> SeriesOccurrences {
        // Reads dates only, so any server will do.
        try await send(to: nil) { client in try await client.seriesOccurrences(of: taskID, from: from, to: to) }
    }

    /// A session that is locked, closed or could not be verified is no answer about the
    /// occurrence, so it reads as a missing connection: Retry looks first whether the
    /// request arrived, and a completion from the Watch is not refused for good.
    private func send<Answer: Sendable>(
        to minimumServer: ServerVersion?, _ request: @Sendable (OpenTodoClient) async throws -> Answer
    ) async throws -> Answer {
        do {
            return try await session.whileOpen(minimumServer: minimumServer, request)
        } catch let error as AppError {
            throw error
        } catch let refusal as OpenTodoRefusal {
            throw refusal
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw AppError.offline
        }
    }
}

/// What an encrypted account may do with its repeating tasks (issues #81 and #10).
///
/// The server plans an occurrence action from the fields that stay plaintext and writes the
/// record itself. Three things differ from an ordinary account:
/// - **The record's text.** "A device copies and encrypts the content into an occurrence
///   record itself, since a ciphertext belongs to one task id. The records the server writes
///   (a REST completion, the occurrence routes, assistants) carry no title or notes; the next
///   unlocked device fills them in from the series" (upstream docs/e2ee.md v1.25.1).
///   ``fill(in:except:now:)`` does that with ordinary ops, which the encrypted transport seals
///   for the record's own ID. Actions need a server that is known to do so
///   (``SessionOccurrences/minimumServer``).
/// - **Other encrypted fields of the series.** Upstream names only title and notes as left
///   out. A ciphertext the server copied to the record would be bound to the series' ID and
///   could never be opened, and an exchange with a value that cannot be opened is not
///   applied, so the account would stop syncing. An action on a series that holds such a
///   field is therefore refused (``eligibility(of:in:)``).
/// - **Shared projects.** Their content is plaintext and every write to them needs the user's
///   approval in ``SharedIntentLedger``. One covers a series' rule and dates
///   (``SharedTextApproval``), but no occurrence. Actions and repairs stay within the
///   account's personal scope.
///
/// Accounts without the encryption marker are never affected.
enum EncryptedOccurrences {
    /// Whether an occurrence of a series can be completed or skipped.
    enum Eligibility: Hashable, Sendable {
        case allowed
        /// The store cannot tell yet whether the series is personal; a sync run can.
        case unproven
        case refused
    }

    /// Doubts that a complete exchange with the server settles.
    private static let missingEvidence: Set<ScopeResolution.BlockReason> = [
        .accountNotProven, .membershipsUnknown, .ownershipNotProven,
    ]

    /// The encrypted fields of a task besides its title and notes: those with a fixed name, and
    /// the text values of custom fields and appended notes.
    private static let otherContent: Set<String> = ["location", "origin", "requester", "ical_extra"]
    private static let otherContentPrefixes = ["fields.", "appends."]

    static func isEncrypted(_ tx: any LocalStoreTransaction) throws -> Bool {
        try tx.syncMetadata(AccountIdentity.encryptionMarker) != nil
    }

    static func eligibility(of series: TaskID, in tx: any LocalStoreTransaction) throws -> Eligibility {
        guard try isEncrypted(tx) else { return .allowed }
        let scope = try eligibility(ofScopeOf: [series], in: tx)
        guard scope == .allowed else { return scope }
        return try holdsOtherContent(series, in: tx) ? .refused : .allowed
    }

    /// `true` for a series the account may move to a free date by itself: always in an
    /// ordinary account, only a personal one in an encrypted account.
    static func mayRepair(_ series: TaskID, in tx: any LocalStoreTransaction) throws -> Bool {
        guard try isEncrypted(tx) else { return true }
        return try eligibility(ofScopeOf: [series], in: tx) == .allowed
    }

    /// The parts of an undo's `ops` that the encrypted transport writes, or the refusal of
    /// the whole undo.
    ///
    /// `skipped` is left out when the transport does not write it and the undo is complete
    /// without it: "A record without `completed_at` is open whatever `skipped` holds"
    /// (docs/server-contract.md, "What the web app writes"), and a record this undo trashes is
    /// no exception date either. Upstream sets it there only to keep the record out of the
    /// Trash, so until the transport writes it the undone record is listed in the Trash.
    ///
    /// - Throws: ``CommandError/unsupported(_:_:)`` with ``UnsupportedWrite/encryptedValue`` when
    ///   any other op could not be sent; `AppError.offline` while the store cannot prove that
    ///   the tasks are personal.
    static func undoOps(
        _ ops: [LocalOp], of series: TaskID, in tx: any LocalStoreTransaction
    ) throws -> [LocalOp] {
        guard try isEncrypted(tx) else { return ops }
        var ops = ops
        if try EncryptedWriteGuard.refusal(of: ops, in: tx) != nil {
            let all = ops
            ops = try all.filter { try !isSpareSkip($0, among: all, in: tx) }
            guard try EncryptedWriteGuard.refusal(of: ops, in: tx) == nil else {
                throw CommandError.unsupported(series, .encryptedValue)
            }
        }
        let tasks = Set(ops.map(\.entity).filter { $0.kind == .task }.map { TaskID($0.id) })
        switch try eligibility(ofScopeOf: tasks, in: tx) {
        case .allowed: return ops
        case .unproven: throw AppError.offline
        case .refused: throw CommandError.unsupported(series, .encryptedValue)
        }
    }

    /// Gives every live occurrence record without a title the title and the note of its series,
    /// and returns the records it wrote.
    ///
    /// Only a record under the ID derived from its series and date is the server's
    /// (``Identifier/occurrenceRecord(of:on:)``). The text comes from the series' registers as
    /// the server confirmed them. A note document (`notes_doc`) is not copied: the record gets
    /// its plain text (`description`). Nothing is queued that could not be sent, because one
    /// such op would hold back the whole outbox (``EncryptedWriteGuard``): both tasks must be
    /// personal and the text must still fit once it is sealed.
    ///
    /// - Parameter known: records already filled in this session. A server that refuses the
    ///   text is not asked again after every pull.
    static func fill(
        in tx: any LocalStoreTransaction, except known: Set<TaskID>, now: Date
    ) throws -> Set<TaskID> {
        guard try isEncrypted(tx) else { return [] }
        var untitled: [(record: TaskItem, series: TaskID)] = []
        for register in try tx.fieldRegisters(kind: .task, field: TaskFactField.seriesID.rawValue) {
            let id = TaskID(register.entity.id)
            guard case let .string(series) = json(register.value), !series.isEmpty, series != id.rawValue,
                !known.contains(id), let record = try untitledRecord(id, of: TaskID(series), in: tx)
            else { continue }
            untitled.append((record, TaskID(series)))
        }
        guard !untitled.isEmpty else { return [] }
        let scopes = try scopes(of: Set(untitled.flatMap { [$0.record.id, $0.series] }), in: tx)
        var rows: [TaskItem] = []
        var ops: [LocalOp] = []
        for (record, series) in untitled.sorted(by: { $0.record.id < $1.record.id })
        where scopes[record.id] == .personal && scopes[series] == .personal {
            guard let title = try text(.title, of: series, in: tx) else { continue }
            var texts = [(TaskField.title, title)]
            if let note = try text(.description, of: series, in: tx) { texts.append((.description, note)) }
            var row = record
            var own: [LocalOp] = []
            for (field, text) in texts {
                let value = JSONCoding.encode(text)
                try field.apply(value, to: &row)
                own.append(LocalOp(entity: .task(record.id), field: field.rawValue, value: value))
            }
            guard try EncryptedWriteGuard.refusal(of: own, in: tx) == nil else { continue }
            rows.append(row)
            ops += own
        }
        guard !ops.isEmpty else { return [] }
        try tx.applyLocalChange(LocalChange(tasks: rows, ops: ops, now: now))
        return Set(rows.map(\.id))
    }

    // MARK: - Scope

    private static func eligibility(
        ofScopeOf tasks: Set<TaskID>, in tx: any LocalStoreTransaction
    ) throws -> Eligibility {
        var result = Eligibility.allowed
        for decision in try scopes(of: tasks, in: tx).values where decision != .personal {
            guard case let .blocked(reason) = decision, missingEvidence.contains(reason) else { return .refused }
            result = .unproven
        }
        return result
    }

    /// Where each task belongs, by the evidence the encrypted transport asks for on sending.
    /// Reads the whole outbox.
    private static func scopes(
        of tasks: Set<TaskID>, in tx: any LocalStoreTransaction
    ) throws -> [TaskID: ScopeResolution.Decision] {
        let evidence = try StoreScopeEvidence(tx)
        // Only asks: none of these ops is stored or sent.
        let probes = tasks.map { id in
            SyncOp(
                id: id.rawValue, entity: EntityKind.task.rawValue, entityId: id.rawValue,
                field: TaskField.completedAt.rawValue, value: .null, ts: 1, device: "")
        }
        let owner = try evidence.storeAccountUserID() ?? ""
        let resolution = try EncryptedScopeResolver.resolve(probes, owner: owner, evidence: evidence)
        return Dictionary(uniqueKeysWithValues: probes.map { (TaskID($0.entityId), resolution.decision(for: $0)) })
    }

    // MARK: - Values

    private static func holdsOtherContent(_ id: TaskID, in tx: any LocalStoreTransaction) throws -> Bool {
        try winners(of: id, in: tx).contains { field, register in
            guard otherContent.contains(field) || otherContentPrefixes.contains(where: field.hasPrefix) else {
                return false
            }
            switch json(register.value) {
            // Empty values and a custom field's numbers and checkmarks stay plaintext.
            case .null, .string(""), .number, .bool: return false
            default: return true
            }
        }
    }

    /// `op` writes a `skipped` that changes nothing for a record this undo leaves without a
    /// completion: the record goes to the Trash, or it reads as not skipped before and after.
    private static func isSpareSkip(
        _ op: LocalOp, among ops: [LocalOp], in tx: any LocalStoreTransaction
    ) throws -> Bool {
        guard op.field == TaskFactField.skipped.rawValue else { return false }
        let trashes = ops.contains {
            $0.entity == op.entity && $0.field == TaskField.deletedAt.rawValue && json($0.value) != .null
        }
        if trashes { return true }
        let stored = try winners(of: TaskID(op.entity.id), in: tx)[op.field]
        return json(op.value) != .bool(true) && stored.map { json($0.value) } != .bool(true)
    }

    /// The live record `id` of `series` when it has no title and no title is waiting to be
    /// sent, or was refused, for it.
    private static func untitledRecord(
        _ id: TaskID, of series: TaskID, in tx: any LocalStoreTransaction
    ) throws -> TaskItem? {
        let title = try tx.fieldRegister(.task(id), field: TaskField.title.rawValue).map { json($0.value) }
        guard title == nil || title == .null || title == .string(""),
            let record = try WriteSafety.current(id, in: tx), !record.isDeleted,
            let date = record.serverFacts.occurrenceDate ?? record.due?.date,
            id == .occurrenceRecord(of: series, on: date),
            try !tx.pendingOps(.entity(.task(id)), limit: nil).contains(where: { $0.field == TaskField.title.rawValue })
        else { return nil }
        return record
    }

    /// The confirmed text of a field of the series, or `nil` when it has none that can be
    /// sealed for another task.
    private static func text(
        _ field: TaskField, of series: TaskID, in tx: any LocalStoreTransaction
    ) throws -> String? {
        guard let register = try tx.fieldRegister(.task(series), field: field.rawValue),
            case let .string(text) = json(register.value), !text.isEmpty, !EncryptedValue.isEncrypted(text),
            SyncValueSize.fits(text), sealedBytes(of: text) <= SyncValueSize.maximumBytes
        else { return nil }
        return text
    }

    /// The most bytes `text` takes as a sealed value: `enc:v1:` and base64 of the nonce, the
    /// text and the tag (28 bytes more than the text), in quotes.
    private static func sealedBytes(of text: String) -> Int {
        2 + 7 + (text.utf8.count + 28 + 2) / 3 * 4
    }

    private static func winners(of id: TaskID, in tx: any LocalStoreTransaction) throws -> [String: FieldRegister] {
        let entity = EntityRef.task(id)
        return RowMaterializer.winners(
            registers: try tx.fieldRegisters(of: entity), pending: try tx.pendingOps(.entity(entity), limit: nil))
    }

    /// A raw value as JSON. One that does not decode is no text and no empty value.
    private static func json(_ data: Data) -> JSONValue {
        (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .array([])
    }
}

extension LiveRepository {
    /// Gives the occurrence records the server wrote for an encrypted account their text
    /// (``SyncEngine``'s `afterPull` hook, ``EncryptedOccurrences/fill(in:except:now:)``). Only
    /// in an account's own session: any other transport would send the text unsealed.
    func fillOccurrencesAfterPull() async {
        guard occurrences is SessionOccurrences else { return }
        let known = filledOccurrences
        let now = clock.now()
        guard
            let filled = try? await store.write({ tx in
                try EncryptedOccurrences.fill(in: tx, except: known, now: now)
            }), !filled.isEmpty
        else { return }
        filledOccurrences.formUnion(filled)
        if !Task.isCancelled { await syncEngine.trigger(.localChange) }
    }
}
