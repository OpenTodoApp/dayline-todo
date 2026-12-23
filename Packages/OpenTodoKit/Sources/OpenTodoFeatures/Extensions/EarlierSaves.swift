import OpenTodoExtensionBridge
import OpenTodoModel

// What the extensions saved for an account as plain text before the app learned that it is
// encrypted (issue #81; docs/encrypted-share-inbox-1.1.md, "Saved before the encryption"). It is
// never taken in by itself. While the account is unlocked the user decides about it in Settings ›
// Account & Server. Everything here lives in memory only, as long as the account's intake.

/// A completion or a reopen from the Today widget that the app had not applied when the account
/// turned out to be encrypted. It is only shown: the task may have changed on another device since,
/// so the user changes it in the app, or not, and then discards the entry.
public struct EarlierWidgetChange: Hashable, Sendable, Identifiable {
    /// What the task is like now, in the account's own database.
    public enum TaskNow: Hashable, Sendable {
        case open(title: String)
        case completed(title: String)
        /// It was deleted, or this device does not have it.
        case missing
    }

    public let command: ExtensionCommand
    public let task: TaskNow

    public var id: CommandID { command.id }
    /// `false` for a reopen.
    public var completes: Bool {
        guard case .complete = command.action else { return false }
        return true
    }
}

/// Everything that waits for the user's decision, as the last pass found it.
public struct EarlierSaves: Hashable, Sendable {
    /// Oldest first. The first one is offered; the next follows once it is decided.
    public var shares: [ExtensionCommand] = []
    /// The Inboxes to pick from when the workspace of the first share is gone, as
    /// ``ExtensionCommandIntake/workspacesForReview`` has them.
    public var workspaces: [Workspace]?
    /// Oldest first.
    public var widgetChanges: [EarlierWidgetChange] = []

    public init() {}

    var commands: [ExtensionCommand] { shares + widgetChanges.map(\.command) }
}

/// What became of a share the user chose to add (``ExtensionCommandIntake/addEarlierShare(_:with:destination:)``).
public enum EarlierShareResult: Hashable, Sendable {
    /// Its task is in the account's database now: the app should sync.
    case added
    /// It was taken in before, and its task is still there. Nothing was written.
    case alreadyAdded
    /// It was taken in before, and its task says something else than the user entered now. Nothing
    /// of that was stored, and the entry still waits, so the text does not go unseen.
    case changesNotSaved
    /// It was taken in before, and its task was deleted since. The task stays deleted, and the entry
    /// still waits until the user discards it.
    case deletedSince
    /// Nothing was written, and it still waits.
    case kept

    /// The entry was taken in before and still waits, for the user to read why saving it again did
    /// nothing. Only they remove it now.
    public var needsAttention: Bool { self == .changesNotSaved || self == .deletedSince }
}
