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
// | app → widget     | `widget-lists.json` (latest wins) | ``SharedWidgetLists``            |
// | extension → app  | `shares/<command id>.json` (each) | ``ExtensionCommand``             |
// | extension → app  | `widget-changes/<command id>.json` (each) | ``ExtensionCommand``     |
// | extension → app  | `open-request.json` (latest wins) | ``SharedOpenRequest``            |
// | app → extension  | `share-inbox.json` (latest wins)  | ``ShareInboxAddress``            |
// | extension → app  | `sealed/<command id>.json` (each) | ``SealedShare``                  |
// | app → extension  | `share-destinations.json` (latest wins) | ``ShareChoices``           |
//
// The address and the sealed shares are for an encrypted account only (issue #81): the Share
// extension seals a new task to the app's public key instead of queueing it as plain text
// (`SealedShare.swift`). The destinations exist only while several accounts are enrolled (issue
// #60, `SharedContainer+ShareTargets.swift`).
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
/// account (server, user, credentials) is in the shared container, except the names the share
/// sheet shows for the unencrypted ones while several are enrolled (``ShareChoice``).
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

/// What a withheld Today state still says of its account (issue #81,
/// ``SharedTodayState/withholding(_:)``): how many tasks Today holds, as the app icon's badge
/// shows it, and nothing else. Never a title, a note, a project, a date or a task's ID.
public struct SharedWithheldAccount: Hashable, Sendable, Codable {
    /// Today's open tasks, as one number.
    public struct TodayCount: Hashable, Sendable, Codable {
        public var openCount: Int
        /// The account's next day start. The number is of the day before it: what joins Today
        /// after that is not said here, so the number is not shown any more.
        public var validUntil: Date

        public init(openCount: Int, validUntil: Date) {
            self.openCount = openCount
            self.validUntil = validUntil
        }

        /// The number to show at `date`; `nil` once its day is over.
        public func openCount(at date: Date) -> Int? {
            date < validUntil && openCount >= 0 ? openCount : nil
        }
    }

    /// The account's random local ID (``SharedAccount/id``). It only ties the number to its
    /// account: another one never keeps it, and a sign-out hides it. Nothing is queued for it.
    public var id: String
    /// `nil` while no number may be shown.
    public var today: TodayCount?

    public init(id: String, today: TodayCount? = nil) {
        self.id = id
        self.today = today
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
    /// export grant. Like ``signedOut`` it carries no ``account`` and no tasks, so nothing can
    /// be queued; the widget asks to open the app, not to sign in. Absent on the wire otherwise
    /// (an older extension reads it as signed out).
    public var withheld: Bool?
    /// What a withheld state may still say (``withholding(_:)``); `nil` for ``withheld``, and
    /// meaningless in a state that is not withheld.
    public var withheldAccount: SharedWithheldAccount?

    public init(
        account: SharedAccount?, today: TodaySnapshot, notCompletableTaskIDs: [TaskID] = [],
        version: Int = ExtensionSchema.version
    ) {
        self.version = version
        self.account = account
        self.today = account == nil ? .none : today
        self.notCompletableTaskIDs = account == nil ? [] : notCompletableTaskIDs
        withheld = nil
        withheldAccount = nil
    }

    /// No account signed in: nothing to show, nothing to queue.
    public static let signedOut = SharedTodayState(account: nil, today: .none)

    /// An account is signed in, but its content stays in the app (issue #81): nothing to
    /// show, nothing to queue, no count and no account named.
    public static let withheld: SharedTodayState = {
        var state = SharedTodayState(account: nil, today: .none)
        state.withheld = true
        return state
    }()

    /// ``withheld`` with what `account` may still say outside the app.
    public static func withholding(_ account: SharedWithheldAccount) -> SharedTodayState {
        var state = SharedTodayState.withheld
        state.withheldAccount = account
        return state
    }

    /// `true` for ``withheld`` and ``withholding(_:)``. A state that names an ``account`` is
    /// never withheld.
    public var isWithheld: Bool { account == nil && withheld == true }

    /// Whose state it is, withheld or not: once that account signed out, nothing of it is shown
    /// or written (``SharedContainer/readState()``).
    var ownerID: String? { account?.id ?? withheldAccount?.id }

    /// Ignore the time within a day. Across account days even identical rows change the
    /// widget's freshness, for instance when future tasks did not fit in the snapshot.
    public func hasSameContent(as other: SharedTodayState, calendar: Calendar = .current) -> Bool {
        version == other.version && account == other.account && today.hasSameContent(as: other.today)
            && notCompletableTaskIDs == other.notCompletableTaskIDs && isWithheld == other.isWithheld
            && withheldAccount == other.withheldAccount
            && (account == nil
                || today.accountDay(today.generatedAt, in: calendar)
                    == other.today.accountDay(other.today.generatedAt, in: calendar))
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
        /// while it was completed by ``ExtensionCommand/issuedAt`` or still bears the completion
        /// time named in ``ExtensionCommand/follows`` after a clock correction.
        case reopen(TaskID)
        /// Create a task in the Inbox. The task ID is generated in the extension, so a
        /// repeated intake finds the task it already created.
        case create(taskID: TaskID, title: String, notes: String?)
    }

    /// The Inbox a share was saved to when the share sheet offered several (issue #60). The
    /// account is always ``ExtensionCommand/accountID``.
    public struct Destination: Hashable, Sendable, Codable {
        /// The workspace shown for it; `nil` on a server without workspaces.
        public var workspaceID: WorkspaceID?

        public init(workspaceID: WorkspaceID? = nil) {
            self.workspaceID = workspaceID
        }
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
    /// `nil` for the account's default Inbox, and in every file written before there was a choice.
    public var destination: Destination?
    /// The due date of a new task from Siri or Shortcuts that waits here until its account's server
    /// has confirmed the workspace (issue #60). No extension saves one.
    public var due: Due?
    /// For a completion or reopening: ``WidgetTodayContent/Row/namesake`` of the row (issue #81).
    /// `nil` for almost every task, and in every file written before there was a mark: the app then
    /// never changes a task that has the ID of an earlier one.
    public var namesake: String?
    /// For a completion or reopening: the change of the same row it was made after, when its time does
    /// not say so because the clock was set back or both have the same time (``inOrder(_:)``).
    /// `nil` for almost every one, and in every file written before there was a reference: these go by
    /// their time alone. An earlier build ignores it.
    public var follows: Reference?

    public init(
        id: CommandID = .generate(), accountID: String, action: Action, issuedAt: Date, source: Source,
        destination: Destination? = nil, due: Due? = nil, namesake: String? = nil,
        version: Int = ExtensionSchema.version
    ) {
        self.version = version
        self.id = id
        self.accountID = accountID
        self.action = action
        self.issuedAt = issuedAt
        self.source = source
        self.destination = destination
        self.due = due
        self.namesake = namesake
    }

    /// The row the change was made on.
    public var shown: ShownTask { ShownTask(taskID, namesake: namesake) }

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
