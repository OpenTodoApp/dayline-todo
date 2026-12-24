import Foundation
import OpenTodoCredentials
import OpenTodoModel

/// Keeps the system's pending reminder notifications equal to the reminders that fire in
/// the next seven days (``ReminderSelection``), at most 64, nearest first (issue #156).
///
/// Each call reads the pending notifications, works out the difference
/// (``ReminderSchedulePlan``) and applies it: removals first, then additions. Calls must
/// not overlap; ``ReminderCoordinator`` runs them one after another, and hands it the wanted
/// notifications of all connected accounts at once (issue #60).
public struct ReminderScheduler: Sendable {
    public let center: any ReminderNotificationCenter
    public var now: @Sendable () -> Date
    public var window: TimeInterval
    public var limit: Int

    public init(
        center: any ReminderNotificationCenter,
        now: @escaping @Sendable () -> Date = { Date() },
        window: TimeInterval = ReminderSelection.window,
        limit: Int = ReminderSelection.limit
    ) {
        self.center = center
        self.now = now
        self.window = window
        self.limit = limit
    }

    /// The notifications `snapshot` of `account` calls for now.
    public func wanted(
        _ snapshot: ReminderSnapshot, showsTitles: Bool, account: AccountID? = nil, moves: ReminderMovePolicy? = nil,
        allowsTimeSensitive: Bool = false
    ) -> [ReminderNotificationRequest] {
        wanted(
            snapshot, at: now(), showsTitles: showsTitles, account: account, moves: moves,
            allowsTimeSensitive: allowsTimeSensitive)
    }

    func wanted(
        _ snapshot: ReminderSnapshot, at date: Date, showsTitles: Bool, account: AccountID?,
        moves: ReminderMovePolicy? = nil, allowsTimeSensitive: Bool = false
    ) -> [ReminderNotificationRequest] {
        ReminderSelection.select(snapshot, now: date, window: window, limit: limit, moves: moves).map {
            ReminderNotificationRequest(
                $0, showsTitles: showsTitles, account: account, allowsTimeSensitive: allowsTimeSensitive)
        }
    }

    /// Makes the pending notifications match `snapshot` of `account`; returns what it
    /// changed.
    @discardableResult
    public func reschedule(
        _ snapshot: ReminderSnapshot, showsTitles: Bool, account: AccountID? = nil
    ) async -> ReminderSchedulePlan {
        await apply(wanted(snapshot, showsTitles: showsTitles, account: account))
    }

    @discardableResult
    func apply(_ wanted: [ReminderNotificationRequest]) async -> ReminderSchedulePlan {
        await apply(wanted, pending: await center.pendingReminders())
    }

    @discardableResult
    func apply(
        _ wanted: [ReminderNotificationRequest], pending: [PendingReminderNotification]
    ) async -> ReminderSchedulePlan {
        let plan = ReminderSchedulePlan.diff(pending: pending, wanted: wanted)
        if !plan.remove.isEmpty { await center.removePending(plan.remove) }
        if !plan.add.isEmpty { await center.add(plan.add) }
        return plan
    }

    /// Removes every pending and delivered reminder notification, snoozed ones included
    /// (reminders turned off).
    public func removeAll() async { await center.removeAllReminders() }

    /// The same, but what `retention` keeps is left alone, pending and delivered (a sign-out,
    /// another account).
    func removeAll(keeping retention: ReminderRetention) async {
        guard retention != .nothing else { return await removeAll() }
        await center.removeReminders(unless: { retention.keeps($0) })
    }

    /// The order in which the notifications of all accounts share the system's limit: whichever
    /// fires first, whoever it belongs to. The IDs only make it the same every time.
    static func nearestFirst(_ requests: [ReminderNotificationRequest]) -> [ReminderNotificationRequest] {
        requests.sorted { a, b in
            if a.fireAt != b.fireAt { return a.fireAt < b.fireAt }
            if a.reminderID != b.reminderID { return a.reminderID < b.reminderID }
            return (a.accountID?.rawValue ?? "") < (b.accountID?.rawValue ?? "")
        }
    }
}
