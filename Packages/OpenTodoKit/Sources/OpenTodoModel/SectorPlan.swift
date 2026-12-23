import Foundation

// The planned part of Upcoming (issue #188): tasks planned by a time sector and no do-on
// date, grouped as upstream groups them. Upstream OpenTodo v1.15.0 (unchanged up to
// v1.17.0): docs/time-sectors.md, "Plan the week from your sectors";
// openspec/specs/time-sectors/spec.md, "Relative names and carry-over" and "Time sectors
// in the planning list"; the rules module web/src/lib/sectors.ts (`currentPeriods`,
// `relativeName`, `isCarried`, `sectorGroup`, `compareSectors`) and its Go twin
// internal/sector, both pinned by web/src/lib/sectors.vectors.json. Upstream is AGPL:
// these rules are written here from that documented behaviour, not copied.

extension TimeSector {
    /// The relative words a sector is named by, in the planning list's order: "This week,
    /// Next week, This month, Next month, This quarter, Next quarter" (upstream
    /// openspec/specs/time-sectors/spec.md v1.15.0, "Relative names and carry-over").
    /// The raw values are upstream's words (`SECTOR_WORDS` in web/src/lib/sectors.ts).
    public enum RelativeName: String, Hashable, Sendable, CaseIterable {
        case thisWeek = "this-week"
        case nextWeek = "next-week"
        case thisMonth = "this-month"
        case nextMonth = "next-month"
        case thisQuarter = "this-quarter"
        case nextQuarter = "next-quarter"

        /// The kind of period the word names.
        public var kind: Period.Kind {
            switch self {
            case .thisWeek, .nextWeek: .week
            case .thisMonth, .nextMonth: .month
            case .thisQuarter, .nextQuarter: .quarter
            }
        }

        /// `true` for Next week, Next month and Next quarter.
        var isNext: Bool {
            switch self {
            case .nextWeek, .nextMonth, .nextQuarter: true
            case .thisWeek, .thisMonth, .thisQuarter: false
            }
        }
    }

    /// The period each relative word means on the viewer's date.
    ///
    /// "This week SHALL be the ISO week that contains the Monday falling inside the
    /// viewer's current week" (upstream openspec/specs/time-sectors/spec.md v1.15.0,
    /// "Relative names and carry-over"); Next week, Next month and Next quarter are the
    /// periods right after. A month and a quarter are the calendar's.
    ///
    /// - Parameters:
    ///   - today: The viewer's local date.
    ///   - firstWeekday: The viewer's first day of the week in `Calendar` numbering (1
    ///     Sunday … 7 Saturday): the account's `user_prefs.week_start`
    ///     (``WeekStart/firstWeekday(in:)``), as upstream: "worked out on each device from
    ///     today's date and your first day of the week" (docs/time-sectors.md).
    public static func period(
        _ name: RelativeName, today: CalendarDay, firstWeekday: Int = 2
    ) -> Period {
        let current = Period.current(name.kind, today: today, firstWeekday: firstWeekday)
        return name.isNext ? current.next : current
    }

    /// The relative word this sector is named by on the viewer's date, or `nil` when none
    /// fits (then the period's own name is used: "Week 47", "January", "Q2 2027"), and for
    /// a value this client cannot read. A week sector is only ever This week or Next week:
    /// a word names a period of its own kind (upstream web/src/lib/sectors.ts,
    /// `relativeName`).
    public func relativeName(today: CalendarDay, firstWeekday: Int = 2) -> RelativeName? {
        guard let period else { return nil }
        return RelativeName.allCases.first {
            $0.kind == period.kind && Self.period($0, today: today, firstWeekday: firstWeekday) == period
        }
    }

    /// The group of the planned list this sector belongs in on the viewer's date (see
    /// ``SectorPlan/Group``); `nil` for a value this client cannot read.
    ///
    /// Carried over first; else the relative word of its own kind; else the first of This
    /// month, Next month, This quarter and Next quarter whose period holds the sector's
    /// first day ("a week two weeks out is in This month", upstream
    /// web/src/lib/sectors.ts, `sectorGroup`); else Later. So a week of next month is in
    /// Next month, and a month of this quarter in This quarter.
    public func plannedGroup(today: CalendarDay, firstWeekday: Int = 2) -> SectorPlan.Group? {
        guard let period else { return nil }
        if isCarriedOver(today: today, firstWeekday: firstWeekday) { return .carriedOver }
        if let own = relativeName(today: today, firstWeekday: firstWeekday) { return SectorPlan.Group(own) }
        let start = period.firstDay
        for name in [RelativeName.thisMonth, .nextMonth, .thisQuarter, .nextQuarter] {
            let candidate = Self.period(name, today: today, firstWeekday: firstWeekday)
            if candidate.firstDay <= start, start <= candidate.lastDay { return SectorPlan.Group(name) }
        }
        return .later
    }
}

extension TimeSector.Period {
    /// The period right after this one, of the same kind: week 52 (or 53) is followed by
    /// week 1 of the next ISO year, December by January, Q4 by Q1.
    public var next: TimeSector.Period {
        let last =
            switch kind {
            case .week: Self.isoWeeks(in: year)
            case .month: 12
            case .quarter: 4
            }
        if number < last { return Self.containing(lastDay.adding(days: 1), kind: kind) }
        return Self.containing(CalendarDay(year: year + 1, month: 1, day: 4), kind: kind)
    }
}

/// The planned part of Upcoming (issue #188): open tasks planned by a time sector and no
/// do-on date, grouped by their sector relative to the viewer's date.
///
/// Upstream has no list of its own for them: the Calendar's **Plan from a list › Time
/// sectors** shows "the tasks grouped under **Carried over**, **This week**, **Next week**
/// and later, each group with its count and estimates. Only tasks you can work on now are
/// listed; a blocked task or one waiting behind an earlier step is counted as **waiting**"
/// (upstream docs/time-sectors.md v1.15.0, "Plan the week from your sectors"). This client
/// has no calendar, so Upcoming shows the same groups (owner decision 2026-12-08, issue
/// #188: tasks planned only by a sector must not disappear).
///
/// Rules ("Time sectors in the planning list", upstream openspec/specs/time-sectors/spec.md
/// v1.15.0; web/src/lib/sectorPlan.ts, `sectorPlan`):
/// - "groups open tasks without a do-on date by sector in this order, hiding empty groups:
///   Carried over, This week, Next week, This month, Next month, This quarter, Next
///   quarter, Later" (``Group``, ``TimeSector/plannedGroup(today:firstWeekday:)``).
/// - "Each task SHALL appear once, by its own sector."
/// - Within a group, by the sector's first day, a week before a month before a quarter
///   that start the same day (`compareSectors`), then the list order `(position, id)`.
/// - "A group SHALL list only available tasks: open, not deleted, not deferred, not
///   blocked, and not waiting behind an earlier open task of a Sequential project or
///   section … Unavailable tasks SHALL be counted in a 'waiting' footer that filters the
///   group to them." This client's model has no `blocked_by` and no flow modes (they are
///   not part of the fields it syncs), so only a task parked in Someday or deferred (a
///   start date after today) counts as waiting here; blocked tasks and tasks waiting in a
///   Sequential project are listed (known gap, issue #188).
/// - Each group also shows "the sum of known estimates" upstream; this client shows only
///   the count (known gap), although it knows the estimates since issue #68.
/// - The groups are shown whether or not the account has time sectors on: "Off hides the
///   controls, never a sector" (docs/time-sectors.md, "Turn them on").
///
/// Deviation, on purpose: a sector value this client cannot read (from a newer server;
/// ``TimeSector/period`` `nil`) has no group upstream and is left out there. Here it is
/// listed under Later, so such a task does not disappear (it is in no other list).
///
/// Derived on each evaluation from the stored tasks; nothing is written.
public enum SectorPlan {
    /// A group of the planned list, in display order (upstream `SECTOR_GROUPS`:
    /// `carried`, the six relative words, `later`).
    public enum Group: String, Hashable, Sendable, CaseIterable, Identifiable {
        case carriedOver = "carried"
        case thisWeek = "this-week"
        case nextWeek = "next-week"
        case thisMonth = "this-month"
        case nextMonth = "next-month"
        case thisQuarter = "this-quarter"
        case nextQuarter = "next-quarter"
        case later

        public var id: String { rawValue }

        /// The group a relative word names.
        public init(_ name: TimeSector.RelativeName) {
            switch name {
            case .thisWeek: self = .thisWeek
            case .nextWeek: self = .nextWeek
            case .thisMonth: self = .thisMonth
            case .nextMonth: self = .nextMonth
            case .thisQuarter: self = .thisQuarter
            case .nextQuarter: self = .nextQuarter
            }
        }

        /// The relative word the group is named by; `nil` for Carried over and Later.
        public var relativeName: TimeSector.RelativeName? {
            TimeSector.RelativeName(rawValue: rawValue)
        }
    }

    /// `true` when `task` belongs in the planned list: open, not deleted, a time sector and
    /// no do-on date ("A task with a sector and no do-on date is planned", upstream
    /// docs/time-sectors.md v1.15.0). A task that holds both "SHALL be placed by its do-on
    /// date" (openspec "One when at a time"), so it is not planned. A deadline does not
    /// matter: a task with a deadline and a sector is also listed on its deadline day.
    public static func isPlanned(_ task: TaskItem) -> Bool {
        !task.isCompleted && !task.isDeleted && task.due == nil && task.sector != nil
    }

    /// `true` when `task` can be worked on now, as far as this client knows: not parked in
    /// Someday and not deferred. Upstream's availability rule (web/src/lib/flow.ts,
    /// `available`) also leaves out blocked tasks and tasks waiting in sequence, which
    /// this client cannot see.
    public static func isAvailable(_ task: TaskItem, today: CalendarDay) -> Bool {
        !task.isSomeday && !task.isDeferred(today: today)
    }

    /// The non-empty groups for `tasks`, in display order. Tasks that are not planned
    /// (``isPlanned(_:)``) are ignored.
    ///
    /// - Parameters:
    ///   - tasks: The candidates, for example the repository's `planned()`.
    ///   - today: The viewer's local date.
    ///   - firstWeekday: The viewer's first day of the week (1 Sunday … 7 Saturday).
    public static func groups(
        for tasks: some Sequence<TaskItem>, today: CalendarDay, firstWeekday: Int = 2
    ) -> [SectorPlanGroup] {
        var byGroup: [Group: (tasks: [TaskItem], waiting: [TaskItem])] = [:]
        for task in tasks where isPlanned(task) {
            guard let sector = task.sector else { continue }
            let group = sector.plannedGroup(today: today, firstWeekday: firstWeekday) ?? .later
            if isAvailable(task, today: today) {
                byGroup[group, default: ([], [])].tasks.append(task)
            } else {
                byGroup[group, default: ([], [])].waiting.append(task)
            }
        }
        return Group.allCases.compactMap { group in
            guard let entry = byGroup[group] else { return nil }
            return SectorPlanGroup(group: group, tasks: sorted(entry.tasks), waiting: sorted(entry.waiting))
        }
    }

    /// By sector (first day, then week before month before quarter; a value this client
    /// cannot read last), then `(position, id)`.
    static func sorted(_ tasks: [TaskItem]) -> [TaskItem] {
        tasks.sorted { a, b in
            let (x, y) = (a.sector?.period, b.sector?.period)
            if x != y {
                guard let x else { return false }
                guard let y else { return true }
                return x < y
            }
            return (a.position, a.id) < (b.position, b.id)
        }
    }
}

/// One group of the planned list (``SectorPlan``): its tasks that can be worked on now and
/// those that wait.
public struct SectorPlanGroup: Identifiable, Hashable, Sendable {
    public var group: SectorPlan.Group
    /// The available tasks, by sector, then `(position, id)`. The group's count.
    public var tasks: [TaskItem]
    /// The group's tasks that cannot be worked on now (parked in Someday or deferred), in
    /// the same order: counted as "waiting".
    public var waiting: [TaskItem]

    public init(group: SectorPlan.Group, tasks: [TaskItem], waiting: [TaskItem] = []) {
        self.group = group
        self.tasks = tasks
        self.waiting = waiting
    }

    public var id: SectorPlan.Group { group }
}
