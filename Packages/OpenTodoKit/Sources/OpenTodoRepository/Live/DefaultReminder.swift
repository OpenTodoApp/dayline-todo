import Foundation
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

/// The signed-in person's default on a manual scheduling change. Mirrors OpenTodo's
/// web/src/lib/defaultReminder.ts (v1.28.0). Sync, unlike REST, expects the client
/// to include the reminder in the task's batch. No preference means no reminder.
struct DefaultReminder {
    let reminder: Reminder
    let fields: [ReminderField]

    static func plan(
        user: UserID, previous: TaskItem?, updated: TaskItem, now: Date, calendar: Calendar,
        in tx: any LocalStoreTransaction
    ) throws -> DefaultReminder? {
        guard !user.rawValue.isEmpty, let due = updated.due, !updated.isCompleted, !updated.isDeleted else { return nil }
        let old = previous?.due
        if let old, (old.time == nil) == (due.time == nil) { return nil }
        guard let offset = try offset(for: due, in: tx),
            let anchor = due.reminderAnchor(in: calendar),
            try tx.fieldRegister(.task(updated.id), field: "habit")?.value != JSONCoding.encode(true)
        else { return nil }

        // Stable across devices, even when two of them schedule the same task offline.
        let id = ReminderID(NameID.make("default-reminder", user.rawValue + "\0" + updated.id.rawValue))
        let existing = try WriteSafety.currentReminder(id, in: tx)
        let oldOffset = try old.flatMap { try Self.offset(for: $0, in: tx) }
        let fields: [ReminderField]
        let createdAt: Date
        if let existing, !existing.isDeleted {
            // A change from day to time or back may move only an untouched default.
            guard existing.taskID == updated.id, existing.kind == .relative,
                let oldOffset, existing.offsetMinutes == oldOffset, oldOffset != offset
            else { return nil }
            createdAt = existing.createdAt ?? now
            fields = [.offsetMinutes, .fireAt, .deliveredAt, .dismissedAt]
        } else {
            // Also covers choosing a date and then a time when only timed tasks have a default.
            guard oldOffset == nil,
                try !tx.reminders(ofTask: updated.id).contains(where: {
                    !$0.isDeleted && ($0.kind == .relative || $0.kind == nil)
                })
            else { return nil }
            let registers = try tx.fieldRegisters(of: .reminder(id))
            if let existing {
                // Web Undo clears the offset explicitly. A deletion keeps its offset.
                // A missing or unreadable field is not evidence of Undo.
                guard old == nil, existing.taskID == updated.id, existing.kind == .relative,
                    existing.offsetMinutes == nil,
                    try tx.pendingOps(.entity(.reminder(id)), limit: nil).isEmpty,
                    registers.contains(where: {
                        $0.field == ReminderField.offsetMinutes.rawValue && $0.value == JSONCoding.encode(Int?.none)
                    })
                else { return nil }
            } else if !registers.isEmpty {
                return nil
            }
            createdAt = now
            fields = [.taskID, .kind, .offsetMinutes, .fireAt, .deliveredAt, .dismissedAt, .createdAt, .deletedAt]
        }
        let fire = anchor.addingTimeInterval(TimeInterval(offset * 60))
        guard fire.timeIntervalSince1970 > 0 else { return nil }
        return DefaultReminder(
            reminder: Reminder(
                id: id, taskID: updated.id, kind: .relative, offsetMinutes: offset,
                fireAt: fire, createdAt: createdAt),
            fields: fields)
    }

    private static func offset(for due: Due, in tx: any LocalStoreTransaction) throws -> Int? {
        let field = due.time == nil ? "reminder_default_dated" : "reminder_default_timed"
        guard let raw = try SyncedUserPreference.value(of: field, in: tx) else { return nil }
        let digits = raw.dropFirst(raw.hasPrefix("-") ? 1 : 0).utf8
        guard (1...7).contains(digits.count), digits.allSatisfy({ (48...57).contains($0) }),
            let minutes = Int(raw), Reminder.offsetRange.contains(minutes)
        else { return nil }
        return minutes
    }
}
