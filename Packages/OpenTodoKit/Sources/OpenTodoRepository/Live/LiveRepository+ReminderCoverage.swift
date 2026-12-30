import Foundation
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

extension LiveRepository {
    /// What the server may ring for, and the cursor, from one read of the store. `nil` while the
    /// store does not have everything up to it (``CopyCompleteness``).
    ///
    /// It is deliberately wider than ``reminderSnapshot()``. A reminder that this device does not
    /// schedule but the server fires is in it too, for example of a task that this version cannot
    /// read, has not received yet or hides, or of a kind that it does not know.
    public nonisolated func reminderCoverageBasis() async throws -> ReminderCoverageBasis? {
        try await store.read { tx in
            guard try CopyCompleteness.isComplete(in: tx) else { return nil }
            var intervals: [String: ReminderCoverageBasis.Repetition] = [:]
            // This client neither shows nor writes the field, so only the register has it.
            for register in try tx.fieldRegisters(kind: .reminder, field: "repeat_minutes") {
                intervals[register.entity.id] = Self.interval(register.value)
            }
            var tasks: [TaskID: CoveredTask] = [:]
            var entries: [ReminderCoverageBasis.Entry] = []
            for reminder in try tx.liveReminders() where reminder.kind?.isLocation != true {
                guard let fireAt = reminder.fireAt else { continue }
                let task = try tasks[reminder.taskID] ?? CoveredTask(reminder.taskID, in: tx)
                tasks[reminder.taskID] = task
                guard task != .silent else { continue }
                var repetition = intervals[reminder.id.rawValue] ?? .none
                // The server takes a missing kind for a relative one.
                if task == .repeating, reminder.kind == .relative || reminder.kind == nil { repetition = .unknown }
                // Its time may come before the task does. Most often the server has no such task
                // either, so an old reminder of one must not count for good.
                if task == .missing { repetition = .none }
                entries.append(
                    ReminderCoverageBasis.Entry(
                        ReminderCoverageBasis.Firing(reminder.id, at: milliseconds(fireAt)),
                        answeredAt: [reminder.deliveredAt, reminder.dismissedAt].compactMap { $0 }.max()
                            .map(milliseconds),
                        repetition: repetition))
            }
            let checkpoint = try tx.syncCheckpoint()
            return ReminderCoverageBasis(
                cursor: checkpoint.cursor, clockOffset: checkpoint.clock.offset, entries: entries)
        }
    }

    private static func interval(_ value: Data) -> ReminderCoverageBasis.Repetition {
        guard let minutes = try? JSONDecoder().decode(Double?.self, from: value) else {
            return value == Data("null".utf8) ? .none : .unknown
        }
        // Upstream's range (`MinReminderRepeat`, `MaxReminderRepeat`).
        return (15...1_440).contains(minutes) ? .every(minutes: Int64(minutes)) : .unknown
    }
}

private func milliseconds(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1_000).rounded()) }

/// What the task of a reminder says about its firings on the server (upstream
/// internal/push/service.go v1.34.0, `eligible`).
private enum CoveredTask {
    /// It is completed or deleted, or in a project that is archived or in the Trash.
    case silent
    case once
    /// It repeats, or cannot be read and may.
    case repeating
    /// It is not here.
    case missing

    init(_ id: TaskID, in tx: any LocalStoreTransaction) throws {
        let task: TaskItem
        do {
            guard let stored = try tx.task(id) else {
                self = .missing
                return
            }
            task = stored
        } catch LocalStoreError.corruptValue {
            self = .repeating
            return
        }
        if try task.isCompleted || task.isDeleted || Self.isQuiet(task.projectID, in: tx) {
            self = .silent
        } else {
            self = task.isRecurring ? .repeating : .once
        }
    }

    /// A project that is not here says nothing, so it does not silence the task.
    private static func isQuiet(_ project: ProjectID?, in tx: any LocalStoreTransaction) throws -> Bool {
        var next = project
        var visited: Set<ProjectID> = []
        while let id = next, visited.insert(id).inserted, let project = try tx.project(id) {
            if try project.isArchived || tx.projectDeletedAt(id) != nil { return true }
            next = project.parentID
        }
        return false
    }
}
