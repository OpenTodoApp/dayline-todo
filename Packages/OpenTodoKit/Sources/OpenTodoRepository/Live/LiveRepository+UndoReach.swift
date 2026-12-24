import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

/// What the windows ask to take names off their undo history that this account must not show any
/// more (issue #81). Only reads, and answers with IDs. ``UndoProtection`` decides, as it does for
/// ``undo(_:)`` itself, which checks again when it writes. Retry of a change that was never stored
/// does so too (``performUnlessKeptAway(_:since:on:)``).
extension LiveRepository {
    /// What can put a step out of reach, or back: a restore's records and the projects in the store.
    private struct Reach: Equatable, Sendable {
        /// `nil` when the records can't be read. Every undo fails then. Another owner of somebody else's
        /// project also shows here, and with it whose its tasks are.
        var mark: RestoreProtection.Mark?
        /// What is guarded. A later answer can add an item to a project that is guarded already.
        var guarded: Set<EntityRef> = []
        /// What has no known place since a restore. A later answer can put something below it.
        var unplaced: Set<EntityRef> = []
        var projects: Set<ProjectID>
    }

    public nonisolated func undoReachChanges() -> AsyncStream<Void> {
        let reaches = observeSyncedValue { store in
            try await store.read { tx in
                var reach = Reach(projects: Set(try tx.projectsWithDeletionDates().map(\.project.id)))
                do {
                    reach.guarded = try RestoreProtection.protectedEntities(in: tx)
                    reach.unplaced = try RestoreProtection.unplacedEntities(in: tx)
                    reach.mark = try RestoreProtection.mark(in: tx)
                } catch LocalStoreError.corruptValue {}
                return reach
            }
        }
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let task = Task {
            for await _ in reaches { continuation.yield() }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    public func undosOutOfReach(among steps: Set<CommandID>) async throws -> Set<CommandID> {
        var protections: [CommandID: UndoProtection] = [:]
        for id in steps { protections[id] = undoProtection(of: id) }
        guard !protections.isEmpty else { return [] }
        return try await store.read { [protections] tx in
            var refused: Set<CommandID> = []
            // The history has no limit, and most of its steps are from the same time.
            var protected: [RestoreProtection.Mark: Set<EntityRef>] = [:]
            for (id, protection) in protections {
                do {
                    let mark = protection.scope.mark
                    let known = try protected[mark] ?? RestoreProtection.protectedEntities(since: mark, in: tx)
                    protected[mark] = known
                    try protection.check(knowing: known, in: tx)
                } catch is UndoProtection.Refusal {
                    refused.insert(id)
                } catch LocalStoreError.corruptValue {
                    // What is kept aside can't be told. The undo fails for the same reason.
                    refused.insert(id)
                }
            }
            return refused
        }
    }

    public nonisolated func isKeptAway(
        tasks: Set<TaskID>, projects: Set<ProjectID>, since mark: RestoreMark
    ) async throws -> Bool {
        let items = Set(tasks.map { EntityRef.task($0) }).union(projects.map { EntityRef.project($0) })
        guard !items.isEmpty else { return false }
        return try await store.read { try Self.isKeptAway(items, since: mark.value, in: $0) }
    }

    static func isKeptAway(
        _ items: Set<EntityRef>, since mark: RestoreProtection.Mark, in tx: any LocalStoreTransaction
    ) throws -> Bool {
        do {
            return try !RestoreProtection.protectedEntities(retrying: mark, in: tx).isDisjoint(with: items)
        } catch LocalStoreError.corruptValue {
            return true
        }
    }

    public func performUnlessKeptAway(
        _ command: Command, since mark: RestoreMark, on opened: OpenedTask?
    ) async throws -> CommandID? {
        var protection = UndoProtection(retrying: command, since: mark)
        protection.parent = command.parentOfNewTask
        protection.opened = opened
        do {
            return try await perform(command, expected: nil, retrying: protection)
        } catch is UndoProtection.Refusal {
            return nil
        }
    }

    public func actOnOccurrenceUnlessKeptAway(
        _ action: OccurrenceAction, since mark: RestoreMark, on opened: OpenedTask?
    ) async throws -> CommandID? {
        var protection = UndoProtection(retrying: action.seriesID, since: mark)
        protection.opened = opened
        do {
            return try await actOnOccurrence(action, redoing: nil, retrying: protection)
        } catch is UndoProtection.Refusal {
            return nil
        }
    }

    /// What ``undo(_:)`` checks for the step `id`, or `nil` for one it doesn't know.
    private func undoProtection(of id: CommandID) -> UndoProtection? {
        if let step = occurrenceSteps[id] {
            switch step.kind {
            case let .action(_, undo):
                return UndoProtection(series: undo.seriesID, record: undo.recordID, scope: step.scope)
            case let .undo(action):
                return UndoProtection(series: action.seriesID, scope: step.scope)
            }
        }
        if let step = structureSteps[id] { return UndoProtection(step) }
        return log[id].map { UndoProtection($0.command.inverse, carried: $0.carried, scope: $0.scope) }
    }
}
