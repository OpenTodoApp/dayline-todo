import Foundation
import OpenTodoModel

// Add Task without a project while several accounts are signed in (issue #60). The user's
// Default for New Tasks (``WorkspaceViews/captureDefault``) names one Inbox: one workspace of
// one account, whichever account Dayline shows. Everything here decides where a task may go
// and never picks another place for it. ``AccountSession/store(_:in:for:mayWrite:)`` writes.

/// One workspace's Inbox in an ordinary account, open or not.
public struct IntentInbox: Hashable, Sendable {
    /// The account and its workspace. The same value ``WorkspaceViews/captureDefault`` holds.
    public let id: WorkspaceRef
    /// `nil` for a server without a workspace directory, and where the account may not be named.
    public let workspace: Workspace?

    public init(id: WorkspaceRef, workspace: Workspace?) {
        self.id = id
        self.workspace = workspace
    }
}

/// Where Add Task can store a task that names no project.
public enum IntentDestination: Hashable, Sendable {
    case inbox(IntentInbox)
    /// The Inbox of the open account, which is encrypted, was reported as such or is not known to be
    /// ordinary (issue #81). It can't be the default, nothing about it is named, and the task goes
    /// through the checks of that account's own session.
    case openProtectedAccount
}

/// The user's Default for New Tasks when an intent starts.
public enum IntentCaptureDefault: Hashable, Sendable {
    /// "Ask Every Time".
    case ask
    case inbox(WorkspaceRef)
    /// There was one, and its account or workspace is gone (``ServerViewStore/lostCaptureDefault``).
    /// Until the user chooses again, no other Inbox takes its place unasked.
    case lost
    /// The setting can't be read, so there may be one that is not known.
    case unreadable

    /// The setting as it is now. One that could not be read before is read again first.
    @MainActor
    public init(_ store: ServerViewStore) {
        store.reloadIfNeeded()
        if !store.isAvailable {
            self = .unreadable
        } else if let source = store.views.captureDefault {
            self = .inbox(source)
        } else {
            self = store.lostCaptureDefault ? .lost : .ask
        }
    }

    /// Whether the user has to say which Inbox is meant, even if there is only one.
    var isMissing: Bool {
        switch self {
        case .ask, .inbox: false
        case .lost, .unreadable: true
        }
    }
}

/// What Add Task does without a project.
public enum IntentCaptureRoute: Hashable, Sendable {
    case store(IntentDestination)
    /// Nothing says which one is meant, so only the user can.
    case ask([IntentDestination])
}

/// The destinations of the signed-in accounts at one moment.
public struct IntentCaptureOptions: Hashable, Sendable {
    /// The account that is open; `nil` while none is, although others are signed in.
    public let openOwner: RouteOwner?
    /// The open account's first, then the others in the order of the account list.
    public let destinations: [IntentDestination]
    /// Whether an account that may have an Inbox could not be read, has to sign in again or
    /// never said whether it is encrypted.
    public let isPartial: Bool
    /// Whether only one account is signed in. Combined Lists is not there then, so its Default for
    /// New Tasks is set in Settings.
    public let isSingleAccount: Bool

    public init(
        openOwner: RouteOwner?, destinations: [IntentDestination], isPartial: Bool, isSingleAccount: Bool = false
    ) {
        self.openOwner = openOwner
        self.destinations = destinations
        self.isPartial = isPartial
        self.isSingleAccount = isSingleAccount
    }

    /// The default when it is there, exactly. A default that is not is never replaced, not even
    /// by the only Inbox left. Without one, a single destination needs no question, but only in
    /// the account the user has open and only when no other account is missing.
    public func route(for preference: IntentCaptureDefault) -> IntentCaptureRoute {
        switch preference {
        case let .inbox(id):
            for case let .inbox(inbox) in destinations where inbox.id == id { return .store(.inbox(inbox)) }
        case .ask:
            if !isPartial, destinations.count == 1, let only = destinations.first, isOpen(only) {
                return .store(only)
            }
        case .lost, .unreadable:
            break
        }
        return .ask(destinations)
    }

    private func isOpen(_ destination: IntentDestination) -> Bool {
        switch destination {
        case let .inbox(inbox): inbox.id.owner == openOwner
        case .openProtectedAccount: true
        }
    }
}

/// What became of a task that ``AccountSession/store(_:in:for:mayWrite:)`` took.
public struct IntentCaptureReceipt: Sendable {
    /// The repository of the Inbox's account, with its owner.
    public let target: IntentTarget
    /// Whether the task waits on this device until the account's server confirmed the Inbox. No
    /// list has it yet, and if the Inbox is gone the user is asked where it should go.
    public let isWaiting: Bool

    public init(target: IntentTarget, isWaiting: Bool = false) {
        self.target = target
        self.isWaiting = isWaiting
    }
}

/// Why nothing was stored: an account, its access or the workspace is not there any more, or
/// can't be read. It names nothing, so it can be reported anywhere.
public struct IntentCaptureUnavailable: Error, Hashable, Sendable {
    /// The account no longer has the workspace, maybe only since its server was asked just now. The
    /// Inboxes read from now on are without it, so the user can be asked for another one.
    public let isInboxGone: Bool

    public init(isInboxGone: Bool = false) {
        self.isInboxGone = isInboxGone
    }
}

/// The Inboxes one question offers, like ``TaskChoicePage``: the system answers with the text
/// of an option, so every text has to name exactly one of them.
public struct InboxChoicePage: Hashable, Sendable {
    public struct Row: Hashable, Sendable {
        public let destination: IntentDestination
        public let label: String
    }

    public enum Answer: Hashable, Sendable {
        case destination(IntentDestination)
        /// The next page.
        case more
    }

    public let rows: [Row]
    /// Whether another page follows; the question then offers it after the rows.
    public let hasMore: Bool

    /// - Parameters:
    ///   - reserved: The texts of the question's other options.
    ///   - label: What a destination is called. Two with the same name get a number.
    public static func pages(
        of destinations: [IntentDestination], avoiding reserved: Set<String> = [], size: Int = TaskChoicePage.size,
        label: (IntentDestination) -> String
    ) -> [InboxChoicePage] {
        let texts = destinations.map { destination in
            label(destination).split(whereSeparator: \.isNewline).joined(separator: " ")
        }
        let rows = zip(destinations, TaskChoicePage.distinct(texts, avoiding: reserved)).map {
            Row(destination: $0, label: $1)
        }
        return stride(from: 0, to: rows.count, by: size).map { start in
            let end = min(start + size, rows.count)
            return InboxChoicePage(rows: Array(rows[start..<end]), hasMore: end < rows.count)
        }
    }

    /// What `chosen` stands for among the options as `shown`: the rows, then "More" when
    /// ``hasMore``, then Cancel. `nil` for Cancel and for a text that is not there or there
    /// twice: an Inbox is never guessed.
    public func answer(_ chosen: String, among shown: [String]) -> Answer? {
        guard let index = TaskChoicePage.position(of: chosen, among: shown) else { return nil }
        if rows.indices.contains(index) { return .destination(rows[index].destination) }
        return hasMore && index == rows.count ? .more : nil
    }
}
