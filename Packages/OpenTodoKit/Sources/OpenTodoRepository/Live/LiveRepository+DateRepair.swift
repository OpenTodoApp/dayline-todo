import Foundation
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

/// What the one-time repair of dates stored in another calendar did on an account
/// (finding A-1). It is kept in the account's store as the repair's marker, so the values
/// it replaced stay on record.
public struct StoredDateRepairReport: Hashable, Sendable, Codable {
    /// One stored value the repair looked at.
    public struct Value: Hashable, Sendable, Codable {
        public var taskID: TaskID
        /// `due`, `deadline` or `start` (``StoredDateRepair/Field``).
        public var field: String
        /// The value as it was stored: `2569-12-16`, `1405-02-31`.
        public var stored: String
        /// The date written in its place; `nil` for a value left as it is.
        public var written: CalendarDay?
    }

    /// When the repair ran.
    public var date: Date
    /// The values that were replaced, through the outbox, like an edit.
    public var repaired: [Value] = []
    /// The values left for the user: more than one date or none fits, or the task may not
    /// be repaired (completed, repeating, in a project the account may only view).
    public var left: [Value] = []
    /// Tasks whose stored row could not be read (a day the Gregorian calendar does not
    /// have) and was derived anew from its synced values, as a sync does.
    public var rederived: [TaskID] = []

    /// `true` when the repair wrote nothing.
    public var isEmpty: Bool { repaired.isEmpty && rederived.isEmpty }
}

/// Repairing the dates that builds before `Calendar.storage` (#82) stored in the user's own
/// calendar (finding A-1; docs/architecture.md, "Repairing dates stored in another
/// calendar"), once per account.
///
/// - **Once.** The repair runs in one transaction with its marker
///   (``storedDateRepairKey`` in the account's `sync_meta`, the run's
///   ``StoredDateRepairReport``), so it runs exactly once per account and a second run
///   writes nothing. It waits for the account's first completed sync, so a new device
///   sees the account's tasks before it decides there is nothing to repair.
/// - **Found** from the synced values and the unsent edits of `due`, `deadline` and
///   `start`: an open task whose year is outside ``StoredDateRepair/plausibleYears``.
/// - **Written** only where exactly one date fits (``StoredDateRepair/Finding/proposal``):
///   one ``Command`` per task through the outbox, as an edit (reminders move with the due
///   date), without an undo step, as nobody asked for it. Sectors, repeat ends, repeating
///   series and their occurrences, completed tasks and the tasks of a project the account
///   may only view are left (``StoredDateRepair/command(applying:to:id:)``).
/// - **Unreadable rows** ("1405-02-31", a day the Gregorian calendar does not have) are left
///   out of the lists but counted in the project counts. Their row is derived anew from
///   the synced values and unsent edits, as a sync does with a damaged row; the value that
///   is no day is then repaired like the others, or left out of the row and kept in the
///   field's register (and in the report). Lists and counts then agree.
extension LiveRepository {
    /// The marker of the repair in the account's `sync_meta`.
    static let storedDateRepairKey = "stored_date_repair_v1"

    /// The report of the repair on this account, `nil` while it has not run.
    public func storedDateRepairReport() async throws -> StoredDateRepairReport? {
        guard let data = try await store.read({ tx in try tx.syncMetadata(Self.storedDateRepairKey) }) else {
            return nil
        }
        return try JSONDecoder().decode(StoredDateRepairReport.self, from: data)
    }

    /// Runs the repair once the account has completed a sync, unless it ran on this account
    /// before. Returns the run's report, or `nil` when it ran before.
    ///
    /// - Throws: `CancellationError` when cancelled while waiting for the first sync; the
    ///   store's error when the repair could not be written (nothing is written then, and
    ///   the next call tries again).
    @discardableResult
    public func repairStoredDatesOnce() async throws -> StoredDateRepairReport? {
        if try await store.syncCheckpoint().lastSyncedAt == nil {
            for await state in syncEngine.activity() where !state.isSyncing {
                if try await store.syncCheckpoint().lastSyncedAt != nil { break }
            }
            try Task.checkCancellation()
        }
        let now = clock.now()
        let calendar = calendar
        let report = try await store.write { tx -> StoredDateRepairReport? in
            guard try tx.syncMetadata(Self.storedDateRepairKey) == nil,
                try tx.syncCheckpoint().lastSyncedAt != nil
            else { return nil }
            let report = try Self.repairStoredDates(now: now, calendar: calendar, in: tx)
            try tx.setSyncMetadata(JSONEncoder().encode(report), for: Self.storedDateRepairKey)
            return report
        }
        if report?.repaired.isEmpty == false { await syncEngine.trigger(.localChange) }
        return report
    }

    /// Repairs every task with an implausible stored date (see the extension's notes).
    static func repairStoredDates(
        now: Date, calendar: Calendar, in tx: any LocalStoreTransaction
    ) throws -> StoredDateRepairReport {
        var report = StoredDateRepairReport(date: now)
        for id in try tasksWithImplausibleDates(in: tx) {
            let task: TaskItem
            var unreadable: [StoredDateRepair.Finding: StoredDate] = [:]
            do {
                guard let stored = try tx.task(id) else { continue }
                task = stored
            } catch LocalStoreError.corruptValue {
                guard let derived = try derivedTask(id, in: tx) else { continue }
                task = derived.task
                for (field, value) in derived.undecoded {
                    guard let date = StoredDate(field, value),
                        let finding = StoredDateRepair.finding(
                            taskID: id, field: field, stored: date.date, createdAt: task.createdAt, now: now)
                    else { continue }
                    unreadable[finding] = date
                }
                try tx.upsertTask(task)
                report.rederived.append(id)
            }
            let findings = StoredDateRepair.findings(in: [task], now: now) + unreadable.keys.sorted { $0.stored < $1.stored }
            guard !findings.isEmpty, !task.isCompleted, !task.isDeleted else { continue }
            let proposals = findings.filter { $0.proposal != nil }
            var written: [StoredDateRepair.Finding: CalendarDay] = [:]
            if StoredDateRepair.mayRepair(task),
                let command = repairCommand(for: task, proposals: proposals, unreadable: unreadable)
            {
                do {
                    let plan = try Self.plan(command, now: now, calendar: calendar, carry: .derive, user: nil, in: tx)
                    try EncryptedWriteGuard.check(command, ops: plan.ops, in: tx)
                    try tx.applyLocalChange(
                        LocalChange(
                            commandID: command.id, tasks: [plan.updated] + plan.records, reminders: plan.reminders,
                            comments: plan.comments, ops: plan.ops, now: now))
                    try WriteSafety.refreshReminderRows(touchedBy: plan.ops, except: nil, in: tx)
                    for finding in proposals { written[finding] = finding.proposal }
                } catch is CommandError {
                    // A project the account may only view, a reminder whose firing time is
                    // unclear, or a change an encrypted account cannot send: left for the user.
                }
            }
            for finding in findings {
                let value = StoredDateRepairReport.Value(
                    taskID: id, field: finding.field.rawValue, stored: finding.stored, written: written[finding])
                if value.written == nil { report.left.append(value) } else { report.repaired.append(value) }
            }
        }
        return report
    }

    /// The one command that writes every proposal for `task`; `nil` when there is none or
    /// the task changed since its findings were made.
    private static func repairCommand(
        for task: TaskItem, proposals: [StoredDateRepair.Finding],
        unreadable: [StoredDateRepair.Finding: StoredDate]
    ) -> Command? {
        var choices: [StoredDateRepair.Finding: CalendarDay] = [:]
        for finding in proposals where unreadable[finding] == nil { choices[finding] = finding.proposal }
        // A value the row could not hold is not in `task`: it is set on top of the
        // readable choices, keeping a due's time and zone.
        var repaired = task
        if !choices.isEmpty {
            guard let readable = StoredDateRepair.repaired(task, applying: choices) else { return nil }
            repaired = readable
        }
        for finding in proposals {
            guard let date = unreadable[finding], let day = finding.proposal else { continue }
            switch finding.field {
            case .due: repaired.due = Due(date: day, time: date.time.flatMap(WallTime.init), timeZoneIdentifier: date.zone)
            case .deadline: repaired.deadline = day
            case .start: repaired.start = .date(day)
            case .sector, .repeatEnd: continue
            }
        }
        return Command.update(task, to: repaired)?.resolved(current: task)
    }

    /// The tasks whose synced value or unsent edit of `due`, `deadline` or `start` holds a
    /// day with an implausible year, by ID.
    static func tasksWithImplausibleDates(in tx: any LocalStoreTransaction) throws -> [TaskID] {
        var ids = Set<TaskID>()
        for field in StoredDate.fields {
            for register in try tx.fieldRegisters(kind: .task, field: field.rawValue)
            where StoredDate(field, register.value)?.isImplausible == true {
                ids.insert(TaskID(register.entity.id))
            }
        }
        for op in try tx.pendingOps(.all, limit: nil) where op.entity.kind == .task && !op.status.isRejected {
            guard let field = StoredDate.fields.first(where: { $0.rawValue == op.field }),
                StoredDate(field, op.value)?.isImplausible == true
            else { continue }
            ids.insert(TaskID(op.entity.id))
        }
        return ids.sorted()
    }

    /// The row of a task whose stored row cannot be read, derived from its synced values and
    /// unsent edits as a sync derives it (``RowMaterializer/task(_:current:winners:)``), with
    /// the date fields whose values did not decode. `nil` without a title to derive it from.
    private static func derivedTask(
        _ id: TaskID, in tx: any LocalStoreTransaction
    ) throws -> (task: TaskItem, undecoded: [StoredDateRepair.Field: Data])? {
        let entity = EntityRef.task(id)
        let winners = RowMaterializer.winners(
            registers: try tx.fieldRegisters(of: entity), pending: try tx.pendingOps(.entity(entity), limit: nil))
        guard winners[TaskField.title.rawValue] != nil else { return nil }
        let (row, skipped) = RowMaterializer.task(id, current: nil, winners: winners)
        guard let task = row else { return nil }
        var undecoded: [StoredDateRepair.Field: Data] = [:]
        for field in StoredDate.fields where skipped.contains(field.rawValue) {
            undecoded[field] = winners[field.rawValue]?.value
        }
        return (task, undecoded)
    }
}

/// A stored value of a task's `due`, `deadline` or `start`, read as text, whatever day it
/// names.
struct StoredDate: Hashable, Sendable {
    /// The date fields the repair reads.
    static let fields: [StoredDateRepair.Field] = [.due, .deadline, .start]

    /// `"YYYY-MM-DD"` as stored.
    var date: String
    /// A due's wall time, `"HH:MM"`.
    var time: String?
    /// A due's zone.
    var zone: String?

    /// The value of `field` in `data` (its JSON); `nil` for none, `"someday"` or another shape.
    init?(_ field: StoredDateRepair.Field, _ data: Data) {
        switch field {
        case .due:
            struct Wire: Decodable {
                var date: String
                var time: String?
                var tz: String?
            }
            guard let wire = try? JSONDecoder().decode(Wire?.self, from: data) else { return nil }
            (date, time, zone) = (wire.date, wire.time, wire.tz)
        case .deadline, .start:
            guard let text = try? JSONDecoder().decode(String?.self, from: data) else { return nil }
            date = text
        case .sector, .repeatEnd:
            return nil
        }
    }

    /// `true` when the value names a day whose year is outside
    /// ``StoredDateRepair/plausibleYears``.
    var isImplausible: Bool {
        StoredDateRepair.storedDay(date).map { !StoredDateRepair.plausibleYears.contains($0.year) } ?? false
    }
}
