import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

/// Changes made on a screen that has a task open (issue #81). A sync can apply a restore at any moment
/// up to the write, so each of these is decided in the transaction that writes (``UndoProtection``).
extension LiveRepository {
    public nonisolated func openedTask(_ id: TaskID) async throws -> OpenedTask {
        try await store.read { tx in
            OpenedTask(
                id, withheldKeys: try WithheldTasks.keys(of: id, in: tx),
                mark: RestoreMark(try RestoreProtection.mark(in: tx)), generation: try tx.syncCheckpoint().generation,
                owners: try WithheldTasks.owners(in: tx))
        }
    }

    public func perform(_ command: Command, on opened: OpenedTask) async throws -> CommandID? {
        let protection = UndoProtection(command, on: opened)
        do {
            return try await perform(command, expected: nil, retrying: protection)
        } catch {
            guard await isRefused(protection, after: error) else { throw error }
            return nil
        }
    }

    public func actOnOccurrence(_ action: OccurrenceAction, on opened: OpenedTask) async throws -> CommandID? {
        let protection = UndoProtection(on: opened, series: action.seriesID)
        do {
            return try await actOnOccurrence(action, redoing: nil, retrying: protection)
        } catch {
            guard await isRefused(protection, after: error) else { throw error }
            return nil
        }
    }

    public func discardRejectedChanges(on opened: OpenedTask) async throws -> Bool {
        let protection = UndoProtection(on: opened)
        do {
            try await store.write { tx in
                try protection.check(in: tx)
                try Self.discardRejectedChanges(of: opened.id, in: tx)
            }
            return true
        } catch is UndoProtection.Refusal {
            return false
        }
    }

    public func appendToNote(on opened: OpenedTask, text: String, appendID: String) async throws {
        do {
            try await appendToNote(opened.id, text: text, appendID: appendID, checking: UndoProtection(on: opened))
        } catch is UndoProtection.Refusal {
            throw NoteAppendError.notFound
        }
    }

    /// Whether `error` stopped a change because the ID stands for another task by now: a change can
    /// also fail before its own check, because it doesn't fit that other task. The error would then
    /// be told as one of the task that was on screen.
    private func isRefused(_ protection: UndoProtection, after error: any Error) async -> Bool {
        if error is UndoProtection.Refusal { return true }
        do {
            try await store.read { try protection.check(in: $0) }
            return false
        } catch {
            return error is UndoProtection.Refusal
        }
    }
}

extension UndoProtection {
    /// Of `command`, made on the screen that has `opened` open.
    init(_ command: Command, on opened: OpenedTask) {
        self.init(command, scope: UndoScope())
        self.opened = opened
        parent = command.parentOfNewTask
    }

    /// Of a change of the opened task alone, or of the series under it that `series` names.
    init(on opened: OpenedTask, series: TaskID? = nil) {
        self.init(series: series ?? opened.id, scope: UndoScope())
        self.opened = opened
    }

    /// Throws ``Refusal`` unless the task under the ID is still the one of `opened`, and what else the
    /// change names is what the user could mean then.
    func check(on opened: OpenedTask, in tx: any LocalStoreTransaction) throws {
        let keys = opened.withheldKeys
        guard try WithheldTasks.keys(of: opened.id, in: tx) == keys else { throw Refusal() }
        // Beside a task kept aside, the next restore can put a third one with the same keys.
        if opened.isBesideWithheld, try tx.syncCheckpoint().generation != opened.generation { throw Refusal() }
        let mark = try RestoreProtection.mark(in: tx)
        let owners = try WithheldTasks.owners(in: tx)
        for ref in items.union(targets).union(origins) {
            switch ref.kind {
            case .project:
                guard !mark.keepsAside(ref.id, since: opened.mark.value) else { throw Refusal() }
            case .task where ref.id != opened.id.rawValue:
                // A subtask is mostly in the same project as the opened task. One that went into another
                // can have got another owner there, or have been kept aside, by itself. And a task can
                // be new in a project whose earlier tasks have the mark of its owner.
                guard owners[ref.id] == opened.owners[ref.id] else { throw Refusal() }
                let aside = try WithheldTasks.keys(of: TaskID(ref.id), in: tx).filter { !WithheldTasks.isOwner($0) }
                if aside.isSubset(of: keys) { continue }
                guard !keys.isEmpty,
                    try !RestoreProtection.protectedEntities(since: opened.mark.value, in: tx).contains(ref)
                else { throw Refusal() }
            default: break
            }
        }
    }

    /// A new subtask needs its parent: without one the server would keep it where no list shows it.
    func checkParent(in tx: any LocalStoreTransaction) throws {
        guard let parent else { return }
        guard let row = try tx.task(parent), !row.isDeleted else { throw CommandError.taskNotFound(parent) }
    }
}

extension Command {
    /// The task that a new one goes under; `nil` for every other command.
    var parentOfNewTask: TaskID? {
        guard case .create(_, let task) = self else { return nil }
        return task.parentID
    }
}
