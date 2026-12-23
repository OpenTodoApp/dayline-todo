import Foundation
import OpenTodoCredentials
import OpenTodoModel

/// Keeps the system's pending reminder notifications equal to the reminders that fire in
/// the next seven days (``ReminderSelection``), at most 64, nearest first (issue #156).
///
/// Each call reads the pending notifications, works out the difference
/// (``ReminderSchedulePlan``) and applies it: removals first, then additions. Calls must
/// not overlap; ``ReminderCoordinator`` runs them one after another.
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
    /// (reminders turned off, sign-out, another account).
    /// - Parameter account: Its notifications that hold nothing of a task stay.
    public func removeAll(exceptContentFreeOf account: AccountID? = nil) async {
        if let account {
            await center.removeReminders(unless: { $0.isContentFree(of: account) })
        } else {
            await center.removeAllReminders()
        }
    }
}
