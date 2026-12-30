import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

/// The checks and extra ops a local write needs so that it never produces an op that the
/// documented server rules treat differently from the official clients (issue #77).
///
/// Runs inside the write transaction of ``LiveRepository/perform(_:)`` and
/// ``LiveRepository/undo(_:)``, before any op exists:
/// - the task's ``TaskServerFacts`` are read again from its registers (the synced truth),
///   then ``Command/apply(to:at:)`` refuses what the task itself rules out
///   (``TaskItem/unsupportedWrite(for:)``);
/// - writes that depend on other entities are checked here: a series' open occurrence
///   records, and the task's reminders, whose `fire_at` follows every due change
///   (relative reminders) and every deadline change (deadline reminders).
///
/// The rules and their upstream sources: docs/architecture.md, "Sync".
enum WriteSafety {
    static let reminder = EntityKind.reminder

    /// The stored task with its server facts read from its registers and this device's
    /// unconfirmed ops (the rows can lag behind, for example right after an upgrade).
    static func current(_ id: TaskID, in tx: any LocalStoreTransaction) throws -> TaskItem? {
        guard var task = try tx.task(id) else { return nil }
        let entity = EntityRef.task(id)
        let registers = try tx.fieldRegisters(of: entity)
        guard !registers.isEmpty else { return task }
        let winners = RowMaterializer.winners(
            registers: registers, pending: try tx.pendingOps(.entity(entity), limit: nil))
        task.serverFacts = RowMaterializer.serverFacts(winners)
        return task
    }

    /// The refusal for `command` on `current` that needs other entities, or `nil`.
    ///
    /// A series with open occurrence records: upstream docs/recurrence.md v1.15.0,
    /// "Completing, skipping and editing": "A change of the title, priority, labels,
    /// section, estimate, time and zone, assignee or location also goes to every open
    /// occurrence record that still holds the series' previous value". This client
    /// carries a new time or zone of the due date (``carriedDues(for:current:in:)``,
    /// issue #223); it does not write the other fields to those records, so it refuses
    /// such a change (and any move) while open records exist.
    ///
    /// A due change of a series (issue #221): upstream web/src/lib/seriesDates.ts v1.15.0,
    /// "A series is never moved onto one of its own records": a date with a live record
    /// of the series, done, skipped or moved, is refused (``UnsupportedWrite/seriesDateTaken``).
    /// Since issue #223 the records of every piece of a split series count, as upstream's
    /// `seriesDateRefusal` reads them (``isException(of:on:in:)``). Also refused for a rule
    /// that repeats after completion (upstream lets that one move): this client cannot read
    /// the rule, so it refuses more, never less.
    ///
    /// Ending a series (``Command/endingSeries(current:)``) needs a rule its undo can write
    /// back: a rule that is not a string is refused (``UnsupportedWrite/recurringDueChange``).
    static func refusal(for command: Command, current: TaskItem, in tx: any LocalStoreTransaction) throws
        -> UnsupportedWrite?
    {
        guard current.isRecurring else { return nil }
        switch command {
        case let .update(_, _, changes):
            if let recurrence = changes.recurrence, recurrence.new == nil {
                guard try hasReadableRule(current.id, rule: recurrence.old, in: tx) else { return .recurringDueChange }
            } else if let due = changes.due?.new, due.date != current.due?.date,
                try isException(of: current, on: due.date, in: tx)
            {
                return .seriesDateTaken
            }
            // `location` since WP-45: it is in the list quoted above.
            // `assignee` since issue #159 and the estimate since issue #68: both are in the
            // list quoted above.
            guard
                changes.title != nil || changes.priority != nil || changes.labelIDs != nil || changes.location != nil
                    || changes.assignee != nil || changes.estimateMinutes != nil
            else { return nil }
        case .move:
            break
        default:
            return nil
        }
        return try hasOpenOccurrences(of: current.id, in: tx) ? .recurringSeriesWithOpenOccurrences : nil
    }

    /// The stored reminder, re-derived from its registers and this device's unconfirmed ops
    /// (WP-45): the row can lag behind, for example after a due change wrote its `fire_at`.
    static func currentReminder(_ id: ReminderID, in tx: any LocalStoreTransaction) throws -> Reminder? {
        let row = try tx.reminder(id)
        let entity = EntityRef.reminder(id)
        let registers = try tx.fieldRegisters(of: entity)
        let pending = try tx.pendingOps(.entity(entity), limit: nil)
        guard !registers.isEmpty || !pending.isEmpty else { return row }
        let winners = RowMaterializer.winners(registers: registers, pending: pending)
        return RowMaterializer.reminder(id, current: row, winners: winners).row ?? row
    }

    /// Throws ``ScheduleReview/Changed`` when `command` is a reviewed schedule change and `current`, the
    /// stored task, or its project is no longer what the user was shown. Every other command passes.
    static func checkScheduleReview(
        of command: Command, current: TaskItem?, in tx: any LocalStoreTransaction
    ) throws {
        guard case let .update(_, _, changes) = command, let review = changes.scheduleReview else { return }
        try review.check(task: current, due: changes.due) { try currentReminder($0, in: tx) }
        if let project = current?.projectID,
            try tx.projectDeletedAt(project) != nil || tx.project(project)?.isArchived == true
        {
            throw ScheduleReview.Changed()
        }
    }

    /// Re-derives the rows of the reminders that `ops` write, except `own` (whose row the
    /// command sets itself), after the ops were enqueued or cancelled in the same
    /// transaction (WP-45): a due or deadline change writes the `fire_at` of the task's
    /// reminders, and their rows show it at once.
    static func refreshReminderRows(touchedBy ops: [LocalOp], except own: ReminderID?, in tx: any LocalStoreTransaction)
        throws
    {
        let touched = Set(ops.map(\.entity).filter { $0.kind == .reminder && $0.id != own?.rawValue })
        for entity in touched.sorted() {
            let id = ReminderID(entity.id)
            let current = try tx.reminder(id)
            let winners = RowMaterializer.winners(
                registers: try tx.fieldRegisters(of: entity), pending: try tx.pendingOps(.entity(entity), limit: nil))
            if winners.isEmpty, ops.contains(where: { $0.entity == entity && $0.field == "task_id" }) {
                // Undo cancelled the only ops that created this device's default.
                try tx.removeReminder(id)
            } else if let row = RowMaterializer.reminder(id, current: current, winners: winners).row, row != current {
                try tx.upsertReminder(row)
            }
        }
    }

    /// `true` when a task with `series_id` = `series` is neither completed nor deleted
    /// ("The record is open (moved or edited), done (`completed_at`) or skipped
    /// (`completed_at` and `skipped`)", docs/sync.md v1.15.0, "Recurring tasks"). A record
    /// known only by its registers, without a row, counts as open.
    static func hasOpenOccurrences(of series: TaskID, in tx: any LocalStoreTransaction) throws -> Bool {
        for register in try tx.fieldRegisters(kind: .task, field: TaskFactField.seriesID.rawValue)
        where register.entity.id != series.rawValue && string(register.value) == series.rawValue {
            guard let record = try tx.task(TaskID(register.entity.id)) else { return true }
            if !record.isCompleted, !record.isDeleted { return true }
        }
        return false
    }

    /// The live occurrence records of `series`, each with the date it stands for, ordered
    /// by ID. Upstream web/src/lib/recurring.ts v1.15.0, `recordsOf` and `isRecordOf`: a
    /// task that is not deleted, whose `series_id` is `series` and whose ID is the one
    /// derived from the series and its date (``TaskID/occurrenceRecord(of:on:)``); the date
    /// is its `occurrence_date`, or its due date when it has none (`recordDate`). A task
    /// with that `series_id` and another ID is a copy, not a record.
    static func records(of series: TaskID, in tx: any LocalStoreTransaction) throws
        -> [(task: TaskItem, date: CalendarDay)]
    {
        var records: [(task: TaskItem, date: CalendarDay)] = []
        for register in try tx.fieldRegisters(kind: .task, field: TaskFactField.seriesID.rawValue)
        where register.entity.id != series.rawValue && string(register.value) == series.rawValue {
            let id = TaskID(register.entity.id)
            guard let record = try liveRecord(id, of: series, in: tx),
                record.task.id == .occurrenceRecord(of: series, on: record.date)
            else { continue }
            records.append(record)
        }
        return records.sorted { $0.task.id < $1.task.id }
    }

    private static func liveRecord(_ id: TaskID, of series: TaskID, in tx: any LocalStoreTransaction) throws
        -> (task: TaskItem, date: CalendarDay)?
    {
        guard let task = try current(id, in: tx), !task.isDeleted, task.serverFacts.seriesID == series,
            let date = task.serverFacts.occurrenceDate ?? task.due?.date
        else { return nil }
        return (task, date)
    }

    /// `true` when `date` is an exception date of `series`' lineage, so that the series
    /// may not be moved onto it (issue #223). Upstream web/src/lib/seriesDates.ts v1.15.0,
    /// `seriesDateRefusal`, reads the rows of the lineage (`lineageRows`) and asks
    /// web/src/lib/recurring.ts `exceptionOn`, which checks `seriesBudget(series).except`:
    /// "Exception dates: the dates of every record of the lineage", and for each piece
    /// before the series that completed, its last due date when that is within the piece's
    /// range ("an earlier piece that ended counts its last occurrence (completing it wrote
    /// no record)"). Done, skipped and open records all count ("{date}: already done",
    /// "{date} was skipped", "{date} was moved").
    static func isException(
        of series: TaskItem, on date: CalendarDay, in tx: any LocalStoreTransaction,
        lineage: SeriesLineage? = nil, recordLinks: [TaskID: TaskID]? = nil
    ) throws -> Bool {
        let lineage = try lineage ?? SeriesLineage(registers: tx.fieldRegisters(kind: .task, field: "split_from"), in: tx)
        let pieces = try lineage.pieces(of: series, in: tx)
        for piece in pieces {
            let owner = piece.task.id
            let id = TaskID.occurrenceRecord(of: owner, on: date)
            guard id != owner else { continue }
            let link: TaskID?
            if let recordLinks {
                link = recordLinks[id]
            } else {
                link = try tx.fieldRegister(.task(id), field: TaskFactField.seriesID.rawValue)
                    .flatMap { string($0.value) }.map { TaskID($0) }
            }
            if link == owner, try liveRecord(id, of: owner, in: tx)?.date == date { return true }
        }
        let at = pieces.firstIndex { $0.task.id == series.id } ?? 0
        for (index, piece) in pieces.prefix(at).enumerated() {
            let end = SeriesLineage.end(of: index, in: pieces)
            if piece.task.isCompleted, piece.task.due?.date == date, end.map({ date <= $0 }) ?? true
            {
                return true
            }
        }
        return false
    }

    /// The record updates that go with `command` on `current`, a series, in the same batch
    /// (issue #223): a new time or zone of its due date goes to its open occurrence records
    /// that still hold the previous one.
    ///
    /// Upstream web/src/lib/seriesPlan.ts v1.15.0, `planCarry` (`#L155-L175`), which
    /// `updateTask` and the undoable series edit add to a series' edit (web/src/lib/ops.ts
    /// `carried`, `planTaskEdit`): for every record of the series (`recordsOf`) whose state is
    /// open (no `completed_at`), when the new due and the series' and the record's due are
    /// set, the time or the zone changes, and the record's due has the series' previous
    /// time and zone, the record gets `{date, time, tz}` with its own date and the new time
    /// and zone, or `{date}` alone when the new due has no time. Done and skipped records,
    /// notes and record dates never change. The batch's write then adds what every due
    /// change adds (web/src/lib/ops.ts `mutateMany`): the cleared time sector
    /// (`withSectorClears`, here ``Command/resolved(current:)``) and the `fire_at` of the
    /// record's relative reminders (`reminderFollowUps`, here ``reminderOps(forDueOf:due:calendar:in:)``).
    static func carriedDues(for command: Command, current: TaskItem, in tx: any LocalStoreTransaction) throws
        -> [Command]
    {
        guard current.isRecurring, case let .update(_, _, changes) = command, let new = changes.due?.new,
            let previous = current.due,
            new.time != previous.time || new.timeZoneIdentifier != previous.timeZoneIdentifier
        else { return [] }
        var updates: [Command] = []
        for (record, _) in try records(of: current.id, in: tx) where !record.isCompleted {
            guard let due = record.due, due.time == previous.time,
                due.timeZoneIdentifier == previous.timeZoneIdentifier
            else { continue }
            var carried = record
            carried.due = Due(
                date: due.date, time: new.time, timeZoneIdentifier: new.time == nil ? nil : new.timeZoneIdentifier)
            if let update = Command.update(record, to: carried) { updates.append(update) }
        }
        return updates
    }

    /// `true` when the stored `recurrence` of `series` is the string `rule`, so that writing
    /// `rule` back restores it exactly (``TaskServerFacts`` reads a rule of another type as
    /// set, without its value).
    static func hasReadableRule(_ series: TaskID, rule: String?, in tx: any LocalStoreTransaction) throws -> Bool {
        let entity = EntityRef.task(series)
        let winners = RowMaterializer.winners(
            registers: try tx.fieldRegisters(of: entity), pending: try tx.pendingOps(.entity(entity), limit: nil))
        guard let rule, let value = winners[TaskFactField.recurrence.rawValue]?.value else { return false }
        return string(value) == rule
    }

    /// The reminder ops that go with a change of `taskID`'s due to `due`, in the same
    /// batch (so with the same timestamp and device as the `due` op).
    ///
    /// Upstream docs/sync.md v1.15.0, "Reminders": "A *relative* reminder also stores
    /// `offset_minutes` and its `fire_at` is the task's due time plus the offset, a
    /// date-only due counting as 09:00 in the computing device's time zone and a zoned
    /// due counting as its own instant; with no due date `fire_at` is null … The device
    /// that changes a task's `due` … writes a `fire_at` op for every live relative
    /// reminder of the task **in the same batch, with the same timestamp and device** as
    /// the `due` op … When the firing moves it also clears `delivered_at` and
    /// `dismissed_at`." Absolute, deadline and location reminders do not follow the due.
    ///
    /// - Throws: ``CommandError/unsupported(_:_:)`` with
    ///   ``UnsupportedWrite/reminderNotRecomputable`` when a live reminder's firing time
    ///   cannot be derived with certainty: a relative reminder without an offset, a kind
    ///   this client does not know (or none, with an offset), or a zoned due whose zone
    ///   this device does not know.
    static func reminderOps(
        forDueOf taskID: TaskID, due: Due?, calendar: Calendar, in tx: any LocalStoreTransaction
    ) throws -> [LocalOp] {
        var ops: [LocalOp] = []
        for (entity, value) in try liveReminders(of: taskID, in: tx) {
            let offset = value("offset_minutes")
            switch value("kind") {
            case .string("relative")?:
                break
            case .string("absolute")?, .string("deadline")?, .string("arrive")?, .string("leave")?:
                continue
            case nil, .null?:
                // No kind: "An *absolute* reminder keeps the moment the user picked"; only
                // a relative one stores an offset. With an offset the kind is unclear.
                if offset == nil || offset == .null { continue }
                throw CommandError.unsupported(taskID, .reminderNotRecomputable)
            default:
                throw CommandError.unsupported(taskID, .reminderNotRecomputable)
            }
            guard case let .number(minutes)? = offset, minutes == minutes.rounded() else {
                throw CommandError.unsupported(taskID, .reminderNotRecomputable)
            }
            var fireAt: Int64?
            if let due {
                guard let anchor = due.reminderAnchor(in: calendar) else {
                    throw CommandError.unsupported(taskID, .reminderNotRecomputable)
                }
                let fire = JSONCoding.milliseconds(anchor) + Int64(minutes) * 60_000
                // "`fire_at`: positive number (Unix ms, the resolved firing instant) or null".
                guard fire > 0 else { throw CommandError.unsupported(taskID, .reminderNotRecomputable) }
                fireAt = fire
            }
            ops += firingOps(entity, fireAt: fireAt, previous: value("fire_at"))
        }
        return ops
    }

    /// The reminder ops that go with a change of `taskID`'s deadline to `deadline`, in the
    /// same batch (so with the same timestamp and device as the `deadline` op) (WP-27b).
    ///
    /// Upstream v1.15.0: docs/sync.md, "Schema (v1)": a reminder of kind `"deadline"`
    /// "fires at 09:00 local on the task's deadline plus the offset", `offset_minutes` are
    /// "minutes from the due time, or from 09:00 on the deadline for `deadline`"; docs/api.md:
    /// "A change to `deadline` does the same for the task's deadline reminders"
    /// (`fire_at` "computed the same way from 09:00 on the task's deadline; null while it
    /// has none"); docs/reminders.md: deadline reminders fire "in your device's time zone.
    /// They follow the deadline when it changes, on any device or through the API, and
    /// never move with the due date". As for a due change (``reminderOps(forDueOf:due:calendar:in:)``),
    /// "When the firing moves it also clears `delivered_at` and `dismissed_at`".
    /// Relative, absolute and location reminders do not follow the deadline.
    ///
    /// - Throws: ``CommandError/unsupported(_:_:)`` with ``UnsupportedWrite/deadlineReminder``
    ///   when a live reminder's firing time cannot be derived with certainty: a kind this
    ///   client does not know, no kind but an offset, a `deadline` reminder without a
    ///   whole-minute offset, or a firing time that is not a positive instant.
    static func reminderOps(
        forDeadlineOf taskID: TaskID, deadline: CalendarDay?, calendar: Calendar, in tx: any LocalStoreTransaction
    ) throws -> [LocalOp] {
        var ops: [LocalOp] = []
        for (entity, value) in try liveReminders(of: taskID, in: tx) {
            let offset = value("offset_minutes")
            switch value("kind") {
            case .string("deadline")?:
                break
            case .string("relative")?, .string("absolute")?, .string("arrive")?, .string("leave")?:
                continue
            case nil, .null?:
                // No kind and no offset reads as an absolute reminder (as for due changes);
                // with an offset the kind is unclear.
                if offset == nil || offset == .null { continue }
                throw CommandError.unsupported(taskID, .deadlineReminder)
            default:
                throw CommandError.unsupported(taskID, .deadlineReminder)
            }
            guard case let .number(minutes)? = offset, minutes == minutes.rounded() else {
                throw CommandError.unsupported(taskID, .deadlineReminder)
            }
            var fireAt: Int64?
            if let deadline {
                guard let anchor = deadline.deadlineReminderAnchor(in: calendar) else {
                    throw CommandError.unsupported(taskID, .deadlineReminder)
                }
                let fire = JSONCoding.milliseconds(anchor) + Int64(minutes) * 60_000
                guard fire > 0 else { throw CommandError.unsupported(taskID, .deadlineReminder) }
                fireAt = fire
            }
            ops += firingOps(entity, fireAt: fireAt, previous: value("fire_at"))
        }
        return ops
    }

    /// The live (not deleted) reminders of `taskID`, each with a reader of its current
    /// field values (registers, overridden by this device's unconfirmed ops).
    private static func liveReminders(of taskID: TaskID, in tx: any LocalStoreTransaction) throws
        -> [(EntityRef, (String) -> JSONValue?)]
    {
        var result: [(EntityRef, (String) -> JSONValue?)] = []
        // An offline default has a row and pending ops, but no server registers yet.
        let links = try tx.fieldRegisters(kind: reminder, field: "task_id")
        var entities = Set(links.filter { string($0.value) == taskID.rawValue }.map(\.entity))
        for row in try tx.reminders(ofTask: taskID) { entities.insert(.reminder(row.id)) }
        for entity in entities.sorted() {
            let winners = RowMaterializer.winners(
                registers: try tx.fieldRegisters(of: entity), pending: try tx.pendingOps(.entity(entity), limit: nil))
            let value: (String) -> JSONValue? = { field in
                winners[field].flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0.value) }
            }
            guard value("task_id") == .string(taskID.rawValue) else { continue }
            if let deletedAt = value("deleted_at"), deletedAt != .null { continue }
            result.append((entity, value))
        }
        return result
    }

    /// The `fire_at` op of a reminder, and when the firing moves the ops that clear
    /// `delivered_at` and `dismissed_at`.
    private static func firingOps(_ entity: EntityRef, fireAt: Int64?, previous: JSONValue?) -> [LocalOp] {
        var ops = [LocalOp(entity: entity, field: "fire_at", value: JSONCoding.encode(fireAt))]
        let old: Int64?
        if case let .number(ms)? = previous { old = Int64(ms) } else { old = nil }
        if old != fireAt {
            ops.append(LocalOp(entity: entity, field: "delivered_at", value: JSONCoding.encode(Int64?.none)))
            ops.append(LocalOp(entity: entity, field: "dismissed_at", value: JSONCoding.encode(Int64?.none)))
        }
        return ops
    }

    private static func string(_ value: Data) -> String? {
        (try? JSONDecoder().decode(String?.self, from: value)) ?? nil
    }
}
