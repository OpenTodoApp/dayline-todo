import Foundation
import OpenTodoModel
import OpenTodoRepository

/// What Complete Task (Siri, Shortcuts) did.
public enum CompleteTaskOutcome: Hashable, Sendable {
    /// Stored locally and queued for sync. `commands` are the IDs to undo, the task's own
    /// completion first.
    case completed(title: String, commands: [CommandID])
    /// The task was stored, but `failedSubtasks` of the open subtasks it completes could
    /// not be (issue #37): they stay open under the completed task. `commands` are the IDs
    /// of what was stored, the task's own completion first, so Undo and Reopen take back
    /// exactly that; running Complete Task again after Reopen retries the subtasks.
    case partiallyCompleted(title: String, commands: [CommandID], failedSubtasks: Int)
    /// The task was completed already; nothing was written.
    case alreadyCompleted(title: String)
    /// The task repeats but has no date, so it has no current occurrence to complete
    /// (``UnsupportedWrite/recurringCompletion``, issue #221). Nothing was written.
    case repeats(title: String)
    /// The task repeats, and completing its occurrence needs the server, which could not
    /// be reached (issue #221). Nothing was written.
    case needsConnection(title: String)
    /// The task is unknown, deleted or in a deleted project, or another one has its ID since a server
    /// restore (issue #81). Nothing was written, and nothing says what the other one is.
    case notFound
    /// The change could not be stored on this device (``AppError``); nothing is queued.
    case notStored
    /// The caller may not write any more (`mayWrite`): the account changed or locked while
    /// the task was read (issue #60). Nothing was written.
    case refused
    /// The task is in a shared project of an encrypted account: Dayline asks in a window
    /// before the project's members get the change (issue #81). Nothing was written.
    case asksInApp(title: String)
}

/// Complete Task's write (an explicit Shortcuts action only, issue #400: never an App
/// Shortcut, a Siri suggestion or a Spotlight result): the same commands as completing in a list (the task with its
/// open subtasks unless the account keeps them, ``SubtreeCompletion``), performed on the
/// repository, so they apply locally, sync like any change and can be undone. A repeating
/// task completes its current occurrence through the server, as in a list (issue #221).
public enum CompleteTaskAction {
    /// Completes the task `shown` at `date`.
    ///
    /// A shortcut can have kept it since before a server restore, and another owner's task can have
    /// its ID by now. That one is not completed, nor are its subtasks or the occurrence of its series:
    /// ``Repository/perform(_:for:ifUnchangedSince:)`` decides in the transaction that writes, as for
    /// the Watch, the widgets and notifications (issue #81).
    /// - Parameter refusesShared: `true` in an encrypted account: a task in a shared project
    ///   is left alone (``CompleteTaskOutcome/asksInApp(title:)``).
    /// - Parameter mayWrite: Asked once, after the task was read and right before the first
    ///   write; `false` writes nothing (``CompleteTaskOutcome/refused``). Not asked between
    ///   the task and its subtasks, which are one completion.
    public static func complete(
        _ shown: ShownTask, in repository: any Repository, at date: Date = Date(), refusesShared: Bool = false,
        mayWrite: @MainActor () -> Bool = { true }
    ) async -> CompleteTaskOutcome {
        let found: TaskItem?
        do {
            // Asked before the task is read and again after it: a restore in between can hand the ID over
            // either way, and no outcome names another owner's task.
            if try await repository.isAnother(shown) { return .notFound }
            found = try await repository.currentTask(shown.id)
            if try await repository.isAnother(shown) { return .notFound }
        } catch {
            return .notStored
        }
        guard let task = found, !task.isDeleted else { return .notFound }
        // A saved entity can outlive project access. Re-check at execution even
        // when the system has cached the result of the entity query.
        var isShared = false
        if let project = task.projectID {
            guard let projects = try? await repository.unscoped.currentProjects() else { return .notStored }
            guard ProjectDestinations.accepts(project, in: projects) else { return .notFound }
            if refusesShared { isShared = await repository.currentTeam().sharesTasks(of: project, in: projects) }
        }
        if task.isCompleted { return .alreadyCompleted(title: task.title) }
        if isShared { return .asksInApp(title: task.title) }
        if task.isRecurring, !task.canActOnOccurrence { return .repeats(title: task.title) }
        guard let commands = try? await SubtreeCompletion.commands(completing: task, at: date, repository: repository)
        else { return .notStored }
        guard await mayWrite() else { return .refused }
        var stored: [CommandID] = []
        var failedSubtasks = 0
        for command in commands {
            do {
                _ = try await repository.perform(command, for: shown, ifUnchangedSince: nil)
                stored.append(command.id)
            } catch {
                // The task itself was not stored: nothing happened. A subtask that could
                // not be stored stays open, as in the lists, and the outcome says so.
                guard stored.isEmpty else {
                    failedSubtasks += 1
                    continue
                }
                // Another completion took the occurrence first, or the series moved on
                // since it was read (C-3): nothing was written, and it is done.
                if case CommandError.occurrenceMoved = error { return .alreadyCompleted(title: task.title) }
                // Gone since it was read, or another task has its ID (issue #81).
                if case CommandError.taskNotFound = error { return .notFound }
                if task.isRecurring {
                    if case CommandError.unsupported = error { return .repeats(title: task.title) }
                    if let error = error as? AppError, error.isTransient {
                        return .needsConnection(title: task.title)
                    }
                }
                return .notStored
            }
        }
        guard failedSubtasks == 0 else {
            return .partiallyCompleted(title: task.title, commands: stored, failedSubtasks: failedSubtasks)
        }
        return .completed(title: task.title, commands: stored)
    }

    /// Undoes a completion: the inverse of each command, the last one first (the system's
    /// Undo after Complete Task, `UndoableIntent`).
    /// - Returns: `true` when every command was undone.
    @discardableResult
    public static func undo(_ commands: [CommandID], in repository: any Repository) async -> Bool {
        var undoneAll = true
        for id in commands.reversed() {
            do {
                try await repository.undo(id)
            } catch {
                undoneAll = false
            }
        }
        return undoneAll
    }
}

/// What Complete Task's result shows after a completion (issue #420): the task's name, and
/// what its Reopen button needs to take exactly that completion back.
public struct CompletionReceipt: Hashable, Sendable {
    /// The title the result may name ("Completed “Buy milk”"); `nil` for the discreet text,
    /// when the title is end-to-end encrypted or blank (the raw value is never shown).
    public var title: String?
    /// The IDs of what the completion wrote, the task's own first: its completion and its
    /// open subtasks', or the occurrence action of a repeating task. Reopen undoes these,
    /// as the in-app Undo would.
    public var commands: [CommandID]
    /// Whose repository the completion was written to (issue #60). Reopen takes it back
    /// only there; `nil` (nothing says whose) is never reopened (``IntentRouting``).
    public var owner: RouteOwner?

    public init(title: String?, commands: [CommandID], owner: RouteOwner? = nil) {
        self.title = title
        self.commands = commands
        self.owner = owner
    }

    /// The receipt of `outcome`, written to `owner`'s repository; `nil` unless it completed
    /// something. A partial completion has one too: Reopen takes back what was stored.
    public init?(_ outcome: CompleteTaskOutcome, owner: RouteOwner? = nil) {
        let title: String
        let commands: [CommandID]
        switch outcome {
        case let .completed(completed, stored), let .partiallyCompleted(completed, stored, _):
            title = completed
            commands = stored
        default:
            return nil
        }
        guard !commands.isEmpty else { return nil }
        self.init(title: Self.visibleTitle(title), commands: commands, owner: owner)
    }

    /// The owner as an App Intent parameter carries it.
    public var ownerValue: String? { owner?.storageValue }

    /// `title` as a result may show it: trimmed; `nil` when it is encrypted or blank.
    public static func visibleTitle(_ title: String) -> String? {
        guard !EncryptedValue.isEncrypted(title) else { return nil }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// The command IDs as an App Intent parameter carries them (strings).
    public var commandValues: [String] { commands.map(\.rawValue) }

    /// The command IDs of ``commandValues``; values that cannot be IDs are left out.
    public static func commands(from values: [String]) -> [CommandID] {
        values.map { CommandID($0) }.filter(\.isWellFormed)
    }
}

/// What the Reopen button of Complete Task's result did (issue #420).
public enum ReopenTaskOutcome: Hashable, Sendable {
    /// Everything the completion wrote was taken back: the task (with the subtasks it
    /// completed) is open again, or the repeating task is back on the occurrence that was
    /// completed.
    case reopened
    /// It had been taken back already (Reopen pressed twice, or Undo in the app); nothing
    /// was written.
    case alreadyReopened
    /// Nothing, or not everything, could be taken back.
    case failed
}

extension CompleteTaskAction {
    /// Reopens what one Complete Task completed: the undo of each of its commands, the
    /// last one first, exactly as the app's Undo after a completion (``undo(_:in:)``).
    /// It never looks the task up again, so a repeating task goes back to the occurrence
    /// that was completed, not to whichever is current now.
    public static func reopen(_ commands: [CommandID], in repository: any Repository) async -> ReopenTaskOutcome {
        guard !commands.isEmpty else { return .failed }
        var undone = 0
        var alreadyUndone = 0
        for id in commands.reversed() {
            do {
                try await repository.undo(id)
                undone += 1
            } catch {
                if case CommandError.alreadyUndone = error { alreadyUndone += 1 }
            }
        }
        if undone + alreadyUndone < commands.count { return .failed }
        return undone > 0 ? .reopened : .alreadyReopened
    }
}
