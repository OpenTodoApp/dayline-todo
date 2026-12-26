import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

/// New tasks from a form that can have been open since before a server restore, or since before the
/// access to its project ended, moves into a project chosen before one, and changes of a project or
/// section begun before one (issue #81).
extension LiveRepository {
    public nonisolated func restoreMark() async throws -> RestoreMark {
        try await store.read { tx in
            do {
                return RestoreMark(try RestoreProtection.mark(in: tx))
            } catch LocalStoreError.corruptValue {
                // Of an unknown time. Writing into a project fails for the same reason.
                return RestoreMark()
            }
        }
    }

    /// Checked like an undo of the same age (``UndoProtection``): before an encrypted session asks,
    /// and in the transaction that writes.
    public func create(
        _ task: TaskItem, id: CommandID, chosenAt mark: RestoreMark, isKnown: Bool
    ) async throws -> CommandID {
        let command = Command.create(id: id, task: task)
        guard let project = task.projectID else { return try await perform(command) }
        var scope = UndoScope(mark: mark)
        if isKnown { scope.places = [.project(project)] }
        do {
            return try await perform(command, expected: nil, retrying: UndoProtection(command, scope: scope))
        } catch is UndoProtection.Refusal {
            throw CommandError.unsupported(task.id, .readOnlyProject)
        }
    }

    public func perform(_ command: Command, chosenAt mark: RestoreMark) async throws -> CommandID? {
        guard case let .move(_, _, _, to) = command, to.projectID != nil else { return try await perform(command) }
        let protection = UndoProtection(choosing: command, at: mark)
        do {
            return try await perform(command, expected: nil, retrying: protection)
        } catch {
            guard await isRefused(protection, after: error) else { throw error }
            return nil
        }
    }

    public func perform(
        _ command: StructureCommand, enteredFor project: ProjectID, at mark: RestoreMark
    ) async throws -> CommandID? {
        let subject = command.intent.subject
        let protection = UndoProtection(
            enteredFor: project, section: subject.kind == .section ? SectionID(subject.id) : nil, at: mark)
        do {
            return try await performOnce(command.id) {
                { repository in try await repository.performStructureNow(command, retrying: protection) }
            }
        } catch is UndoProtection.Refusal {
            return nil
        }
    }
}
