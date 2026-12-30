import Foundation
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

// The field mapping (`TaskField`, `JSONCoding`) lives in OpenTodoSync, which
// materializes pulled ops through the same mapping (WP-30).

/// How each ``Command`` becomes field ops (server-contract.md, sections 3 and 5): one op
/// per field, every op with its own ID generated here once and then persisted in the
/// outbox (the store never changes it; retries resend it).
///
/// Writes the server treats differently (a repeating series' completion, a note
/// document, an encrypted value, …) never get here: ``Command/apply(to:at:)`` and
/// ``WriteSafety`` refuse them first (issue #77).
enum CommandOps {
    /// The fields `command` writes.
    ///
    /// - `create`: every modelled field, plus `deleted_at: null`; the planning fields
    ///   (`deadline`, `start`, `evening`, WP-27b; `day_part`, `sector`, WP-27c) and
    ///   `workspace_id` (issue #196) and `assignee_id` (issue #159) only when they are set,
    ///   because a new
    ///   task's registers start at their schema defaults ("or null"; `evening` "boolean,
    ///   default false", upstream docs/sync.md v1.15.0, "Schema (v1)"). Over a tombstone
    ///   (the undo of a delete, `restoring`) only `deleted_at: null`: "restore writes
    ///   `deleted_at: null`" (docs/sync.md, "Deletes"), so the stored values, a note
    ///   document's projection or an encrypted title included, are never sent again.
    /// - `complete` / `uncomplete`: `completed_at` (a number or `null`), plus
    ///   `completed_by: null` (``ops(for:previous:updated:)``).
    /// - `update`: the fields it holds (the changed ones; a part of the day always writes
    ///   both `day_part` and `evening`, ``Command/setPartOfDay(_:to:id:)``).
    /// - `move`: `project_id`, `section_id` and `parent_id` together, in one batch, plus
    ///   `workspace_id` when the move carries one (``TaskPlacement/workspace``, issue #196)
    ///   and `position` when it carries one (``TaskPlacement/position``, a drop into another
    ///   section at a place, issue #336).
    /// - `delete`: `deleted_at`.
    /// - reminder commands: no task field (``reminderOps(for:restoring:updated:)``).
    static func fields(of command: Command, restoring: Bool = false) -> [TaskField] {
        switch command {
        case let .create(_, task):
            restoring
                ? [.deletedAt]
                : [
                    .title, .description, .due, .priority, .labels, .projectID, .sectionID, .parentID, .position,
                    .createdAt, .completedAt, .deletedAt, .deadline, .start, .evening, .location, .dayPart, .sector,
                    .workspaceID, .assigneeID, .estimateMinutes,
                ].filter { $0.isWritten(creating: task) }
        case .complete, .uncomplete:
            [.completedAt]
        case let .update(_, _, changes):
            [
                changes.title.map { _ in TaskField.title },
                changes.notes.map { _ in .description },
                changes.due.map { _ in .due },
                changes.priority.map { _ in .priority },
                changes.labelIDs.map { _ in .labels },
                changes.position.map { _ in .position },
                changes.deadline.map { _ in .deadline },
                changes.start.map { _ in .start },
                changes.evening.map { _ in .evening },
                changes.location.map { _ in .location },
                changes.dayPart.map { _ in .dayPart },
                changes.sector.map { _ in .sector },
                changes.assignee.map { _ in .assigneeID },
                changes.estimateMinutes.map { _ in .estimateMinutes },
            ].compactMap { $0 }
        case let .move(_, _, _, to):
            [.projectID, .sectionID, .parentID] + (to.workspace == nil ? [] : [.workspaceID])
                + (to.position == nil ? [] : [.position])
        case .delete:
            [.deletedAt]
        case .addReminder, .updateReminder, .deleteReminder, .addComment, .deleteComment:
            []
        }
    }

    /// The ops that send a reminder command (WP-45), with the values of `updated` (the
    /// reminder after the command was applied locally), on the entity `reminder`:
    /// - `addReminder`: `task_id`, `kind`, `radius_m`, `created_at` and `deleted_at: null` (as
    ///   a task create does, so re-adding a removed reminder clears its tombstone); a location reminder
    ///   has "never a `fire_at` or an offset" (upstream docs/sync.md v1.15.0), so those stay
    ///   at their default, null. Over a tombstone the server holds (`restoring`, the undo of
    ///   a removal) only `deleted_at: null`, as for tasks.
    /// - `updateReminder`: the changed fields only (`kind`, `radius_m`, `dismissed_at`).
    ///   Dismiss writes `dismissed_at` = now, arm again `dismissed_at: null`.
    /// - `deleteReminder`: `deleted_at`.
    static func reminderOps(for command: Command, restoring: Bool, updated: Reminder) -> [LocalOp] {
        var fields: [ReminderField]
        switch command {
        case .addReminder:
            fields = restoring ? [.deletedAt] : [.taskID, .kind, .radiusMeters, .createdAt, .deletedAt]
        case let .updateReminder(_, _, _, changes):
            fields = [
                changes.kind.map { _ in ReminderField.kind }, changes.radiusMeters.map { _ in .radiusMeters },
                changes.dismissedAt.map { _ in .dismissedAt },
            ].compactMap { $0 }
        case .deleteReminder:
            fields = [.deletedAt]
        default:
            fields = []
        }
        return fields.map { field in
            LocalOp(entity: .reminder(updated.id), field: field.rawValue, value: reminderValue(field, of: updated))
        }
    }

    /// The ops that send a comment command (issue #159), with the values of `updated` (the
    /// comment after the command was applied locally), on the entity `comment`:
    /// - `addComment`: `task_id` and `author_id` first ("they place and authorize the
    ///   comment"), then `body`, `parent_id`, `mentions`, `created_at`, `edited_at` and
    ///   `deleted_at`: the fields upstream's web app writes for a new comment
    ///   (web/src/lib/comments.ts v1.15.0, `createComment`; docs/sync.md "Schema (v1)",
    ///   `comment`). `mentions` is `[]`: this client mentions nobody yet. Over a tombstone
    ///   the server holds (`restoring`, the undo of a deletion) only `deleted_at: null`, as
    ///   for tasks; the server accepts it from the author.
    /// - `deleteComment`: `deleted_at` ("Delete sets `deleted_at`", docs/sync.md "Comments").
    static func commentOps(for command: Command, restoring: Bool, updated: TaskComment) -> [LocalOp] {
        func ms(_ date: Date?) -> Data { JSONCoding.encode(date.map(JSONCoding.milliseconds)) }
        var values: [(String, Data)]
        switch command {
        case .addComment where restoring:
            values = [("deleted_at", ms(nil))]
        case .addComment:
            values = [
                ("task_id", JSONCoding.encode(updated.taskID.rawValue)),
                ("author_id", JSONCoding.encode(updated.authorID)),
                ("body", JSONCoding.encode(updated.body)),
                ("parent_id", JSONCoding.encode(updated.parentID?.rawValue)),
                ("mentions", JSONCoding.encode([String]())),
                ("created_at", ms(updated.createdAt)),
                ("edited_at", ms(updated.editedAt)),
                ("deleted_at", ms(nil)),
            ]
        case .deleteComment:
            values = [("deleted_at", ms(updated.deletedAt))]
        default:
            values = []
        }
        return values.map { field, value in LocalOp(entity: .comment(updated.id), field: field, value: value) }
    }

    static func reminderOps(_ plan: DefaultReminder) -> [LocalOp] {
        plan.fields.map { field in
            LocalOp(
                entity: .reminder(plan.reminder.id), field: field.rawValue,
                value: reminderValue(field, of: plan.reminder))
        }
    }

    /// The wire value of a reminder field: strings, integers, Unix milliseconds or null.
    private static func reminderValue(_ field: ReminderField, of reminder: Reminder) -> Data {
        func ms(_ date: Date?) -> Data { JSONCoding.encode(date.map(JSONCoding.milliseconds)) }
        return switch field {
        case .taskID: JSONCoding.encode(reminder.taskID.rawValue)
        case .kind: JSONCoding.encode(reminder.kind?.rawValue)
        case .offsetMinutes: JSONCoding.encode(reminder.offsetMinutes)
        case .fireAt: ms(reminder.fireAt)
        case .radiusMeters: JSONCoding.encode(reminder.radiusMeters)
        case .deliveredAt: ms(reminder.deliveredAt)
        case .dismissedAt: ms(reminder.dismissedAt)
        case .createdAt: ms(reminder.createdAt)
        case .deletedAt: ms(reminder.deletedAt)
        }
    }

    /// The ops that send `command`, with the values of `updated` (the task after the
    /// command was applied locally). `restoring`: `command` is a create over a tombstone
    /// of a task the server holds (it has registers), so only `deleted_at` is written; a
    /// tombstone the server never saw (its create was undone before it was sent) is
    /// created in full.
    ///
    /// `complete` and `uncomplete` also write `completed_by: null`. Upstream schema
    /// (docs/sync.md v1.15.0): `completed_by` is "written in the same batch as
    /// `completed_at` (the signed-in account when completing, null when reopening); null
    /// when unknown". This client does not know the account ID, so it writes null and
    /// never leaves an earlier completer's ID on its own completion.
    static func ops(for command: Command, restoring: Bool, updated: TaskItem) -> [LocalOp] {
        var ops = fields(of: command, restoring: restoring).map { field in
            LocalOp(id: .generate(), entity: .task(updated.id), field: field.rawValue, value: field.value(of: updated))
        }
        if command.kind == .complete || command.kind == .uncomplete {
            ops.append(
                LocalOp(entity: .task(updated.id), field: "completed_by", value: JSONCoding.encode(String?.none)))
        }
        // Issue #312: a task created with a rule (Quick Add's Repeat chip or a typed repeat
        // phrase) writes it with the task, as upstream's quick add does.
        if case let .create(_, task) = command, !restoring, let rule = task.serverFacts.recurrence {
            ops.append(
                LocalOp(entity: .task(updated.id), field: TaskFactField.recurrence.rawValue,
                    value: JSONCoding.encode(rule)))
        }
        // Issue #221: a series that loses its due date stops repeating in the same batch
        // (``Command/endingSeries(current:)``), and the undo gives the rule back; issue #312: a
        // rule set, changed or stopped (``Command/setRepeat(_:to:today:id:)``). The rule
        // is a server fact, not a modelled field, so its op is written here.
        if case let .update(_, _, changes) = command, let recurrence = changes.recurrence {
            ops.append(
                LocalOp(entity: .task(updated.id), field: TaskFactField.recurrence.rawValue,
                    value: JSONCoding.encode(recurrence.new)))
        }
        return ops
    }
}
