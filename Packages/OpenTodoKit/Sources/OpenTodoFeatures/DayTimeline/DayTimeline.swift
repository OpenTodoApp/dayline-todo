import Foundation
import OpenTodoModel

// Today's timeline (issue #68, docs/timeline.md): the tasks of Today and the events of the
// calendars the user shows, on the hours of one day, with the free time between them. Pure
// and worked out on the device: the same tasks, events and time always give the same day.

/// Which tasks the timeline names. The others keep their place as busy time without a title.
public enum DayTimelineFilter: Hashable, Sendable {
    case all
    /// Tasks in no project.
    case noProject
    /// Tasks of exactly this project, without its subprojects.
    case project(ProjectID)

    public func includes(_ task: TaskItem) -> Bool {
        switch self {
        case .all: true
        case .noProject: task.projectID == nil
        case let .project(id): task.projectID == id
        }
    }
}

/// One day as the timeline shows it.
public struct DayTimeline: Hashable, Sendable {
    /// Something with a time.
    public struct Block: Identifiable, Hashable, Sendable {
        public enum ID: Hashable, Sendable {
            case task(TaskID)
            case event(String)
        }

        public enum Content: Hashable, Sendable {
            case task(TaskItem)
            /// A task the filter leaves out: only that its time is taken.
            case hiddenTask
            case event(CalendarEventOccurrence)
        }

        public var id: ID
        public var content: Content
        /// From the start to the end, also where they are outside the day.
        public var time: Range<Date>
        /// The part drawn: `time` on this day, at least ``DayTimelinePlanner/shortestShown``
        /// long so that its title can be read.
        public var shown: Range<Date>
        /// The end is the user's estimate or the event's end. `false` for a task without an
        /// estimate, drawn with ``DayTimelinePlanner/assumedMinutes``.
        public var hasLength: Bool
        /// Its column among the blocks at the same time, from 0.
        public var lane = 0
        /// How many columns those blocks need.
        public var laneCount = 1

        public var task: TaskItem? {
            if case let .task(task) = content { return task }
            return nil
        }
    }

    /// The date shown: the account's today.
    public var day: CalendarDay
    /// The hours shown, from the day start to midnight.
    public var window: Range<Date>
    /// Every task of Today with a time on ``day`` and every timed event, by start.
    public var blocks: [Block]
    /// The free time from now on, earliest first.
    public var gaps: [Range<Date>]
    /// The tasks of Today without a time on ``day``, in Today's order: all-day ones, overdue
    /// ones, and those listed for their deadline or start date.
    public var untimed: [TaskItem]
    public var allDayEvents: [CalendarEventOccurrence]
    /// How many tasks the filter leaves out of ``untimed``.
    public var hiddenUntimedCount: Int
    /// The projects with a task in Today, whatever the filter.
    public var projectIDs: Set<ProjectID>
    /// Today has a task in no project, whatever the filter.
    public var hasTasksWithoutProject: Bool
}

/// A change the timeline makes to one task. Only what it names is written.
public struct DayTimelineEdit: Hashable, Sendable {
    public enum Start: Hashable, Sendable {
        case keep
        /// Due today at this instant.
        case at(Date)
        /// Due today without a time.
        case untimed
    }

    public enum Length: Hashable, Sendable {
        case keep
        /// The estimate in minutes; `nil` removes it.
        case minutes(Int?)
    }

    public var start: Start
    public var length: Length

    public init(start: Start = .keep, length: Length = .keep) {
        self.start = start
        self.length = length
    }
}

/// Works out a ``DayTimeline`` and the changes made on it. Of `calendar` only the time zone
/// counts.
public struct DayTimelinePlanner: Sendable {
    /// The grid that moves and resizes keep to, in minutes.
    public static let step = 15
    /// How long a task without an estimate is drawn and counted as busy. Never written.
    public static let assumedMinutes = 30
    /// The shortest block drawn, in minutes.
    static let shortestShown = 20
    /// Free time shorter than this is not offered, in minutes.
    static let shortestGap = 15
    /// Free time begins at the next multiple of this many minutes after now.
    static let nowRounding = 5

    public var now: Date
    public var calendar: Calendar
    public var dayStart: DayStart

    public init(now: Date, calendar: Calendar, dayStart: DayStart = .midnight) {
        self.now = now
        self.calendar = calendar.storage
        self.dayStart = dayStart
    }

    /// The account's today.
    public var today: CalendarDay { dayStart.day(of: now, in: calendar) }

    // MARK: - The day

    /// The day of `tasks`, the open tasks of Today as listed, and `events`, today's
    /// occurrences. `nil` only when the calendar has no such day.
    public func timeline(
        tasks: [TaskItem], events: [CalendarEventOccurrence] = [], filter: DayTimelineFilter = .all
    ) -> DayTimeline? {
        // Each task's time is read from the calendar once: the hours shown, the blocks and the
        // free time all need it.
        let today = today
        let times = tasks.map { time(of: $0, on: today) }
        guard let window = window(of: today, for: times) else { return nil }
        var blocks: [DayTimeline.Block] = []
        var untimed: [TaskItem] = []
        var hiddenUntimedCount = 0
        for (task, time) in zip(tasks, times) {
            if let time {
                blocks.append(
                    DayTimeline.Block(
                        id: .task(task.id), content: filter.includes(task) ? .task(task) : .hiddenTask, time: time,
                        shown: shown(time, in: window), hasLength: TaskItem.validEstimate(task.estimateMinutes) != nil))
            } else if filter.includes(task) {
                untimed.append(task)
            } else {
                hiddenUntimedCount += 1
            }
        }
        var allDayEvents: [CalendarEventOccurrence] = []
        for occurrence in events {
            guard !occurrence.span.isAllDay, case let .timed(start, end) = occurrence.event.time else {
                allDayEvents.append(occurrence)
                continue
            }
            let time = start..<max(start, end)
            guard start < window.upperBound, time.upperBound > window.lowerBound || start == window.lowerBound else {
                continue
            }
            blocks.append(
                DayTimeline.Block(
                    id: .event(occurrence.id), content: .event(occurrence), time: time, shown: shown(time, in: window),
                    hasLength: true))
        }
        let busy = times.compactMap(\.self) + TodayPlanBusyTime(events).timed
        return DayTimeline(
            day: today, window: window, blocks: Self.inLanes(blocks), gaps: gaps(in: window, busy: busy),
            untimed: untimed, allDayEvents: allDayEvents, hiddenUntimedCount: hiddenUntimedCount,
            projectIDs: Set(tasks.compactMap(\.projectID)),
            hasTasksWithoutProject: tasks.contains { $0.projectID == nil })
    }

    /// When a task due today at a time takes place; `nil` for every other task. The end is
    /// the estimate or ``assumedMinutes`` after the start, in elapsed time.
    public func time(of task: TaskItem) -> Range<Date>? {
        time(of: task, on: today)
    }

    private func time(of task: TaskItem, on today: CalendarDay) -> Range<Date>? {
        guard let start = start(of: task, on: today) else { return nil }
        let minutes = TaskItem.validEstimate(task.estimateMinutes) ?? Self.assumedMinutes
        return start..<start.addingTimeInterval(TimeInterval(minutes * 60))
    }

    private func start(of task: TaskItem, on today: CalendarDay) -> Date? {
        guard let due = task.due else { return nil }
        let local = due.local(in: calendar)
        guard local.date == today, let time = local.time else { return nil }
        return due.zonedInstant ?? today.instant(at: time, in: calendar)
    }

    /// From the day start to midnight. A task can only be due today at a time of today's
    /// date, so with a day start of 04:00 the hours after midnight are not part of the day;
    /// a task due today before the day start opens the hours from 00:00 on.
    private func window(of today: CalendarDay, for times: [Range<Date>?]) -> Range<Date>? {
        guard let midnight = today.start(in: calendar), let end = today.adding(days: 1).start(in: calendar),
            let begins = dayStart.start(of: today, in: calendar)
        else { return nil }
        let isEarlier = times.contains { $0.map { $0.lowerBound < begins } ?? false }
        let start = isEarlier ? midnight : begins
        return start < end ? start..<end : nil
    }

    /// `time` on this day, long enough to read.
    private func shown(_ time: Range<Date>, in window: Range<Date>) -> Range<Date> {
        let shortest = TimeInterval(Self.shortestShown * 60)
        let latest = window.upperBound.addingTimeInterval(-shortest)
        let start = min(max(time.lowerBound, window.lowerBound), latest)
        let end = min(max(time.upperBound, start.addingTimeInterval(shortest)), window.upperBound)
        return start..<end
    }

    /// Puts blocks that overlap as drawn side by side, by start, the longer one first.
    private static func inLanes(_ blocks: [DayTimeline.Block]) -> [DayTimeline.Block] {
        // Sorted by index: a block holds a whole task, which is slow to move around.
        let spans = blocks.map(\.shown)
        var result = blocks.indices.sorted { lhs, rhs in
            let (left, right) = (spans[lhs], spans[rhs])
            if left.lowerBound != right.lowerBound { return left.lowerBound < right.lowerBound }
            if left.upperBound != right.upperBound { return left.upperBound > right.upperBound }
            return lhs < rhs
        }.map { blocks[$0] }
        var clusterStart = 0
        var laneEnds: [Date] = []
        func closeCluster(before end: Int) {
            for index in clusterStart..<end { result[index].laneCount = laneEnds.count }
            clusterStart = end
            laneEnds = []
        }
        for index in result.indices {
            let shown = result[index].shown
            if laneEnds.allSatisfy({ $0 <= shown.lowerBound }) { closeCluster(before: index) }
            if let lane = laneEnds.firstIndex(where: { $0 <= shown.lowerBound }) {
                laneEnds[lane] = shown.upperBound
                result[index].lane = lane
            } else {
                result[index].lane = laneEnds.count
                laneEnds.append(shown.upperBound)
            }
        }
        closeCluster(before: result.endIndex)
        return result
    }

    // MARK: - Free time

    /// What `busy` leaves of `window` from now on.
    private func gaps(in window: Range<Date>, busy: [Range<Date>]) -> [Range<Date>] {
        let shortest = TimeInterval(Self.shortestGap * 60)
        let rounding = TimeInterval(Self.nowRounding * 60)
        var start = window.lowerBound
        if now > start {
            // Counted from midnight, which is on the grid in every time zone.
            let elapsed = now.timeIntervalSince(gridOrigin(in: window))
            start = gridOrigin(in: window).addingTimeInterval((elapsed / rounding).rounded(.up) * rounding)
        }
        var gaps: [Range<Date>] = []
        func add(until end: Date) {
            if end.timeIntervalSince(start) >= shortest { gaps.append(start..<end) }
        }
        for interval in busy.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            add(until: min(interval.lowerBound, window.upperBound))
            start = max(start, interval.upperBound)
        }
        add(until: window.upperBound)
        return gaps
    }

    // MARK: - Moving

    /// Where a block let go at `instant` starts: the nearest start of free time within half
    /// a step, else the nearest quarter hour. Always a start the clock can name: the hour
    /// it repeats in autumn is skipped the second time.
    public func start(near instant: Date, in timeline: DayTimeline) -> Date {
        let half = TimeInterval(Self.step * 60) / 2
        let nearest = timeline.gaps.map(\.lowerBound)
            .min { abs($0.timeIntervalSince(instant)) < abs($1.timeIntervalSince(instant)) }
        if let nearest, abs(nearest.timeIntervalSince(instant)) <= half, isNamed(nearest) { return nearest }
        let start = onGrid(instant, .toNearestOrAwayFromZero, in: timeline.window)
        return named(start, step: Self.step, in: timeline.window) ?? named(start, step: -Self.step, in: timeline.window)
            ?? timeline.window.lowerBound
    }

    /// The next quarter hour after `start`, or before it; `nil` at the end of the day.
    public func start(steppedFrom start: Date, later: Bool, in window: Range<Date>) -> Date? {
        let step = later ? Self.step : -Self.step
        // One second on, so that a start on the grid moves a whole step.
        let next = onGrid(start.addingTimeInterval(later ? 1 : -1), later ? .up : .down, in: window, clamped: false)
        guard let stepped = named(next, step: step, in: window) else { return nil }
        return later == (stepped > start) && stepped != start ? stepped : nil
    }

    /// The first instant from `start` on, in steps of `step` minutes, that today's clock can
    /// name, still on this day.
    private func named(_ start: Date, step: Int, in window: Range<Date>) -> Date? {
        var candidate = start
        while candidate >= window.lowerBound, candidate <= latestStart(in: window) {
            if isNamed(candidate) { return candidate }
            candidate.addTimeInterval(TimeInterval(step * 60))
        }
        return nil
    }

    /// A due date stores a time of day, not an instant. In the hour the clock repeats in
    /// autumn, a time names its first occurrence.
    private func isNamed(_ instant: Date) -> Bool {
        guard let named = today.instant(at: wallTime(of: instant), in: calendar) else { return false }
        return abs(named.timeIntervalSince(instant)) < 1
    }

    private func latestStart(in window: Range<Date>) -> Date {
        max(window.lowerBound, window.upperBound.addingTimeInterval(-TimeInterval(Self.step * 60)))
    }

    private func gridOrigin(in window: Range<Date>) -> Date {
        today.start(in: calendar) ?? window.lowerBound
    }

    private func onGrid(
        _ instant: Date, _ rule: FloatingPointRoundingRule, in window: Range<Date>, clamped: Bool = true
    ) -> Date {
        let origin = gridOrigin(in: window)
        let step = TimeInterval(Self.step * 60)
        let result = origin.addingTimeInterval((instant.timeIntervalSince(origin) / step).rounded(rule) * step)
        return clamped ? min(max(result, window.lowerBound), latestStart(in: window)) : result
    }

    func wallTime(of instant: Date) -> WallTime {
        let parts = calendar.dateComponents([.hour, .minute], from: instant)
        return WallTime(hour: parts.hour ?? 0, minute: parts.minute ?? 0)
    }

    // MARK: - Resizing

    /// The estimate of a block that starts at `start` and is pulled to end at `end`: to the
    /// nearest start of something else within half a step, else to the nearest quarter hour,
    /// at least one step long and no longer than the day.
    public func minutes(from start: Date, to end: Date, in timeline: DayTimeline) -> Int {
        let half = TimeInterval(Self.step * 60) / 2
        let nearest = timeline.gaps.map(\.upperBound)
            .min { abs($0.timeIntervalSince(end)) < abs($1.timeIntervalSince(end)) }
        var snapped: Date
        if let nearest, abs(nearest.timeIntervalSince(end)) <= half {
            snapped = nearest
        } else {
            let origin = gridOrigin(in: timeline.window)
            let step = TimeInterval(Self.step * 60)
            let steps = (end.timeIntervalSince(origin) / step).rounded(.toNearestOrAwayFromZero)
            snapped = origin.addingTimeInterval(steps * step)
        }
        snapped = min(snapped, timeline.window.upperBound)
        let minutes = Int((snapped.timeIntervalSince(start) / 60).rounded())
        return min(max(minutes, Self.step), TaskItem.estimateRange.upperBound)
    }

    /// The next longer or shorter estimate on the grid of ``step`` minutes; a task without
    /// one counts from ``assumedMinutes``. `nil` at either end.
    public static func minutes(steppedFrom estimate: Int?, longer: Bool) -> Int? {
        let current = estimate ?? assumedMinutes
        let next = longer ? (current / step + 1) * step : ((current - 1) / step) * step
        return next >= step && TaskItem.estimateRange.contains(next) ? next : nil
    }

    // MARK: - Commands

    /// `edit` on `task` as one change, or `nil` when it changes nothing. A new start writes
    /// only what a new date in the When picker writes (the due date, and it takes a task out
    /// of Someday or its time sector), a new length only the estimate. The deadline, This
    /// Evening and the part of the day stay as they are; only a repeating series that comes to
    /// today from another day takes its deadline and start date along
    /// (``Command/movingSeriesDates(current:)``).
    public func command(for edit: DayTimelineEdit, of task: TaskItem) -> Command? {
        var edited = task
        switch edit.start {
        case .keep: break
        case .untimed: edited.due = .allDay(today)
        case let .at(instant):
            let planner = WhenPlanner(now: now, calendar: calendar, dayStartMinutes: dayStart.minutes)
            edited.due = planner.due(for: .date(today), time: .at(wallTime(of: instant)), existing: task.due)
        }
        if case let .minutes(minutes) = edit.length { edited.estimateMinutes = minutes }
        return Command.update(task, to: edited)
    }
}
