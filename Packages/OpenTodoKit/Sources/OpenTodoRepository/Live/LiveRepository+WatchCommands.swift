import Foundation
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

extension LiveRepository {
    /// Handles a Watch mutation with an account-local durable receipt. Returns `true`
    /// if this call performed it and `false` if the account had accepted it before.
    ///
    /// A completion that names an occurrence (``Command/occurrence``) completes that one or
    /// nothing (issue #10). The Watch may have shown it long ago, so it never follows the series
    /// to another date, not even to the one a repair moves it to; it is refused for good.
    ///
    /// - Parameter shown: the row the change was made on, `nil` for one without a mark. The task
    ///   that has its ID when the change is written must be the one it showed (issue #81,
    ///   ``perform(_:for:ifUnchangedSince:)``). Otherwise the change is refused for good.
    @discardableResult
    public func performFromWatch(_ command: Command, for shown: ShownTask? = nil) async throws -> Bool {
        let id = command.id
        let shown = shown ?? ShownTask(command.taskID)
        let prior = try await store.write { tx -> CommandRecord? in
            let record = try tx.commandRecord(id)
            if try tx.hasWatchCommandReceipt(id) { return record }
            // Preserve already queued or confirmed commands from an earlier app version.
            if !record.ops.isEmpty || record.outcome != nil {
                try tx.saveWatchCommandReceipt(id, outcome: record.outcome)
                return record
            }
            return nil
        }
        if let prior {
            if case let .rejected(reason) = prior.syncState { throw WatchCommandRefusal(reason: reason) }
            return false
        }
        // The Watch delivers again later while the command is being performed here.
        guard log[id] == nil, runningCommands[id] == nil else { throw AppError.offline }
        return try await startRun(id) { repository in try await repository.performWatchNow(command, for: shown) }.wait()
    }

    /// The run of ``performFromWatch(_:)``, whose ID is reserved: ``log`` or
    /// ``occurrenceSteps`` get the command once it is written.
    private func performWatchNow(_ command: Command, for shown: ShownTask) async throws -> Bool {
        let id = command.id
        do {
            if let attempt = try await watchOccurrenceAttempt(id) {
                try await performWatchOccurrence(attempt.action, for: shown, retrying: attempt)
            } else if let action = try await occurrenceAction(for: command) {
                try await performWatchOccurrence(
                    action, for: shown, namesOccurrence: command.occurrence != nil)
            } else {
                return try await applyWatchLocalChange(command, for: shown)
            }
            return true
        } catch let refusal as WatchCommandRefusal {
            try await finalizeWatchReceipt(id, outcome: .rejected(reason: refusal.reason))
            throw refusal
        } catch is UndoProtection.Refusal {
            let refusal = WatchCommandRefusal(.taskNotFound(command.taskID))
            try await finalizeWatchReceipt(id, outcome: .rejected(reason: refusal.reason))
            throw refusal
        } catch let error as CommandError {
            let refusal = WatchCommandRefusal(error)
            try await finalizeWatchReceipt(id, outcome: .rejected(reason: refusal.reason))
            throw refusal
        }
    }

    private func applyWatchLocalChange(_ command: Command, for shown: ShownTask) async throws -> Bool {
        let protection = UndoProtection(command, for: shown)
        let now = clock.now()
        let calendar = calendar
        let result = try await store.write { tx -> (Command, [Command], UndoScope)? in
            guard try !tx.hasWatchCommandReceipt(command.id) else { return nil }
            try protection.check(in: tx)
            let current = try WriteSafety.current(command.taskID, in: tx)
            // A Watch create is a dictation, never an explicit restore. A fresh delivery ID
            // after ledger loss must not let Command.apply clear an existing tombstone.
            if case .create = command, current?.isDeleted == true {
                throw CommandError.taskNotFound(command.taskID)
            }
            let resolved = command.resolved(current: current)
            let plan = try Self.plan(
                resolved, now: now, calendar: calendar, carry: .derive, user: self.userID, in: tx)
            // Nobody can be asked here, so nothing is approved for a shared project.
            try EncryptedWriteGuard.check(resolved, ops: plan.ops, in: tx)
            let ops = try tx.applyLocalChange(
                LocalChange(
                    commandID: command.id, tasks: [plan.updated] + plan.records, reminders: plan.reminders,
                    comments: plan.comments, ops: plan.ops, now: now))
            try WriteSafety.refreshReminderRows(touchedBy: plan.ops, except: resolved.reminderID, in: tx)
            try tx.saveWatchCommandReceipt(command.id, outcome: ops.isEmpty ? .nothingToSend : nil)
            return (resolved, plan.carried, try UndoScope(of: resolved, in: tx))
        }
        guard let (resolved, carried, scope) = result else { return false }
        log[command.id] = LogEntry(command: keepingLoggedNotes(resolved), carried: carried, scope: scope)
        await syncEngine.trigger(.localChange)
        return true
    }
}
