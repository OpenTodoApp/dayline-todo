import Foundation
import OpenTodoModel
import OpenTodoPersistence
import Synchronization

/// Which tasks are kept aside with a project of the account's own that a server restore left
/// without a confirmed owner (issue #81, ``WithheldProjects``), or because nobody knows where they
/// belong since then (``UnplacedItems``). It only reads, and only IDs: for what the app keeps about
/// a task outside the store, such as text that is not saved yet.
///
/// Also which tasks in the store have the ID of an earlier one: of one kept aside, or of one that
/// was in somebody else's project before a restore gave that another owner (``FormerShares``).
package enum WithheldTasks {
    /// The keys that tell the task with this ID from another one that has it or had it, empty for none:
    /// those of the parts that hold `task`, and one of the owner that its project got.
    ///
    /// Every time a project is kept aside its part gets a new key, and the key goes when the
    /// project comes back. So a task that the store shows while one of these keys is there is
    /// another one with the same ID.
    ///
    /// A task without a known place has the key of that record until it is shown again or gone.
    ///
    /// One that was in somebody else's project before a restore gave that another owner has a key of
    /// that owner (``isOwner(_:)``). It stays for good, and changes only with the owner.
    ///
    /// - Throws: ``LocalStoreError/corruptValue(_:)`` when a part that may hold the task cannot be
    ///   read: that is not "none". One that is missing may hold any task. One that is damaged may hold
    ///   those it still names, and every task here that can be somebody else's.
    package static func keys(of task: TaskID, in tx: any LocalStoreTransaction) throws -> Set<String> {
        var keys = try parts(of: task, in: tx)
        if try UnplacedItems.read(tx).hidden(in: tx).contains(.task(task)) { keys.insert(UnplacedItems.key) }
        if let owner = try owners(in: tx)[task.rawValue] { keys.insert(ownerPrefix + owner) }
        return keys
    }

    private static let ownerPrefix = FormerShares.key + "."

    /// Whether a key of ``keys(of:in:)`` says whose the task is now, and not that something is kept
    /// aside under its ID.
    package static func isOwner(_ key: String) -> Bool { key.hasPrefix(ownerPrefix) }

    /// Which tasks were in somebody else's project before a restore gave that another owner, by ID,
    /// each with a mark of the owner (``FormerShares/marks``).
    package static func owners(in tx: any LocalStoreTransaction) throws -> [String: String] {
        try FormerShares.read(tx).marks
    }

    private static func parts(of task: TaskID, in tx: any LocalStoreTransaction) throws -> Set<String> {
        let parts = try allParts(in: tx)
        guard !parts.isEmpty else { return [] }
        // As the part was encoded. A project can be large: most tasks need no decoding.
        let quoted = try JSONEncoder().encode(task.rawValue)
        return try parts.filter { key in
            let data = try data(of: key, in: tx)
            if data.range(of: quoted) != nil { return try part(key, from: data).tasks.contains(task) }
            // Damaged data can have lost the ID. That must not pass for "not in it" where the task can be
            // the next owner's. What is clearly the account's own stays in reach.
            if try canBeSomebodyElses(task, in: tx) { try checkReadable(key, data) }
            return false
        }
    }

    /// Whether the store has the task in a project of somebody else, or cannot tell where it is.
    private static func canBeSomebodyElses(_ task: TaskID, in tx: any LocalStoreTransaction) throws -> Bool {
        guard var projects = try SyncMetadata.read(tx).sharedProjects else { return true }
        let directory = try TeamDirectory.read(tx)
        projects.formUnion(directory.map(\.projectID.rawValue))
        projects.subtract(directory.filter { $0.role == .owner }.map(\.projectID.rawValue))
        return try !UnplacedItems.isKnownOutside(projects, .task(task), in: tx)
    }

    // MARK: - Another task with the same ID

    /// The mark of the task that has the ID of an earlier one (``TaskNamesake/mark``), `nil` for an
    /// ID that never stood for another task. It says nothing about whether the store has such a task.
    ///
    /// What has no known place is left out: a change to it waits on the device with it.
    ///
    /// - Throws: ``LocalStoreError/corruptValue(_:)``, as ``keys(of:in:)``.
    package static func mark(of task: TaskID, in tx: any LocalStoreTransaction) throws -> String? {
        try mark(of: try parts(of: task, in: tx), in: tx) ?? FormerShares.read(tx).marks[task.rawValue]
    }

    /// ``mark(of:in:)`` of every ID that has one.
    package static func marks(in tx: any LocalStoreTransaction) throws -> [TaskID: String] {
        var holders: [TaskID: Set<String>] = [:]
        for key in try allParts(in: tx) {
            for task in try part(key, from: data(of: key, in: tx)).tasks { holders[task, default: []].insert(key) }
        }
        let marks = Dictionary(
            uniqueKeysWithValues: try FormerShares.read(tx).marks.map { (TaskID($0.key), $0.value) })
        // What is kept aside of the account's own counts first.
        return try marks.merging(holders.compactMapValues { try mark(of: $0, in: tx) }) { _, own in own }
    }

    /// The tasks in the store that have the ID of an earlier one.
    package static func namesakes(in tx: any LocalStoreTransaction) throws -> [TaskID: TaskNamesake] {
        var namesakes: [TaskID: TaskNamesake] = [:]
        for (id, mark) in try marks(in: tx) {
            guard let task = try tx.task(id) else { continue }
            namesakes[id] = TaskNamesake(mark: mark, task: task)
        }
        return namesakes
    }

    /// Whether a change made on the row `shown` may write to `task`, which is that task or one that
    /// changes with it, such as a subtask. Ask in the transaction that writes.
    ///
    /// The row's task has to be the one that has the ID now: a namesake only for a change that names
    /// it, and the account's own only for one that names none. The other task must not be another
    /// namesake: a restore can come after the subtasks were read. A mark of ``FormerShares`` stays for
    /// good, so there the owner can have put a task that has one below one that has none, or another
    /// one. What is below the row's task now belongs to it.
    package static func isShown(
        _ shown: ShownTask, writing task: TaskID, in tx: any LocalStoreTransaction
    ) throws -> Bool {
        guard try mark(of: shown.id, in: tx) == shown.namesake else { return false }
        guard task != shown.id, let mark = try mark(of: task, in: tx) else { return true }
        if mark == shown.namesake { return true }
        return try parts(of: task, in: tx).isEmpty && isBelow(task, shown.id, in: tx)
    }

    /// Whether both tasks are in the store, and `task` is a subtask of the other one at any depth.
    private static func isBelow(_ task: TaskID, _ other: TaskID, in tx: any LocalStoreTransaction) throws -> Bool {
        guard try tx.task(other) != nil else { return false }
        var seen: Set<TaskID> = []
        var next = try tx.task(task)?.parentID
        while let parent = next, seen.insert(parent).inserted {
            if parent == other { return true }
            next = try tx.task(parent)?.parentID
        }
        return false
    }

    /// The generation is in it as in ``RestoreProtection/mark(in:)``: after another restore the ID
    /// can belong to a third project, and nothing more is kept aside for that.
    private static func mark(of parts: Set<String>, in tx: any LocalStoreTransaction) throws -> String? {
        guard !parts.isEmpty else { return nil }
        let generation = try tx.syncCheckpoint().generation ?? ""
        return FormerShares.shortHash(parts.sorted() + [generation])
    }

    // MARK: - Reading the parts

    private static func allParts(in tx: any LocalStoreTransaction) throws -> Set<String> {
        Set(try RestoredProjects.read(tx).withheld.values.flatMap(\.parts))
    }

    private static func data(of key: String, in tx: any LocalStoreTransaction) throws -> Data {
        guard let data = try tx.syncMetadata(key) else { throw LocalStoreError.corruptValue("sync_meta.\(key)") }
        return data
    }

    private static func part(_ key: String, from data: Data) throws -> Part {
        guard let part = try? JSONDecoder().decode(Part.self, from: data) else {
            throw LocalStoreError.corruptValue("sync_meta.\(key)")
        }
        return part
    }

    /// The parts that this process could read, each with a hash of all its bytes. A large one takes long to
    /// decode, and a task with many subtasks asks for each of them. Nothing changes a part that is kept,
    /// but it can get damaged at any time.
    private static let readable = Mutex<[String: Int]>([:])

    private static func checkReadable(_ key: String, _ data: Data) throws {
        var hasher = Hasher()
        data.withUnsafeBytes { hasher.combine(bytes: $0) }
        let hash = hasher.finalize()
        guard readable.withLock({ $0[key] }) != hash else { return }
        _ = try part(key, from: data)
        readable.withLock { $0[key] = hash }
    }

    /// As much of a part as names its tasks. A waiting change alone does not count: it can be about
    /// a task that stayed where it was.
    private struct Part: Decodable {
        struct Register: Decodable {
            var entity: EntityRef
        }

        struct Row: Decodable {
            var id: TaskID
        }

        var registers: [Register]
        var rows: [Row]

        private enum CodingKeys: String, CodingKey {
            case registers
            case rows = "tasks"
        }

        var tasks: Set<TaskID> {
            Set(rows.map(\.id) + registers.lazy.filter { $0.entity.kind == .task }.map { TaskID($0.entity.id) })
        }
    }
}
