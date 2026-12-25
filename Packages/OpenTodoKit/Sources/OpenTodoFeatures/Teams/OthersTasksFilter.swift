import Foundation
import OpenTodoModel
import OpenTodoRepository

/// Which tasks the app shows outside its lists (issue #334): the Watch's Today, the widgets
/// (``SharedTodayFeed``, audit G-1), the Spotlight index and the reminder notifications
/// leave out the tasks assigned to someone else where "Show tasks assigned to others"
/// leaves them out of the lists, that is unless the switch is on
/// (``Repository/showsOthersTasks()``). Without a known account ID nothing is left out
/// (``Team/isAssignedToSomeoneElse(_:)``). The app badge follows it too (``AppBadgeCount``).
public struct OthersTasksFilter: Hashable, Sendable {
    public var team: Team
    /// "Show tasks assigned to others" is on.
    public var showsOthersTasks: Bool

    public init(team: Team, showsOthersTasks: Bool) {
        self.team = team
        self.showsOthersTasks = showsOthersTasks
    }

    /// Leaves nothing out.
    public static let none = OthersTasksFilter(team: .none, showsOthersTasks: true)

    /// `true` when `task` is left out.
    public func hides(_ task: TaskItem) -> Bool {
        !showsOthersTasks && team.isAssignedToSomeoneElse(task)
    }

    /// `true` when the task of `summary` is left out (``TaskSummary/assigneeID``).
    public func hides(_ summary: TaskSummary) -> Bool {
        guard !showsOthersTasks, let me = team.me, let assignee = summary.assigneeID else { return false }
        return assignee != me
    }

    /// `snapshot` without the tasks left out and their reminders.
    public func visible(_ snapshot: ReminderSnapshot) -> ReminderSnapshot {
        let hidden = Set(snapshot.tasks.filter(hides).map(\.id))
        guard !hidden.isEmpty else { return snapshot }
        var result = snapshot
        result.tasks.removeAll { hidden.contains($0.id) }
        result.reminders.removeAll { hidden.contains($0.taskID) }
        return result
    }

    /// `tasks` without the ones left out, in the order given.
    public func visible(_ tasks: [TaskItem]) -> [TaskItem] {
        tasks.filter { !hides($0) }
    }

    /// `buckets` without the tasks left out.
    public func visible(_ buckets: TodayBuckets) -> TodayBuckets {
        showsOthersTasks ? buckets : team.withoutOthersTasks(buckets)
    }

    /// The filter of `repository`'s account: now and after every change of the team or of
    /// the switch, without repeats.
    public static func updates(of repository: any Repository) -> AsyncStream<OthersTasksFilter> {
        LatestValues.combine(repository.team(), repository.showsOthersTasks()) { team, shows in
            OthersTasksFilter(team: team, showsOthersTasks: shows)
        }
    }

    /// Today as the Watch shows it: `repository`'s ``Repository/today()`` without the
    /// tasks left out, again after every change of either.
    public static func today(of repository: any Repository) -> AsyncStream<TodayBuckets> {
        LatestValues.combine(repository.today(), updates(of: repository)) { buckets, filter in
            filter.visible(buckets)
        }
    }

    /// ``today(of:)`` with the tasks of the next `days` days (``Repository/todayAhead(days:)``)
    /// and what its rows need to name their task (``Repository/namesakes()``).
    public static func todayAhead(
        of repository: any Repository, days: Int = TodayAhead.sharedDays
    ) -> AsyncStream<TodayAhead> {
        let shown = LatestValues.combine(repository.todayAhead(days: days), updates(of: repository)) { ahead, filter in
            TodayAhead(tasks: filter.visible(ahead.tasks), through: ahead.through)
        }
        return LatestValues.combine(shown, repository.namesakes()) { ahead, namesakes in
            TodayAhead(tasks: ahead.tasks, through: ahead.through, namesakes: namesakes)
        }
    }

    /// The tasks completed today, as the Watch shows them: `repository`'s
    /// ``Repository/completedToday()`` without the tasks left out.
    public static func completedToday(of repository: any Repository) -> AsyncStream<[TaskItem]> {
        LatestValues.combine(repository.completedToday(), updates(of: repository)) { tasks, filter in
            filter.visible(tasks)
        }
    }

    /// The current filter: the first value of ``updates(of:)``.
    public static func current(of repository: any Repository) async -> OthersTasksFilter {
        for await filter in updates(of: repository) { return filter }
        return .none
    }
}

/// Combines the latest values of two streams.
enum LatestValues {
    /// A value from the latest of `first` and `second`, once both have one and again after
    /// every change of either, without repeats. It ends when `first` ends (`second` may
    /// end earlier: its last value stays) or when the caller stops iterating.
    static func combine<A: Sendable, B: Sendable, Output: Sendable & Equatable>(
        _ first: AsyncStream<A>, _ second: AsyncStream<B>,
        _ transform: @escaping @Sendable (A, B) -> Output
    ) -> AsyncStream<Output> {
        let (stream, continuation) = AsyncStream.makeStream(of: Output.self, bufferingPolicy: .bufferingNewest(1))
        let latest = Latest<A, B, Output>(transform: transform, continuation: continuation)
        let driver = Task {
            await withTaskGroup(of: Bool.self) { group in
                group.addTask {
                    for await value in first { await latest.setFirst(value) }
                    return true
                }
                group.addTask {
                    for await value in second { await latest.setSecond(value) }
                    return false
                }
                // Once the first stream ended (or the caller stopped), stop following the second.
                while let isFirst = await group.next(), !isFirst {}
                group.cancelAll()
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in driver.cancel() }
        return stream
    }

    private actor Latest<A: Sendable, B: Sendable, Output: Sendable & Equatable> {
        private var first: A?
        private var second: B?
        private var last: Output?
        private let transform: @Sendable (A, B) -> Output
        private let continuation: AsyncStream<Output>.Continuation

        init(transform: @escaping @Sendable (A, B) -> Output, continuation: AsyncStream<Output>.Continuation) {
            self.transform = transform
            self.continuation = continuation
        }

        func setFirst(_ value: A) {
            first = value
            send()
        }

        func setSecond(_ value: B) {
            second = value
            send()
        }

        private func send() {
            guard let first, let second else { return }
            let output = transform(first, second)
            guard output != last else { return }
            last = output
            continuation.yield(output)
        }
    }
}
