import Foundation
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import OpenTodoSync

/// Posts team notifications; the app's implementation uses `UNUserNotificationCenter`.
public protocol TeamNotificationPoster: Sendable {
    /// Hands the notifications to the system at once.
    func post(_ requests: [TeamNotificationRequest]) async
    /// Removes every delivered team notification (sign-out, another account).
    func removeAll() async
}

/// The account a ``TeamNotificationCoordinator`` follows.
public struct TeamNotificationAccount: Sendable {
    /// The account's random local ID, carried by each notification.
    public var id: AccountID
    /// The account's server ID (`user.id` of `GET /api/v1/me`): who "me" is in the ops.
    public var serverID: String
    /// The signals of each sync exchange (``SyncEngine/teamSignals()``).
    public var signals: AsyncStream<[TeamSignal]>
    /// The comments of a task, for a new comment's excerpt.
    public var comments: @Sendable (TaskID) -> AsyncStream<[TaskComment]>
    /// The account's memberships (``Repository/team()``), for the names of who made the
    /// changes (issue #334).
    public var team: @Sendable () -> AsyncStream<Team>
    /// The account is encrypted (issue #81): its notifications name no task and nobody, and
    /// quote no comment, since the system stores them.
    public var protectsContent: Bool

    public init(
        id: AccountID, serverID: String, signals: AsyncStream<[TeamSignal]>,
        comments: @escaping @Sendable (TaskID) -> AsyncStream<[TaskComment]>,
        team: @escaping @Sendable () -> AsyncStream<Team> = { AsyncStream { $0.finish() } },
        protectsContent: Bool = false
    ) {
        self.id = id
        self.serverID = serverID
        self.signals = signals
        self.comments = comments
        self.team = team
        self.protectsContent = protectsContent
    }

    /// The account behind `repository`, or `nil` when it does not sync (fixture or demo
    /// data) or the account's ID is not known: neither reported at sign-in (`serverID`)
    /// nor learned by the repository since (``LiveRepository/userID``, issue #159).
    public static func live(
        _ repository: any Repository, account: AccountID?, serverID: String?, protectsContent: Bool = false
    ) -> TeamNotificationAccount? {
        guard let live = repository as? LiveRepository, let account,
            let serverID = serverID.flatMap({ $0.isEmpty ? nil : $0 }) ?? live.userID?.rawValue
        else {
            return nil
        }
        return TeamNotificationAccount(
            id: account, serverID: serverID, signals: live.syncEngine.teamSignals(),
            comments: { live.comments(of: $0) }, team: { live.team() }, protectsContent: protectsContent)
    }
}

/// Turns the changes other members make to shared tasks into local notifications (issue
/// #159, T5), while the app syncs: in the foreground, while the Mac app runs, and in a
/// background refresh. There is no push: upstream sends none to native apps, and this
/// client never asks another route.
///
/// Each exchange's ``TeamSignal``s go through ``TeamNotificationRules`` with the account's
/// server ID, the switches and the account's ``TeamNotificationLog`` (the five-minute limit,
/// kept across launches). Nothing is posted while every switch is off or the system does
/// not allow notifications. Exchanges are handled one after another.
///
/// The same changes go into the notifications bell (``NotificationInbox``), also those that
/// are not posted: too old, within the five minutes, or not allowed by the system.
@MainActor
public final class TeamNotificationCoordinator {
    public let settings: TeamNotificationSettingsModel
    /// The account followed; `nil` while signed out or on fixture data.
    public private(set) var account: TeamNotificationAccount?

    private let poster: any TeamNotificationPoster
    private let logs: any TeamNotificationLogStore
    private let inbox: NotificationInbox?
    private let now: @Sendable () -> Date
    private var listener: Task<Void, Never>?
    private var tail: Task<Void, Never>?

    public init(
        settings: TeamNotificationSettingsModel, poster: any TeamNotificationPoster,
        logs: any TeamNotificationLogStore, inbox: NotificationInbox? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.settings = settings
        self.poster = poster
        self.logs = logs
        self.inbox = inbox
        self.now = now
    }

    /// Follows `account` (`nil`: none). Another account, or none, removes the previous
    /// account's delivered notifications and its log.
    public func follow(_ account: TeamNotificationAccount?) {
        let previous = self.account?.id
        listener?.cancel()
        listener = nil
        self.account = account
        if let previous, previous != account?.id {
            let poster = poster
            logs.removeAll()
            enqueue { await poster.removeAll() }
        }
        guard let account else { return }
        let signals = account.signals
        listener = Task { [weak self] in
            for await batch in signals {
                guard !Task.isCancelled else { return }
                self?.receive(batch, for: account.id)
            }
        }
    }

    /// Follows none, and removes every delivered notification and the logs, also those of an
    /// earlier launch: for an encrypted account that closes or may show nothing any more before
    /// it was followed in this launch (issue #81).
    public func removeAll() {
        follow(nil)
        logs.removeAll()
        let poster = poster
        enqueue { await poster.removeAll() }
    }

    /// Handles one exchange's signals (after those received before).
    public func receive(_ signals: [TeamSignal], for accountID: AccountID) {
        enqueue { [weak self] in await self?.handle(signals, for: accountID) }
    }

    /// Waits until the signals received so far are handled (a background refresh waits for
    /// it before it ends).
    public func settle() async {
        // Lets a batch the sync engine has just sent reach ``receive(_:for:)`` first.
        await Task.yield()
        await tail?.value
    }

    // MARK: - Private

    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = tail
        tail = Task { @MainActor in
            await previous?.value
            await work()
        }
    }

    private func handle(_ signals: [TeamSignal], for accountID: AccountID) async {
        guard let account, account.id == accountID, settings.preferences.isAnyOn else { return }
        inbox?.record(
            signals.compactMap { NotificationEvent($0, me: account.serverID, preferences: settings.preferences) },
            for: accountID)
        await settings.refreshAuthorization()
        guard settings.postsNotifications else { return }
        let date = now()
        var log = logs.load(accountID)
        log.prune(at: date)
        // Only what can give a notification is looked at further.
        let candidates = signals.filter {
            TeamNotificationRules.kind(of: $0, me: account.serverID, preferences: settings.preferences) != nil
        }
        guard !candidates.isEmpty else { return }
        var excerpts: [CommentID: String] = [:]
        let quoted = account.protectsContent ? [] : TeamNotificationRules.commentIDs(in: candidates)
        for (taskID, commentID) in quoted {
            for await comments in account.comments(taskID) {
                if let comment = comments.first(where: { $0.id == commentID }) { excerpts[commentID] = comment.body }
                break
            }
        }
        var team = Team.none
        for await current in account.team() {
            team = current
            break
        }
        let requests = TeamNotificationRules.requests(
            for: candidates, me: account.serverID, account: account.id, preferences: settings.preferences, now: date,
            log: &log, excerpts: excerpts, team: team)
        // Another account opened while the comments and names were read: its opening removed
        // this one's log and notifications, and nothing brings them back.
        guard self.account?.id == accountID else { return }
        logs.save(log, for: accountID)
        guard !requests.isEmpty else { return }
        await poster.post(account.protectsContent ? requests.map { $0.withoutContent() } : requests)
    }
}
