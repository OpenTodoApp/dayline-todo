import Foundation

/// How the pending reminders and snoozes of an earlier build (Dayline 1.0) get the identifiers
/// that name their account (``AccountNotificationIdentifier``, issue #60).
///
/// A pending notification keeps the identifier it was scheduled with. A snooze exists nowhere
/// else, so one that is not found any more would be lost, and one scheduled next to its earlier
/// self would show twice. ``ReminderCoordinator`` therefore has them moved before it reads or
/// removes any. Content and time stay as they are.
///
/// **Left alone:** a notification that names no account, or whose user info does not fit its
/// identifier. The scheduler removes these, as before. Delivered notifications cannot be
/// renamed; their buttons and their removal go by the user info.
public struct EarlierReminderAdoption: Hashable, Sendable {
    /// One notification to move.
    public struct Step: Hashable, Sendable {
        /// What it is pending as.
        public var earlierIdentifier: String
        /// What it is called now.
        public var identifier: String
        /// When it fires.
        public var fireAt: Date
        /// One with the new identifier is pending already: the app ended between the two
        /// halves of this step. Only the earlier one has to go.
        public var isScheduled: Bool
    }

    /// The moves, in order. Each is scheduled under its new identifier and only then removed
    /// under the earlier one, so none is lost when the system refuses it.
    ///
    /// The one that fires first comes first: the system keeps the 64 that fire first, so in a
    /// full queue the first new one pushes out the last earlier one, whose turn is still to
    /// come. The caller must therefore hold the content of all of them.
    public let steps: [Step]
    /// Some fire within ``margin`` and were left out: between the two halves of a step, both
    /// could show. Asking again later moves or no longer finds them.
    public let leavesSome: Bool

    /// Far longer than one step takes.
    public static let margin: TimeInterval = 2

    /// - Parameter pending: Every pending notification of the app.
    public init(_ pending: [(identifier: String, userInfo: [AnyHashable: Any])], at now: Date) {
        let scheduled = Set(pending.map { $0.identifier })
        let earlier = pending.compactMap { Self.step($0.identifier, userInfo: $0.userInfo, scheduled: scheduled) }
        let ready = earlier.filter { $0.isScheduled || $0.fireAt.timeIntervalSince(now) > Self.margin }
        steps = ready.sorted { a, b in
            a.fireAt != b.fireAt ? a.fireAt < b.fireAt : a.earlierIdentifier < b.earlierIdentifier
        }
        leavesSome = ready.count != earlier.count
    }

    /// The move of one notification; `nil` for one that is left alone.
    private static func step(
        _ identifier: String, userInfo: [AnyHashable: Any], scheduled: Set<String>
    ) -> Step? {
        func step(as current: String, at fireAt: Date) -> Step? {
            guard current != identifier else { return nil }
            return Step(
                earlierIdentifier: identifier, identifier: current, fireAt: fireAt,
                isScheduled: scheduled.contains(current))
        }
        if let snooze = SnoozedReminderRequest(userInfo: userInfo), snooze.localIdentifier == identifier {
            return step(as: snooze.identifier, at: snooze.fireAt)
        }
        if let reminder = ReminderNotificationRequest(userInfo: userInfo), reminder.localIdentifier == identifier {
            return step(as: reminder.identifier, at: reminder.fireAt)
        }
        return nil
    }
}
