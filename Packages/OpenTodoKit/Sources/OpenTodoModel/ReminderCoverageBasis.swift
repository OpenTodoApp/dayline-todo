import Foundation

/// What the server may ring for, as this device's copy has it at one moment: the reminders of open
/// tasks, and how far that copy has followed the server's log. All times are Unix milliseconds.
///
/// The server leaves a reminder to the phone when it fires no later than the reported `until` and
/// nobody else changed it, its task or a project above it after the reported `cursor` (upstream
/// internal/push/applewake.go v1.34.0, `mayMiss`). So a report must never reach further than what
/// is really pending on the phone (``until(pending:now:window:)``).
public struct ReminderCoverageBasis: Hashable, Sendable {
    /// One firing of one reminder.
    public struct Firing: Hashable, Sendable {
        public var reminderID: ReminderID
        public var fireAt: Int64

        public init(_ reminderID: ReminderID, at fireAt: Int64) {
            self.reminderID = reminderID
            self.fireAt = fireAt
        }
    }

    /// The later firings the server works out by itself. This client schedules none of them.
    public enum Repetition: Hashable, Sendable {
        case none
        /// `repeat_minutes` (upstream internal/push/interval.go).
        case every(minutes: Int64)
        /// It fires again at a time this device cannot tell: a missed occurrence of a repeating task,
        /// which the server places in the zone that one of the user's devices reported last (upstream
        /// internal/push/repeat.go), or an interval that is not known here.
        case unknown
    }

    public struct Entry: Hashable, Sendable {
        public var firing: Firing
        /// The later of `delivered_at` and `dismissed_at`: up to then the server fires nothing more.
        public var answeredAt: Int64?
        public var repetition: Repetition

        public init(_ firing: Firing, answeredAt: Int64? = nil, repetition: Repetition = .none) {
            self.firing = firing
            self.answeredAt = answeredAt
            self.repetition = repetition
        }
    }

    /// The place in the server's log that the copy has reached, read together with ``entries``.
    public var cursor: Int64
    /// How far the server's clock is ahead of this device's, as of the last exchange.
    public var clockOffset: Int64
    public var entries: [Entry]

    public init(cursor: Int64, clockOffset: Int64 = 0, entries: [Entry]) {
        self.cursor = cursor
        self.clockOffset = clockOffset
        self.entries = entries
    }

    /// The server tries a reminder until five minutes after its time (`dueRetryWindow`), and
    /// the clocks may be ``clockTolerance`` apart.
    static let pastWindow: Int64 = 5 * 60_000 + clockTolerance
    static let clockTolerance: Int64 = 5 * 60_000
    /// Longer ago than this, a missed occurrence does not fire again (`repeatLookback`, 400 days).
    static let repeatLookback: Int64 = 401 * 86_400_000

    /// The last moment up to which every firing the server may push is in `pending`; `nil` when
    /// nothing can be said, because this device's clock is wrong and so is what it scheduled.
    ///
    /// A firing that passed just now counts too: a reminder that arrived after its time was never
    /// scheduled here, and the server may still push it. Once the server recorded its delivery it
    /// does not. The result can therefore lie before `now`.
    /// - Parameter window: How far ahead this device schedules.
    public func until(pending: Set<Firing>, now: Int64, window: Int64) -> Int64? {
        guard cursor >= 0, abs(clockOffset) < Self.clockTolerance else { return nil }
        let past = now - Self.pastWindow
        var until = now + window
        for entry in entries {
            let (firing, answeredAt) = (entry.firing, entry.answeredAt ?? .min)
            if firing.fireAt > past, answeredAt < firing.fireAt, !pending.contains(firing) {
                until = min(until, firing.fireAt - 1)
            }
            switch entry.repetition {
            case .none:
                break
            case .every(let minutes):
                guard minutes > 0 else { continue }
                let step = minutes * 60_000
                let after = max(past, answeredAt, firing.fireAt)
                until = min(until, firing.fireAt + ((after - firing.fireAt) / step + 1) * step - 1)
            case .unknown:
                guard firing.fireAt > now - Self.repeatLookback else { continue }
                until = min(until, max(firing.fireAt, past))
            }
        }
        return max(0, until)
    }
}
