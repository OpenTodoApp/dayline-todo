import Foundation
import OpenTodoModel
import OpenTodoWatchBridge

// What the app and its extensions (the Today widget, the Quick Add control, the Share
// extension) exchange through the App Group container (docs/architecture.md, "Widgets and
// extensions").
//
// | Direction        | File                              | Content                          |
// |------------------|-----------------------------------|----------------------------------|
// | app → extensions | `today.json` (latest wins)        | ``SharedTodayState``             |
// | extension → app  | `queue/<command id>.json` (each)  | ``ExtensionCommand``             |
// | extension → app  | `open-request.json` (latest wins) | ``SharedOpenRequest``            |
//
// The app writes the Today state and sends every change to the server. An extension only
// reads that state and queues commands; it holds no credentials and never talks to the
// network. Every file carries ``ExtensionSchema/version``.

/// The version of every file in the shared container. A reader ignores a file of another
/// version (an app and an extension of different builds after an update): the widget then
/// shows "Open OpenTodo", and a command of another version stays queued until the app that
/// understands it runs. Additive optional fields keep the version, and so does a new command
/// action (``ExtensionCommand/Action/reopen(_:)``): the app and its extensions ship in one
/// bundle, and an app that does not know an action removes the command as one it can never
/// apply (``SharedContainer/queuedCommands()``). Any other change bumps it.
public enum ExtensionSchema {
    public static let version = 1
}

/// The signed-in account, as far as an extension needs to know it: only its local ID, so a
/// command queued for one account is never applied to another. Nothing else about the
/// account (server, user, credentials) is in the shared container.
public struct SharedAccount: Hashable, Sendable, Codable {
    /// The app's local account ID (`AccountID`).
    public var id: String

    public init(id: String) {
        self.id = id
    }

    /// Whether `id` can name an account in a link or an intent parameter: not blank, and
    /// no longer than any ID the app generates could be.
    public static func isUsableID(_ id: String) -> Bool {
        !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && id.utf8.count <= 256
    }
}

/// The latest Today list for the widget, written by the app.
///
/// `account` is `nil` while no account is signed in: the widget then asks the user to open
/// OpenTodo and sign in, and an extension queues nothing. The list is the Watch's
/// ``TodaySnapshot`` (the same rows, cap and day rules), so the widget re-buckets it at the
/// account's day start without new data (``TodaySnapshot/rebucketed(now:calendar:)``).
public struct SharedTodayState: Hashable, Sendable, Codable {
    public var version: Int
    /// The signed-in account; `nil` while signed out.
    public var account: SharedAccount?
    /// Open Overdue, Today and This Evening tasks, plus Today's tasks completed today.
    public var today: TodaySnapshot
    /// Tasks of ``today`` that cannot be completed here (a repeating series, issue #77):
    /// the widget shows no completion button for them.
    public var notCompletableTaskIDs: [TaskID]
    /// `true` while an account is signed in whose content the extensions may not show
    /// (issue #81, ``IntegrationPrivacy``): locked, not known yet, or encrypted without an
    /// export grant. Like ``signedOut`` it carries no account, no tasks and no count, so
    /// nothing can be queued; the widget asks to open the app, not to sign in. Absent on
    /// the wire otherwise (an older extension reads it as signed out).
    public var withheld: Bool?

    public init(
        account: SharedAccount?, today: TodaySnapshot, notCompletableTaskIDs: [TaskID] = [],
        version: Int = ExtensionSchema.version
    ) {
        self.version = version
        self.account = account
        self.today = account == nil ? .none : today
        self.notCompletableTaskIDs = account == nil ? [] : notCompletableTaskIDs
        withheld = nil
    }

    /// No account signed in: nothing to show, nothing to queue.
    public static let signedOut = SharedTodayState(account: nil, today: .none)

    /// An account is signed in, but its content stays in the app (issue #81): nothing to
    /// show, nothing to queue, and no account named.
    public static let withheld: SharedTodayState = {
        var state = SharedTodayState(account: nil, today: .none)
        state.withheld = true
        return state
    }()

    /// `true` for ``withheld``. A state that names an account is never withheld.
    public var isWithheld: Bool { account == nil && withheld == true }

    /// `true` when both show the same thing (only the snapshot's time may differ).
    public func hasSameContent(as other: SharedTodayState) -> Bool {
        version == other.version && account == other.account && today.hasSameContent(as: other.today)
            && notCompletableTaskIDs == other.notCompletableTaskIDs && isWithheld == other.isWithheld
    }
}

/// A change made in an extension, for the app to perform. It becomes a normal ``Command``
/// with the same ``id``, so it is stored, synced and deduplicated like any other change.
public struct ExtensionCommand: Hashable, Sendable, Codable, Identifiable {
    /// Where the change was made (diagnostics; the app treats all alike).
    public enum Source: String, Hashable, Sendable, Codable {
        case widget
        case share
    }

    public enum Action: Hashable, Sendable, Codable {
        /// Complete a task (with its open subtasks unless the account keeps them, as in
        /// the lists).
        case complete(TaskID)
        /// Reopen a task completed in the widget, also when the app took that completion in
        /// already (audit G-3): only the task, as unchecking it in a list does, and only
        /// while it was completed no later than ``ExtensionCommand/issuedAt``.
        case reopen(TaskID)
        /// Create a task in the Inbox. The task ID is generated in the extension, so a
        /// repeated intake finds the task it already created.
        case create(taskID: TaskID, title: String, notes: String?)
    }

    public var version: Int
    /// Generated once in the extension; becomes the ``Command`` ID.
    public var id: CommandID
    /// The account the change was made for (``SharedTodayState/account``). The app drops a
    /// command of any other account.
    public var accountID: String
    public var action: Action
    /// When the user acted: the completion, reopening or creation time.
    public var issuedAt: Date
    public var source: Source

    public init(
        id: CommandID = .generate(), accountID: String, action: Action, issuedAt: Date, source: Source,
        version: Int = ExtensionSchema.version
    ) {
        self.version = version
        self.id = id
        self.accountID = accountID
        self.action = action
        self.issuedAt = issuedAt
        self.source = source
    }

    /// The task the command is about.
    public var taskID: TaskID {
        switch action {
        case let .complete(id), let .reopen(id), let .create(id, _, _): id
        }
    }
}

/// A request from an extension to open a place in the app (the Quick Add control). The app
/// takes it when it becomes active, and only while it is fresh (``isFresh(at:)``), so a
/// request the app never saw does not open Quick Add hours later.
public struct SharedOpenRequest: Hashable, Sendable, Codable {
    public enum Place: String, Hashable, Sendable, Codable {
        case quickAdd
    }

    /// How long a request stays valid.
    public static let lifetime: TimeInterval = 60

    public var version: Int
    public var place: Place
    public var requestedAt: Date

    public init(place: Place, requestedAt: Date, version: Int = ExtensionSchema.version) {
        self.version = version
        self.place = place
        self.requestedAt = requestedAt
    }

    /// Requested at most ``lifetime`` before `now` (and not in the future by more than
    /// that, for a clock that was set back).
    public func isFresh(at now: Date) -> Bool {
        abs(now.timeIntervalSince(requestedAt)) <= Self.lifetime
    }
}

/// Encodes and decodes the shared files. The app and every extension must use it.
public enum ExtensionCoder {
    public static func encode<Value: Encodable>(_ value: Value) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    public static func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        try JSONDecoder().decode(type, from: data)
    }
}
