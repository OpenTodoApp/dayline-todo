import Foundation
import OpenTodoModel
import OpenTodoPersistence

/// Which tasks went out of sight because of a server restore (issue #81): with a project of
/// somebody else that was lost in it (``RestoreAccessGuard``), with one of the account's own that
/// is withheld (``RestoredProjects``), or because nobody knows where they belong since then
/// (``UnplacedItems``).
///
/// For what was shown outside the lists before and still names a task, such as a delivered
/// notification or what the Watch completed today. A missing row alone says nothing about the
/// reason. So only what the restore's own records name is hidden. Everything else is not: an
/// ordinary deletion or revocation, a project the server has not decided yet, a task never seen.
///
/// Only reads, and answers with IDs.
package enum RestoreHiddenTasks {
    /// The hidden ones of `tasks`.
    package static func among(_ tasks: Set<TaskID>, in tx: any LocalStoreTransaction) throws -> Set<TaskID> {
        guard !tasks.isEmpty else { return [] }
        let guarded = try RestoreAccessGuard.read(tx).projects.values
        let withheld = try RestoredProjects.read(tx).withheld.values
        let unplaced = try UnplacedItems.read(tx)
        guard !guarded.isEmpty || !withheld.isEmpty || !unplaced.protected.isEmpty else { return [] }
        // What the store has is shown, whatever a record says: the task moved on, or came back.
        let missing = try tasks.filter { try !isStored($0, in: tx) }
        guard !missing.isEmpty else { return [] }
        let kind = EntityKind.task.rawValue
        var hidden = missing.filter { task in
            guarded.contains { $0[kind]?.contains(task.rawValue) == true }
        }
        let open = try unplaced.hidden(in: tx)
        hidden.formUnion(missing.filter { open.contains(.task($0)) })
        // The guard forgets a project once it is listed. A withheld one that is listed under
        // another owner is still out of sight with the tasks it had here.
        for key in withheld.flatMap(\.parts) where hidden.count < missing.count {
            guard let data = try tx.syncMetadata(key),
                let part = try? JSONDecoder().decode(Part.self, from: data)
            else { continue }
            hidden.formUnion(missing.intersection(part.tasks.map(\.id)))
        }
        return hidden
    }

    /// The IDs in what ``WithheldProjects`` keeps aside. Nothing else of it is read.
    private struct Part: Decodable {
        struct Row: Decodable {
            var id: TaskID
        }

        var tasks: [Row]
    }

    /// A damaged row is there too: it can be derived again.
    private static func isStored(_ task: TaskID, in tx: any LocalStoreTransaction) throws -> Bool {
        do {
            return try tx.task(task) != nil
        } catch LocalStoreError.corruptValue {
            return true
        }
    }
}
