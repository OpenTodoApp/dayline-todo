import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository

/// The Completed list (issue #89, docs/ux-concept.md §6.3, owner decision Q8): every
/// completed task of the local copy, newest first, grouped by the account's day it was
/// completed (Today, Yesterday, then dates; the day begins at the day start); or, with
/// ``CompletedScope/project(_:)``, one project's completed tasks for its "Show completed".
///
/// It reads the local copy only (``Repository/completed(_:limit:)``), so it works
/// offline. It asks for one page (``CompletedList/pageSize``) and grows it with
/// ``showMore()``, so a long history is not decoded on every change (issue #168). The
/// circle reopens a task (`completed_at` and `completed_by` null), with the usual undo
/// toast. Since issue #221 that includes a done occurrence record (it becomes an open
/// occurrence of its date) and a repeating series that ended; a skipped record is not
/// listed (``CompletedList/isCompletion(_:)``, issue #83). Whether a
/// row can be reopened is one rule for every control and for the write
/// (``ReopenDecision``): not in a project the user may only view, nor in an archived one.
@Observable
@MainActor
public final class CompletedModel {
    public let scope: CompletedScope
    /// The latest page: the most recently completed tasks, newest first, at most
    /// ``limit``.
    public private(set) var tasks: [TaskItem] = []
    /// How many completed tasks the scope holds, those not shown yet included.
    public private(set) var totalCount = 0
    /// How many tasks the list asks for: one page, plus one for each ``showMore()``.
    public private(set) var limit = CompletedList.pageSize
    /// `true` once the first snapshot has arrived.
    public private(set) var hasLoaded = false
    /// Today in the list's calendar, for the day headings (``CompletedSchedule``): the
    /// account's day, so a task completed at 01:00 with a 04:30 day start is under Today
    /// until 04:30, like the Watch's completed rows. Read again with every page and at every
    /// day change (``Repository/dayContexts(calendars:now:)``), so the headings move on at
    /// the day start while the list is open (audit C-8).
    public private(set) var today: CalendarDay
    /// The account's day start (``Repository/dayStartMinutes``) as ``today`` last read it.
    private var dayStartMinutes: Int

    public let undo: UndoCoordinator
    public let status: StatusModel
    public let projects: ProjectsModel
    @ObservationIgnored private let repository: any Repository
    @ObservationIgnored private let calendar: Calendar
    /// The account's day (``DayContext``) on the model's clock and calendar.
    @ObservationIgnored private let dayContexts: DayContextSource
    @ObservationIgnored private var limits: AsyncStream<Int>.Continuation?
    @ObservationIgnored private var activeRun: UUID?

    public init(
        scope: CompletedScope,
        repository: any Repository,
        undo: UndoCoordinator,
        status: StatusModel,
        projects: ProjectsModel,
        now: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar = .autoupdatingCurrent
    ) {
        self.scope = scope
        self.repository = repository
        self.undo = undo
        self.status = status
        self.projects = projects
        self.calendar = calendar
        dayContexts = repository.dayContexts(calendars: .fixed(calendar), now: now)
        let context = dayContexts.current
        dayStartMinutes = context.dayStartMinutes
        today = context.today
    }

    /// The tasks of the page by the account's day they were completed (it begins at the
    /// day start, ``Repository/dayStartMinutes``, as in Today), newest day first.
    public var days: [CompletedDay] {
        CompletedList.days(tasks, calendar: calendar, dayStartMinutes: dayStartMinutes)
    }

    /// `true` when the scope holds more completed tasks than the list shows: offer "Show
    /// More".
    public var hasMore: Bool { totalCount > tasks.count }

    /// `true` after ``showMore()`` until the longer page has arrived.
    public var isLoadingMore: Bool { hasLoaded && tasks.count < min(limit, totalCount) }

    public var phase: ListPhase {
        ListPhase(hasLoaded: hasLoaded, isEmpty: tasks.isEmpty, status: status.status)
    }

    /// Observes the completed tasks until the calling task is cancelled, asking again
    /// with every new ``limit``. Only the latest limit is observed. Moves ``today`` on at
    /// every day change.
    public func run() async {
        await withDiscardingTaskGroup { group in
            group.addTask { await self.observePages() }
            group.addTask { await self.observeDayChanges() }
        }
    }

    private func observePages() async {
        let (stream, continuation) = AsyncStream.makeStream(of: Int.self, bufferingPolicy: .bufferingNewest(1))
        let run = UUID()
        activeRun = run
        limits = continuation
        continuation.yield(limit)
        var current: Task<Void, Never>?
        for await limit in stream {
            current?.cancel()
            current = Task { await self.observe(limit: limit) }
        }
        current?.cancel()
        if activeRun == run { limits = nil }
    }

    /// Asks for one more page (``CompletedList/pageSize``) when there is more to show.
    /// The rows shown stay until the longer page arrives.
    public func showMore() {
        guard hasMore else { return }
        limit += CompletedList.pageSize
        limits?.yield(limit)
    }

    private func observe(limit: Int) async {
        for await page in repository.completed(scope, limit: limit) {
            guard !Task.isCancelled else { return }
            refreshToday()
            tasks = page.tasks
            totalCount = page.totalCount
            hasLoaded = true
        }
    }

    /// The day start passes without a new page (no task was completed or reopened), and
    /// the headings still say Today for yesterday's completions (audit C-8).
    private func observeDayChanges() async {
        for await context in dayContexts.updates() {
            apply(context)
        }
    }

    /// Reads the account's day now: the day start the repository applies, and today from it.
    private func refreshToday() {
        apply(dayContexts.current)
    }

    /// Takes the day start and today of `context`, setting only what changed.
    private func apply(_ context: DayContext) {
        if dayStartMinutes != context.dayStartMinutes { dayStartMinutes = context.dayStartMinutes }
        if today != context.today { today = context.today }
    }

    /// Reopens a completed task with the undo toast ("Marked as not done: …").
    ///
    /// The coordinator decides again from the stored role and archive state
    /// (``ReopenDecision/check(_:in:)``), so a row that still looks writable writes nothing
    /// once access was lost; the failure banner says why.
    /// - Parameter focus: Asked to continue on the row that takes the task's place in this
    ///   list (``rowAfterReopening(_:)``) once it is reopened. A refused task keeps its row
    ///   and the focus.
    /// - Returns: `true` when the change was stored; `false` for an open task, or when the
    ///   write was refused or failed (``UndoCoordinator/failure``).
    @discardableResult
    public func reopen(_ task: TaskItem, focus: RowFocusModel? = nil) async -> Bool {
        guard task.isCompleted else { return false }
        // Before the write: the task is gone from the rows when it returns.
        let next = rowAfterReopening(task.id)
        guard await undo.toggleCompletion(of: task, playsFeedback: false) else { return false }
        focus?.restore(next)
        return true
    }

    /// The row to continue on once `id` is reopened: the completed task below it, or the
    /// one above when it is the last. Without another one `id` itself: a project shows it
    /// among its open tasks then.
    public func rowAfterReopening(_ id: TaskID) -> TaskID {
        TaskSelection.neighbour(of: id, in: tasks.map(\.id)) ?? id
    }

    /// The project name a row shows.
    public func projectName(for task: TaskItem) -> String? {
        projects.name(for: task.projectID)
    }
}

/// How a day of the Completed list is named (``CompletedSchedule/title(for:today:)``).
public enum CompletedDayTitle: Hashable, Sendable {
    case today
    case yesterday
    /// The weekday, for the five days before yesterday ("Monday").
    case weekday
    /// The date; with the year when it is not this year's.
    case date(showsYear: Bool)
}

/// Names the days of the Completed list: "Today", "Yesterday", the weekday within the
/// last week, then the date (with the year once it is another year's).
public enum CompletedSchedule {
    public static func title(for day: CalendarDay, today: CalendarDay) -> CompletedDayTitle {
        if day == today { return .today }
        if day == today.adding(days: -1) { return .yesterday }
        if day < today, day >= today.adding(days: -6) { return .weekday }
        return .date(showsYear: day.year != today.year)
    }
}

/// Where the device keeps per-project display choices that are not synced.
public enum CompletedPreferences {
    /// The `UserDefaults` key of a project's "Show completed" switch on this device (not
    /// synced: the server has no such setting). Off when missing.
    public static func showsCompletedKey(for projectID: ProjectID, owner: RouteOwner = .fixtures) -> String {
        // A legacy key has no owner. Never guess which account set it. Keep the fixture
        // reset keys stable and use a separate namespace for the demo and live accounts.
        if owner == .fixtures { return "project.showsCompleted.\(projectID.rawValue)" }
        let scope = Data(owner.storageValue.utf8).base64EncodedString()
        return "scopedProject.showsCompleted.\(scope).\(projectID.rawValue)"
    }
}

/// Every project's "Show Completed" switch on this device, read and written in one
/// place (issue #168), so the Mac's View › Show Completed and the project's list always
/// agree. Kept in `defaults` under ``CompletedPreferences/showsCompletedKey(for:owner:)``, the
/// key the iPhone's `@AppStorage` uses; off when missing. Not synced.
@Observable
@MainActor
public final class CompletedVisibility {
    @ObservationIgnored private let defaults: UserDefaults
    private let owner: RouteOwner
    /// Bumped on every write, so views that read a switch see the change.
    private var revision = 0

    public init(owner: RouteOwner = .fixtures, defaults: UserDefaults = .standard) {
        self.owner = owner
        self.defaults = defaults
    }

    /// Whether the project shows its completed tasks below the open ones.
    public func showsCompleted(in projectID: ProjectID) -> Bool {
        _ = revision
        return defaults.bool(forKey: CompletedPreferences.showsCompletedKey(for: projectID, owner: owner))
    }

    public func setShowsCompleted(_ shows: Bool, in projectID: ProjectID) {
        defaults.set(shows, forKey: CompletedPreferences.showsCompletedKey(for: projectID, owner: owner))
        revision += 1
    }

    /// Turns the project's switch over.
    public func toggle(in projectID: ProjectID) {
        setShowsCompleted(!showsCompleted(in: projectID), in: projectID)
    }
}

extension TaskLists {
    /// A model for the Completed list (``CompletedScope/all``) or one project's
    /// completed tasks.
    public func completedModel(_ scope: CompletedScope = .all) -> CompletedModel {
        CompletedModel(
            scope: scope, repository: repository, undo: undo, status: status, projects: projects, now: now)
    }
}
