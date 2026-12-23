import Foundation
import OpenTodoModel
import OpenTodoPersistence

extension LocalStructure {
    /// Drops a completely unsent change of one existing project, so that nothing of it is ever
    /// published: its row goes back to what the registers and the rest of the outbox say.
    ///
    /// - Returns: `false`, with nothing changed, when any op of `command` may have been sent or
    ///   refused, when `writes` are not its ops or touch anything but one project, when a later
    ///   op writes the same field, or when the value before it is no longer known here.
    package static func cancelLocalProject(
        _ command: CommandID, writes: [FieldWrite], in tx: any LocalStoreTransaction
    ) throws -> Bool {
        guard let id = writes.first?.id else { return false }
        let project = EntityRef.project(ProjectID(id))
        let queued = try tx.pendingOps(.command(command), limit: nil)
        guard queued.count == writes.count,
            queued.allSatisfy({ $0.attempts == 0 && $0.status == .pending }),
            zip(queued, writes).allSatisfy({ op, write in
                write.entity == .project && write.id == id && write.previous != nil && op.entity == project
                    && op.field == write.field && op.value == value(write.value)
            })
        else { return false }
        let others = try tx.pendingOps(.entity(project), limit: nil)
            .filter { $0.commandID != command && !$0.status.isRejected }
        let registers = try tx.fieldRegisters(of: project)
        for op in queued {
            let same = others.filter { $0.field == op.field }
            guard same.allSatisfy({ $0.sequence < op.sequence }) else { return false }
            // A project the server confirmed can lack these two: no colour, and not archived.
            let hasDefault = op.field == "color" || op.field == "archived"
            let isKnown = hasDefault ? !registers.isEmpty : registers.contains { $0.field == op.field }
            guard isKnown || !same.isEmpty else { return false }
        }
        try tx.cancelUnsentOps(of: command)
        _ = try ExchangeApplier.materialize(
            [project], purged: [], refusedFields: [project: Set(queued.map(\.field))], in: tx)
        return true
    }
}
