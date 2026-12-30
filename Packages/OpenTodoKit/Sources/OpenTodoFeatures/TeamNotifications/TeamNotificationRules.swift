import Foundation
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoSync

// Team notifications (issue #159, part T5): local notifications about shared tasks, derived
// from the ops this device pulls when it syncs (owner decision 2026-12-10, option b).
//
// Upstream OpenTodo v1.15.0 sends these as web push only: "The iPhone and Android apps
// don't receive these pushes yet" (docs/assignment-notifications.md). Its rules, which
// this client follows (same document, "Turn them on" and "When you get one"):
// - "Assigned to me: someone else assigns you a task"; "Completed or reopened: someone
//   else completes or reopens a task assigned to you". "Each device decides for itself,
//   and both are off until you turn them on."
// - "Never for your own changes."
// - "At most one about the same task every five minutes, however often it's ticked and
//   unticked."
// - "They are best effort: one that can't be delivered right away is not sent later."
// The owner added a third switch: a comment by someone else on a task assigned to the user
// or created by them. Nothing arrives while the app does not sync: there is no push.

/// The switches of Settings › Notifications › Shared Tasks, per device, all off by default.
public struct TeamNotificationPreferences: Hashable, Sendable, Codable {
    /// Someone else assigns the user a task.
    public var assignedToMe: Bool
    /// Someone else completes or reopens a task assigned to the user.
    public var completedOrReopened: Bool
    /// Someone else comments on a task assigned to the user or created by them.
    public var comments: Bool

    public init(assignedToMe: Bool = false, completedOrReopened: Bool = false, comments: Bool = false) {
        self.assignedToMe = assignedToMe
        self.completedOrReopened = completedOrReopened
        self.comments = comments
    }

    /// At least one switch is on.
    public var isAnyOn: Bool { assignedToMe || completedOrReopened || comments }
}

/// What a team notification says.
public enum TeamNotificationKind: String, Hashable, Sendable, CaseIterable {
    /// "Assigned to you".
    case assigned
    /// "Completed by a team member".
    case completed
    /// "Reopened by a team member".
    case reopened
    /// "New comment".
    case commented
}

/// One local notification about a shared task, as the app hands it to the system.
public struct TeamNotificationRequest: Hashable, Sendable {
    /// Every identifier of a team notification starts with it, so reminders are never
    /// touched.
    public static let identifierPrefix = "opentodo.team."

    public var kind: TeamNotificationKind
    public var taskID: TaskID
    /// The task's title; `nil` when it is end-to-end encrypted or empty.
    public var title: String?
    /// The start of a new comment, on one line; `nil` for the other kinds and for a body
    /// this device cannot read.
    public var excerpt: String?
    /// The account the notification belongs to: a tap opens the task only in that account.
    public var accountID: AccountID?
    /// When the change was made (the op's clock).
    public var at: Date
    /// The name of the member who made the change, as the memberships list it (issue
    /// #334: "Ben assigned you a task", upstream docs/assignment-notifications.md v1.15.0);
    /// `nil` when no list gives one ("a team member").
    public var actorName: String?

    public init(
        kind: TeamNotificationKind, taskID: TaskID, title: String?, excerpt: String? = nil,
        accountID: AccountID? = nil, at: Date, actorName: String? = nil
    ) {
        self.kind = kind
        self.taskID = taskID
        self.title = title
        self.excerpt = excerpt
        self.accountID = accountID
        self.at = at
        self.actorName = actorName
    }

    /// The same change without the task's title, the comment's words and the member's name, for
    /// an encrypted account (issue #81).
    func withoutContent() -> TeamNotificationRequest {
        var request = self
        request.title = nil
        request.excerpt = nil
        request.actorName = nil
        return request
    }

    /// ``localIdentifier`` with the account (``AccountNotificationIdentifier``, issue #60):
    /// `opentodo.team.a1/<account>.<kind>.<task id>.<time in Unix ms>`.
    public var identifier: String {
        AccountNotificationIdentifier.owned(localIdentifier, prefix: Self.identifierPrefix, by: accountID)
    }

    /// `opentodo.team.<kind>.<task id>.<time in Unix ms>`: names the change within its account.
    /// The notifications bell keeps it (``NotificationEvent/id``), and up to Dayline 1.0 it was
    /// the notification's identifier, so it must not change.
    public var localIdentifier: String {
        let milliseconds = Int64((at.timeIntervalSince1970 * 1_000).rounded())
        return "\(Self.identifierPrefix)\(kind.rawValue).\(taskID.rawValue).\(milliseconds)"
    }

    /// Check the task against the local identifier before opening it. The ID itself can contain dots.
    static func identifies(_ task: TaskID, in local: String) -> Bool {
        let event = local.dropFirst(identifierPrefix.count)
        guard let first = event.firstIndex(of: "."), let last = event.lastIndex(of: "."), first < last,
            TeamNotificationKind(rawValue: String(event[..<first])) != nil,
            Int64(event[event.index(after: last)...]) != nil
        else { return false }
        return event[event.index(after: first)..<last] == task.rawValue
    }

    /// Whether `identifier` is a team notification's.
    public static func isTeamIdentifier(_ identifier: String) -> Bool {
        identifier.hasPrefix(identifierPrefix)
    }

    /// The keys of ``userInfo``.
    public enum UserInfoKey {
        public static let taskID = "opentodo.taskID"
        public static let kind = "opentodo.teamKind"
        public static let accountID = "opentodo.accountID"
    }

    /// What the notification carries, so a tap can open the task (strings only).
    public var userInfo: [String: String] {
        var info = [UserInfoKey.taskID: taskID.rawValue, UserInfoKey.kind: kind.rawValue]
        if let accountID { info[UserInfoKey.accountID] = accountID.rawValue }
        return info
    }

    /// The task a delivered notification names, from its ``userInfo``.
    public static func taskID(fromUserInfo userInfo: [AnyHashable: Any]) -> TaskID? {
        guard let raw = userInfo[UserInfoKey.taskID] as? String, !raw.isEmpty else { return nil }
        return TaskID(raw)
    }

    /// The account a delivered notification belongs to, from its ``userInfo``.
    public static func accountID(fromUserInfo userInfo: [AnyHashable: Any]) -> AccountID? {
        (userInfo[UserInfoKey.accountID] as? String).map { AccountID(rawValue: $0) }
    }
}

/// Which pulled changes become notifications. Pure, so it is tested on Linux.
public enum TeamNotificationRules {
    /// "At most one about the same task every five minutes".
    public static let minimumInterval: TimeInterval = 5 * 60
    /// "One that can't be delivered right away is not sent later": a change pulled more
    /// than this long after it was made (the device was offline, or the app did not run)
    /// gives no notification.
    public static let maximumAge: TimeInterval = 24 * 60 * 60
    /// The longest comment excerpt, in characters.
    public static let excerptLength = 120

    /// What `signal` is about for the account `me`, or `nil` when it gives no notification
    /// under `preferences`: one's own change, a change by an unknown author, a switch that
    /// is off, or a task that is neither assigned to nor created by the user.
    public static func kind(
        of signal: TeamSignal, me: String, preferences: TeamNotificationPreferences
    ) -> TeamNotificationKind? {
        guard !me.isEmpty, let actor = signal.actor, !actor.isEmpty, actor != me else { return nil }
        switch signal.change {
        case let .assigned(to: assignee):
            return preferences.assignedToMe && assignee == me ? .assigned : nil
        case .completed:
            return preferences.completedOrReopened && signal.assigneeID == me ? .completed : nil
        case .reopened:
            return preferences.completedOrReopened && signal.assigneeID == me ? .reopened : nil
        case .commented:
            let isMine = signal.assigneeID == me || signal.creatorID == me || signal.createdOnThisDevice
            return preferences.comments && isMine ? .commented : nil
        }
    }

    /// The notifications for one exchange's `signals`, oldest change first, at most one
    /// per task, none for a task notified less than ``minimumInterval`` before `now`
    /// (``TeamNotificationLog``), and none for a change older than ``maximumAge``. Records
    /// each one in `log`.
    /// - Parameters:
    ///   - me: The signed-in account's server ID.
    ///   - account: The account the notifications belong to.
    ///   - excerpts: The text of a new comment, `nil` when unknown.
    ///   - team: The account's memberships, for the name of who made each change.
    public static func requests(
        for signals: [TeamSignal], me: String, account: AccountID?, preferences: TeamNotificationPreferences,
        now: Date, log: inout TeamNotificationLog, excerpts: [CommentID: String] = [:], team: Team = .none
    ) -> [TeamNotificationRequest] {
        var requests: [TeamNotificationRequest] = []
        for signal in signals.sorted(by: { $0.at < $1.at }) {
            guard now.timeIntervalSince(signal.at) <= maximumAge,
                let kind = kind(of: signal, me: me, preferences: preferences),
                log.allows(signal.taskID, at: now)
            else { continue }
            log.record(signal.taskID, at: now)
            var excerpt: String?
            if case let .commented(commentID) = signal.change { excerpt = excerpts[commentID].flatMap(Self.excerpt) }
            requests.append(
                TeamNotificationRequest(
                    kind: kind, taskID: signal.taskID, title: readableTitle(signal.taskTitle), excerpt: excerpt,
                    accountID: account, at: signal.at,
                    actorName: signal.actor.flatMap { team.memberName(of: UserID($0)) }))
        }
        return requests
    }

    /// The comments whose text a notification of `signals` may quote.
    public static func commentIDs(in signals: [TeamSignal]) -> [(TaskID, CommentID)] {
        signals.compactMap { signal in
            if case let .commented(id) = signal.change { return (signal.taskID, id) }
            return nil
        }
    }

    /// A title shown in a notification: never an encrypted one, never an empty one.
    static func readableTitle(_ title: String) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !EncryptedValue.isEncrypted(title) else { return nil }
        return trimmed
    }

    /// The start of a comment on one line (upstream internal/notify/notify.go: "Excerpt is
    /// the start of the comment body on one line"); `nil` for an encrypted or empty one.
    static func excerpt(_ body: String) -> String? {
        guard !EncryptedValue.isEncrypted(body) else { return nil }
        let line = body.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        guard !line.isEmpty else { return nil }
        guard line.count > excerptLength else { return line }
        return String(line.prefix(excerptLength - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// When each task last gave a team notification on this device, for the five-minute limit.
/// Kept per account (``TeamNotificationLogStore``), so a relaunch keeps the limit.
public struct TeamNotificationLog: Hashable, Sendable, Codable {
    /// Task ID → time of the last notification.
    public var lastNotified: [String: Date]

    public init(lastNotified: [String: Date] = [:]) {
        self.lastNotified = lastNotified
    }

    /// No notification about `taskID` in the five minutes before `now`.
    public func allows(_ taskID: TaskID, at now: Date) -> Bool {
        guard let last = lastNotified[taskID.rawValue] else { return true }
        return now.timeIntervalSince(last) >= TeamNotificationRules.minimumInterval || now < last
    }

    public mutating func record(_ taskID: TaskID, at now: Date) {
        lastNotified[taskID.rawValue] = now
    }

    /// Drops the entries that no longer limit anything.
    public mutating func prune(at now: Date) {
        lastNotified = lastNotified.filter { now.timeIntervalSince($0.value) < TeamNotificationRules.minimumInterval }
    }
}
