import Foundation

// Data safety before live writes (issue #77).
//
// Some writes are correct for a plain task but are a different operation on the server
// for a repeating series, an occurrence record, a note document or an end-to-end
// encrypted value (upstream docs/sync.md and docs/recurrence.md, v1.15.0). Until this
// client implements those operations, it refuses the write locally with
// ``CommandError/unsupported(_:_:)`` and produces no op. The rules and the doc text
// behind each one are listed in docs/architecture.md, "Sync" › "Writes this client
// refuses".

/// What the server holds about a task that this client keeps but never writes: the
/// recurrence bookkeeping and whether the note is a mergeable document. Derived from
/// the synced field registers by the sync engine; a task created on this device has
/// none of them.
public struct TaskServerFacts: Hashable, Sendable, Codable {
    /// `recurrence`: the rule of a repeating series (`every last weekday`), as the
    /// server sent it. `nil`: the task is not a series.
    public var recurrence: String?
    /// `series_id`: set on an *occurrence record*, the task that stands for one date
    /// of a series (done, skipped, or moved and still open).
    public var seriesID: TaskID?
    /// `occurrence_date`: the date an occurrence record stands for. Records written
    /// before the field existed have none; they stand for their `due` date.
    public var occurrenceDate: CalendarDay?
    /// `skipped`: the occurrence record was skipped rather than done.
    public var isSkipped: Bool
    /// `notes_doc` is not `""`: the note is a mergeable (Yjs) document, and
    /// ``TaskItem/notes`` is only its Markdown projection.
    public var hasNoteDocument: Bool

    public init(
        recurrence: String? = nil,
        seriesID: TaskID? = nil,
        occurrenceDate: CalendarDay? = nil,
        isSkipped: Bool = false,
        hasNoteDocument: Bool = false
    ) {
        self.recurrence = recurrence
        self.seriesID = seriesID
        self.occurrenceDate = occurrenceDate
        self.isSkipped = isSkipped
        self.hasNoteDocument = hasNoteDocument
    }

    /// No facts: a plain task.
    public static let none = TaskServerFacts()
}

/// A write this client refuses because the server treats it differently from a plain
/// field write and the client does not implement that operation yet (issue #77).
///
/// Some cases are no longer refused since issue #221 (the server acts on occurrences);
/// they stay so that values stored or sent before still decode.
public enum UnsupportedWrite: String, Hashable, Sendable, Codable, CaseIterable {
    /// Completing a repeating series as a plain field write. Upstream writes an
    /// occurrence record and moves the series to its next occurrence in one batch; this
    /// client asks the server to do that (``OccurrenceAction``, issue #221), and
    /// ``Command/complete(id:taskID:completedAt:)`` on an open series is refused. A series
    /// without a due date has no occurrence this client can name, so it cannot be
    /// completed here.
    case recurringCompletion
    /// Changing the due date of a repeating series. Not refused since issue #221: the
    /// change moves the deadline and a start date by the same days
    /// (``Command/movingSeriesDates(current:)``), and ``seriesDateTaken`` refuses a date
    /// that has a record.
    case recurringDueChange
    /// Changing the title, priority, labels or place of a series that has open
    /// occurrence records. Upstream carries those changes to the open records that
    /// still hold the previous value.
    case recurringSeriesWithOpenOccurrences
    /// Deleting an occurrence record. Upstream never moves a record to the Trash; it
    /// writes a skip.
    case occurrenceDelete
    /// Changing the due date of an occurrence record without `occurrence_date`: the
    /// record stands for its due date, so moving it would change which occurrence it is.
    case occurrenceWithoutDateDueChange
    /// Editing a note that is a mergeable document. A plain-text write would replace the
    /// document's content.
    case noteDocument
    /// Editing an end-to-end encrypted title or note. This client cannot decrypt or
    /// encrypt.
    case encryptedValue
    /// Changing the due date of a task with a reminder whose firing time this client
    /// cannot recompute (an unknown reminder kind, a relative reminder without an
    /// offset, or a due in a time zone this device does not know).
    case reminderNotRecomputable
    /// Parking a repeating series in Someday (WP-27b). Not refused since issue #221:
    /// upstream docs/recurrence.md v1.15.0, "Parking a repeating task in Someday clears
    /// its due date and so ends the repetition", and the clearing writes
    /// `recurrence: null` in the same batch (``Command/endingSeries(current:)``).
    case recurringSomeday
    /// Changing the deadline of a task with a live reminder whose firing time cannot be
    /// derived with certainty (WP-27b): a kind this client does not know, no kind but an
    /// offset, or a `deadline` reminder without a whole-minute offset. A deadline change
    /// writes the `fire_at` of every live `deadline` reminder in the same batch (upstream
    /// docs/api.md v1.15.0: "A change to `deadline` does the same for the task's deadline
    /// reminders"; docs/sync.md: a `deadline` reminder "fires at 09:00 local on the task's
    /// deadline plus the offset"); with such a reminder it cannot, so it refuses rather
    /// than leave a reminder on the old day.
    case deadlineReminder
    /// Changing a task location this client cannot read and that is not encrypted (WP-45):
    /// a value with a member or a type upstream v1.15.0 does not define. Writing a new
    /// value would replace it, and an undo could not write it back.
    case locationNotReadable
    /// Setting a location upstream would refuse (WP-45): none of name, address or a
    /// coordinate pair, a coordinate out of range, a name over 200 or an address over 500
    /// characters, or an empty member ("Location validation",
    /// openspec/specs/task-locations/spec.md v1.15.0).
    case invalidLocation
    /// Linking a saved location whose values cannot be copied (WP-45): it is deleted,
    /// encrypted or unreadable here.
    case placeNotReadable
    /// Adding, changing, dismissing, arming again or removing a reminder that is not a
    /// location reminder (`arrive` or `leave`), or changing a location reminder into
    /// another kind (WP-45). This client writes only location reminders; the other kinds'
    /// fields (`fire_at`, `offset_minutes`) are written only by a due or deadline change
    /// (``reminderNotRecomputable``, ``deadlineReminder``).
    case notLocationReminder
    /// A location reminder upstream would refuse (WP-45): a radius outside 100…5000, or a
    /// stored `fire_at` or offset on it. Upstream docs/sync.md v1.15.0: a batch "whose
    /// result would give a location kind a `fire_at` or `offset_minutes` … has those four
    /// fields' ops of that reminder refused with reason `invalid_reminder`".
    case invalidLocationReminder
    /// Giving a repeating series a time sector (issue #166). Upstream
    /// openspec/specs/time-sectors/spec.md v1.15.0, "One when at a time": "A repeating task
    /// SHALL NOT be given a sector from the app"; the When editor says "Repeating tasks keep
    /// a date". Clearing a series' sector is allowed.
    case recurringSector
    /// Moving a repeating series onto a date that already has one of its occurrence
    /// records, done, skipped or moved (issue #221). Upstream web/src/lib/seriesDates.ts
    /// v1.15.0: "A series is never moved onto one of its own records … every date action
    /// checks first and says why" ("{date}: already done", "{date} was skipped", "{date}
    /// was moved").
    case seriesDateTaken
    /// Changing a task of a project the user may only view (issue #159). "Viewers write
    /// nothing in the project, except comments" and their own reminders, labels and
    /// `project_prefs` (upstream docs/sync.md v1.15.0, "Sharing scopes"; docs/roles-and-
    /// assignments.md: "For viewers, the project is read-only"). The server would refuse
    /// the write with `forbidden`. Reminders stay the user's own and are not refused.
    case readOnlyProject
    /// An estimate the server would refuse (issue #68): `estimate_minutes` is a whole number
    /// from 1 to 10,080 or null (``TaskItem/estimateRange``; docs/server-contract.md, "Task
    /// fields").
    case invalidEstimate
}

/// End-to-end encrypted values (upstream docs/sync.md, "Encrypted values"): a content
/// field of an encrypted account carries `"enc:v1:" + base64url(…)`.
public enum EncryptedValue {
    /// `true` for a value in the encrypted envelope (`enc:v<digits>:`). A later format
    /// version is treated as encrypted too: this client can read none of them.
    public static func isEncrypted(_ value: String?) -> Bool {
        guard let value, value.hasPrefix("enc:v") else { return false }
        let rest = value.dropFirst("enc:v".count)
        let digits = rest.prefix { $0.isASCII && $0.isNumber }
        return !digits.isEmpty && rest.dropFirst(digits.count).first == ":"
    }
}

extension TaskItem {
    /// The task is a repeating series (`recurrence` set).
    public var isRecurring: Bool { serverFacts.recurrence != nil }

    /// The task is an occurrence record of a series (`series_id` set).
    public var isOccurrence: Bool { serverFacts.seriesID != nil }

    /// The task is a skipped occurrence record: `completed_at` and `skipped` ("done
    /// (`completed_at`) or skipped (`completed_at` and `skipped`)", upstream docs/sync.md
    /// v1.15.0, "Recurring tasks"). It is not a completion (``CompletedList/isCompletion(_:)``);
    /// Search still finds it and shows it as skipped (issue #417). A record reopened since
    /// (`completed_at` null) is an open occurrence, whatever `skipped` holds.
    public var isSkippedOccurrence: Bool { isCompleted && !isDeleted && serverFacts.isSkipped }

    /// The title is end-to-end encrypted: show a placeholder, not the raw value.
    public var isTitleEncrypted: Bool { EncryptedValue.isEncrypted(title) }

    /// The note is end-to-end encrypted: show a placeholder, not the raw value.
    public var areNotesEncrypted: Bool { EncryptedValue.isEncrypted(notes) }

    /// The note can be edited as text: it is not a mergeable document and not
    /// encrypted. Otherwise the note is read-only in this client.
    public var canEditNotes: Bool { !serverFacts.hasNoteDocument && !areNotesEncrypted }

    /// The title can be edited (it is not encrypted).
    public var canEditTitle: Bool { !isTitleEncrypted }

    /// The task can be completed or reopened here. An open series is completed through
    /// the server (``OccurrenceAction``), which needs its due date
    /// (``currentOccurrence``); a series that ended (completed) is reopened like any task.
    /// An occurrence record, done or skipped, can be reopened (issue #221).
    public var canChangeCompletion: Bool {
        if isRecurring { return isCompleted || canActOnOccurrence }
        return true
    }

    /// The due date can be changed here. A reminder that cannot be recomputed, or a date
    /// that has a record of the series (``UnsupportedWrite/seriesDateTaken``), can still
    /// refuse the change when it is performed.
    public var canChangeDue: Bool {
        if isOccurrence, serverFacts.occurrenceDate == nil { return false }
        return true
    }

    /// The task can be deleted here (occurrence records cannot).
    public var canDelete: Bool { !isOccurrence }

    /// The task's repeat rule can be set, changed or stopped here (issue #312,
    /// ``Command/setRepeat(_:to:today:id:)``): an open task that is not an occurrence
    /// record. A record stands for one date of its series ("Edit or move the record
    /// freely", upstream docs/recurrence.md v1.15.0) and the series' rule is edited on the
    /// series; a done task has no next date to repeat from.
    public var canEditRepeat: Bool { !isOccurrence && !isCompleted }

    /// The task can be parked in Someday here. Every task can since issue #221: parking a
    /// repeating series ends it (``Command/endingSeries(current:)``). A start date, the
    /// deadline and This Evening can be changed on every task; a reminder of unknown or
    /// unclear kind can still refuse a deadline change when it is performed
    /// (``UnsupportedWrite/deadlineReminder``).
    public var canPark: Bool { true }

    /// The task can be given a time sector here (a repeating series cannot:
    /// ``UnsupportedWrite/recurringSector``). Its sector can always be cleared, and its part
    /// of the day always set.
    public var canPlanSector: Bool { !isRecurring }

    /// Why `command` cannot be performed on this task (its current state), or `nil`
    /// when it can. Checks only what the task itself knows; the repository adds checks
    /// that need other entities (open occurrence records, reminders).
    public func unsupportedWrite(for command: Command) -> UnsupportedWrite? {
        switch command {
        case .create:
            // A create over a tombstone only clears `deleted_at` (``Command/apply(to:at:)``);
            // a new task's own values are checked by ``unsupportedNewTask``.
            return nil
        case .complete:
            // An open series moves on through the server (``OccurrenceAction``); the
            // repositories send a `complete` of a series that way, never as a field write.
            return isRecurring ? .recurringCompletion : nil
        case .uncomplete:
            // A series that ended is reopened like a plain task (upstream web/src/lib/ops.ts
            // v1.15.0, `setTaskCompleted`); a record, done or skipped, becomes an open
            // occurrence of its date and the series stays where it is (docs/recurrence.md:
            // "Reopen an occurrence record and it becomes an open occurrence of its date
            // again; the series is not moved back").
            return nil
        case let .update(_, _, changes):
            if changes.title != nil, !canEditTitle { return .encryptedValue }
            if changes.notes != nil {
                if areNotesEncrypted { return .encryptedValue }
                if serverFacts.hasNoteDocument { return .noteDocument }
            }
            if let sector = changes.sector, sector.new != nil, isRecurring { return .recurringSector }
            if changes.due != nil, isOccurrence, serverFacts.occurrenceDate == nil {
                return .occurrenceWithoutDateDueChange
            }
            // A series' due change and Someday are plain writes since issue #221, with the
            // fields ``Command/resolved(current:)`` adds; the repository refuses a date that
            // has one of the series' records (``UnsupportedWrite/seriesDateTaken``).
            if let location = changes.location {
                if let refusal = unsupportedLocationChange(to: location.new) { return refusal }
            }
            if let estimate = changes.estimateMinutes, !Self.isWritableEstimate(estimate.new) {
                return .invalidEstimate
            }
            // `deadline`, a start date and `evening` are plain writes on every task: on a
            // series "Every other edit … applies to the series, because the series is the
            // task", and they are not among the fields carried to open occurrence records
            // ("Notes, dates and done or skipped records never change this way"; "This
            // Evening stays on the series"), upstream docs/recurrence.md v1.15.0. An
            // occurrence record is a task of its own: "Edit or move the record freely".
            // `day_part` likewise (issue #166): "The part SHALL be kept when … a recurring
            // task or habit advances" (openspec/specs/day-parts/spec.md v1.15.0).
            return nil
        case .move:
            return nil
        case .delete:
            return isOccurrence ? .occurrenceDelete : nil
        case .addReminder, .updateReminder, .deleteReminder:
            // Checked against the reminder: ``Reminder/unsupportedWrite(for:)``.
            return nil
        case .addComment:
            // A comment on a task of an encrypted account's personal scope would need an
            // encrypted body (``canBeCommented``).
            return isTitleEncrypted ? .encryptedValue : nil
        case .deleteComment:
            return nil
        }
    }

    /// Why this task's location cannot be set to `new` (WP-45), or `nil`.
    ///
    /// - The stored location is encrypted → ``UnsupportedWrite/encryptedValue``; it is
    ///   unreadable → ``UnsupportedWrite/locationNotReadable`` (the #77 rule: "Show
    ///   encrypted values as encrypted; never send them back").
    /// - `new` is encrypted or unreadable (a value this client did not make) →
    ///   ``UnsupportedWrite/encryptedValue`` or ``UnsupportedWrite/locationNotReadable``.
    /// - `new` is not valid → ``UnsupportedWrite/invalidLocation``.
    /// - The title or note is encrypted, so the account is end-to-end encrypted, and a
    ///   plaintext location would be stored readable on the server (docs/e2ee.md v1.15.0:
    ///   the task's `location` is "one ciphertext string") → ``UnsupportedWrite/encryptedValue``.
    public func unsupportedLocationChange(to new: TaskLocation?) -> UnsupportedWrite? {
        if let location {
            if location.isEncrypted { return .encryptedValue }
            if !location.isReadable { return .locationNotReadable }
        }
        guard let new else { return nil }
        return Self.unsupportedLocation(new, encryptedAccount: isTitleEncrypted || areNotesEncrypted)
    }

    /// Why a new task with these values cannot be created here (WP-45: its location; issue
    /// #68: its estimate), or `nil`.
    public var unsupportedNewTask: UnsupportedWrite? {
        guard Self.isWritableEstimate(estimateMinutes) else { return .invalidEstimate }
        guard let location else { return nil }
        return Self.unsupportedLocation(location, encryptedAccount: isTitleEncrypted || areNotesEncrypted)
    }

    /// No estimate, or one the server takes (``TaskItem/estimateRange``).
    private static func isWritableEstimate(_ minutes: Int?) -> Bool {
        minutes == nil || validEstimate(minutes) != nil
    }

    private static func unsupportedLocation(_ location: TaskLocation, encryptedAccount: Bool) -> UnsupportedWrite? {
        if location.isEncrypted { return .encryptedValue }
        if !location.isReadable { return .locationNotReadable }
        if !location.isValidForWriting { return .invalidLocation }
        if encryptedAccount { return .encryptedValue }
        return nil
    }
}

extension Due {
    /// The instant a relative reminder counts from (upstream docs/sync.md v1.15.0,
    /// "Reminders": "the task's due time plus the offset, a date-only due counting as
    /// 09:00 in the computing device's time zone and a zoned due counting as its own
    /// instant"). A floating time is read in `calendar`'s zone, the computing device's.
    /// `nil` for a zoned due whose zone this device does not know.
    public func reminderAnchor(in calendar: Calendar) -> Date? {
        if timeZoneIdentifier != nil, time != nil { return zonedInstant }
        return calendar.resolve(date, time ?? WallTime(hour: 9, minute: 0))
    }
}

extension CalendarDay {
    /// The instant a `deadline` reminder counts from, with this day as the task's
    /// deadline: 09:00 on it in `calendar`'s zone, the computing device's (upstream
    /// docs/sync.md v1.15.0, "Schema (v1)": a `deadline` reminder "fires at 09:00 local on
    /// the task's deadline plus the offset"; `offset_minutes` counts "from 09:00 on the
    /// deadline for `deadline`"; docs/reminders.md: "in your device's time zone").
    public func deadlineReminderAnchor(in calendar: Calendar) -> Date? {
        calendar.resolve(self, WallTime(hour: 9, minute: 0))
    }
}
