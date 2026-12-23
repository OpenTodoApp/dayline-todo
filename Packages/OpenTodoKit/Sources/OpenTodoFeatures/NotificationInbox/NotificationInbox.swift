import Foundation
import Observation
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoSync
import Synchronization

// The notifications bell: what it remembers on this device. Team activity comes from the
// same signals and rules as the team notifications (``TeamNotificationRules``); reminders
// are never stored, only whether they were read (``NotificationListModel`` reads them from
// the local copy). Nothing here is synced and nothing is made up: an entry exists only
// because another member's change was pulled.

extension TeamNotificationKind: Codable {}

/// Something another member did that the user asked to hear about. Holds IDs only: the
/// title, the comment and the member's name are read when the entry is shown, so an entry
/// never outlives the user's access to its task and never holds its text.
public struct NotificationEvent: Hashable, Sendable, Codable, Identifiable {
    public var kind: TeamNotificationKind
    public var taskID: TaskID
    /// The new comment, for ``TeamNotificationKind/commented``.
    public var commentID: CommentID?
    /// The account that made the change.
    public var actorID: String
    /// When the change was made (the op's clock).
    public var at: Date

    public init(kind: TeamNotificationKind, taskID: TaskID, commentID: CommentID? = nil, actorID: String, at: Date) {
        self.kind = kind
        self.taskID = taskID
        self.commentID = commentID
        self.actorID = actorID
        self.at = at
    }

    /// The entry for `signal`, or `nil` when the rules give no notification for it
    /// (``TeamNotificationRules/kind(of:me:preferences:)``).
    public init?(_ signal: TeamSignal, me: String, preferences: TeamNotificationPreferences) {
        guard let actor = signal.actor,
            let kind = TeamNotificationRules.kind(of: signal, me: me, preferences: preferences)
        else { return nil }
        var commentID: CommentID?
        if case let .commented(id) = signal.change { commentID = id }
        self.init(kind: kind, taskID: signal.taskID, commentID: commentID, actorID: actor, at: signal.at)
    }

    /// What the system notification for the same change is called within the account
    /// (``TeamNotificationRequest/localIdentifier``), so tapping that one marks this one read
    /// (``NotificationInbox/Opened``). Each account has its own log, so it names no account.
    public var id: String { TeamNotificationRequest(kind: kind, taskID: taskID, title: nil, at: at).localIdentifier }

    /// Completed and reopened are two states of one thing.
    fileprivate var isCompletionChange: Bool { kind == .completed || kind == .reopened }
}

/// One account's entries and what was read, as stored.
public struct NotificationInboxLog: Hashable, Sendable, Codable {
    /// How long an entry stays.
    public static let retention: TimeInterval = 30 * 24 * 60 * 60
    /// How many entries stay, the newest ones.
    public static let limit = 100

    /// Oldest first.
    public private(set) var events: [NotificationEvent]
    /// The read items' identifiers within the account (team activity and reminders), with the
    /// item's time.
    public private(set) var read: [String: Date]

    public init(events: [NotificationEvent] = [], read: [String: Date] = [:]) {
        self.events = events
        self.read = read
    }

    /// Adds `event` once. A task ticked and unticked within five minutes, the rules' limit
    /// for one task, keeps only its last state.
    mutating func add(_ event: NotificationEvent) {
        guard !events.contains(where: { $0.id == event.id }) else { return }
        if event.isCompletionChange,
            let index = events.firstIndex(where: {
                $0.taskID == event.taskID && $0.isCompletionChange
                    && abs($0.at.timeIntervalSince(event.at)) < TeamNotificationRules.minimumInterval
            })
        {
            guard events[index].at < event.at else { return }
            read[events.remove(at: index).id] = nil
        }
        events.append(event)
        events.sort { $0.at < $1.at }
    }

    mutating func markRead(_ items: [String: Date]) {
        read.merge(items) { _, new in new }
    }

    /// Drops what is older than ``retention`` and the oldest entries over ``limit``.
    mutating func prune(at now: Date) {
        let start = now.addingTimeInterval(-Self.retention)
        events = Array(events.filter { $0.at > start }.suffix(Self.limit))
        read = read.filter { $0.value > start }
    }
}

/// Where one account's ``NotificationInboxLog`` is kept.
public protocol NotificationInboxStore: Sendable {
    func load() -> NotificationInboxLog
    func save(_ log: NotificationInboxLog)
}

/// The log in memory (tests, and an account without a data folder).
public final class InMemoryNotificationInboxStore: NotificationInboxStore {
    private let stored: Mutex<NotificationInboxLog>

    public init(_ log: NotificationInboxLog = NotificationInboxLog()) {
        stored = Mutex(log)
    }

    public func load() -> NotificationInboxLog { stored.withLock { $0 } }
    public func save(_ log: NotificationInboxLog) { stored.withLock { $0 = log } }
}

/// The log in one small JSON file in the account's data folder, deleted with it at
/// sign-out. A missing or damaged file reads as an empty log. The account folder itself is
/// never created, so a late write cannot bring a signed-out account's folder back.
public struct FileNotificationInboxStore: NotificationInboxStore {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func load() -> NotificationInboxLog {
        guard let data = try? Data(contentsOf: url),
            let stored = try? JSONDecoder().decode(Stored.self, from: data), stored.version == Self.version
        else { return NotificationInboxLog() }
        return stored.log
    }

    public func save(_ log: NotificationInboxLog) {
        guard let data = try? JSONEncoder().encode(Stored(version: Self.version, log: log)) else { return }
        // Fails when the folder exists already or the account folder is gone; the write
        // then works or fails with it.
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: false)
        try? data.write(to: url, options: .atomic)
    }

    private static let version = 1

    private struct Stored: Codable {
        var version: Int
        var log: NotificationInboxLog
    }
}

extension AccountDataFolder {
    /// The notifications bell's log (``FileNotificationInboxStore``): IDs and times only.
    public var notificationInbox: URL {
        url.appendingPathComponent("Notifications", isDirectory: true)
            .appendingPathComponent("inbox.json", isDirectory: false)
    }
}

/// The open account's bell entries and read marks, one for the app; every window's
/// ``NotificationListModel`` shows them.
@Observable
@MainActor
public final class NotificationInbox {
    /// The account the entries belong to; `nil` while signed out and on fixture data.
    public private(set) var account: AccountID?
    public private(set) var log = NotificationInboxLog()

    @ObservationIgnored private var store: (any NotificationInboxStore)?
    @ObservationIgnored let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    /// Opens `account`'s log, or none. The previous account's stays in its own folder and
    /// is no longer shown or written.
    public func follow(_ account: AccountID?, store: (any NotificationInboxStore)? = nil) {
        self.account = account
        self.store = account == nil ? nil : store
        var log = self.store?.load() ?? NotificationInboxLog()
        log.prune(at: now())
        self.log = log
    }

    /// Adds what others did, unless `account` is no longer the open one.
    public func record(_ events: [NotificationEvent], for account: AccountID) {
        guard account == self.account, !events.isEmpty else { return }
        update { log in
            for event in events { log.add(event) }
        }
    }

    public func isRead(_ id: String) -> Bool { log.read[id] != nil }

    /// Marks items read: identifier → the item's time.
    public func markRead(_ items: [String: Date]) {
        guard account != nil, !items.isEmpty else { return }
        update { $0.markRead(items) }
    }

    /// A delivered notification the user acted on in the system's list.
    public struct Opened: Hashable, Sendable {
        var account: AccountID
        var id: String
        /// `nil` for team activity: the entry knows its time.
        var at: Date?

        /// `nil` for a notification the bell does not list (a location reminder, a
        /// follow-up), that names no account, or whose identifier contradicts its user info.
        public init?(identifier: String, userInfo: [AnyHashable: Any]) {
            if TeamNotificationRequest.isTeamIdentifier(identifier) {
                guard let account = TeamNotificationRequest.accountID(fromUserInfo: userInfo),
                    let entry = AccountNotificationIdentifier.local(
                        identifier, prefix: TeamNotificationRequest.identifierPrefix, of: account)
                else { return nil }
                self.account = account
                id = entry
            } else if ReminderNotificationRequest.isReminderIdentifier(identifier)
                || SnoozedReminderRequest.isSnoozeIdentifier(identifier)
            {
                guard let request = ReminderNotificationRequest(userInfo: userInfo),
                    request.isIdentified(by: identifier), let account = request.accountID
                else { return nil }
                self.account = account
                id = request.localIdentifier
                at = request.fireAt
            } else {
                return nil
            }
        }
    }

    /// Marks the bell's entry of a tapped notification read, in its own account only.
    public func markRead(_ opened: Opened) {
        guard opened.account == account,
            let at = opened.at ?? log.events.first(where: { $0.id == opened.id })?.at
        else { return }
        markRead([opened.id: at])
    }

    private func update(_ change: (inout NotificationInboxLog) -> Void) {
        var next = log
        change(&next)
        next.prune(at: now())
        guard next != log else { return }
        log = next
        store?.save(next)
    }
}
