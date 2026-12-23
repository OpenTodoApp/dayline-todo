import Foundation

/// One user change to a task. Every write in the app is a `Command`.
///
/// Commands live in `OpenTodoModel` (not `OpenTodoRepository`) because the
/// persistence outbox and the sync engine store and push them too, and those modules
/// sit below the repository.
///
/// Every command carries a stable, client-generated ``id`` (see ``CommandID``) and
/// enough data to build its ``inverse``, which is how undo works:
///
/// | Command | Inverse |
/// |---|---|
/// | `create(task)` | `delete(task)` |
/// | `complete(at)` | `uncomplete(previouslyCompletedAt: at)` |
/// | `update(changes)` | `update(changes.inverse)` (old and new swapped) |
/// | `move(from, to)` | `move(to, from)` |
/// | `delete(task)` | `create(task)` (restores the deleted task) |
/// | `addReminder(reminder)` | `deleteReminder(reminder)` |
/// | `updateReminder(changes)` | `updateReminder(changes.inverse)` |
/// | `deleteReminder(reminder)` | `addReminder(reminder)` (restores it) |
/// | `addComment(comment)` | `deleteComment(comment)` |
/// | `deleteComment(comment)` | `addComment(comment)` (restores it) |
///
/// Deletes are tombstones, as on the server: `delete` sets ``TaskItem/deletedAt``,
/// and `create` over a tombstone restores the task as it is stored now (the sync engine
/// sends that as `deleted_at: null` only: "restore writes `deleted_at: null`", upstream
/// docs/sync.md, "Deletes").
///
/// Mapping to server operations (WP-30): `create` writes every modelled field, `update`
/// writes the changed fields (the planning fields `deadline`, `start` and `evening`
/// included: ``setDeadline(_:to:id:)``, ``setStart(_:to:id:)``,
/// ``setEvening(_:to:id:)``; the part of the day and the time sector, issue #166:
/// ``setPartOfDay(_:to:id:)``, ``setSector(_:to:id:)``), `complete`/`uncomplete` write `completed_at` and
/// `completed_by`, `move` writes `project_id`, `section_id` and `parent_id` in one batch
/// (and `position` when its placement carries one, issue #336), `delete` writes `deleted_at`. The location (WP-45) is one `update` field:
/// ``setLocation(_:to:id:)``, ``setLocation(_:toPlace:id:)``.
///
/// Reminder commands (WP-45) change one reminder of a task (a sync entity of its own):
/// `addReminder` writes the new reminder's fields, `updateReminder` the changed ones and
/// `deleteReminder` its `deleted_at`. This client adds and changes only location
/// reminders (`arrive`, `leave`): see ``Reminder/unsupportedWrite(for:)`` and
/// ``addLocationReminder(to:kind:radiusMeters:reminderID:at:id:)``.
///
/// Writes that are a different operation on the server (completing a repeating series,
/// editing a note document or an encrypted value, …) are refused with
/// ``CommandError/unsupported(_:_:)`` before any op exists (issue #77,
/// ``TaskItem/unsupportedWrite(for:)``).
///
/// `command.inverse.inverse == command` for every command, except that the undo of a
/// completion's undo no longer names the occurrence it was made for (``occurrence``).
public enum Command: Hashable, Sendable, Codable, Identifiable {
    /// Creates `task`. Its ID is generated on the device.
    case create(id: CommandID, task: TaskItem)
    /// Completes a task at `completedAt`.
    ///
    /// `occurrence` is the occurrence of a repeating task that the completion was made
    /// for: ``TaskItem/currentOccurrence`` of the task as the screen showed it
    /// (``complete(_:at:id:)``). A repository drops a completion whose occurrence the
    /// task as stored no longer stands on (``missesOccurrence(of:)``,
    /// ``CommandError/occurrenceMoved(_:)``, C-3): completed, skipped or moved on since,
    /// here or elsewhere. Completing the stored task instead would complete an occurrence
    /// the user never saw. `nil` for every other task, and in a completion stored before
    /// the field existed, which completes the task as stored, as it always did.
    case complete(id: CommandID, taskID: TaskID, completedAt: Date, occurrence: CalendarDay? = nil)
    /// Reopens a completed task. Carries the completion time it removes, so the
    /// inverse can restore it exactly.
    case uncomplete(id: CommandID, taskID: TaskID, previouslyCompletedAt: Date)
    /// Changes fields of a task. Each change carries the old and the new value.
    case update(id: CommandID, taskID: TaskID, changes: TaskChanges)
    /// Moves a task to another project, section or parent.
    case move(id: CommandID, taskID: TaskID, from: TaskPlacement, to: TaskPlacement)
    /// Deletes a task (sets a tombstone). Carries the whole task as it was, so the
    /// inverse can restore it exactly. The payload's ``TaskItem/deletedAt`` is the
    /// deletion time the command writes, or `nil` for the time it is performed
    /// (``delete(_:at:id:)``).
    case delete(id: CommandID, task: TaskItem)
    /// Adds `reminder` to its task (``Reminder/taskID``); over a tombstone it restores
    /// the reminder as stored now.
    case addReminder(id: CommandID, reminder: Reminder)
    /// Changes fields of a reminder of `taskID`.
    case updateReminder(id: CommandID, taskID: TaskID, reminderID: ReminderID, changes: ReminderChanges)
    /// Removes a reminder (sets its tombstone). Carries the reminder as it was, so the
    /// inverse can restore it.
    case deleteReminder(id: CommandID, reminder: Reminder)
    /// Writes a new comment on its task (``TaskComment/taskID``, issue #159); over a
    /// tombstone it restores the comment as stored now.
    case addComment(id: CommandID, comment: TaskComment)
    /// Deletes a comment (sets its tombstone). Carries the comment as it was, so the
    /// inverse can restore it.
    case deleteComment(id: CommandID, comment: TaskComment)

    public var id: CommandID {
        switch self {
        case let .create(id, _), let .delete(id, _): id
        case let .complete(id, _, _, _), let .uncomplete(id, _, _): id
        case let .update(id, _, _): id
        case let .move(id, _, _, _): id
        case let .addReminder(id, _), let .deleteReminder(id, _): id
        case let .updateReminder(id, _, _, _): id
        case let .addComment(id, _), let .deleteComment(id, _): id
        }
    }

    /// The task this command changes.
    public var taskID: TaskID {
        switch self {
        case let .create(_, task), let .delete(_, task): task.id
        case let .complete(_, taskID, _, _), let .uncomplete(_, taskID, _): taskID
        case let .update(_, taskID, _): taskID
        case let .move(_, taskID, _, _): taskID
        case let .addReminder(_, reminder), let .deleteReminder(_, reminder): reminder.taskID
        case let .updateReminder(_, taskID, _, _): taskID
        case let .addComment(_, comment), let .deleteComment(_, comment): comment.taskID
        }
    }

    /// The kind of command, without its data.
    public var kind: Kind {
        switch self {
        case .create: .create
        case .complete: .complete
        case .uncomplete: .uncomplete
        case .update: .update
        case .move: .move
        case .delete: .delete
        case .addReminder: .addReminder
        case .updateReminder: .updateReminder
        case .deleteReminder: .deleteReminder
        case .addComment: .addComment
        case .deleteComment: .deleteComment
        }
    }

    public enum Kind: String, Hashable, Sendable, Codable, CaseIterable {
        case create, complete, uncomplete, update, move, delete
        /// Reminder commands (WP-45).
        case addReminder, updateReminder, deleteReminder
        /// Comment commands (issue #159).
        case addComment, deleteComment

        /// A command that changes a reminder, not the task's own fields.
        public var isReminder: Bool { self == .addReminder || self == .updateReminder || self == .deleteReminder }

        /// A command that changes a comment, not the task's own fields.
        public var isComment: Bool { self == .addComment || self == .deleteComment }
    }

    /// The command that undoes this one.
    ///
    /// Its ID is derived deterministically (``Identifier/inverse``), which makes
    /// `inverse` an involution. A repository that sends an undo to the server must
    /// give it a fresh ID with ``withID(_:)``, so that a later redo is not dropped
    /// by the server as a duplicate of the original command.
    public var inverse: Command {
        switch self {
        case let .create(id, task):
            .delete(id: id.inverse, task: task)
        case let .delete(id, task):
            .create(id: id.inverse, task: task)
        case let .complete(id, taskID, completedAt, _):
            .uncomplete(id: id.inverse, taskID: taskID, previouslyCompletedAt: completedAt)
        case let .uncomplete(id, taskID, previouslyCompletedAt):
            .complete(id: id.inverse, taskID: taskID, completedAt: previouslyCompletedAt)
        case let .update(id, taskID, changes):
            .update(id: id.inverse, taskID: taskID, changes: changes.inverse)
        case let .move(id, taskID, from, to):
            .move(id: id.inverse, taskID: taskID, from: to, to: from)
        case let .addReminder(id, reminder):
            .deleteReminder(id: id.inverse, reminder: reminder)
        case let .deleteReminder(id, reminder):
            .addReminder(id: id.inverse, reminder: reminder)
        case let .updateReminder(id, taskID, reminderID, changes):
            .updateReminder(id: id.inverse, taskID: taskID, reminderID: reminderID, changes: changes.inverse)
        case let .addComment(id, comment):
            .deleteComment(id: id.inverse, comment: comment)
        case let .deleteComment(id, comment):
            .addComment(id: id.inverse, comment: comment)
        }
    }

    /// The same command with another ID.
    public func withID(_ newID: CommandID) -> Command {
        switch self {
        case let .create(_, task): .create(id: newID, task: task)
        case let .delete(_, task): .delete(id: newID, task: task)
        case let .complete(_, taskID, at, occurrence):
            .complete(id: newID, taskID: taskID, completedAt: at, occurrence: occurrence)
        case let .uncomplete(_, taskID, at):
            .uncomplete(id: newID, taskID: taskID, previouslyCompletedAt: at)
        case let .update(_, taskID, changes): .update(id: newID, taskID: taskID, changes: changes)
        case let .move(_, taskID, from, to): .move(id: newID, taskID: taskID, from: from, to: to)
        case let .addReminder(_, reminder): .addReminder(id: newID, reminder: reminder)
        case let .deleteReminder(_, reminder): .deleteReminder(id: newID, reminder: reminder)
        case let .updateReminder(_, taskID, reminderID, changes):
            .updateReminder(id: newID, taskID: taskID, reminderID: reminderID, changes: changes)
        case let .addComment(_, comment): .addComment(id: newID, comment: comment)
        case let .deleteComment(_, comment): .deleteComment(id: newID, comment: comment)
        }
    }

    /// Applies this command to the current local state of its task.
    ///
    /// - Parameters:
    ///   - current: the task as stored now (possibly a tombstone), or `nil` if it
    ///     does not exist locally.
    ///   - now: the time recorded as `deletedAt` by a `delete` without a time of its own
    ///     (``delete(_:at:id:)``).
    /// - Returns: the new state of the task. A reminder command leaves the task as it is
    ///   (it needs the task to exist and not be deleted); its reminder's new state comes
    ///   from ``applyToReminder(_:at:)``.
    /// - Throws: ``CommandError`` if the command does not fit the current state, or
    ///   ``CommandError/unsupported(_:_:)`` if this client may not make that write
    ///   (``TaskItem/unsupportedWrite(for:)``).
    public func apply(to current: TaskItem?, at now: Date) throws(CommandError) -> TaskItem {
        if case let .create(_, task) = self {
            if let current {
                guard current.isDeleted else { throw .taskAlreadyExists(task.id) }
                // Restore: the stored values (pulled changes, server facts) stay.
                var restored = current
                restored.deletedAt = nil
                return restored
            }
            if let refusal = task.unsupportedNewTask { throw .unsupported(task.id, refusal) }
            var created = task
            created.deletedAt = nil
            return created
        }
        guard var task = current, !task.isDeleted else { throw .taskNotFound(taskID) }
        if let refusal = task.unsupportedWrite(for: self) { throw .unsupported(taskID, refusal) }
        switch self {
        case .create:
            break
        case let .delete(_, deleted):
            task.deletedAt = deleted.deletedAt ?? now
        case let .complete(_, _, completedAt, _):
            task.completedAt = completedAt
        case .uncomplete:
            task.completedAt = nil
        case let .update(_, _, changes):
            changes.apply(to: &task)
        case let .move(_, _, _, to):
            task.placement = to
        case .addReminder, .updateReminder, .deleteReminder, .addComment, .deleteComment:
            break
        }
        return task
    }
}

extension Command {
    // Builders that take the old values from the current task, so the inverse is
    // always exact. Prefer these over the raw cases in feature code.

    /// Completes `task`, the task as the screen showed it, at `date`; a repeating task's
    /// completion names the occurrence it stood on (``occurrence``).
    public static func complete(_ task: TaskItem, at date: Date, id: CommandID = .generate()) -> Command {
        .complete(id: id, taskID: task.id, completedAt: date, occurrence: task.currentOccurrence)
    }

    /// The occurrence of a repeating task that a `complete` was made for (see the case);
    /// `nil` for every other command.
    public var occurrence: CalendarDay? {
        guard case let .complete(_, _, _, occurrence) = self else { return nil }
        return occurrence
    }

    /// `true` for a completion made for an occurrence (``occurrence``) that `current`, the
    /// task as stored now, no longer stands on: completed, skipped or moved on since, ended,
    /// or no longer repeating. A repository drops such a completion and writes nothing
    /// (``CommandError/occurrenceMoved(_:)``, C-3). `false` for every other command, and
    /// for a task that is gone or deleted: the write reports that.
    public func missesOccurrence(of current: TaskItem?) -> Bool {
        guard let occurrence, let current, !current.isDeleted else { return false }
        return current.currentOccurrence != occurrence
    }

    /// Reopens `task`, or `nil` if it is not completed.
    public static func uncomplete(_ task: TaskItem, id: CommandID = .generate()) -> Command? {
        guard let completedAt = task.completedAt else { return nil }
        return .uncomplete(id: id, taskID: task.id, previouslyCompletedAt: completedAt)
    }

    /// Changes `task` into `edited` (the fields of ``TaskChanges``), or `nil` if
    /// none of those fields differ. The rules of ``resolved(current:)`` apply: a due date
    /// given to a task in Someday also takes it out of Someday, and a due date, a start
    /// date or Someday given to a task with a time sector also clears the sector.
    public static func update(_ task: TaskItem, to edited: TaskItem, id: CommandID = .generate()) -> Command? {
        let changes = TaskChanges(from: task, to: edited)
        guard !changes.isEmpty else { return nil }
        return Command.update(id: id, taskID: task.id, changes: changes).resolved(current: task)
    }

    /// Moves `task` to `placement`, or `nil` if it is already there. A placement with a
    /// ``TaskPlacement/position`` (issue #336) also moves the task to that place in its
    /// list; the command then carries the task's old position, so its inverse puts it back.
    public static func move(_ task: TaskItem, to placement: TaskPlacement, id: CommandID = .generate()) -> Command? {
        var from = task.placement
        if placement.position != nil { from.position = task.position }
        guard from != placement else { return nil }
        return .move(id: id, taskID: task.id, from: from, to: placement)
    }

    /// Moves `task` to the top level of `project` (`nil`: no project), leaving its
    /// section and parent; or `nil` if it is already there.
    public static func move(_ task: TaskItem, toProject project: ProjectID?, id: CommandID = .generate()) -> Command? {
        move(task, to: TaskPlacement(projectID: project), id: id)
    }

    /// Assigns `task` to `user`, or unassigns it (`nil`); `nil` when it already is (issue
    /// #159). The server decides who may be assigned: "a current member of the task's shared
    /// project, or the author for a task in a personal scope; otherwise the op is refused
    /// with reason `not_a_member`", and viewers are refused with `forbidden` (upstream
    /// docs/sync.md v1.15.0, "Sharing scopes"). ``Team/assigneeChoices(for:)`` lists who
    /// may be.
    public static func assign(_ task: TaskItem, to user: UserID?, id: CommandID = .generate()) -> Command? {
        guard task.assigneeID != user else { return nil }
        let change = FieldChange(old: task.assigneeID, new: user)
        return .update(id: id, taskID: task.id, changes: TaskChanges(assignee: change))
    }

    /// Deletes `task` at `date`, or at the time the command is performed (`nil`).
    ///
    /// A deletion of several tasks that belong together (a parent with its subtree, issue
    /// #148) gives each command the same `date`, so they share one `deleted_at`: upstream's
    /// Trash restores with a parent only the descendants deleted at the same time
    /// (docs/server-contract.md, "Nesting and sections"). The time travels in the
    /// payload's ``TaskItem/deletedAt``, which is the only part of the payload a delete
    /// writes; the inverse `create` ignores it (it clears `deleted_at`), and its own
    /// inverse, the redo, carries the same time again, so `inverse.inverse` stays equal.
    public static func delete(_ task: TaskItem, at date: Date? = nil, id: CommandID = .generate()) -> Command {
        var deleted = task
        deleted.deletedAt = date
        return .delete(id: id, task: deleted)
    }

    // Planning fields (WP-27b). Each is an `update`, so its inverse restores the old values
    // exactly.

    /// Sets or clears (`nil`) the deadline of `task`, or `nil` if it is already that.
    public static func setDeadline(_ task: TaskItem, to deadline: CalendarDay?, id: CommandID = .generate())
        -> Command?
    {
        var edited = task
        edited.deadline = deadline
        return update(task, to: edited, id: id)
    }

    /// Sets or clears (`nil`) the estimate of `task` in minutes (issue #68), or `nil` if it
    /// is already that. Writes `estimate_minutes` alone: the due date, its time and the
    /// deadline stay. A value outside ``TaskItem/estimateRange`` is refused when performed
    /// (``UnsupportedWrite/invalidEstimate``).
    ///
    /// The estimate is among the fields upstream carries to a series' open occurrence
    /// records (docs/recurrence.md v1.15.0, "Completing, skipping and editing"), which this
    /// client does not do: with such records the repository refuses it
    /// (``UnsupportedWrite/recurringSeriesWithOpenOccurrences``).
    public static func setEstimate(_ task: TaskItem, to minutes: Int?, id: CommandID = .generate()) -> Command? {
        var edited = task
        edited.estimateMinutes = minutes
        return update(task, to: edited, id: id)
    }

    /// Sets the start of `task`: Someday (``StartValue/someday``), a start date, or none
    /// (`nil`); or `nil` if it is already that.
    ///
    /// Someday also clears the due date, as the official app does: "**Someday** parks the
    /// task: … and its due date is cleared (a repeating task stops repeating)" (upstream
    /// docs/deadlines-and-start-dates.md v1.15.0). Both fields are one `update`, so they
    /// are sent in one batch (with the due change's reminder ops, see the repository) and
    /// undo restores both. The REST API alone would not do this ("unlike the app, it does
    /// not clear `due` when parking", docs/api.md). Parking a repeating series also ends
    /// it (``endingSeries(current:)``, issue #221). A start date, or leaving Someday,
    /// writes only `start`: a cleared due date does not come back.
    public static func setStart(_ task: TaskItem, to start: StartValue?, id: CommandID = .generate()) -> Command? {
        var edited = task
        edited.start = start
        if start == .someday { edited.due = nil }
        return update(task, to: edited, id: id)
    }

    /// Sets, changes or stops (`nil`) the repeat rule of `task` (issue #312), or `nil` if
    /// nothing changes. Upstream web/src/lib/ops.ts v1.15.0, `setRecurrence` without the
    /// panel's "This and following" or "Also past ones" scopes: one plain write of
    /// `recurrence`, and, for a task without a due date, `due` = the rule's first
    /// occurrence on or after `today` ("A rule set on a task without a due date gives it
    /// one: the first matching date from today on", docs/recurrence.md). The rule is
    /// stored in the form a 1.0 client reads for that due date (``RepeatRule/stored(due:)``).
    /// Stopping writes `recurrence: null` and keeps the due date. A Someday task is
    /// brought back and a time sector cleared by the due date, as every dated change does
    /// (``resolved(current:)``).
    ///
    /// The recurrence is not among the fields carried to a series' open occurrence records
    /// ("A change of the title, priority, labels, section, estimate, time and zone,
    /// assignee or location", docs/recurrence.md "Completing, skipping and editing"), so a
    /// new rule changes the series only.
    public static func setRepeat(
        _ task: TaskItem, to rule: RepeatRule?, today: CalendarDay, id: CommandID = .generate()
    ) -> Command? {
        var edited = task
        if let rule {
            let due = task.due ?? .allDay(rule.firstOccurrence(onOrAfter: today))
            edited.due = due
            edited.serverFacts.recurrence = rule.stored(due: due.date)
        } else {
            edited.serverFacts.recurrence = nil
        }
        return update(task, to: edited, id: id)
    }

    /// This command with the rules that add fields to an `update`, judged on `current`,
    /// the task as stored now: ``bringingBackFromSomeday(current:)``,
    /// ``clearingSector(current:)``, ``movingSeriesDates(current:)`` and
    /// ``endingSeries(current:)``. Both repositories apply it again when a command is
    /// performed, so a command built from a stale copy of the task is resolved the same
    /// way; the log keeps the resolved command, so undo restores every field it wrote. An
    /// undo (an inverse) is never resolved again: it writes back exactly what the command
    /// changed, as upstream's undo does (web/src/lib/ops.ts v1.15.0, `mutateMany`: "if
    /// (!opts.restore) changes = await withSectorClears(changes)").
    public func resolved(current: TaskItem?) -> Command {
        bringingBackFromSomeday(current: current).clearingSector(current: current)
            .movingSeriesDates(current: current).endingSeries(current: current)
    }

    /// This command with the rule that a repeating series keeps its dates together
    /// (issue #221): an `update` that moves the due date of `current`, a series with a due
    /// date, to another day also moves its deadline and a start date by the same number
    /// of days, unless it changes them itself. Someday, the time and This Evening stay as
    /// they are.
    ///
    /// Upstream web/src/lib/seriesDates.ts v1.15.0, `duePatch`: "A series' new due with its
    /// start and deadline moved by the same days, as the series moves on; other tasks get
    /// the due alone", through `moveDates` (web/src/lib/recurring.ts: "A start date moves
    /// the same way; evening stays on the series"). All fields are one `update`, so undo
    /// puts every date back.
    public func movingSeriesDates(current: TaskItem?) -> Command {
        guard case let .update(id, taskID, changes) = self, let current, current.isRecurring,
            let old = current.due?.date, let new = changes.due?.new?.date, old != new
        else { return self }
        let days = old.days(until: new)
        var resolved = changes
        if changes.deadline == nil, let deadline = current.deadline {
            resolved.deadline = FieldChange(old: deadline, new: deadline.adding(days: days))
        }
        if changes.start == nil, case let .date(start)? = current.start {
            resolved.start = FieldChange(old: .date(start), new: .date(start.adding(days: days)))
        }
        return .update(id: id, taskID: taskID, changes: resolved)
    }

    /// This command with the rule that a repeating series without a due date stops
    /// repeating (issue #221): an `update` that clears the due date of `current`, a series,
    /// also clears its rule (`recurrence: null`), unless it changes the rule itself. Parking
    /// a series in Someday clears its due date (``setStart(_:to:id:)``), so it ends the
    /// series the same way.
    ///
    /// Upstream web/src/lib/ops.ts v1.15.0, `fullPatch`: "A recurrence rule needs a due
    /// date; clearing the date ends the repetition"; docs/recurrence.md: "Parking a
    /// repeating task in Someday clears its due date and so ends the repetition". Both
    /// fields are one `update`: the inverse gives the rule and the date back.
    public func endingSeries(current: TaskItem?) -> Command {
        guard case let .update(id, taskID, changes) = self, let rule = current?.serverFacts.recurrence,
            let due = changes.due, due.new == nil, changes.recurrence == nil
        else { return self }
        var resolved = changes
        resolved.recurrence = FieldChange(old: rule, new: nil)
        return .update(id: id, taskID: taskID, changes: resolved)
    }

    /// This command with the rule that a due date brings a task back from Someday (issue
    /// #101): an `update` that sets a due date (not one that clears it) on `current`, a
    /// task in Someday, also clears `start`, unless it changes `start` itself. Upstream
    /// docs/deadlines-and-start-dates.md v1.15.0: "**Someday** parks the task: … and its
    /// due date is cleared (a repeating task stops repeating). Giving it a due date or a
    /// start date brings it back."
    ///
    /// Both fields are then one `update`: they are sent in one batch with the same
    /// timestamp and device, and the inverse puts the task back into Someday without its
    /// due date. Every other command is returned as it is. Repositories apply this again
    /// to the stored task when a command is performed, so a stale copy of the task in the
    /// UI cannot leave a dated task parked.
    public func bringingBackFromSomeday(current: TaskItem?) -> Command {
        guard case let .update(id, taskID, changes) = self, current?.start == .someday,
            let due = changes.due, due.new != nil, changes.start == nil
        else { return self }
        var resolved = changes
        resolved.start = FieldChange(old: .someday, new: nil)
        return .update(id: id, taskID: taskID, changes: resolved)
    }

    /// This command with the "one when at a time" rule (issue #166): an `update` that
    /// gives `current`, a task with a time sector, a due date, a start date or Someday
    /// (a `due` or `start` that is not `nil`) also clears the sector, unless it changes
    /// the sector itself. Clearing a due date or a start, and a deadline, leave the sector
    /// alone.
    ///
    /// Upstream openspec/specs/time-sectors/spec.md v1.15.0, "One when at a time":
    /// "setting a do-on date, a start date or Someday from the app SHALL clear the sector
    /// in the same batch. The deadline, its reminders, the estimate and the labels SHALL be
    /// kept." The app's code (web/src/lib/sectorWrites.ts v1.15.0, `withSectorClears`):
    /// "The batch with `sector: ''` added to every task change that dates a task holding a
    /// sector and does not write the sector itself. Tasks without a sector get no op",
    /// where a change dates a task when `due` is set and not null, or `start` is a
    /// non-empty string.
    ///
    /// Both fields are one `update`: one batch with the same timestamp and device, and the
    /// inverse puts the sector back and takes the date away. Every other command is
    /// returned as it is.
    public func clearingSector(current: TaskItem?) -> Command {
        guard case let .update(id, taskID, changes) = self, let sector = current?.sector, changes.sector == nil,
            changes.due?.new != nil || changes.start?.new != nil
        else { return self }
        var resolved = changes
        resolved.sector = FieldChange(old: sector, new: nil)
        return .update(id: id, taskID: taskID, changes: resolved)
    }

    // Part of the day and time sector (issue #166).

    /// Sets the part of the day of `task`: Morning, Afternoon, Evening (This Evening) or
    /// Any time (`nil`); or `nil` if it is already in that part. Writes `day_part` and
    /// `evening` together, always both, in one batch; the due date and its time stay as
    /// they are.
    ///
    /// Upstream openspec/specs/day-parts/spec.md v1.15.0, "Day part field": "Every client
    /// SHALL set a part by writing `day_part` and `evening` together in one batch (Morning:
    /// `morning`/false; Afternoon: `afternoon`/false; Evening: null/true; Any time:
    /// null/false)", so that per-field last-writer-wins converges on one part ("never
    /// Morning and Evening at once", scenario "Concurrent parts converge"). "Every other
    /// way of setting a part, and every other writer, SHALL leave the due time as it is"
    /// (same spec, "Setting the part of the day"; only the When editor's Do on row clears
    /// the time, which this client does not have yet). As upstream's `dayPartUndoable`
    /// (web/src/lib/undoActions.ts v1.15.0: "a task already in that part writes
    /// nothing"), nothing is written when the task's part (``TaskItem/partOfDay``) and its
    /// stored `day_part` already match the pair.
    ///
    /// A plain write on every task, a repeating series and an occurrence record included:
    /// "The part SHALL be kept when the task is rescheduled, when a recurring task or habit
    /// advances" (same requirement), and docs/recurrence.md v1.15.0 does not list the part
    /// among the fields carried to open occurrence records. It "is not content and is not
    /// encrypted". Whether day parts are on (Morning and Afternoon are offered only then,
    /// `user_prefs.day_parts`) is the screen's decision, not this command's.
    public static func setPartOfDay(_ task: TaskItem, to part: PartOfDay?, id: CommandID = .generate()) -> Command? {
        var changes = TaskChanges()
        changes.setPartOfDay(part, current: task)
        guard !changes.isEmpty else { return nil }
        return .update(id: id, taskID: task.id, changes: changes)
    }

    /// Puts `task` into This Evening (`true`) or Any time (`false`): ``setPartOfDay(_:to:id:)``
    /// with ``PartOfDay/evening`` or `nil`, so `day_part` is written with `evening`; or
    /// `nil` if it is already there.
    ///
    /// Upstream openspec/specs/day-parts/spec.md v1.15.0, "Setting the part of the day":
    /// "`Shift+E` SHALL keep toggling Evening. Each SHALL write the pairing of the Day part
    /// field requirement with Undo"; scenario "Evening from the keyboard": "the task moves
    /// to This Evening and its `day_part` is null". The app's This Evening toggle writes
    /// the same pair (web/src/lib/undoActions.ts v1.15.0, `eveningUndoable`). So `false` on
    /// a Morning task also clears Morning, as upstream; the lists offer it only on tasks in
    /// This Evening.
    public static func setEvening(_ task: TaskItem, to evening: Bool, id: CommandID = .generate()) -> Command? {
        setPartOfDay(task, to: evening ? .evening : nil, id: id)
    }

    /// Plans `task` for a time sector, or clears its sector (`nil`); `nil` if nothing
    /// changes.
    ///
    /// Setting a sector also clears the due date, the start (a date or Someday), This
    /// Evening and the part of the day, in the same batch; the deadline, the reminders and
    /// the labels stay. Only the fields that change are written. Clearing writes the
    /// sector alone. Upstream openspec/specs/time-sectors/spec.md v1.15.0, "One when at a
    /// time": "Setting a sector from the app SHALL write the sector and clear the do-on
    /// date, the start (date or Someday) and the evening flag in one batch … The deadline,
    /// its reminders, the estimate and the labels SHALL be kept"; and the app's code
    /// (web/src/lib/sectorWrites.ts v1.15.0, `sectorPatch`): "the sector, and the do-on
    /// date, the start, the evening flag and the part of the day cleared. Only fields that
    /// change are written; clearing (`''`) writes the sector alone." Undo restores every
    /// field ("one Undo restores the due date and clears the sector", scenario "Sector
    /// replaces a fake date").
    ///
    /// Clearing the due date writes the due rule's reminder ops in the same batch, as any
    /// due change does (docs/architecture.md, "Data safety"). "A repeating task SHALL NOT be
    /// given a sector from the app" (same requirement): refused when performed
    /// (``UnsupportedWrite/recurringSector``). A period is always one the server accepts
    /// (``TimeSector/Period`` checks the years, weeks, months and quarters).
    public static func setSector(_ task: TaskItem, to period: TimeSector.Period?, id: CommandID = .generate())
        -> Command?
    {
        let sector = period.map(TimeSector.init)
        var changes = TaskChanges()
        if task.sector != sector { changes.sector = FieldChange(old: task.sector, new: sector) }
        if sector != nil {
            if task.due != nil { changes.due = FieldChange(old: task.due, new: nil) }
            if task.start != nil { changes.start = FieldChange(old: task.start, new: nil) }
            if task.evening { changes.evening = FieldChange(old: true, new: false) }
            if task.dayPart != nil { changes.dayPart = FieldChange(old: task.dayPart, new: nil) }
        }
        guard !changes.isEmpty else { return nil }
        return .update(id: id, taskID: task.id, changes: changes)
    }

    // Location (WP-45). An `update` of one whole value, so its inverse writes the old
    // location back.

    /// Sets or clears (`nil`) the location of `task`, or `nil` if it is already that.
    ///
    /// Upstream v1.15.0 docs/api.md: "`location` … `{name?, address?, lat?, lon?,
    /// place_id?}` or null". A location this client cannot read, an encrypted one, or one
    /// that is not valid (``TaskLocation/isValidForWriting``) is refused when performed:
    /// ``TaskItem/unsupportedWrite(for:)``.
    public static func setLocation(_ task: TaskItem, to location: TaskLocation?, id: CommandID = .generate())
        -> Command?
    {
        var edited = task
        edited.location = location
        return update(task, to: edited, id: id)
    }

    /// Sets the location of `task` to a copy of the saved location `place` that stays
    /// linked to it: "A task location that has `place_id` shows that place's current
    /// name, address and point" (upstream openspec task-locations). The copy carries the
    /// place's values as they are now, so the task keeps them if the place is deleted.
    ///
    /// - Throws: ``CommandError/unsupported(_:_:)`` with
    ///   ``UnsupportedWrite/placeNotReadable`` when the place is deleted, encrypted or
    ///   unreadable: its values cannot be copied, and a bare `{"place_id"}` is a REST
    ///   shortcut the server resolves, not a sync value.
    public static func setLocation(_ task: TaskItem, toPlace place: Place, id: CommandID = .generate())
        throws(CommandError) -> Command?
    {
        guard let location = TaskLocation(copying: place) else { throw .unsupported(task.id, .placeNotReadable) }
        return setLocation(task, to: location, id: id)
    }
}

extension Identifier where Tag == CommandTag {
    private static var inverseSuffix: String { ":inverse" }

    /// The ID of the inverse command: appends `:inverse`, or removes it if present,
    /// so `id.inverse.inverse == id`.
    public var inverse: CommandID {
        if rawValue.hasSuffix(Self.inverseSuffix) {
            return CommandID(String(rawValue.dropLast(Self.inverseSuffix.count)))
        }
        return CommandID(rawValue + Self.inverseSuffix)
    }
}

/// A command that does not fit the local state, or an undo that cannot be done.
/// These are local consistency errors; network and server failures are ``AppError``.
public enum CommandError: Error, Hashable, Sendable {
    case taskNotFound(TaskID)
    case taskAlreadyExists(TaskID)
    /// A reminder command for a reminder that does not exist (or is deleted, or belongs
    /// to another task).
    case reminderNotFound(ReminderID)
    /// `addReminder` for a reminder that exists and is not deleted.
    case reminderAlreadyExists(ReminderID)
    /// A comment command for a comment that does not exist (or is deleted, or belongs to
    /// another task).
    case commentNotFound(CommentID)
    /// `addComment` for a comment that exists and is not deleted.
    case commentAlreadyExists(CommentID)
    case unknownCommand(CommandID)
    case alreadyUndone(CommandID)
    /// The write is a different operation on the server that this client does not
    /// implement yet, so it is refused and nothing is written (issue #77). The UI says
    /// so; the task stays as it is.
    case unsupported(TaskID, UnsupportedWrite)
    /// A completion made for an occurrence of a repeating task that the task as stored no
    /// longer stands on (``Command/missesOccurrence(of:)``, C-3): that occurrence was
    /// completed, skipped or moved on since, here or elsewhere, or another completion or skip
    /// of it is still being sent. Nothing was written. The change the user asked for was
    /// made or is no longer there to make, so a screen shows no failure for it. A skip, and
    /// Retry of an occurrence action that got no answer, are dropped the same way; an undo
    /// that finds the series ended or moved since is refused with it (issue #10).
    case occurrenceMoved(TaskID)
}

/// An old and a new value of one field.
public struct FieldChange<Value: Hashable & Sendable & Codable>: Hashable, Sendable, Codable {
    public var old: Value
    public var new: Value

    public init(old: Value, new: Value) {
        self.old = old
        self.new = new
    }

    /// Old and new swapped.
    public var inverse: FieldChange { FieldChange(old: new, new: old) }
}

/// Field changes of an `update` command. Only fields that change are set.
///
/// Covers the editable fields of ``TaskItem`` except completion, placement (project,
/// section, parent) and deletion, which have their own commands. On the server each field is its own
/// last-writer-wins register; `labelIDs` is replaced as a whole.
///
/// The planning fields `deadline`, `start` and `evening` (WP-27b) and `day_part` and
/// `sector` (issue #166) are plain fields here: each is one register on the server
/// (upstream docs/sync.md v1.15.0, "Schema (v1)"), and its inverse writes the old value
/// back, which is how their undo works. A change may hold a field whose old and new value
/// are the same: the repository still writes it, which is how a part of the day is always
/// written as the pair `day_part` and `evening` (``Command/setPartOfDay(_:to:id:)``).
public struct TaskChanges: Hashable, Sendable, Codable {
    package var scheduleReview: ScheduleReview?
    public var title: FieldChange<String>?
    public var notes: FieldChange<String?>?
    public var due: FieldChange<Due?>?
    public var priority: FieldChange<Int>?
    public var labelIDs: FieldChange<[LabelID]>?
    public var position: FieldChange<Double>?
    /// `deadline` (``TaskItem/deadline``).
    public var deadline: FieldChange<CalendarDay?>?
    /// `start` (``TaskItem/start``): Someday, a date, or `nil` for none.
    public var start: FieldChange<StartValue?>?
    /// `evening` (``TaskItem/evening``).
    public var evening: FieldChange<Bool>?
    /// `location` (``TaskItem/location``, WP-45): one whole value.
    public var location: FieldChange<TaskLocation?>?
    /// `day_part` (``TaskItem/dayPart``, issue #166). Written together with ``evening``:
    /// ``Command/setPartOfDay(_:to:id:)``.
    public var dayPart: FieldChange<DayPart?>?
    /// `sector` (``TaskItem/sector``, issue #166): ``Command/setSector(_:to:id:)``.
    public var sector: FieldChange<TimeSector?>?
    /// `recurrence` (``TaskServerFacts/recurrence``): cleared when a series loses its due
    /// date (``Command/endingSeries(current:)``, issue #221) and given back by that change's
    /// undo; set, changed or stopped with ``Command/setRepeat(_:to:today:id:)`` (issue #312).
    public var recurrence: FieldChange<String?>?
    /// `assignee_id` (``TaskItem/assigneeID``, issue #159): ``Command/assign(_:to:id:)``.
    public var assignee: FieldChange<UserID?>?
    /// `estimate_minutes` (``TaskItem/estimateMinutes``, issue #68):
    /// ``Command/setEstimate(_:to:id:)``.
    public var estimateMinutes: FieldChange<Int?>?

    public init(
        title: FieldChange<String>? = nil,
        notes: FieldChange<String?>? = nil,
        due: FieldChange<Due?>? = nil,
        priority: FieldChange<Int>? = nil,
        labelIDs: FieldChange<[LabelID]>? = nil,
        position: FieldChange<Double>? = nil,
        deadline: FieldChange<CalendarDay?>? = nil,
        start: FieldChange<StartValue?>? = nil,
        evening: FieldChange<Bool>? = nil,
        location: FieldChange<TaskLocation?>? = nil,
        dayPart: FieldChange<DayPart?>? = nil,
        sector: FieldChange<TimeSector?>? = nil,
        recurrence: FieldChange<String?>? = nil,
        assignee: FieldChange<UserID?>? = nil,
        estimateMinutes: FieldChange<Int?>? = nil
    ) {
        self.title = title
        self.notes = notes
        self.due = due
        self.priority = priority
        self.labelIDs = labelIDs
        self.position = position
        self.deadline = deadline
        self.start = start
        self.evening = evening
        self.location = location
        self.dayPart = dayPart
        self.sector = sector
        self.recurrence = recurrence
        self.assignee = assignee
        self.estimateMinutes = estimateMinutes
    }

    /// The changes that turn `old` into `new`.
    public init(from old: TaskItem, to new: TaskItem) {
        func change<V>(_ a: V, _ b: V) -> FieldChange<V>? {
            a == b ? nil : FieldChange(old: a, new: b)
        }
        self.init(
            title: change(old.title, new.title),
            notes: change(old.notes, new.notes),
            due: change(old.due, new.due),
            priority: change(old.priority, new.priority),
            labelIDs: change(old.labelIDs, new.labelIDs),
            position: change(old.position, new.position),
            deadline: change(old.deadline, new.deadline),
            start: change(old.start, new.start),
            evening: change(old.evening, new.evening),
            location: change(old.location, new.location),
            dayPart: change(old.dayPart, new.dayPart),
            sector: change(old.sector, new.sector),
            recurrence: change(old.serverFacts.recurrence, new.serverFacts.recurrence),
            assignee: change(old.assigneeID, new.assigneeID),
            estimateMinutes: change(old.estimateMinutes, new.estimateMinutes)
        )
    }

    public var isEmpty: Bool {
        title == nil && notes == nil && due == nil && priority == nil
            && labelIDs == nil && position == nil && deadline == nil && start == nil && evening == nil
            && location == nil && dayPart == nil && sector == nil && recurrence == nil && assignee == nil
            && estimateMinutes == nil
    }

    /// Sets `evening` and `dayPart` to the pair that stands for `part` (Morning:
    /// `morning`/false, Afternoon: `afternoon`/false, Evening: null/true, Any time:
    /// null/false), both always, unless `current` is already in that part with that stored
    /// `day_part` (then neither). See ``Command/setPartOfDay(_:to:id:)``.
    public mutating func setPartOfDay(_ part: PartOfDay?, current: TaskItem) {
        let pair = PartOfDay.fields(part)
        guard current.partOfDay != part || current.dayPart != pair.dayPart else { return }
        evening = FieldChange(old: current.evening, new: pair.evening)
        dayPart = FieldChange(old: current.dayPart, new: pair.dayPart)
    }

    /// Every change with old and new swapped.
    public var inverse: TaskChanges {
        TaskChanges(
            title: title?.inverse,
            notes: notes?.inverse,
            due: due?.inverse,
            priority: priority?.inverse,
            labelIDs: labelIDs?.inverse,
            position: position?.inverse,
            deadline: deadline?.inverse,
            start: start?.inverse,
            evening: evening?.inverse,
            location: location?.inverse,
            dayPart: dayPart?.inverse,
            sector: sector?.inverse,
            recurrence: recurrence?.inverse,
            assignee: assignee?.inverse,
            estimateMinutes: estimateMinutes?.inverse
        )
    }

    /// Writes the new values into `task`.
    public func apply(to task: inout TaskItem) {
        if let title { task.title = title.new }
        if let notes { task.notes = notes.new }
        if let due { task.due = due.new }
        if let priority { task.priority = priority.new }
        if let labelIDs { task.labelIDs = labelIDs.new }
        if let position { task.position = position.new }
        if let deadline { task.deadline = deadline.new }
        if let start { task.start = start.new }
        if let evening { task.evening = evening.new }
        if let location { task.location = location.new }
        if let dayPart { task.dayPart = dayPart.new }
        if let sector { task.sector = sector.new }
        if let recurrence { task.serverFacts.recurrence = recurrence.new }
        if let assignee { task.assigneeID = assignee.new }
        if let estimateMinutes { task.estimateMinutes = estimateMinutes.new }
    }
}
