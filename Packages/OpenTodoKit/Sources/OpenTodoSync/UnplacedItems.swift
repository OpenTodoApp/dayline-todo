import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence

/// Items that a pull brought only in part when a server restore cut it off (issue #81).
///
/// An op names only its own item, so a task's title can come on an earlier page than its
/// `project_id`, and a comment's text before its task. If the server is restored in between, this
/// device has the title and nothing that says where it belongs. After a restore it queues every
/// stored field again, and the server puts an item it doesn't know into the account of whoever
/// sends it first. So a task of a shared project could end up in this account's Inbox.
///
/// While pages are missing, the new items without a place are noted (``arriving``). That changes
/// nothing yet. Only a restore protects those that still have none (``protected``), and only in an
/// account that has or had shared projects: with everything that hangs on them they lose their
/// rows and are not sent. Their fields and the user's changes to them stay in the store.
///
/// The restored server ends that, item by item:
/// - a page says where the item belongs, or what it is on does: it is back at once, unless that is
///   a project this account may not see or whose owner is not confirmed;
/// - the pull is complete and brought the item: a task without a project is in the Inbox.
///
/// An item that the server doesn't bring stays protected, also in later syncs and restores.
///
/// **What this device made itself is never noted**, whether it names a project, the Inbox or
/// nothing at all, and neither is what an earlier, complete pull brought. Both are sent as ever.
///
/// Kept in `sync_meta` of the account's own store, in the transaction of the answer: IDs only.
struct UnplacedItems: Codable, Hashable, Sendable {
    /// The `sync_meta` key.
    static let key = "unplaced_items"

    /// New in the pull that goes on now, without a place when their last op came.
    private(set) var arriving: Set<EntityRef> = []
    /// Without a place when the server was restored.
    private(set) var protected: Set<EntityRef> = []
    /// Those of ``protected`` that the restored server has.
    private(set) var returned: Set<EntityRef> = []

    private static let projectField = TaskField.projectID.rawValue
    /// The kinds that belong to a project, each with what else can say to which one, first the most
    /// direct. A reminder is the account's own, whatever it is on.
    private static let parents: [EntityKind: [(field: String, kind: EntityKind)]] = [
        .task: [("parent_id", .task), ("series_id", .task)],
        .section: [], "note": [], "field": [], "rule": [], "form": [],
        .comment: [("task_id", .task), ("note_id", "note")],
        "attachment": [("task_id", .task), ("note_id", "note"), ("comment_id", .comment)],
        "time_entry": [("task_id", .task)],
        "habit_tally": [("series_id", .task)],
    ]

    /// - Throws: ``LocalStoreError/corruptValue(_:)`` for a value that does not decode. Going on
    ///   without it could send what belongs to nobody known.
    static func read(_ tx: any LocalStoreTransaction) throws -> UnplacedItems {
        guard let data = try tx.syncMetadata(key) else { return UnplacedItems() }
        guard let stored = try? JSONDecoder().decode(UnplacedItems.self, from: data) else {
            throw LocalStoreError.corruptValue("sync_meta.\(key)")
        }
        return stored
    }

    func write(replacing stored: UnplacedItems, in tx: any LocalStoreTransaction) throws {
        guard self != stored else { return }
        try tx.setSyncMetadata(self == UnplacedItems() ? nil : JSONCoding.encode(self), for: Self.key)
    }

    // MARK: - A pull

    /// Notes what a page brings. Call it before the page is applied.
    ///
    /// - Parameters:
    ///   - isShared: the account has shared projects, or a restore left some open. Otherwise every
    ///     item is its own.
    ///   - hasMore: more pages follow. Without them an item that names no place has none.
    mutating func note(
        _ received: [ReceivedOp], isShared: Bool, hasMore: Bool, in tx: any LocalStoreTransaction
    ) throws {
        let touched = Set(received.map(\.entity))
        returned.formUnion(protected.intersection(touched))
        guard isShared, hasMore else { return }
        for entity in touched where Self.parents[entity.kind] != nil && !protected.contains(entity) {
            // What this device made has a field or a waiting change here already.
            guard try !Self.isStored(entity, in: tx), try tx.pendingOps(.entity(entity), limit: 1).isEmpty
            else { continue }
            arriving.insert(entity)
        }
    }

    /// Settles what an answer decided. Call it once the answer is applied, with all it removes.
    ///
    /// - Parameters:
    ///   - isComplete: it was the last page.
    ///   - earlier: ``hidden(in:)`` before the answer was applied.
    ///   - isAccessible: whether the content of a project may be shown and sent.
    ///   - requeue: `false` for an account that encrypts, which sends no shared field again
    ///     (``EncryptedRestoreReplay``).
    /// - Returns: what is back, with everything that hangs on it. Its rows have to be derived.
    mutating func settle(
        _ received: [ReceivedOp], isComplete: Bool, requeue: Bool, hidden earlier: Set<EntityRef>, at now: Date,
        in tx: any LocalStoreTransaction, isAccessible: (String) -> Bool
    ) throws -> Set<EntityRef> {
        let open = arriving.union(protected)
        if isComplete {
            arriving = []
        } else if !arriving.isEmpty {
            for entity in Set(received.map(\.entity)).intersection(arriving)
            where try Self.place(of: entity, open: open, in: tx) != nil { arriving.remove(entity) }
        }
        guard !protected.isEmpty else { return [] }
        // The server deleted these, or they went aside or were removed with their project.
        let gone = try protected.filter { try !Self.isStored($0, in: tx) }
        protected.subtract(gone)
        returned.subtract(gone)
        let staying = try protected.filter { entity in
            switch try Self.place(of: entity, open: open, in: tx) {
            case .inbox?: return false
            case .project(let project)?: return !isAccessible(project)
            case nil: return !isComplete || !returned.contains(entity)
            }
        }
        // What hangs on an item that stays waits with it.
        let closed = try Self.contents(of: staying, in: tx)
        let released = protected.subtracting(closed)
        // The user's own subtask of a deleted task, for example, is an ordinary task again.
        let back = try Self.contents(of: released.union(gone), in: tx).subtracting(closed).subtracting(gone)
        protected.subtract(released)
        returned.subtract(released)
        // The answer can put something with a row below an item that stays, or take it away again.
        let hidden = try self.hidden(in: tx)
        for entity in hidden.subtracting(earlier) { try Self.removeRow(of: entity, in: tx) }
        let shown = back.union(earlier.subtracting(hidden).subtracting(gone))
        guard requeue else { return shown }
        for entity in back.sorted() {
            for register in try tx.fieldRegisters(of: entity) {
                try tx.insertPendingOp(
                    PendingOp(
                        id: .generate(), entity: entity, field: register.field, value: register.value,
                        ts: register.ts, device: register.device, createdAt: now))
            }
        }
        return shown
    }

    // MARK: - A restore

    /// The server was restored: protects what has no place. Call it once the projects that are not
    /// confirmed are kept aside.
    ///
    /// - Parameters:
    ///   - isShared: as for ``note(_:isShared:hasMore:in:)``, before the restore.
    ///   - reemitted: what ``LocalStoreTransaction/resetForNewGeneration(_:now:)`` returned.
    /// - Returns: what has no row from now on (``hidden(in:)``).
    mutating func restart(
        isShared: Bool, reemitted: [PendingOp], in tx: any LocalStoreTransaction
    ) throws -> Set<EntityRef> {
        let open = arriving.union(protected)
        let unplaced = try isShared ? arriving.filter { try Self.place(of: $0, open: open, in: tx) == nil } : []
        protected = try protected.union(unplaced).filter { try Self.isStored($0, in: tx) }
        arriving = []
        returned = []
        let hidden = try self.hidden(in: tx)
        guard !hidden.isEmpty else { return [] }
        // They only repeat the fields, which stay. The user's own changes wait (``held(in:)``).
        try tx.removePendingOps(reemitted.filter { hidden.contains($0.entity) }.map(\.id))
        for entity in hidden { try Self.removeRow(of: entity, in: tx) }
        return hidden
    }

    /// Removes a row that can be derived again from the fields and the waiting changes.
    private static func removeRow(of entity: EntityRef, in tx: any LocalStoreTransaction) throws {
        // The row of an item whose creation was refused exists nowhere else.
        let waiting = try isStored(entity, in: tx) ? [] : tx.pendingOps(.entity(entity), limit: nil)
        guard !waiting.contains(where: \.status.isRejected) else { return }
        switch entity.kind {
        case .task: try tx.removeTask(TaskID(entity.id))
        case .section: try tx.removeSection(SectionID(entity.id))
        case .comment: try tx.removeComment(CommentID(entity.id))
        case .reminder: try tx.removeReminder(ReminderID(entity.id))
        default: break
        }
    }

    // MARK: - What is protected

    /// The protected items and everything that hangs on them. None of it has a row.
    func hidden(in tx: any LocalStoreTransaction) throws -> Set<EntityRef> {
        try Self.contents(of: protected, in: tx)
    }

    /// What no request may carry: ``hidden(in:)``, and changes that would move something else to it.
    func held(in tx: any LocalStoreTransaction) throws -> Set<EntityRef> {
        guard !protected.isEmpty else { return [] }
        return protected.union(try ProjectContents(of: Set(protected.map(\.id)), in: tx).affected)
    }

    /// `items` and everything that hangs on them. What names a project of its own does not.
    private static func contents(
        of items: Set<EntityRef>, in tx: any LocalStoreTransaction
    ) throws -> Set<EntityRef> {
        guard !items.isEmpty else { return [] }
        let contents = try ProjectContents(of: Set(items.map(\.id)), in: tx).entities
        // It takes the IDs for projects. None of them is one, and none hangs on an item.
        return items.union(contents.filter { $0.kind != .project })
    }

    // MARK: - Where an item belongs

    /// Whether the server said that `item` is outside `projects`: with another project, or with `null`. A
    /// missing `project_id` doesn't say so. A pull leaves out what this device once wrote, so another owner's
    /// task that it put into the project looks like one in the Inbox. Any other value says nothing either:
    /// it is stored as it came. What the server never sent is outside: it is not in the store, or only this
    /// device has it.
    static func isKnownOutside(
        _ projects: Set<String>, _ item: EntityRef, in tx: any LocalStoreTransaction
    ) throws -> Bool {
        guard try isStored(item, in: tx) else { return true }
        switch try place(of: item, open: [], needsNull: true, in: tx) {
        case .inbox?: return true
        case .project(let project)?: return !projects.contains(project)
        case nil: return false
        }
    }

    private enum Home {
        case inbox
        case project(String)
    }

    /// Where an item belongs as far as the server said, `nil` for unknown. Its project decides,
    /// then what it is on or part of: that can be missing here, or be one of `open` itself.
    /// - Parameter needsNull: only an explicit `null` puts an item into the Inbox.
    private static func place(
        of entity: EntityRef, open: Set<EntityRef>, needsNull: Bool = false, in tx: any LocalStoreTransaction
    ) throws -> Home? {
        var next: EntityRef? = entity
        var seen: Set<EntityRef> = []
        while let current = next, seen.insert(current).inserted {
            let registers = try tx.fieldRegisters(of: current)
            guard !registers.isEmpty else { return nil }
            let values = Dictionary(registers.map { ($0.field, $0.value) }, uniquingKeysWith: { first, _ in first })
            if let project = id(values[projectField]) { return .project(project) }
            if needsNull, let value = values[projectField], !isNull(value) { return nil }
            next = nil
            for link in parents[current.kind] ?? [] where next == nil {
                next = id(values[link.field]).map { EntityRef(kind: link.kind, id: $0) }
            }
            // `null` says that it is in no project. So does a missing field, but only of an item
            // that came whole.
            if next == nil {
                return values[projectField] != nil || !needsNull && !open.contains(current) ? .inbox : nil
            }
        }
        return nil
    }

    private static func id(_ value: Data?) -> String? {
        value.flatMap(RestoreAccessGuard.string).flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func isNull(_ value: Data) -> Bool {
        (try? JSONDecoder().decode(JSONValue.self, from: value)) == .null
    }

    private static func isStored(_ entity: EntityRef, in tx: any LocalStoreTransaction) throws -> Bool {
        try !tx.fieldRegisters(of: entity).isEmpty
    }
}
