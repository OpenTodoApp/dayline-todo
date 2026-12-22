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
        _ snapshot: ReminderSnapshot, showsTitles: Bool, account: AccountID? = nil, moves: ReminderMovePolicy? = nil
    ) -> [ReminderNotificationRequest] {
        wanted(snapshot, at: now(), showsTitles: showsTitles, account: account, moves: moves)
    }

    func wanted(
        _ snapshot: ReminderSnapshot, at date: Date, showsTitles: Bool, account: AccountID?,
        moves: ReminderMovePolicy? = nil
    ) -> [ReminderNotificationRequest] {
        ReminderSelection.select(snapshot, now: date, window: window, limit: limit, moves: moves).map {
            ReminderNotificationRequest($0, showsTitles: showsTitles, account: account)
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

    /// Removes pending snoozes using a snapshot that lists every open task. The sparse
    /// scheduling snapshot cannot answer whether these tasks are still open.
    @discardableResult
    public func removeSnoozes(notIn snapshot: ReminderSnapshot) async -> [String] {
        let open = Set(snapshot.tasks.filter { !$0.isCompleted && !$0.isDeleted }.map(\.id))
        let stale = await staleSnoozeIdentifiers(await center.pendingSnoozes()) { open.contains($0) }
        if !stale.isEmpty { await center.removePending(stale) }
        return stale
    }

    func staleSnoozeIdentifiers(
        _ snoozes: [SnoozedReminderRequest], isTaskOpen: @Sendable (TaskID) async -> Bool?
    ) async -> [String] {
        var closed: Set<TaskID> = []
        for id in Set(snoozes.map(\.taskID)) where await isTaskOpen(id) == false {
            closed.insert(id)
        }
        return snoozes.filter { closed.contains($0.taskID) }.map(\.identifier).sorted()
    }

    /// Removes every pending and delivered reminder notification, snoozed ones included
    /// (reminders turned off, sign-out, another account).
    public func removeAll() async {
        await center.removeAllReminders()
    }
}
