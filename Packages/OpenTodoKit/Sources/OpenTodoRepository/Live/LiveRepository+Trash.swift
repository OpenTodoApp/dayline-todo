import Foundation
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

extension LiveRepository {
    /// Both local writes and successful exchanges change the replica the Trash reads.
    ///
    /// The stream stays open through the database's failures, as the store's observed lists
    /// do (audit A-5): a task whose stored values cannot be decoded is left out and its row
    /// stays stored, and a read that fails keeps the last list and is tried again
    /// (``observeSyncedValue(default:also:_:)``). Nothing is sent before the first list is read:
    /// a Trash that cannot be read is not an empty one.
    public nonisolated func trash() -> AsyncStream<[TrashItem]> {
        observeSyncedValue { store in
            try await store.read { tx in try TrashContents.read(in: tx).items(tasks: tx.listedTrashTasks()) }
        }
    }

    /// A task of a shared project in an encrypted session comes back only after the user
    /// confirmed it (``restoreSharedTask(_:)``, issue #81).
    public func restore(_ item: TrashItem.ID) async throws {
        #if canImport(CryptoKit)
        if case let .task(id) = item, try await restoreSharedTask(id) { return }
        #endif
        let now = clock.now()
        let accountID = userID
        let changed = try await store.write { tx in
            let contents = try TrashContents.read(in: tx)
            let ops: [LocalOp]
            switch item {
            case let .task(id):
                ops = try contents.restoreTask(id, accountID: accountID, in: tx)
            case let .project(id):
                ops = try contents.restoreProject(id, in: tx)
            }
            guard !ops.isEmpty else { return false }
            guard try EncryptedWriteGuard.refusal(of: ops, in: tx) == nil else { throw TrashRestoreError.forbidden }
            try LocalStructure.apply(ops, commandID: .generate(), now: now, in: tx)
            return true
        }
        if changed { await syncEngine.trigger(.localChange) }
    }
}

extension TrashContents {
    static func read(in tx: any LocalStoreTransaction) throws -> Self {
        try Self(
            projects: tx.projectsWithDeletionDates(),
            team: Team(me: nil, memberships: TeamDirectory.read(tx)), sections: tx.allSections())
    }

    fileprivate func restoreProject(_ id: ProjectID, in tx: any LocalStoreTransaction) throws -> [LocalOp] {
        guard let project = projects[id] else { throw TrashRestoreError.unavailable }
        guard canRestoreProject(id) else { throw TrashRestoreError.forbidden }
        guard project.deletedAt != nil else { return [] }
        // Only the project's own tombstone, as in the web client. Deleting a shared project
        // copied its open tasks into the owner's Inbox and tombstoned the originals (issue
        // #334): those stay deleted, so the owner doesn't get the copies twice. A personal
        // project's tasks were never tombstoned and come back with it.
        return [Self.clearDeletion(.project(id))]
    }

    func restoreTask(
        _ id: TaskID, accountID: UserID?, in tx: any LocalStoreTransaction
    ) throws -> [LocalOp] {
        guard let root = try tx.task(id), !Self.isUndoneOccurrence(root) else { throw TrashRestoreError.unavailable }
        guard canRestoreTask(root) else { throw TrashRestoreError.forbidden }
        guard let deletedAt = root.deletedAt else { return [] }
        let subtree = try Self.subtree(of: root, among: tx.trashTasks(includingLiveChildren: true))
        if restoresCopy(root) {
            guard let accountID else { throw TrashRestoreError.unavailable }
            return try restoreCopies(subtree, rootID: id, deletedAt: deletedAt, accountID: accountID, in: tx)
        }

        let toInbox = goesToInbox(root)
        let partition = try WorkspacePartition(
            workspaces: WorkspaceDirectory.read(tx), projects: projects.values.map(\.project))
        let workspace = root.projectID.flatMap(partition.workspace(ofProject:))
        let restoredIDs = Set(subtree.map(\.id))
        return try subtree.flatMap { task in
            let entity = EntityRef.task(task.id)
            var ops = [Self.clearDeletion(entity)]
            if toInbox {
                ops.append(Self.clear(entity, "project_id"))
                if let workspace, workspace != partition.defaultID {
                    ops.append(
                        LocalOp(entity: entity, field: "workspace_id", value: JSONCoding.encode(workspace.rawValue)))
                } else if task.workspaceID != nil {
                    ops.append(Self.clear(entity, "workspace_id"))
                }
            }
            if let section = task.sectionID, toInbox || !hasOriginalSection(section, of: task) {
                ops.append(Self.clear(entity, "section_id"))
            }
            if let parentID = task.parentID, task.id == id || !restoredIDs.contains(parentID) {
                let parent = try tx.task(parentID)
                if toInbox || parent == nil || (parent?.isDeleted == true && !restoredIDs.contains(parentID))
                    || parent?.projectID != task.projectID
                {
                    ops.append(Self.clear(entity, "parent_id"))
                }
            }
            return ops
        }
    }

    /// A shared task's ID cannot cross scopes. Keep the original in its scope and use
    /// one stable personal ID per deletion so a repeated action does not duplicate it.
    private func restoreCopies(
        _ tasks: [TaskItem], rootID: TaskID, deletedAt: Date, accountID: UserID, in tx: any LocalStoreTransaction
    ) throws -> [LocalOp] {
        let ids = Dictionary(
            uniqueKeysWithValues: tasks.map { task in
                let key =
                    "\(accountID.rawValue.utf8.count):\(accountID):\(task.id):\(JSONCoding.milliseconds(deletedAt))"
                return (task.id, TaskID(NameID.make("dayline-trash-copy", key)))
            })
        return try tasks.flatMap { source -> [LocalOp] in
            guard let id = ids[source.id], try tx.task(id) == nil, var task = try tx.task(source.id) else { return [] }
            task.id = id
            task.parentID = source.id == rootID ? nil : task.parentID.flatMap { ids[$0] }
            task.projectID = nil
            task.sectionID = nil
            task.workspaceID = nil
            if task.assigneeID != accountID { task.assigneeID = nil }
            task.deletedAt = nil
            let create = Command.create(id: .generate(), task: task)
            var ops = CommandOps.ops(for: create, restoring: false, updated: task)
            let sourceEntity = EntityRef.task(source.id)
            let registers = try tx.fieldRegisters(of: sourceEntity)
            let pending = try tx.pendingOps(.entity(sourceEntity), limit: nil)
            let winners = RowMaterializer.winners(registers: registers, pending: pending)
            // These web-client copy fields have no editable value in TaskItem.
            for field in ["notes_doc", "span", "energy", "origin", "completed_by"] {
                if let register = winners[field] {
                    ops.append(LocalOp(entity: .task(id), field: field, value: register.value))
                }
            }
            return ops
        }
    }

    private static func clearDeletion(_ entity: EntityRef) -> LocalOp { clear(entity, "deleted_at") }

    private static func clear(_ entity: EntityRef, _ field: String) -> LocalOp {
        LocalOp(entity: entity, field: field, value: JSONCoding.encode(String?.none))
    }
}
