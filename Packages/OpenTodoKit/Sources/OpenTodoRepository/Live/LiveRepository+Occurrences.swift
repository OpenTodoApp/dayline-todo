import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

/// Sends an occurrence action to the server (issue #221), and reads a series' dates for its
/// repair (issue #223): ``OpenTodoClient``.
protocol OccurrenceTransport: Sendable {
    /// - Throws: `AppError`, `OpenTodoRefusal`, `CancellationError`.
    func actOnOccurrence(
        _ kind: OccurrenceAction.Kind, taskID: TaskID, date: CalendarDay, completedAt: Date
    ) async throws -> OccurrenceAnswer
    func actOnWatchOccurrence(_ action: OccurrenceAction) async throws -> OccurrenceAnswer

    /// `GET /api/v1/tasks/{id}/occurrences`.
    /// - Throws: `AppError`, `OpenTodoRefusal`, `CancellationError`.
    func seriesOccurrences(of taskID: TaskID, from: CalendarDay, to: CalendarDay) async throws -> SeriesOccurrences
}

extension OpenTodoClient: OccurrenceTransport {}

/// One occurrence action or its undo, for ``LiveRepository/undo(_:)``.
struct OccurrenceStep: Sendable {
    enum Kind: Sendable {
        /// Sent and answered. Undo writes ``OccurrenceUndo``. While it is being sent, the
        /// action is in ``LiveRepository/runningCommands`` and not here.
        case action(OccurrenceAction, OccurrenceUndo)
        /// The undo of `action`. Undoing it sends the action again (redo).
        case undo(OccurrenceAction)
    }

    var kind: Kind
    var isUndone = false
    /// What was in reach before the action was sent. Its undo and redo keep it
    /// (``UndoProtection``).
    var scope = UndoScope()
}

/// What an occurrence action changed, read from the registers before it was sent, so
/// that its undo can write every value back (docs/server-contract.md, "Repeating tasks",
/// "Undo of a complete or skip").
struct OccurrenceUndo: Sendable {
    var seriesID: TaskID
    /// The series' fields the server's plan writes, before the action (`nil`: no value).
    var series: [String: Data?]
    /// The server's answer: the record, or the series.
    var answer: OccurrenceAnswer
    /// The record's fields before the action, when it existed then; `nil` when the
    /// action created it (or wrote none).
    var recordBefore: [String: Data?]?
    /// Where the user approved the action for; `nil` when nobody was asked.
    var destination: SharedOccurrenceDestination?

    /// The answer is a record of the series, not the series.
    var recordID: TaskID? { answer.id == seriesID ? nil : answer.id }
}

/// An occurrence of a task that a completion or skip is being performed for
/// (``LiveRepository/takeOccurrence(of:)``, C-3).
struct CompletingOccurrence: Hashable, Sendable {
    var taskID: TaskID
    var date: CalendarDay
}

/// An occurrence action whose request failed without an answer (issue #223). Retry first
/// pulls and compares with the series as it was before that request
/// (``LiveRepository/settled(_:)``). It sends the same action, for the same date, only when
/// the request never arrived.
struct OccurrenceAttempt: Sendable, Codable {
    var action: OccurrenceAction
    var before: OccurrenceSnapshot
}

/// A series and its records as stored before an occurrence action was sent.
struct OccurrenceSnapshot: Sendable, Codable {
    /// The series' fields the server's plan writes (`nil`: no value).
    var series: [String: Data?]
    /// The fields of each record of the series.
    var records: [TaskID: [String: Data?]]
    /// The series' winning `due` register, with its clock and device.
    var seriesDue: FieldRegister?
    var seriesCompletion: FieldRegister?
    var generation: String?
}

/// Completing and skipping occurrences of a repeating series (issue #221; rules and
/// sources: docs/server-contract.md, "Repeating tasks: complete, skip, reopen and
/// reschedule (D9)").
///
/// - **Send.** The server plans the next date with the full rule grammar, which this
///   client does not have, so the action is a REST request
///   (``OpenTodoClient/actOnOccurrence(_:taskID:date:completedAt:)``) that names the
///   occurrence. The series' unsent changes are sent first; the action is refused while
///   any remain. Nothing is written locally: a sync run pulls what the server wrote.
/// - **A series on a recorded date** (issue #223) is repaired first
///   (``repairSeries(_:beforeAction:)``), and its repair sent, so that the action names
///   the free date the series moved to instead of the recorded one, which the server
///   would refuse (`not_an_occurrence`). A retry after a lost answer is not repaired: it
///   names the same date as the first attempt.
/// - **A lost answer** (issues #223 and #10). A repeat of an applied action is refused with
///   `not_an_occurrence`, or with `not_recurring` when it ended the series. After a pull the
///   client looks for what the first request wrote (``appliedEarlier(_:before:)``): the
///   record with the action's completion time, the series' own completion at that time, or
///   for a plain series' skip (which writes no record) the series' due moved on by a REST
///   write (device `server:…`) newer than the due it had, with no record on that date. Then
///   the action counts as done. Retry after a failure without an answer looks before it
///   sends (``settled(_:)``): an action that was applied is not sent again, nor one whose
///   series changed in another way since.
/// - **Undo** writes ordinary sync ops in one batch, as the web app's undo of a
///   completion does (web/src/lib/undoActions.ts v1.15.0, `completeUndoable`): the
///   series' dates (and completion, when the action ended it) back, the record the action
///   created trashed and marked undone (`deleted_at`, `completed_at: null`,
///   `skipped: true`), a record that existed before back to its values. It waits until the
///   action's ops were pulled, so that its own ops are newer. Redo sends the action again.
/// - **Encrypted accounts** (issue #81) act only through their open session
///   (``SessionOccurrences``) and only on series that ``EncryptedOccurrences`` allows. The
///   request has no content; the text of the record follows as a sealed change after the pull.
///   In a shared project every action and every undo is asked about first
///   (LiveRepository+SharedOccurrences.swift).
extension LiveRepository {
    /// The series fields an action may write: the dates moved to the next occurrence,
    /// `completed_at` and `completed_by` when it ends the series, `assignee_id` when a
    /// rotation passes it on (upstream internal/httpapi/occurrence_actions.go v1.15.0,
    /// `writeOccurrencePlan`; internal/sync/occurrences.go, `PlanActOn`).
    static let seriesFields = ["due", "deadline", "start", "completed_at", "completed_by", "assignee_id"]
    /// The record fields an action writes on a record that already exists.
    static let recordFields = ["completed_at", "completed_by", "skipped", "deleted_at"]

    /// Sends `action` to the server and pulls its result. See the extension's notes. A
    /// call with the ID of an action being sent waits for its result
    /// (``performOnce(_:start:)``). Like a completion, the action takes its occurrence
    /// (C-3): two windows cannot skip it twice, or skip and complete it at once.
    ///
    /// - Throws: ``CommandError/occurrenceMoved(_:)`` while another completion or skip of the
    ///   occurrence is being performed, and for a Retry whose series changed in another way
    ///   since its request got no answer;
    ///   ``CommandError/taskNotFound(_:)`` for an unknown or deleted series;
    ///   ``CommandError/unsupported(_:_:)`` with ``UnsupportedWrite/recurringCompletion``
    ///   for a task that is not an open series, or when no server is configured; the
    ///   sync run's ``AppError`` (``AppError/offline`` when there is none) while the
    ///   series has unsent changes; whatever the request throws.
    @discardableResult
    public func actOnOccurrence(_ action: OccurrenceAction) async throws -> CommandID {
        try await actOnOccurrence(action, redoing: nil)
    }

    /// - Parameters:
    ///   - scope: of the action that a redo sends again; `nil` for a new one.
    ///   - protection: of an action that is tried again (``actOnOccurrenceUnlessKeptAway(_:since:on:)``).
    func actOnOccurrence(
        _ action: OccurrenceAction, redoing scope: UndoScope?, retrying protection: UndoProtection? = nil
    ) async throws -> CommandID {
        try await performOnce(action.id) {
            let taken = try takeOccurrence(
                CompletingOccurrence(taskID: action.seriesID, date: action.date), for: action.id)
            return { repository in
                defer { if let taken { repository.completingOccurrences[taken] = nil } }
                return try await repository.actOnOccurrenceNow(action, redoing: scope, retrying: protection)
            }
        }
    }

    /// The run of ``actOnOccurrence(_:)`` and of a completion of a series
    /// (``perform(_:)``), whose ID is reserved: the step is recorded once the server
    /// answered.
    func actOnOccurrenceNow(
        _ action: OccurrenceAction, redoing earlier: UndoScope? = nil, retrying protection: UndoProtection? = nil
    ) async throws -> Bool {
        guard let occurrences else { throw CommandError.unsupported(action.seriesID, .recurringCompletion) }
        if let earlier {
            // Before a repair of the series is written or the user is asked.
            let protection = UndoProtection(series: action.seriesID, scope: earlier)
            try await store.read { try protection.check(beforeRequest: true, in: $0) }
        }
        // Read before the request: after a restore meanwhile the step counts as older.
        let scope =
            if let earlier { earlier } else {
                try await occurrenceScope(of: action.seriesID, retrying: protection)
            }
        do {
            let (sent, undo) = try await send(action, through: occurrences, scope: scope, checking: protection)
            occurrenceSteps[action.id] = OccurrenceStep(kind: .action(sent, undo), scope: scope)
        } catch let refusal as UndoProtection.Refusal where earlier == nil {
            // Retry is dropped only for what a restore keeps aside.
            if protection != nil,
                try await isKeptAway(tasks: [action.seriesID], projects: [], since: RestoreMark(scope.mark))
            {
                throw refusal
            }
            throw CommandError.taskNotFound(action.seriesID)
        }
        return true
    }

    private func occurrenceScope(
        of series: TaskID, retrying protection: UndoProtection? = nil
    ) async throws -> UndoScope {
        try await store.read { tx in
            // Together: a restore applied after this shows in the scope.
            try protection?.check(in: tx)
            return try UndoScope(items: [.task(series)], places: [], in: tx)
        }
    }

    /// The occurrence action that a `complete` of an open series stands for, or `nil` for
    /// every other command (``perform(_:)`` sends those as field writes).
    ///
    /// A completion that names an occurrence (``Command/occurrence``) the task as stored no
    /// longer stands on is dropped (C-3): that occurrence was completed, skipped or moved
    /// on since, here or on another device, or the series ended. Sending it for the stored
    /// series would complete the next occurrence, which the user never saw.
    ///
    /// - Throws: ``CommandError/occurrenceMoved(_:)`` for such a completion;
    ///   ``CommandError/unsupported(_:_:)`` with
    ///   ``UnsupportedWrite/recurringCompletion`` for a series without a due date, and for
    ///   a completion made more than a minute ago (a late delivery from the Watch) when
    ///   the series' due date has changed since: it would complete another occurrence.
    func occurrenceAction(for command: Command, expected: CompletionRevision? = nil) async throws -> OccurrenceAction? {
        guard case let .complete(id, taskID, completedAt, _) = command else { return nil }
        // Retry of a completion that got no answer: the same occurrence, whatever was
        // pulled since (issue #223).
        if let attempt = occurrenceAttempts[id] { return attempt.action }
        let now = clock.now()
        return try await store.write { tx -> OccurrenceAction? in
            let current = try WriteSafety.current(taskID, in: tx)
            if command.missesOccurrence(of: current) { throw CommandError.occurrenceMoved(taskID) }
            guard let series = current, series.isRecurring, !series.isCompleted, !series.isDeleted else {
                return nil
            }
            if let expected, try Self.completionRevision(of: taskID, in: tx) != expected {
                throw CompletionSuperseded()
            }
            // A viewer completes nothing in a shared project (issue #159).
            if Team(me: nil, memberships: try TeamDirectory.read(tx)).isReadOnly(series) {
                throw CommandError.unsupported(taskID, .readOnlyProject)
            }
            guard let date = series.currentOccurrence else {
                throw CommandError.unsupported(taskID, .recurringCompletion)
            }
            if now.timeIntervalSince(completedAt) > 60 {
                let entity = EntityRef.task(taskID)
                let winners = RowMaterializer.winners(
                    registers: try tx.fieldRegisters(of: entity),
                    pending: try tx.pendingOps(.entity(entity), limit: nil))
                if let due = winners[TaskField.due.rawValue], due.ts > JSONCoding.milliseconds(completedAt) {
                    throw CommandError.unsupported(taskID, .recurringCompletion)
                }
            }
            return OccurrenceAction(id: id, kind: .complete, seriesID: taskID, date: date, at: completedAt)
        }
    }

    /// Takes the occurrence that `command` completes, when it names one
    /// (``Command/occurrence``), for as long as ``perform(_:)`` performs it; the run gives
    /// it back. Taken before the first suspension, so that of two completions of one
    /// occurrence that come in at once (two windows, a row and the detail) the second finds
    /// it taken and is dropped (C-3): until the first one's result is pulled, the series as
    /// stored still stands on that occurrence, and the second would be sent as well.
    /// - Returns: The occurrence to give back, or `nil` when nothing was taken: `command`
    ///   names no occurrence, or it is a repeat of the command that holds it, which waits
    ///   for that command's result (``performOnce(_:start:)``) and takes nothing.
    /// - Throws: ``CommandError/occurrenceMoved(_:)`` while another completion or skip of the
    ///   occurrence is being performed.
    func takeOccurrence(of command: Command) throws(CommandError) -> CompletingOccurrence? {
        guard let date = command.occurrence else { return nil }
        return try takeOccurrence(CompletingOccurrence(taskID: command.taskID, date: date), for: command.id)
    }

    private func takeOccurrence(_ occurrence: CompletingOccurrence, for id: CommandID) throws(CommandError)
        -> CompletingOccurrence?
    {
        if let holder = completingOccurrences[occurrence] {
            guard holder == id else { throw .occurrenceMoved(occurrence.taskID) }
            return nil
        }
        completingOccurrences[occurrence] = id
        return occurrence
    }

    /// Undoes an occurrence action, or redoes one (the undo of its undo).
    func undoOccurrenceStep(_ id: CommandID) async throws -> CommandID {
        guard let step = occurrenceSteps[id] else { throw CommandError.unknownCommand(id) }
        guard !step.isUndone else { throw CommandError.alreadyUndone(id) }
        switch step.kind {
        case let .action(action, undo):
            occurrenceSteps[id]?.isUndone = true
            do {
                let undoID = try await writeUndo(undo, of: id, scope: step.scope)
                occurrenceSteps[undoID] = OccurrenceStep(kind: .undo(action), scope: step.scope)
                await syncEngine.trigger(.localChange)
                return undoID
            } catch {
                // Taken back elsewhere stays undone: asking again would find the same.
                if (error as? CommandError) != .alreadyUndone(id) { occurrenceSteps[id]?.isUndone = false }
                throw error
            }
        case let .undo(action):
            occurrenceSteps[id]?.isUndone = true
            do {
                // A redo that got no answer before is the same request, so it is looked up first
                // (``settled(_:)``) instead of being sent again under a new ID.
                let unanswered = occurrenceAttempts.values.first { $0.action == action.withID($0.action.id) }
                return try await actOnOccurrence(
                    unanswered?.action ?? action.withID(.generate()), redoing: step.scope)
            } catch {
                occurrenceSteps[id]?.isUndone = false
                throw error
            }
        }
    }

    // MARK: - Watch occurrence receipts

    func watchOccurrenceAttempt(_ id: CommandID) async throws -> OccurrenceAttempt? {
        try await store.write { tx in
            try tx.syncMetadata(Self.watchOccurrenceKey(id)).map {
                try JSONDecoder().decode(OccurrenceAttempt.self, from: $0)
            }
        }
    }

    private static func watchOccurrenceKey(_ id: CommandID) -> String { "watch_occurrence." + id.rawValue }

    func finalizeWatchReceipt(_ id: CommandID, outcome: CommandOutcome) async throws {
        try await store.write { tx in
            try tx.saveWatchCommandReceipt(id, outcome: outcome)
            try tx.setSyncMetadata(nil, for: Self.watchOccurrenceKey(id))
        }
    }

    /// Persist the exact REST operation before sending it. A retry first pulls and looks
    /// for the original completion, and never resolves a different occurrence date.
    ///
    /// - Parameters:
    ///   - shown: the row on the Watch (``performFromWatch(_:for:)``).
    ///   - namesOccurrence: the Watch said which date it showed. A series standing on a
    ///     recorded date then is not completed for the free date its repair moves it to: the date
    ///     shown is done already, and the user never saw the other (issue #10).
    /// - Throws: ``UndoProtection/Refusal`` when the row showed another task.
    func performWatchOccurrence(
        _ requested: OccurrenceAction, for shown: ShownTask, retrying saved: OccurrenceAttempt? = nil,
        namesOccurrence: Bool = false
    ) async throws {
        guard let occurrences else { throw CommandError.unsupported(requested.seriesID, .recurringCompletion) }
        let protection = UndoProtection(series: requested.seriesID, for: shown)
        let scope = try await occurrenceScope(of: requested.seriesID, retrying: protection)
        let attempt: OccurrenceAttempt
        if let saved {
            attempt = saved
            guard case .completed = try await syncEngine.syncForOccurrence() else {
                throw syncEngine.currentActivity.lastError ?? AppError.offline
            }
        } else {
            let action = try await prepare(requested)
            guard !namesOccurrence || action.date == requested.date else {
                throw CommandError.occurrenceMoved(action.seriesID)
            }
            attempt = OccurrenceAttempt(action: action, before: try await snapshot(of: action.seriesID))
            try await store.write { tx in
                let key = Self.watchOccurrenceKey(action.id)
                guard try tx.syncMetadata(key) == nil, try !tx.hasWatchCommandReceipt(action.id) else {
                    throw AppError.offline
                }
                try tx.setSyncMetadata(JSONEncoder().encode(attempt), for: key)
            }
        }
        let action = attempt.action
        let before = attempt.before
        let answer: OccurrenceAnswer
        if saved != nil, let reconciled = try await watchCompletionEvidence(attempt) {
            answer = reconciled
        } else {
            if saved != nil {
                let current = try await snapshot(of: action.seriesID)
                guard current.generation == before.generation, current.seriesDue == before.seriesDue,
                    current.seriesCompletion == before.seriesCompletion, current.records == before.records,
                    try await checkSeries(action.seriesID)
                else { throw WatchCommandRefusal(reason: "occurrence_unverified") }
            }
            try await syncEngine.requireCheckedConnection()
            // The request goes past the outbox, so nothing else holds it back.
            try await store.read { tx in
                try protection.check(in: tx)
                do {
                    try UndoProtection(series: action.seriesID, scope: scope).check(beforeRequest: true, in: tx)
                } catch is UndoProtection.Refusal {
                    // Whose project it is, is still open after a restore. The Watch asks again.
                    throw AppError.offline
                }
            }
            do {
                answer = try await occurrences.actOnWatchOccurrence(action)
            } catch let refusal as OpenTodoRefusal {
                guard case .completed = try await syncEngine.syncForOccurrence() else {
                    throw syncEngine.currentActivity.lastError ?? AppError.offline
                }
                guard let reconciled = try await watchCompletionEvidence(attempt) else {
                    switch refusal.code {
                    case .notFound: throw WatchCommandRefusal(reason: "not_found")
                    case .notAnOccurrence, .notRecurring, .forbidden, .invalidInput:
                        throw WatchCommandRefusal(reason: "occurrence_unverified")
                    default: throw refusal
                    }
                }
                answer = reconciled
            }
        }
        try await finalizeWatchReceipt(action.id, outcome: .confirmed)
        await syncEngine.sync()
        let undo = OccurrenceUndo(
            seriesID: action.seriesID, series: before.series, answer: answer,
            recordBefore: answer.id == action.seriesID ? nil : before.records[answer.id])
        occurrenceSteps[action.id] = OccurrenceStep(kind: .action(action, undo), scope: scope)
    }

    private func watchCompletionEvidence(_ attempt: OccurrenceAttempt) async throws -> OccurrenceAnswer? {
        let action = attempt.action
        if let record = try await ownRecord(action, before: attempt.before) {
            let confirmed = try await store.write { tx in
                let completion = try tx.fieldRegister(.task(record), field: "completed_at")
                let row = try tx.task(record)
                return completion?.device.hasPrefix("server:") == true && row?.serverFacts.isSkipped == false
            }
            if confirmed { return OccurrenceAnswer(id: record, fields: [:]) }
        }
        guard try await seriesEnded(action, before: attempt.before) else { return nil }
        return OccurrenceAnswer(id: action.seriesID, fields: [:])
    }

    // MARK: - Sending

    /// Sends `requested` (after a repair of its series, the action for the date the series
    /// moved to) and returns the action sent with what its undo needs. A Retry after a
    /// request without an answer looks first whether that request was applied
    /// (``settled(_:)``).
    ///
    /// - Throws: ``UndoProtection/Refusal`` when a restore took the series out of reach while the
    ///   request was prepared.
    private func send(
        _ requested: OccurrenceAction, through occurrences: any OccurrenceTransport, scope: UndoScope,
        checking earlier: UndoProtection?
    ) async throws -> (OccurrenceAction, OccurrenceUndo) {
        if let attempt = occurrenceAttempts[requested.id], let applied = try await settled(attempt) {
            return try await finish(attempt.action, answer: applied, before: attempt.before)
        }
        let action = try await prepare(requested, mayAsk: disclosureGate?.sessionID != nil)
        #if canImport(CryptoKit)
        if let applied = try await approvedEarlier(action) { return applied }
        let approval = try await confirmSharedOccurrence(action, through: occurrences)
        sharedOccurrences[action.id] = approval
        #endif
        let before = try await snapshot(of: action.seriesID)
        let answer: OccurrenceAnswer
        try await syncEngine.requireCheckedConnection()
        // The request goes past the outbox, so nothing else holds it back.
        let protection = UndoProtection(series: action.seriesID, scope: scope)
        try await store.read {
            try protection.check(beforeRequest: true, in: $0)
            // The project can also have come back while the request was prepared.
            try earlier?.check(in: $0)
        }
        do {
            #if canImport(CryptoKit)
            if let approval {
                answer = try await sendShared(approval, through: occurrences)
            } else {
                answer = try await occurrences.actOnOccurrence(
                    action.kind, taskID: action.seriesID, date: action.date, completedAt: action.at)
            }
            #else
            answer = try await occurrences.actOnOccurrence(
                action.kind, taskID: action.seriesID, date: action.date, completedAt: action.at)
            #endif
        } catch let error as OccurrenceNotSent {
            // Nothing left this device, so a Retry has nothing new to look for and asks again.
            if occurrenceAttempts[action.id] == nil { sharedOccurrences[action.id] = nil }
            throw error.reason
        } catch let refusal as OpenTodoRefusal {
            guard refusal.code == .notAnOccurrence || refusal.code == .notRecurring else {
                occurrenceAttempts[action.id] = nil
                sharedOccurrences[action.id] = nil
                // Pull what the server holds, so the lists show it.
                await syncEngine.sync()
                throw refusal
            }
            return try await finishRefused(action, before: before, refusal: refusal)
        } catch {
            // No answer: the request may have been applied. Retry compares with this.
            occurrenceAttempts[action.id] = OccurrenceAttempt(action: action, before: before)
            throw error
        }
        // Pull the result. Offline now, the next sync run pulls it; undo waits for it.
        await syncEngine.sync()
        return try await finish(action, answer: answer, before: before)
    }

    /// The series does not stand on the action's date (`not_an_occurrence`), or has ended
    /// (`not_recurring`). An earlier request whose answer was lost may be the reason: the
    /// client's own repeat of this action, or one the user gave up before tapping again. Only
    /// a complete pull can tell. Until there is one, the action counts as unanswered and
    /// Retry looks again.
    ///
    /// - Throws: `refusal` when nothing shows such a request; the sync run's ``AppError``
    ///   while not everything was pulled.
    private func finishRefused(
        _ action: OccurrenceAction, before: OccurrenceSnapshot, refusal: OpenTodoRefusal
    ) async throws -> (OccurrenceAction, OccurrenceUndo) {
        let own = OccurrenceAttempt(action: action, before: before)
        occurrenceAttempts[action.id] = own
        guard case .completed = try await syncEngine.syncForOccurrence() else {
            throw syncEngine.currentActivity.lastError ?? AppError.offline
        }
        for attempt in [own] + unanswered(like: action) {
            guard let applied = try await appliedEarlier(attempt.action, before: attempt.before) else { continue }
            return try await finish(action, answer: applied, before: attempt.before, sentAs: attempt.action.id)
        }
        occurrenceAttempts[action.id] = nil
        sharedOccurrences[action.id] = nil
        throw refusal
    }

    /// Other requests for the same action on the same occurrence that got no answer: the user
    /// gave them up and tapped again.
    private func unanswered(like action: OccurrenceAction) -> [OccurrenceAttempt] {
        occurrenceAttempts.values.filter {
            $0.action.id != action.id && $0.action.kind == action.kind && $0.action.seriesID == action.seriesID
                && $0.action.date == action.date
        }
    }

    #if canImport(CryptoKit)
    /// `action` as done when an approved request for the same occurrence was applied although
    /// its answer was lost. Looked up before the user is asked about the new tap: the occurrence
    /// is done, so there is nothing left to approve.
    private func approvedEarlier(_ action: OccurrenceAction) async throws -> (OccurrenceAction, OccurrenceUndo)? {
        let earlier = unanswered(like: action).filter { sharedOccurrences[$0.action.id] != nil }
        guard !earlier.isEmpty else { return nil }
        guard case .completed = try await syncEngine.syncForOccurrence() else {
            throw syncEngine.currentActivity.lastError ?? AppError.offline
        }
        for attempt in earlier {
            guard let applied = try await appliedEarlier(attempt.action, before: attempt.before) else { continue }
            return try await finish(action, answer: applied, before: attempt.before, sentAs: attempt.action.id)
        }
        return nil
    }
    #endif

    /// Records that the server stored `action`, and returns it with what its undo needs.
    ///
    /// - Parameter sent: the action whose request the server applied, when it is an earlier one.
    private func finish(
        _ action: OccurrenceAction, answer: OccurrenceAnswer, before: OccurrenceSnapshot, sentAs sent: CommandID? = nil
    ) async throws -> (OccurrenceAction, OccurrenceUndo) {
        occurrenceAttempts[action.id] = nil
        let sent = sent ?? action.id
        // The series itself answered: there is no record that could need its text.
        if answer.id == action.seriesID { sharedOccurrences[sent]?.fillsRecord = false }
        let now = clock.now()
        _ = try await store.write { tx in
            // Issue #75: the action has no op of its own; the server stored it.
            try tx.applyLocalChange(LocalChange(commandID: action.id, now: now))
        }
        let recordBefore = before.records[answer.id] ?? nil
        let undo = OccurrenceUndo(
            seriesID: action.seriesID, series: before.series, answer: answer,
            recordBefore: answer.id == action.seriesID ? nil : recordBefore,
            destination: sharedOccurrences[sent]?.destination)
        return (action, undo)
    }

    /// What became of a request that got no answer, looked up before Retry sends it again
    /// (issue #10): pulls everything the server has and compares it with the series as it
    /// was before the request.
    ///
    /// - Returns: What the request wrote, as the answer it would have had. `nil` when the
    ///   series still has the due date and the completion of then, down to their clocks:
    ///   every action writes one of the two, so the request never arrived and may be sent.
    /// - Throws: ``CommandError/occurrenceMoved(_:)`` when the series changed in another way,
    ///   also when it is back on the action's date, for example after an undo on another
    ///   device: the server would then apply the action a second time. The attempt is kept,
    ///   so the same action is never sent again. The sync run's ``AppError`` while not
    ///   everything was pulled.
    private func settled(_ attempt: OccurrenceAttempt) async throws -> OccurrenceAnswer? {
        guard case .completed = try await syncEngine.syncForOccurrence() else {
            throw syncEngine.currentActivity.lastError ?? AppError.offline
        }
        if let applied = try await appliedEarlier(attempt.action, before: attempt.before) { return applied }
        let current = try await snapshot(of: attempt.action.seriesID)
        guard current.seriesDue == attempt.before.seriesDue,
            current.seriesCompletion == attempt.before.seriesCompletion
        else { throw CommandError.occurrenceMoved(attempt.action.seriesID) }
        return nil
    }

    /// `action` once its series can be acted on: the series as stored, and its unsent
    /// changes sent first (the server plans from its own copy, and a change sent after the
    /// action would be older than the server's ops and lose to them).
    ///
    /// A new action on a series that stands on a recorded date repairs the series first
    /// and sends the repair (issue #223), then names the date the series moved to. The
    /// repair waits for the series' unsent changes, and a pull can bring a record that
    /// needs one, so it is tried again after each sync run (at most three runs). A retry
    /// after a request without an answer names the first attempt's date, unrepaired.
    ///
    /// - Parameter mayAsk: the user can be asked about a series in a shared project of an
    ///   encrypted account. Without that it is refused.
    /// - Throws: the sync run's ``AppError`` (``AppError/offline`` when there is none)
    ///   while the series still has unsent changes; the ``AppError`` of the read of the
    ///   series' dates.
    private func prepare(_ action: OccurrenceAction, mayAsk: Bool = false) async throws -> OccurrenceAction {
        try await syncEngine.checkConnectionForOccurrence()
        let seriesID = action.seriesID
        if let attempt = occurrenceAttempts[action.id] {
            if !(try await checkSeries(seriesID, mayAsk: mayAsk)) {
                try await syncEngine.syncForOccurrence()
                guard try await checkSeries(seriesID, mayAsk: mayAsk) else {
                    throw syncEngine.currentActivity.lastError ?? AppError.offline
                }
            }
            return attempt.action
        }
        seriesRepairs.moved[seriesID] = nil
        var runs = 0
        while true {
            try await repairSeries(seriesID, beforeAction: true)
            if try await checkSeries(seriesID, mayAsk: mayAsk) { break }
            guard runs < 3 else { throw syncEngine.currentActivity.lastError ?? AppError.offline }
            runs += 1
            if case .completed = try await syncEngine.syncForOccurrence() { continue }
            // A run that stopped may still have sent the series' changes.
            guard try await checkSeries(seriesID, mayAsk: mayAsk) else {
                throw syncEngine.currentActivity.lastError ?? AppError.offline
            }
        }
        var action = action
        if let repair = seriesRepairs.moved[seriesID], repair.from == action.date { action.date = repair.to }
        return action
    }

    /// `true` when the series can be acted on now: it has no change waiting to be sent and, in
    /// an encrypted account, it is known where it belongs.
    /// - Parameter mayAsk: see ``prepare(_:mayAsk:)``.
    /// - Throws: ``CommandError`` when it is not an open series, or one an encrypted account
    ///   cannot act on.
    private func checkSeries(_ seriesID: TaskID, mayAsk: Bool = false) async throws -> Bool {
        try await store.write { tx in
            guard let series = try WriteSafety.current(seriesID, in: tx), !series.isDeleted else {
                throw CommandError.taskNotFound(seriesID)
            }
            guard series.isRecurring, !series.isCompleted else {
                throw CommandError.unsupported(seriesID, .recurringCompletion)
            }
            switch try EncryptedOccurrences.eligibility(of: seriesID, in: tx) {
            case .allowed: break
            case .shared: guard mayAsk else { throw CommandError.unsupported(seriesID, .recurringCompletion) }
            case .unproven: return false
            case .refused: throw CommandError.unsupported(seriesID, .recurringCompletion)
            }
            return try tx.pendingOps(.entity(.task(seriesID)), limit: nil).allSatisfy(\.status.isRejected)
        }
    }

    /// The series' and its records' fields as stored now.
    private func snapshot(of seriesID: TaskID) async throws -> OccurrenceSnapshot {
        try await store.write { tx in
            let series = try Self.values(of: seriesID, fields: Self.seriesFields, in: tx)
            var records: [TaskID: [String: Data?]] = [:]
            for id in try Self.recordIDs(of: seriesID, in: tx) {
                records[id] = try Self.values(of: id, fields: Self.recordFields + ["due", "occurrence_date"], in: tx)
            }
            return OccurrenceSnapshot(
                series: series, records: records, seriesDue: try Self.register(of: seriesID, field: "due", in: tx),
                seriesCompletion: try Self.register(of: seriesID, field: "completed_at", in: tx),
                generation: try tx.syncCheckpoint().generation)
        }
    }

    /// After a complete pull: what an earlier request of `action` wrote, as the answer it
    /// would have had, or `nil` when the store shows nothing of it. See the extension's
    /// notes, "A lost answer".
    private func appliedEarlier(_ action: OccurrenceAction, before: OccurrenceSnapshot) async throws
        -> OccurrenceAnswer?
    {
        if let record = try await ownRecord(action, before: before) {
            return OccurrenceAnswer(id: record, fields: [:])
        }
        let applied =
            switch action.kind {
            case .complete: try await seriesEnded(action, before: before)
            case .skip: try await seriesSkipped(action, before: before)
            }
        return applied ? OccurrenceAnswer(id: action.seriesID, fields: [:]) : nil
    }

    /// `true` when the store shows that the completion ended the series: "at the end
    /// condition the series completes instead and no record is written". The series is still
    /// on the action's date, and a REST write (device `server:…`) gave it the action's
    /// completion time, which it did not have before.
    private func seriesEnded(_ action: OccurrenceAction, before: OccurrenceSnapshot) async throws -> Bool {
        let at = JSONValue.number(Double(JSONCoding.milliseconds(action.at)))
        return try await store.write { tx in
            guard let series = try WriteSafety.current(action.seriesID, in: tx), series.due?.date == action.date,
                let completed = try tx.fieldRegister(.task(action.seriesID), field: "completed_at")
            else { return false }
            return completed.device.hasPrefix("server:") && Self.json(completed.value) == at
                && Self.json(before.seriesCompletion?.value) != at
        }
    }

    /// The live record of the action's date that holds the action's completion time and did
    /// not hold it before, if the pull brought one: a completion, or a habit's skip
    /// (upstream internal/sync/occurrences.go v1.15.0, `actionFields`: both write the
    /// request's `completed_at`).
    private func ownRecord(_ action: OccurrenceAction, before: OccurrenceSnapshot) async throws -> TaskID? {
        let at = JSONValue.number(Double(JSONCoding.milliseconds(action.at)))
        return try await store.write { tx in
            for id in try Self.liveRecords(of: action.seriesID, on: action.date, in: tx) {
                let values = try Self.values(of: id, fields: ["completed_at"], in: tx)
                guard Self.json(values["completed_at"] ?? nil) == at else { continue }
                if let earlier = before.records[id], Self.json(earlier["completed_at"] ?? nil) == at { continue }
                return id
            }
            return nil
        }
    }

    /// `true` when the store shows a plain series' skip of the action's date, which writes
    /// no record (upstream `PlanActOn`, "A plain series' skip of its current occurrence
    /// writes no record"): the series stood on that date before, its due now stands
    /// later and was written by the server for a REST request (device `server:…`,
    /// docs/server-contract.md, "What comes back through sync") after the due it had, and
    /// no live record of the series is on that date.
    ///
    /// A rule that repeats after completion is skipped "as if completed today", the server's
    /// today. An occurrence skipped ahead of its date can therefore move the series to an
    /// earlier date, so any other date the server wrote counts.
    private func seriesSkipped(_ action: OccurrenceAction, before: OccurrenceSnapshot) async throws -> Bool {
        guard let earlier = before.seriesDue, Self.dueDate(earlier.value) == action.date else { return false }
        return try await store.write { tx in
            guard let series = try WriteSafety.current(action.seriesID, in: tx), series.isRecurring,
                !series.isCompleted, !series.isDeleted,
                let due = try Self.register(of: action.seriesID, field: "due", in: tx),
                due.device.hasPrefix("server:"), due.wins(over: earlier), let date = Self.dueDate(due.value),
                date > action.date
                    || (date < action.date && series.serverFacts.recurrence.map(Self.repeatsAfterCompletion) == true)
            else { return false }
            return try Self.liveRecords(of: action.seriesID, on: action.date, in: tx).isEmpty
        }
    }

    // MARK: - Undo

    private func writeUndo(_ undo: OccurrenceUndo, of id: CommandID, scope: UndoScope) async throws -> CommandID {
        let protection = UndoProtection(series: undo.seriesID, record: undo.recordID, scope: scope)
        // Without the series there is nothing a sync could still bring.
        try await store.read { try protection.check(in: $0) }
        if !(try await isPulled(undo)) {
            let outcome = try await syncEngine.syncForOccurrence()
            if !(try await isPulled(undo)) {
                guard outcome == .completed else { throw syncEngine.currentActivity.lastError ?? AppError.offline }
                try await checkChangedSince(undo, of: id)
            }
        }
        #if canImport(CryptoKit)
        if let undoID = try await undoSharedOccurrence(undo, protection: protection) {
            sharedOccurrences[id]?.fillsRecord = false
            return undoID
        }
        #endif
        let undoID = CommandID.generate()
        let now = clock.now()
        let calendar = calendar
        try await store.write { tx in
            try protection.check(in: tx)
            let ops = try EncryptedOccurrences.undoOps(
                Self.undoOps(undo, now: now, calendar: calendar, in: tx), of: undo.seriesID, in: tx)
            try Self.applyUndo(ops, as: undoID, now: now, in: tx)
        }
        return undoID
    }

    /// Queues the `ops` of an undo and changes the rows they write.
    static func applyUndo(
        _ ops: [LocalOp], as undoID: CommandID, now: Date, in tx: any LocalStoreTransaction
    ) throws {
        var rows: [TaskItem] = []
        for id in Set(ops.map(\.entity).filter { $0.kind == .task }.map { TaskID($0.id) }) {
            guard var row = try tx.task(id) else { continue }
            for op in ops where op.entity == .task(id) {
                try TaskField(rawValue: op.field)?.apply(op.value, to: &row)
                if op.field == TaskFactField.skipped.rawValue { row.serverFacts.isSkipped = true }
            }
            rows.append(row)
        }
        try tx.applyLocalChange(LocalChange(commandID: undoID, tasks: rows, ops: ops, now: now))
        try WriteSafety.refreshReminderRows(touchedBy: ops, except: nil, in: tx)
    }

    /// `true` when the store holds what the server answered: the answered task's
    /// `completed_at` and, for the series, its `due`.
    private func isPulled(_ undo: OccurrenceUndo) async throws -> Bool {
        guard !undo.answer.fields.isEmpty else { return true }
        let fields = undo.answer.id == undo.seriesID ? ["completed_at", "due"] : ["completed_at"]
        return try await store.write { tx in
            let values = try Self.values(of: undo.answer.id, fields: fields, in: tx)
            return fields.allSatisfy { Self.json(values[$0] ?? nil) == (undo.answer.fields[$0] ?? .null) }
        }
    }

    /// Everything was pulled, and the store does not hold what the server answered: another
    /// change replaced it since. That is no missing connection (issue #10).
    ///
    /// Returns when the undo is still right: the skipped series only moved on from the date it
    /// got. Its dates go back then, as with the undo of a completion, and the occurrences done
    /// meanwhile keep their records, so the server passes over their dates.
    ///
    /// - Throws: ``CommandError/alreadyUndone(_:)`` when the completion (or a habit's skip) was
    ///   taken back or replaced elsewhere: its record may hold newer work, so it is not trashed.
    ///   ``CommandError/occurrenceMoved(_:)`` when the series ended after the skip, or was moved
    ///   after this action ended it.
    private func checkChangedSince(_ undo: OccurrenceUndo, of id: CommandID) async throws {
        let answered = undo.answer.fields["completed_at"] ?? .null
        let current = try await store.write { tx in
            Self.json(try Self.values(of: undo.answer.id, fields: ["completed_at"], in: tx)["completed_at"] ?? nil)
        }
        if current != answered, answered != .null { throw CommandError.alreadyUndone(id) }
        guard current == answered, answered == .null else { throw CommandError.occurrenceMoved(undo.seriesID) }
    }

    /// The ops of an undo, in one batch.
    static func undoOps(
        _ undo: OccurrenceUndo, now: Date, calendar: Calendar, in tx: any LocalStoreTransaction
    ) throws -> [LocalOp] {
        var ops: [LocalOp] = []
        let series = EntityRef.task(undo.seriesID)
        let current = try values(of: undo.seriesID, fields: seriesFields, in: tx)
        for field in seriesFields {
            let old = undo.series[field] ?? nil
            guard json(old) != json(current[field] ?? nil) else { continue }
            ops.append(LocalOp(entity: series, field: field, value: old ?? JSONCoding.encode(String?.none)))
        }
        // The reminders follow the series' dates back, as with every due and deadline change.
        if var row = try tx.task(undo.seriesID) {
            for op in ops { try TaskField(rawValue: op.field)?.apply(op.value, to: &row) }
            if ops.contains(where: { $0.field == TaskField.due.rawValue }) {
                ops += try WriteSafety.reminderOps(forDueOf: undo.seriesID, due: row.due, calendar: calendar, in: tx)
            }
            if ops.contains(where: { $0.field == TaskField.deadline.rawValue }) {
                ops += try WriteSafety.reminderOps(
                    forDeadlineOf: undo.seriesID, deadline: row.deadline, calendar: calendar, in: tx)
            }
        }
        guard let recordID = undo.recordID else { return ops }
        let record = EntityRef.task(recordID)
        if let before = undo.recordBefore {
            let current = try values(of: recordID, fields: recordFields, in: tx)
            for field in recordFields {
                let old = before[field] ?? nil
                guard json(old) != json(current[field] ?? nil) else { continue }
                ops.append(LocalOp(entity: record, field: field, value: old ?? JSONCoding.encode(String?.none)))
            }
        } else {
            // web/src/lib/undoActions.ts v1.15.0: the created record is trashed and marked
            // undone, "so no live record makes that date an exception and the Trash leaves
            // it out".
            ops += [
                LocalOp(entity: record, field: "deleted_at", value: JSONCoding.encode(JSONCoding.milliseconds(now))),
                LocalOp(entity: record, field: "completed_at", value: JSONCoding.encode(Int64?.none)),
                LocalOp(entity: record, field: "completed_by", value: JSONCoding.encode(String?.none)),
                LocalOp(entity: record, field: "skipped", value: JSONCoding.encode(true)),
            ]
        }
        return ops
    }

    // MARK: - Registers

    /// The IDs of the tasks whose `series_id` is `seriesID`.
    private static func recordIDs(of seriesID: TaskID, in tx: any LocalStoreTransaction) throws -> [TaskID] {
        try tx.fieldRegisters(kind: .task, field: TaskFactField.seriesID.rawValue).compactMap { register in
            guard register.entity.id != seriesID.rawValue, json(register.value) == .string(seriesID.rawValue)
            else { return nil }
            return TaskID(register.entity.id)
        }
    }

    /// The live records of `seriesID` that stand for `date`.
    private static func liveRecords(of seriesID: TaskID, on date: CalendarDay, in tx: any LocalStoreTransaction)
        throws -> [TaskID]
    {
        try recordIDs(of: seriesID, in: tx).filter { id in
            guard let record = try WriteSafety.current(id, in: tx), !record.isDeleted else { return false }
            return (record.serverFacts.occurrenceDate ?? record.due?.date) == date
        }
    }

    /// The winning raw value of each of `fields` of a task (register or unconfirmed op);
    /// `nil` for a field with neither.
    private static func values(of id: TaskID, fields: [String], in tx: any LocalStoreTransaction) throws
        -> [String: Data?]
    {
        let winners = try winners(of: id, in: tx)
        var result: [String: Data?] = [:]
        for field in fields { result[field] = winners[field]?.value }
        return result
    }

    /// The winning register of one field of a task (register or unconfirmed op), with its
    /// clock and device.
    private static func register(of id: TaskID, field: String, in tx: any LocalStoreTransaction) throws
        -> FieldRegister?
    {
        try winners(of: id, in: tx)[field]
    }

    private static func winners(of id: TaskID, in tx: any LocalStoreTransaction) throws -> [String: FieldRegister] {
        let entity = EntityRef.task(id)
        return RowMaterializer.winners(
            registers: try tx.fieldRegisters(of: entity), pending: try tx.pendingOps(.entity(entity), limit: nil))
    }

    /// The calendar date of a raw `due` value (`{"date": "YYYY-MM-DD", …}`), the date the
    /// server's occurrences count in.
    private static func dueDate(_ data: Data) -> CalendarDay? {
        guard case let .object(due) = json(data), case let .string(date)? = due["date"] else { return nil }
        return CalendarDay(date)
    }

    /// A raw value as JSON; no value reads as `null`, the default of every field.
    private static func json(_ data: Data?) -> JSONValue {
        guard let data else { return .null }
        return (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null
    }
}
