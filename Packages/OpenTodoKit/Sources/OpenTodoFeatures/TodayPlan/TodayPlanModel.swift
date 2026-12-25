import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository

/// Where the hours and the time per task are kept: on this device only.
@MainActor
public struct TodayPlanConstraintsStore {
    public var load: () -> TodayPlanConstraints
    public var save: (TodayPlanConstraints) -> Void

    public init(load: @escaping () -> TodayPlanConstraints, save: @escaping (TodayPlanConstraints) -> Void) {
        self.load = load
        self.save = save
    }

    public static let key = "OpenTodoTodayPlanConstraints"

    public static func userDefaults(_ defaults: UserDefaults = .standard) -> TodayPlanConstraintsStore {
        TodayPlanConstraintsStore {
            defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(TodayPlanConstraints.self, from: $0) }
                ?? TodayPlanConstraints()
        } save: { constraints in
            guard let data = try? JSONEncoder().encode(constraints) else { return }
            defaults.set(data, forKey: key)
        }
    }

    /// Keeps nothing (tests, previews, fixture launches).
    public static func transient(_ constraints: TodayPlanConstraints = TodayPlanConstraints())
        -> TodayPlanConstraintsStore
    {
        TodayPlanConstraintsStore { constraints } save: { _ in }
    }
}

/// Plan Today (issue #45) for one window's account: the plan, and scheduling one of its
/// tasks. Make a new one for each presentation.
///
/// It reads what the window already has, Today's lists and ``CalendarEventsModel``, and sends
/// nothing. The one write goes through the window's ``UndoCoordinator`` into the account's
/// ``TaskLists/repository``, so it works offline and is one undo step.
@Observable
@MainActor
public final class TodayPlanModel {
    /// Why a confirmed suggestion was skipped. Nothing was changed.
    public enum Skipped: Hashable, Sendable {
        /// The task was changed, completed, deleted or can't be changed any more.
        case taskChanged
        /// The time passed or was taken, the calendars can't be read any more, or the day or
        /// the time zone changed.
        case timeTaken
        /// The task could not be read on this device.
        case unreadable
    }

    /// What the user is asked to confirm.
    public struct Proposal: Hashable, Sendable {
        public let task: TaskItem
        public let slot: Range<Date>
        /// The row the user is asked about: which of two tasks with its ID (``namesakes``).
        let shown: ShownTask
        let day: CalendarDay
        let timeZone: TimeZone
    }

    public private(set) var skipped: Skipped?
    /// A confirmed suggestion is being checked.
    public private(set) var isChecking = false
    public var constraints: TodayPlanConstraints {
        didSet { if constraints != oldValue { store.save(constraints) } }
    }

    /// The tasks that have the ID of one a server restore keeps aside (``run()``).
    private(set) var namesakes: [TaskID: TaskNamesake] = [:]

    @ObservationIgnored private let lists: TaskLists
    @ObservationIgnored private let calendarEvents: CalendarEventsModel?
    @ObservationIgnored private let store: TodayPlanConstraintsStore
    @ObservationIgnored private let calendars: CalendarProvider

    public init(
        lists: TaskLists, calendarEvents: CalendarEventsModel?, store: TodayPlanConstraintsStore,
        calendars: CalendarProvider = .system
    ) {
        self.lists = lists
        self.calendarEvents = calendarEvents
        self.store = store
        self.calendars = calendars
        constraints = store.load()
    }

    /// Follows which tasks have the ID of one a server restore keeps aside, until the calling task
    /// is cancelled. The sheet stays open over a restore, and another owner's task can then have
    /// the ID and the looks of the one the user was asked about (issue #81). Until this has said
    /// so, such a task is not scheduled; no other task needs it.
    public func run() async {
        for await namesakes in lists.repository.namesakes() { self.namesakes = namesakes }
    }

    /// The plan at `now`. Read in a view, it follows the lists, the calendars and the limits.
    public func plan(at now: Date) -> TodayPlan {
        let planner = planner(at: now)
        return planner.plan(lists.today.buckets, calendar: events(on: planner.today))
    }

    /// Reads the calendars again for today.
    public func refresh() async {
        guard let calendarEvents else { return }
        let planner = planner(at: lists.now())
        await calendarEvents.show(
            through: planner.today, dayStartMinutes: planner.dayStart.minutes, calendar: planner.calendar)
        await calendarEvents.refresh()
    }

    /// The question for `choice`; `nil` while the plan has no free time to put it in.
    public func proposal(for choice: TodayPlan.Choice, in plan: TodayPlan) -> Proposal? {
        guard !isChecking, let slot = plan.freeTime.slot else { return nil }
        skipped = nil
        return Proposal(
            task: choice.task, slot: slot,
            shown: ShownTask(choice.task.id, namesake: namesakes[choice.task.id]?.mark),
            day: plan.day, timeZone: calendars.current.timeZone)
    }

    /// The change for a confirmed `proposal`, or `nil` when it no longer fits, with
    /// ``skipped`` saying why. Reads the calendars and the stored task again first. Writes
    /// nothing; ``schedule(_:)`` does. A cancelled task gets `nil` and no reason.
    public func command(for proposal: Proposal) async -> Command? {
        guard !isChecking else { return nil }
        isChecking = true
        skipped = nil
        defer { isChecking = false }
        await refresh()
        guard !Task.isCancelled else { return nil }
        let stored: TaskItem?
        let isAnother: Bool
        do {
            stored = try await lists.repository.currentTask(proposal.task.id)
            isAnother = try await lists.repository.isAnother(proposal.shown)
        } catch {
            if !Task.isCancelled { skipped = .unreadable }
            return nil
        }
        guard !Task.isCancelled else { return nil }

        let planner = planner(at: lists.now())
        guard let stored, !isAnother, Self.isSame(stored, proposal.task),
            case .suggested = planner.eligibility(of: stored)
        else {
            skipped = .taskChanged
            return nil
        }
        guard proposal.day == planner.today, proposal.timeZone == planner.calendar.timeZone,
            case let .known(busy) = events(on: planner.today),
            planner.isFree(proposal.slot, busy: busy, tasks: lists.today.buckets.all)
        else {
            skipped = .timeTaken
            return nil
        }
        guard let command = planner.command(for: stored, at: proposal.slot.lowerBound) else {
            skipped = .taskChanged
            return nil
        }
        // The write checks the row again: a restore can also come after this.
        return command.reviewingSchedule(of: stored, shown: proposal.shown)
    }

    /// Performs a command of ``command(for:)`` as one undo step of the window. A change that
    /// can't be stored is kept for Retry in the window's banner, like any other.
    @discardableResult
    public func schedule(_ command: Command) async -> Bool {
        await lists.undo.perform(command, action: .scheduled(.today))
    }

    // MARK: - Private

    private func planner(at now: Date) -> TodayPlanner {
        let team = lists.team.team
        return TodayPlanner(
            now: now, calendar: calendars.current, dayStart: DayStart(minutes: lists.repository.dayStartMinutes),
            constraints: constraints, isReadOnly: { team.isReadOnly($0) })
    }

    /// The events' times only (``TodayPlanBusyTime``).
    private func events(on day: CalendarDay) -> TodayPlanCalendar {
        guard let calendarEvents else { return .unavailable(.off) }
        guard calendarEvents.status.showsEvents else { return .unavailable(calendarEvents.status) }
        guard calendarEvents.loadedDays?.contains(day) == true else { return .loading }
        return .known(TodayPlanBusyTime(calendarEvents.occurrences(on: day)))
    }

    /// Apply the same location and scheduling checks as the write, starting from the row
    /// the user saw. The note can be shortened in that row and does not affect the plan.
    private static func isSame(_ stored: TaskItem, _ shown: TaskItem) -> Bool {
        stored.due == shown.due && ScheduleReview(stored) == ScheduleReview(shown)
    }
}
