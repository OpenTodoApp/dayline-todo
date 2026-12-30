import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync
import Synchronization

/// A series' due date that a repair moved (issue #223).
struct SeriesRepair: Hashable, Sendable {
    /// The recorded date the series stood on.
    var from: CalendarDay
    /// The free date it moved to.
    var to: CalendarDay
}

/// What ``LiveRepository`` remembers of its repairs in this session.
struct SeriesRepairLog: Sendable {
    /// The latest repair of each series, for the occurrence action that waits for it.
    var moved: [TaskID: SeriesRepair] = [:]
    /// The due of each series for which the server listed no free date: not asked again
    /// after a pull until the due changes.
    var unrepairable: [TaskID: Due] = [:]
}

/// Hands the sync engine's ``SyncEngine/init(store:transport:versionCheck:ownership:clock:configuration:afterPull:)``
/// hook to the repository, which exists only after its engine.
final class AfterPullForwarder: Sendable {
    private let target = Mutex<(@Sendable () async -> Void)?>(nil)

    func forward(to target: @escaping @Sendable () async -> Void) {
        self.target.withLock { $0 = target }
    }

    func run() async {
        await target.withLock { $0 }?()
    }
}

/// Repairing a series that stands on a recorded date (issue #223, item 5; owner decision
/// 2026-12-10: "repair like the web app with the server's dates"). Rules and sources:
/// docs/server-contract.md, "Repeating tasks: complete, skip, reopen and reschedule (D9)".
///
/// A series gets there only through sync: one device moves or rolls it before another
/// device's record of that date reaches it. Upstream docs/sync.md v1.15.0, "Recurring
/// tasks": a device that finds a series due on one of its exception dates "writes the
/// series' `due` to the next free occurrence after a pull"; docs/recurrence.md: "Any device
/// that may edit the task then moves it to the next free date". The web app does it in
/// web/src/lib/seriesRepair.ts (`seriesUpkeep`, `planRepair` in seriesPlan.ts).
///
/// This client has no rule grammar, so it asks the server for the date:
/// 1. **Detect** (after every pull that brought ops, ``repairSeriesAfterPull()``): an open
///    series (not completed, deleted or a record itself) whose due date is an exception
///    date of its split lineage (``WriteSafety/isException(of:on:in:)``: a live record of
///    any piece, or the last date of an earlier piece that ended).
/// 2. **Skip** a rule that repeats after completion (the canonical rule contains `after
///    completion`, upstream docs/recurrence.md "every <pattern> [after completion] …";
///    upstream `planRepair` repairs only `actsOnFuture` rules), a series in a project where
///    the account is a viewer (the memberships of ``TeamDirectory``, ``Team/isReadOnly(_:)``;
///    upstream `seriesUpkeep`), a series
///    with unsent changes, and in an encrypted account a series that is not provably personal
///    (``EncryptedOccurrences/mayRepair(_:in:)``).
/// 3. **Read** `GET /api/v1/tasks/{id}/occurrences?from=<due + 1 day>&to=<due + 366 days>` and take
///    the first `projected` date of this series' own `series_id`. While a range lists no date
///    to come, the next one is read, up to ``repairRangeLimit``
///    (``searchFreeDate(of:standingOn:through:)``). None (the end condition, the end of a
///    split piece, or past the last range): nothing is written; upstream devices complete
///    the series or write its `until`.
/// 4. **Write** through the due-change path, in one batch: `due` with that date (time and
///    zone kept), `deadline` and a start date moved by the same days, a cleared time
///    sector (``Command/resolved(current:)``) and the reminder ops of any due and deadline
///    change. The series must still have the due that was read. No undo entry: nobody
///    asked for it, as in the web app.
/// 5. **Before Complete or Skip** on such a series the same repair runs first
///    (``prepare(_:)`` in LiveRepository+Occurrences.swift).
///
/// Differences from upstream: "today" is the server's date, not the device's day with the
/// account's day start (only for an overdue series that catches up); a series without a
/// free date is left as it is instead of completed; a split piece's `until` is not
/// rewritten.
extension LiveRepository {
    /// The due date is already recorded. Use all 366 inclusive days for future dates
    /// so the next yearly date is in range even across February 29.
    static let repairRangeDays = OpenTodoClient.seriesOccurrenceMaximumDays
    /// The most ranges read for one repair, back to back: four years. `every 2 years` fits
    /// even when its next date is recorded too. After pulls, a series without a free date
    /// costs this many reads once per due date and session.
    static let repairRangeLimit = 4

    /// Repairs every series that stands on a recorded date (``SyncEngine``'s `afterPull`
    /// hook). Failures are left for the next pull: nothing is written then.
    func repairSeriesAfterPull() async {
        guard occurrences != nil,
            let candidates = try? await store.write({ tx in try Self.seriesOnRecordedDates(in: tx) })
        else { return }
        for id in candidates {
            guard !Task.isCancelled else { return }
            _ = try? await repairSeries(id, beforeAction: false)
        }
    }

    /// Moves `seriesID` to its next free date when it stands on a recorded date and may be
    /// repaired (see the extension's notes), and returns the repair, or `nil` when nothing
    /// was written.
    ///
    /// - Parameter beforeAction: the repair before an occurrence action: the series' dates
    ///   are read even when an earlier read listed no free date, and a failed read throws.
    /// - Throws: with `beforeAction`, the ``AppError`` of the read (offline, …); a
    ///   refusal of the read, or a write the series rules out, repairs nothing instead.
    @discardableResult
    func repairSeries(_ seriesID: TaskID, beforeAction: Bool) async throws -> SeriesRepair? {
        guard let occurrences,
            let due = try await store.write({ tx in try Self.repairableSeries(seriesID, in: tx)?.due })
        else { return nil }
        if !beforeAction, seriesRepairs.unrepairable[seriesID] == due { return nil }
        try Task.checkCancellation()
        let search: FreeDateSearch
        do {
            search = try await searchFreeDate(of: seriesID, standingOn: due, through: occurrences)
        } catch let error as AppError where beforeAction {
            throw error
        } catch is CancellationError where beforeAction {
            throw CancellationError()
        } catch {
            return nil
        }
        try Task.checkCancellation()
        let next: CalendarDay
        switch search {
        case let .found(date): next = date
        case .exhausted:
            seriesRepairs.unrepairable[seriesID] = due
            return nil
        case .moved: return nil
        }
        let now = clock.now()
        let calendar = calendar
        let written: Bool
        do {
            written = try await store.write { tx in
                // Still standing where it was read: a pull or an edit since wins.
                guard let current = try Self.repairableSeries(seriesID, in: tx), current.due == due else {
                    return false
                }
                var moved = current
                moved.due = Due(date: next, time: due.time, timeZoneIdentifier: due.timeZoneIdentifier)
                guard let command = Command.update(current, to: moved)?.resolved(current: current) else { return false }
                let plan = try Self.plan(command, now: now, calendar: calendar, carry: .derive, user: nil, in: tx)
                try EncryptedWriteGuard.check(command, ops: plan.ops, in: tx)
                try tx.applyLocalChange(
                    LocalChange(
                        commandID: command.id, tasks: [plan.updated] + plan.records, reminders: plan.reminders,
                        comments: plan.comments, ops: plan.ops, now: now))
                try WriteSafety.refreshReminderRows(touchedBy: plan.ops, except: nil, in: tx)
                return true
            }
        } catch is CommandError {
            // A reminder whose firing time is unclear, or another write the series rules
            // out: left for a device that can write it.
            return nil
        }
        guard written else { return nil }
        let repair = SeriesRepair(from: due.date, to: next)
        seriesRepairs.moved[seriesID] = repair
        seriesRepairs.unrepairable[seriesID] = nil
        if !Task.isCancelled { await syncEngine.trigger(.localChange) }
        return repair
    }

    /// What the server's dates say about a series that stands on a recorded date.
    private enum FreeDateSearch {
        /// The series' first free date.
        case found(CalendarDay)
        /// No free date in the ranges read, or a later piece of the split series follows.
        case exhausted
        /// The series left the recorded date meanwhile, here or on the server.
        case moved
    }

    /// Reads the series' dates after `due` range by range until one lists a date to come.
    ///
    /// The server walks the rule from the series' due date for every range and lists the part
    /// inside it, with the end condition and the recorded dates applied (upstream
    /// internal/recurrence/occurrences.go v1.15.0, `OccurrencesExcept`). Ranges back to back
    /// therefore miss no date, and an empty one says that none is free up to its end.
    private func searchFreeDate(
        of seriesID: TaskID, standingOn due: Due, through occurrences: any OccurrenceTransport
    ) async throws -> FreeDateSearch {
        for range in 0..<Self.repairRangeLimit {
            try Task.checkCancellation()
            if range > 0 {
                // A pull or an edit during the last read ends the search.
                let current = try await store.write { tx in try Self.repairableSeries(seriesID, in: tx)?.due }
                guard current == due else { return .moved }
            }
            let from = due.date.adding(days: range * Self.repairRangeDays + 1)
            let dates = try await occurrences.seriesOccurrences(
                of: seriesID, from: from, to: from.adding(days: Self.repairRangeDays - 1))
            let ahead = dates.occurrences.filter { $0.date >= from && ($0.isProjected || $0.state == "current") }
            let own = ahead.first { $0.seriesID == seriesID }
            if let own { return own.isProjected ? .found(own.date) : .moved }
            // Past a split the list continues into the later pieces: this one has ended.
            if !ahead.isEmpty { return .exhausted }
        }
        return .exhausted
    }

    /// The series that may stand on a recorded date and that may be repaired, by ID: the
    /// series that have records, the pieces of split series and the series they continue.
    static func seriesOnRecordedDates(in tx: any LocalStoreTransaction) throws -> [TaskID] {
        var recordLinks: [TaskID: TaskID] = [:]
        for register in try tx.fieldRegisters(kind: .task, field: TaskFactField.seriesID.rawValue) {
            guard let series = string(register.value), !series.isEmpty, series != register.entity.id else { continue }
            recordLinks[TaskID(register.entity.id)] = TaskID(series)
        }
        let splits = try tx.fieldRegisters(kind: .task, field: "split_from")
        // An earlier piece that ended takes its last date without a record.
        guard !recordLinks.isEmpty || !splits.isEmpty else { return [] }
        var ids = Set(recordLinks.values)
        struct Split: Decodable { var series: String }
        for register in splits {
            guard let split = try? JSONDecoder().decode(Split.self, from: register.value) else { continue }
            ids.insert(TaskID(register.entity.id))
            ids.insert(TaskID(split.series))
        }
        let lineage = try SeriesLineage(registers: splits, in: tx)
        return try ids.sorted().filter {
            try repairableSeries($0, in: tx, lineage: lineage, recordLinks: recordLinks) != nil
        }
    }

    /// The series `id` with its server facts when it stands on a recorded date and may be
    /// repaired now (steps 1 and 2 of the extension's notes), else `nil`.
    static func repairableSeries(
        _ id: TaskID, in tx: any LocalStoreTransaction,
        lineage: SeriesLineage? = nil, recordLinks: [TaskID: TaskID]? = nil
    ) throws -> TaskItem? {
        guard let series = try WriteSafety.current(id, in: tx), let rule = series.serverFacts.recurrence,
            !series.isCompleted, !series.isDeleted, series.serverFacts.seriesID == nil, let due = series.due
        else { return nil }
        if repeatsAfterCompletion(rule) { return nil }
        if try Team(me: nil, memberships: TeamDirectory.read(tx)).isReadOnly(series) { return nil }
        if try tx.pendingOps(.entity(.task(id)), limit: nil).contains(where: { !$0.status.isRejected }) { return nil }
        guard try WriteSafety.isException(of: series, on: due.date, in: tx, lineage: lineage, recordLinks: recordLinks),
            try EncryptedOccurrences.mayRepair(id, in: tx)
        else { return nil }
        return series
    }

    /// `true` for a rule that repeats after completion. "every <pattern> [after completion]
    /// [until …|for N times]": a fixed word, not the grammar.
    static func repeatsAfterCompletion(_ rule: String) -> Bool {
        rule.lowercased().contains("after completion")
    }

    private static func string(_ value: Data) -> String? {
        (try? JSONDecoder().decode(String?.self, from: value)) ?? nil
    }
}
