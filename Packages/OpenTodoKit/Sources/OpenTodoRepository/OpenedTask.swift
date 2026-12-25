import OpenTodoModel
import OpenTodoSync

/// The task that a screen has open, told apart from another one with the same ID (issue #81). After a
/// server restore a project of the account's own can be kept aside while another owner's has its ID,
/// or somebody else's project can have another owner. Then the store has that owner's task under the
/// ID of the one on screen. It can even have the same values.
///
/// A screen asks for it when it shows the task, and again whenever ``Repository/undoReachChanges()``
/// yields. It passes it on with every change made there, as it was when the user acted
/// (``Repository/perform(_:on:)``): the write decides in its own transaction. It holds IDs only.
public struct OpenedTask: Hashable, Sendable {
    public let id: TaskID
    /// What was kept aside under ``id``, and whose the task is if its project got another owner
    /// (``Repository/withheldKeys(of:)``). Empty for the account's own task, and for every task of an
    /// account whose server was never restored.
    public let withheldKeys: Set<String>
    /// What was kept aside altogether, and which projects had another owner since a restore: for the
    /// project a change puts something into, and for Retry.
    package let mark: RestoreMark
    /// The server's generation. Every restore gives it a new one.
    package let generation: String?
    /// ``WithheldTasks/owners(in:)``, for the subtasks: one can get another owner than ``id``, or have one
    /// already when ``id`` is new in the project.
    package let owners: [String: String]

    /// - Parameter mark: Without one, every project kept aside, or under another owner since a restore,
    ///   counts as the one that was meant.
    public init(_ id: TaskID, withheldKeys: Set<String> = [], mark: RestoreMark = RestoreMark()) {
        self.init(id, withheldKeys: withheldKeys, mark: mark, generation: nil, owners: [:])
    }

    package init(
        _ id: TaskID, withheldKeys: Set<String>, mark: RestoreMark, generation: String?, owners: [String: String]
    ) {
        self.id = id
        self.withheldKeys = withheldKeys
        self.mark = mark
        self.generation = generation
        self.owners = owners
    }

    /// Something is kept aside under ``id``, so Retry writes nothing about it
    /// (``Repository/isKeptAway(tasks:projects:since:)``). A project that only has another owner doesn't
    /// count: its tasks keep their key for good.
    public var isBesideWithheld: Bool { withheldKeys.contains { !WithheldTasks.isOwner($0) } }
}

/// For a repository that doesn't write in transactions: asks right before it writes.
extension Repository {
    public func openedTask(_ id: TaskID) async throws -> OpenedTask {
        let mark = try await restoreMark()
        return OpenedTask(id, withheldKeys: try await withheldKeys(of: id), mark: mark)
    }

    public func perform(_ command: Command, on opened: OpenedTask) async throws -> CommandID? {
        guard try await isStill(opened) else { return nil }
        return try await perform(command)
    }

    public func actOnOccurrence(_ action: OccurrenceAction, on opened: OpenedTask) async throws -> CommandID? {
        guard try await isStill(opened) else { return nil }
        return try await actOnOccurrence(action)
    }

    public func discardRejectedChanges(on opened: OpenedTask) async throws -> Bool {
        guard try await isStill(opened) else { return false }
        try await discardRejectedChanges(of: opened.id)
        return true
    }

    public func appendToNote(on opened: OpenedTask, text: String, appendID: String) async throws {
        guard try await isStill(opened) else { throw NoteAppendError.notFound }
        try await appendToNote(opened.id, text: text, appendID: appendID)
    }

    /// Whether the ID still stands for the task it stood for in `opened`. Only for a message: the
    /// writes above decide for themselves.
    public func isStill(_ opened: OpenedTask) async throws -> Bool {
        try await withheldKeys(of: opened.id) == opened.withheldKeys
    }
}
