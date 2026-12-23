import Foundation
import OpenTodoModel

// Plan Today (issue #45, docs/plan-today.md): the free time left today between the events
// of the calendars the user shows, and at most a few tasks to do next. Pure and worked out
// on the device by fixed rules: the same tasks, events, limits and time always give the
// same plan, with or without Apple Intelligence.

/// What the user sets: the hours to plan in and how long one task takes.
public struct TodayPlanConstraints: Hashable, Sendable, Codable {
    /// Plan from this time on.
    public var from: WallTime
    /// Plan up to this time; 00:00 is midnight at the end of the day.
    public var until: WallTime
    /// The time counted for every task, one of ``taskMinuteChoices``. A task's own estimate
    /// (``TaskItem/estimateMinutes``) is not used here yet.
    public var taskMinutes: Int
    /// All-day events fill the whole day. Off by default: birthdays and holidays are
    /// all-day events too.
    public var allDayEventsAreBusy: Bool

    public static let taskMinuteChoices = [15, 30, 45, 60, 90, 120]
    public static let defaultTaskMinutes = 30

    public init(
        from: WallTime = WallTime(hour: 9), until: WallTime = WallTime(hour: 18),
        taskMinutes: Int = Self.defaultTaskMinutes, allDayEventsAreBusy: Bool = false
    ) {
        self.from = from
        self.until = until
        self.taskMinutes = Self.taskMinuteChoices.contains(taskMinutes) ? taskMinutes : Self.defaultTaskMinutes
        self.allDayEventsAreBusy = allDayEventsAreBusy
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            from: try container.decode(WallTime.self, forKey: .from),
            until: try container.decode(WallTime.self, forKey: .until),
            taskMinutes: try container.decode(Int.self, forKey: .taskMinutes),
            allDayEventsAreBusy: try container.decode(Bool.self, forKey: .allDayEventsAreBusy))
    }

    var taskDuration: TimeInterval { TimeInterval(taskMinutes * 60) }
}

/// All the plan learns about the day's calendar events: when they are. No title, place,
/// guest, calendar name or identifier gets past this type.
public struct TodayPlanBusyTime: Hashable, Sendable {
    /// The timed events, in any order; they may overlap.
    public var timed: [Range<Date>]
    /// How many all-day events the day has.
    public var allDayCount: Int

    public init(timed: [Range<Date>] = [], allDayCount: Int = 0) {
        self.timed = timed
        self.allDayCount = allDayCount
    }

    /// The times of a day's events. An event without length takes no time.
    public init(_ occurrences: [CalendarEventOccurrence]) {
        self.init()
        for occurrence in occurrences {
            switch occurrence.event.time {
            case .allDay: allDayCount += 1
            case let .timed(start, end) where end > start: timed.append(start..<end)
            case .timed: break
            }
        }
    }
}

/// What is known about the day's calendar events.
public enum TodayPlanCalendar: Hashable, Sendable {
    /// Turned off, no access or no calendar chosen: the plan shows the workload only.
    case unavailable(CalendarEventsStatus)
    /// Not read yet.
    case loading
    case known(TodayPlanBusyTime)
}

/// Today's workload, the free time and at most ``maximumChoices`` tasks to do next.
public struct TodayPlan: Hashable, Sendable {
    public static let maximumChoices = 3
    /// The shortest time between now and a suggested start, so that there is time to decide.
    static let lead: TimeInterval = 5 * 60
    /// Suggested starts are on five-minute marks of the clock.
    static let step = 5

    /// How many open tasks Today lists.
    public struct Workload: Hashable, Sendable {
        public var overdue = 0
        public var today = 0
        public var evening = 0
        /// The time the tasks need at the user's time per task, without those set for a time
        /// later today: that time is already missing from ``TodayPlan/freeTime``.
        public var duration: TimeInterval = 0

        public var count: Int { overdue + today + evening }
    }

    /// Why a task is suggested. The cases are in the order of the suggestions.
    public enum Reason: Hashable, Sendable {
        case deadlinePassed(CalendarDay)
        case deadlineToday
        case overdue(since: CalendarDay)
        /// Due today, or its start date has come.
        case today
    }

    public struct Choice: Identifiable, Hashable, Sendable {
        public var task: TaskItem
        public var reason: Reason

        public var id: TaskID { task.id }
    }

    /// The tasks of Today that are never suggested, and why.
    public struct LeftOut: Hashable, Sendable {
        /// Set for a time later today. They count as busy time.
        public var timed = 0
        /// Kept for This Evening.
        public var evening = 0
        /// A new time would change the whole series.
        public var repeating = 0
        /// In a project the user may only view, or a change this client can't make.
        public var locked = 0

        public var isEmpty: Bool { self == LeftOut() }
    }

    public enum FreeTime: Hashable, Sendable {
        case unavailable(CalendarEventsStatus)
        case loading
        /// The hours end before they start.
        case invalidHours
        /// The intervals left, earliest first and maybe none, and the first place a task
        /// fits; `nil` when none is long enough.
        case known([Range<Date>], slot: Range<Date>?)

        public var slot: Range<Date>? {
            if case let .known(_, slot) = self { return slot }
            return nil
        }
    }

    public var day: CalendarDay
    public var workload: Workload
    public var freeTime: FreeTime
    /// Alternatives for the same time, best first: the user picks one.
    public var choices: [Choice]
    public var leftOut: LeftOut
    /// The day has all-day events, so ``TodayPlanConstraints/allDayEventsAreBusy`` matters.
    public var hasAllDayEvents: Bool

    /// The time left in ``freeTime``; `nil` while it is unknown.
    public var freeDuration: TimeInterval? {
        guard case let .known(intervals, _) = freeTime else { return nil }
        return intervals.reduce(0) { $0 + $1.upperBound.timeIntervalSince($1.lowerBound) }
    }
}

/// Works out a ``TodayPlan``. Of `calendar` only the time zone counts.
public struct TodayPlanner: Sendable {
    public var now: Date
    public var calendar: Calendar
    public var dayStart: DayStart
    public var constraints: TodayPlanConstraints
    /// `true` for a task the user may only view.
    var isReadOnly: @Sendable (TaskItem) -> Bool

    public init(
        now: Date, calendar: Calendar, dayStart: DayStart = .midnight,
        constraints: TodayPlanConstraints = TodayPlanConstraints(),
        isReadOnly: @escaping @Sendable (TaskItem) -> Bool = { _ in false }
    ) {
        self.now = now
        self.calendar = calendar
        self.dayStart = dayStart
        self.constraints = constraints
        self.isReadOnly = isReadOnly
    }

    /// The account's today.
    public var today: CalendarDay { dayStart.day(of: now, in: calendar) }

    /// The plan for `tasks`, the lists of Today as shown.
    public func plan(_ tasks: TodayBuckets, calendar events: TodayPlanCalendar) -> TodayPlan {
        var leftOut = TodayPlan.LeftOut()
        var candidates: [TodayPlan.Choice] = []
        for task in tasks.all {
            switch eligibility(of: task) {
            case let .suggested(reason): candidates.append(TodayPlan.Choice(task: task, reason: reason))
            case .timed: leftOut.timed += 1
            case .evening: leftOut.evening += 1
            case .repeating: leftOut.repeating += 1
            case .locked: leftOut.locked += 1
            case .notToday: break
            }
        }
        var hasAllDayEvents = false
        if case let .known(busy) = events { hasAllDayEvents = busy.allDayCount > 0 }
        return TodayPlan(
            day: today,
            workload: TodayPlan.Workload(
                overdue: tasks.overdue.count, today: tasks.today.count, evening: tasks.evening.count,
                duration: Double(tasks.count - leftOut.timed) * constraints.taskDuration),
            freeTime: freeTime(events, tasks: tasks.all),
            choices: Array(candidates.sorted(by: precedes).prefix(TodayPlan.maximumChoices)),
            leftOut: leftOut, hasAllDayEvents: hasAllDayEvents)
    }

    // MARK: - Free time

    private func freeTime(_ events: TodayPlanCalendar, tasks: [TaskItem]) -> TodayPlan.FreeTime {
        switch events {
        case let .unavailable(status): return .unavailable(status)
        case .loading: return .loading
        case let .known(busy):
            guard let window else { return .invalidHours }
            let free = freeIntervals(
                in: window, busy: busy, tasks: tasks, from: now.addingTimeInterval(TodayPlan.lead))
            return .known(free, slot: free.lazy.compactMap(firstSlot).first)
        }
    }

    /// The hours to plan in, on today's date: a task can only be due today at a time of that
    /// date, so with a day start of 04:00 the hours after midnight are left out. `nil` when
    /// they end before they start.
    var window: Range<Date>? {
        let day = today
        let until =
            constraints.until == WallTime(hour: 0)
            ? day.adding(days: 1).instant(at: constraints.until, in: calendar)
            : day.instant(at: constraints.until, in: calendar)
        guard let until, let from = day.instant(at: constraints.from, in: calendar),
            let begins = dayStart.start(of: day, in: calendar)
        else { return nil }
        let start = max(from, begins)
        return start < until ? start..<until : nil
    }

    /// What `window` leaves from `earliest` on, between the events and the tasks set for a
    /// time later today.
    private func freeIntervals(
        in window: Range<Date>, busy: TodayPlanBusyTime, tasks: [TaskItem], from earliest: Date
    ) -> [Range<Date>] {
        if constraints.allDayEventsAreBusy, busy.allDayCount > 0 { return [] }
        let taken = (busy.timed + tasks.compactMap(plannedTime)).sorted { $0.lowerBound < $1.lowerBound }
        var free: [Range<Date>] = []
        var start = max(window.lowerBound, earliest)
        for interval in taken {
            let end = min(interval.lowerBound, window.upperBound)
            if start < end { free.append(start..<end) }
            start = max(start, interval.upperBound)
        }
        if start < window.upperBound { free.append(start..<window.upperBound) }
        return free
    }

    /// The first place in `interval` that holds a task.
    private func firstSlot(in interval: Range<Date>) -> Range<Date>? {
        let parts = calendar.dateComponents([.minute, .second, .nanosecond], from: interval.lowerBound)
        let past =
            Double((parts.minute ?? 0) % TodayPlan.step * 60 + (parts.second ?? 0))
            + Double(parts.nanosecond ?? 0) / 1_000_000_000
        let step = Double(TodayPlan.step * 60)
        var start = past > 0 ? interval.lowerBound.addingTimeInterval(step - past) : interval.lowerBound
        while start.addingTimeInterval(constraints.taskDuration) <= interval.upperBound {
            // In the hour the clock repeats in autumn, a time names its first occurrence.
            if let named = today.instant(at: wallTime(of: start), in: calendar),
                abs(named.timeIntervalSince(start)) < 1
            {
                return start..<start.addingTimeInterval(constraints.taskDuration)
            }
            start.addTimeInterval(step)
        }
        return nil
    }

    /// `slot` has not begun and is still free.
    func isFree(_ slot: Range<Date>, busy: TodayPlanBusyTime, tasks: [TaskItem]) -> Bool {
        guard slot.lowerBound > now, let window else { return false }
        return freeIntervals(in: window, busy: busy, tasks: tasks, from: now).contains {
            $0.lowerBound <= slot.lowerBound && slot.upperBound <= $0.upperBound
        }
    }

    func wallTime(of instant: Date) -> WallTime {
        let parts = calendar.dateComponents([.hour, .minute], from: instant)
        return WallTime(hour: parts.hour ?? 0, minute: parts.minute ?? 0)
    }

    /// When a task set for a time today takes place, with the user's time per task; `nil` for
    /// any other task and once that time is over.
    private func plannedTime(of task: TaskItem) -> Range<Date>? {
        guard !task.isCompleted, !task.isDeleted, let due = task.due else { return nil }
        let local = due.local(in: calendar)
        guard local.date == today, let time = local.time,
            let start = due.zonedInstant ?? today.instant(at: time, in: calendar)
        else { return nil }
        let end = start.addingTimeInterval(constraints.taskDuration)
        return end > now ? start..<end : nil
    }

    // MARK: - Tasks

    enum Eligibility: Hashable {
        case suggested(TodayPlan.Reason)
        case timed
        case evening
        case repeating
        case locked
        case notToday
    }

    func eligibility(of task: TaskItem) -> Eligibility {
        let today = today
        let accountNow = dayStart.accountTime(now, in: calendar)
        guard let group = TodayBucketing.todayGroup(for: task, now: accountNow, calendar: calendar) else {
            return .notToday
        }
        if plannedTime(of: task) != nil { return .timed }
        if group == .evening { return .evening }
        if task.isRecurring || task.isOccurrence { return .repeating }
        if isReadOnly(task) { return .locked }
        // Any time will do: whether this client can write the due date doesn't depend on it.
        if let command = command(for: task, at: now), task.unsupportedWrite(for: command) != nil { return .locked }
        if let deadline = task.deadline, deadline < today { return .suggested(.deadlinePassed(deadline)) }
        if task.deadline == today { return .suggested(.deadlineToday) }
        if let day = task.due?.local(in: calendar).date, day < today { return .suggested(.overdue(since: day)) }
        return .suggested(.today)
    }

    /// The one change that sets `task` for `start` today, as the When picker does.
    func command(for task: TaskItem, at start: Date) -> Command? {
        WhenPlanner(now: now, calendar: calendar, dayStartMinutes: dayStart.minutes)
            .command(for: task, choice: .today, time: .at(wallTime(of: start)))
    }

    /// Deadlines that passed or are today, then overdue tasks, then the rest of today; in
    /// each by priority, then the oldest date, then the list's order.
    private func precedes(_ lhs: TodayPlan.Choice, _ rhs: TodayPlan.Choice) -> Bool {
        let (a, b) = (rank(lhs), rank(rhs))
        if a.group != b.group { return a.group < b.group }
        if lhs.task.priority != rhs.task.priority { return lhs.task.priority < rhs.task.priority }
        if a.day != b.day { return a.day < b.day }
        return (lhs.task.position, lhs.task.id) < (rhs.task.position, rhs.task.id)
    }

    private func rank(_ choice: TodayPlan.Choice) -> (group: Int, day: CalendarDay) {
        switch choice.reason {
        case let .deadlinePassed(day): (0, day)
        case .deadlineToday: (0, today)
        case let .overdue(day): (1, day)
        case .today: (2, today)
        }
    }
}
