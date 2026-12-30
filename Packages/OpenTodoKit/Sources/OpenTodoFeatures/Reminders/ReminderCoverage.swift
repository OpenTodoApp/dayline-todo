import Foundation
import OpenTodoCredentials
import OpenTodoModel

/// How far the notifications that are really pending on this device stand in for the server's push
/// to it, for one account (``ReminderCoordinator/reportCoverage(of:to:)``).
///
/// ``cursor`` and ``untilMilliseconds`` are the body of OpenTodo 1.34's
/// `PUT /api/v1/push/apple/{id}/schedule`. The server then pushes only what fires later than
/// `until`, and what somebody else changed after `cursor`. Both can go down as well as up, so a
/// later report always replaces an earlier one.
public struct ReminderCoverage: Hashable, Sendable {
    public enum State: Hashable, Sendable {
        /// The pending notifications were read back after the plan, and cover what the report says.
        case scheduled
        /// Nothing can be said: the account is locked, not open or not readable, a server restore
        /// hides something of it, this device's clock is wrong, or its notifications are being
        /// replaced.
        case unavailable
        /// Reminders are turned off in the app.
        case remindersOff
        /// The system does not allow notifications.
        case notPermitted
    }

    public let account: AccountID
    public let state: State
    /// `cursor`. 0 unless ``state`` is ``State/scheduled``.
    public let cursor: Int64
    /// `until`, inclusive, in Unix milliseconds. 0 unless ``state`` is ``State/scheduled``, which
    /// leaves every reminder to the server. It can be in the past.
    public let untilMilliseconds: Int64

    public init(account: AccountID, state: State, cursor: Int64 = 0, untilMilliseconds: Int64 = 0) {
        self.account = account
        self.state = state
        self.cursor = cursor
        self.untilMilliseconds = untilMilliseconds
    }

    /// What `pending` covers of `basis`.
    init(
        _ account: AccountID, _ basis: ReminderCoverageBasis, pending: [ReminderNotificationRequest], now: Date,
        window: TimeInterval
    ) {
        let firings = pending.filter { $0.accountID == account }.map {
            ReminderCoverageBasis.Firing($0.reminderID, at: $0.fireAtMilliseconds)
        }
        // Rounded down, so nothing that fires within the last millisecond is claimed too much.
        let until = basis.until(
            pending: Set(firings), now: Int64((now.timeIntervalSince1970 * 1_000).rounded(.down)),
            window: Int64((window * 1_000).rounded(.down)))
        if let until {
            self.init(account: account, state: .scheduled, cursor: basis.cursor, untilMilliseconds: until)
        } else {
            self.init(account: account, state: .unavailable)
        }
    }
}
