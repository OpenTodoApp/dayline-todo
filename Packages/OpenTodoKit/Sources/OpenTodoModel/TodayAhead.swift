import Foundation

/// The tasks of Today and of the days after it, for a surface that keeps showing Today
/// while the app does not run: the Watch and the widgets get a week at a time, so a task
/// due on Thursday is there on Thursday even when the iPhone was last open on Monday.
///
/// One list, not one per day: a task that is in Today on some day stays there on every
/// later one until it changes (it turns overdue, or stays started), so the tasks of
/// "Today on the last day" are exactly those of every day up to it. ``buckets(now:calendar:)``
/// and ``joining(after:calendar:)`` split it with the rules of ``TodayBucketing``.
public struct TodayAhead: Hashable, Sendable {
    /// How many days after today the Watch and the widgets get: with today, a week.
    public static let sharedDays = 6

    /// The open tasks that are in Today now or join it by ``through``.
    public var tasks: [TaskItem]
    /// The last day ``tasks`` is complete for (the account's day, see ``DayStart``); `nil`
    /// when only today is known.
    public var through: CalendarDay?
    /// The account's tasks that have the ID of an earlier one, in Today or not
    /// (``TaskNamesake``, issue #81). The rows of the Watch and the widgets name them.
    public var namesakes: [TaskID: TaskNamesake]

    public init(tasks: [TaskItem], through: CalendarDay? = nil, namesakes: [TaskID: TaskNamesake] = [:]) {
        self.tasks = tasks
        self.through = through
        self.namesakes = namesakes
    }

    /// Only today, nothing known about the days after it.
    public init(_ buckets: TodayBuckets) {
        self.init(tasks: buckets.all)
    }

    /// Today at `now` (already moved back by the day start, as for ``TodayBucketing``).
    public func buckets(now: Date, calendar: Calendar) -> TodayBuckets {
        TodayBucketing.buckets(for: tasks, now: now, calendar: calendar)
    }

    /// The tasks that join Today on one day.
    public struct Day: Hashable, Sendable {
        public var day: CalendarDay
        public var buckets: TodayBuckets
    }

    /// The tasks that join Today on each day after `now`'s, up to ``through``: each task once,
    /// on its first day, in that day's order. Days nothing joins on are left out.
    public func joining(after now: Date, calendar: Calendar) -> [Day] {
        guard let through else { return [] }
        let today = CalendarDay(now, in: calendar)
        let listed = Set(buckets(now: now, calendar: calendar).all.map(\.id))
        var waiting = tasks.filter { !listed.contains($0.id) }
        var days: [Day] = []
        for offset in stride(from: 1, through: min(today.days(until: through), 31), by: 1) where !waiting.isEmpty {
            let day = today.adding(days: offset)
            guard let start = day.start(in: calendar) else { continue }
            let buckets = TodayBucketing.buckets(for: waiting, now: start, calendar: calendar)
            guard !buckets.isEmpty else { continue }
            days.append(Day(day: day, buckets: buckets))
            let joined = Set(buckets.all.map(\.id))
            waiting.removeAll { joined.contains($0.id) }
        }
        return days
    }
}
