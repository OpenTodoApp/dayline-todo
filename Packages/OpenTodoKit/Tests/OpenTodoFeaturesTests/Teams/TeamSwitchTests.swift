import Foundation
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing

/// One subscription to the account's switch. The test hands over its values.
@MainActor
private final class SwitchSubscription {
    /// The model's request for a value. It asks only once it is done with the value before.
    private var request: CheckedContinuation<Bool?, Never>?
    private var isCancelled = false
    /// A value has left the stream and has not reached the model yet, so cancelling no longer
    /// stops it.
    var hasValueOnItsWay = false

    nonisolated init() {}

    var isAsked: Bool { request != nil }

    func next() async -> Bool? {
        guard !isCancelled else { return nil }
        return await withCheckedContinuation { request = $0 }
    }

    /// Hands over `value`; `nil` ends the stream.
    func send(_ value: Bool?) {
        hasValueOnItsWay = false
        request?.resume(returning: value)
        request = nil
    }

    func cancel() {
        isCancelled = true
        if !hasValueOnItsWay { send(nil) }
    }
}

/// The account's switch, one step at a time: the test decides which value the model reads and
/// when each write ends.
@MainActor
private final class SteppedSwitch {
    /// Every subscription the model has asked for a value, in this order.
    private(set) var subscriptions: [SwitchSubscription] = []
    /// Every write that has begun, in this order.
    private(set) var writes: [Bool] = []
    private var openWrites: [CheckedContinuation<Void, any Error>] = []

    nonisolated func values() -> AsyncStream<Bool> {
        let subscription = SwitchSubscription()
        return AsyncStream(
            unfolding: { await self.next(of: subscription) },
            onCancel: { Task { @MainActor in subscription.cancel() } })
    }

    private func next(of subscription: SwitchSubscription) async -> Bool? {
        if !subscriptions.contains(where: { $0 === subscription }) { subscriptions.append(subscription) }
        return await subscription.next()
    }

    func write(_ isOn: Bool) async throws {
        writes.append(isOn)
        try await withCheckedThrowingContinuation { openWrites.append($0) }
    }

    /// Ends the write that began first.
    func endWrite(failing fails: Bool = false) {
        openWrites.removeFirst().resume(with: fails ? .failure(AppError.offline) : .success(()))
    }

    /// Returns whether the model asks its `number`-th subscription, the latest, for a value.
    func isAsked(onSubscription number: Int) async -> Bool {
        await eventually { self.subscriptions.count == number && self.subscriptions.last?.isAsked == true }
    }

    /// Hands `value` to the model on its latest subscription, and returns once the model is
    /// done with it: it asks for the next one, there or on a new subscription.
    func deliver(_ value: Bool) async throws {
        try #require(await eventually { self.subscriptions.last?.isAsked == true })
        subscriptions.last?.send(value)
        try #require(await eventually { self.subscriptions.last?.isAsked == true })
    }
}

/// An empty repository whose switch is `account`. Its other team data ends at once.
private final class SteppedSwitchRepository: Repository {
    let account: SteppedSwitch
    private let base = makeRepository(empty: true)

    init(_ account: SteppedSwitch) {
        self.account = account
    }

    func showsOthersTasks() -> AsyncStream<Bool> { account.values() }
    func setShowsOthersTasks(_ shows: Bool) async throws { try await account.write(shows) }

    func perform(_ command: Command) async throws -> CommandID { try await base.perform(command) }
    func undo(_ commandID: CommandID) async throws -> CommandID { try await base.undo(commandID) }
    func retryFailed() async { await base.retryFailed() }
    func today() -> AsyncStream<TodayBuckets> { base.today() }
    func upcoming() -> AsyncStream<[UpcomingDay]> { base.upcoming() }
    func openTaskCounts() -> AsyncStream<OpenTaskCounts> { base.openTaskCounts() }
    func inbox() -> AsyncStream<[TaskItem]> { base.inbox() }
    func planned() -> AsyncStream<[TaskItem]> { base.planned() }
    func projects() -> AsyncStream<[Project]> { base.projects() }
    func project(_ id: ProjectID) -> AsyncStream<[TaskItem]> { base.project(id) }
    func sections(_ projectID: ProjectID) -> AsyncStream<[ProjectSection]> { base.sections(projectID) }
    func groupedProject(_ id: ProjectID) -> AsyncStream<[SectionGroup]> { base.groupedProject(id) }
    func labels() -> AsyncStream<[TaskLabel]> { base.labels() }
    func labelTasks(_ id: LabelID) -> AsyncStream<[TaskItem]> { base.labelTasks(id) }
    func places() -> AsyncStream<[Place]> { base.places() }
    func reminders(of taskID: TaskID) -> AsyncStream<[Reminder]> { base.reminders(of: taskID) }
    func subtasks(of taskID: TaskID) -> AsyncStream<[TaskItem]> { base.subtasks(of: taskID) }
    func task(_ id: TaskID) -> AsyncStream<TaskItem?> { base.task(id) }
    func keepsOpenSubtasks() -> AsyncStream<Bool> { base.keepsOpenSubtasks() }
    func setKeepsOpenSubtasks(_ keeps: Bool) async throws { await base.setKeepsOpenSubtasks(keeps) }
    func groupsTodayByDayPart() -> AsyncStream<Bool> { base.groupsTodayByDayPart() }
    func offersTimeSectors() -> AsyncStream<Bool> { base.offersTimeSectors() }
    func search(_ text: String) -> AsyncStream<[TaskItem]> { base.search(text) }
    func status() -> AsyncStream<RepositoryStatus> { base.status() }
    func weekStart() -> AsyncStream<WeekStart> { base.weekStart() }
    func completedToday() -> AsyncStream<[TaskItem]> { base.completedToday() }
    func completed(_ scope: CompletedScope, limit: Int) -> AsyncStream<CompletedPage> {
        base.completed(scope, limit: limit)
    }
    func commandSyncState(_ id: CommandID) -> AsyncStream<CommandSyncState> { base.commandSyncState(id) }
    func commandSyncStateSnapshot(_ id: CommandID) async throws -> CommandSyncState {
        await base.commandSyncStateSnapshot(id)
    }
}

/// "Show tasks assigned to others" while the account's choice is read and written at the same
/// time. Every step waits for the one before, so each order is the same in every run.
@Suite("Show tasks assigned to others: choices, writes and late values", .timeLimit(.minutes(2)))
@MainActor
struct TeamSwitchTests {
    private let account = SteppedSwitch()

    /// A window that follows the account's switch and has read `stored`.
    private func window(stored: Bool) async throws -> (TeamModel, Task<Void, Never>) {
        let model = TeamModel(repository: SteppedSwitchRepository(account))
        let run = Task { await model.run() }
        try await account.deliver(stored)
        #expect(model.showsOthersTasks == stored)
        return (model, run)
    }

    @Test("A value read before the latest choice was written does not turn the switch back", arguments: [false, true])
    func lateValue(arrivesAfterTheWrite: Bool) async throws {
        let (model, run) = try await window(stored: true)
        defer { run.cancel() }

        account.subscriptions[0].hasValueOnItsWay = true
        let write = model.setShowsOthersTasks(false)
        #expect(!model.showsOthersTasks, "Off at once")
        try #require(await eventually { account.writes == [false] })
        if arrivesAfterTheWrite {
            account.endWrite()
            await write.value
        }
        try await account.deliver(true)
        #expect(!model.showsOthersTasks, "The late value is older than the choice")
        if !arrivesAfterTheWrite {
            account.endWrite()
            await write.value
        }

        // What another window or device changes after that still shows.
        try #require(await account.isAsked(onSubscription: 2))
        try await account.deliver(false)
        #expect(!model.showsOthersTasks)
        try await account.deliver(true)
        #expect(model.showsOthersTasks)
    }

    @Test("Two quick choices are written one after the other, and the first does not come back")
    func quickChoices() async throws {
        let (model, run) = try await window(stored: false)
        defer { run.cancel() }

        let first = model.setShowsOthersTasks(true)
        let second = model.setShowsOthersTasks(false)
        #expect(!model.showsOthersTasks)
        try #require(await eventually { !account.writes.isEmpty })
        #expect(account.writes == [true], "The second write waits for the first")

        account.endWrite()
        await first.value
        try await account.deliver(true)
        #expect(!model.showsOthersTasks, "Stored, but no longer the latest choice")

        try #require(await eventually { account.writes.count == 2 })
        #expect(account.writes == [true, false])
        account.endWrite()
        await second.value
        #expect(!model.showsOthersTasks)
    }

    @Test(
        "When a write fails, the switch goes back to what is stored, not to a choice that failed too",
        arguments: [([true, true], false), ([false, true], true), ([true, false], false)])
    func failedWrites(fails: [Bool], ends: Bool) async throws {
        let (model, run) = try await window(stored: false)
        defer { run.cancel() }

        let writes = [true, false].map { model.setShowsOthersTasks($0) }
        for (index, write) in writes.enumerated() {
            try #require(await eventually { account.writes.count > index })
            account.endWrite(failing: fails[index])
            await write.value
        }
        #expect(model.showsOthersTasks == ends)
    }

    @Test("After a write the choice is read anew, because the old subscription may not report a change since")
    func changeTheOldSubscriptionMisses() async throws {
        let (model, run) = try await window(stored: false)
        defer { run.cancel() }

        let write = model.setShowsOthersTasks(true)
        try #require(await eventually { account.writes == [true] })
        account.endWrite()
        await write.value
        // Another device turned it off before the first subscription read "on". It sent "off"
        // last, so it has nothing to report.
        try #require(await account.isAsked(onSubscription: 2))
        try await account.deliver(false)
        #expect(!model.showsOthersTasks)
    }

    @Test("A stream that ends is not asked again", arguments: [false, true])
    func endedStream(afterAWrite: Bool) async throws {
        let (model, run) = try await window(stored: true)
        defer { run.cancel() }
        if afterAWrite {
            let write = model.setShowsOthersTasks(false)
            try #require(await eventually { account.writes == [false] })
            account.endWrite()
            await write.value
        }
        let subscriptions = afterAWrite ? 2 : 1
        try #require(await account.isAsked(onSubscription: subscriptions))

        // Nothing else is open, so the run returns when the switch is no longer followed.
        account.subscriptions.last?.send(nil)
        await run.value
        #expect(account.subscriptions.count == subscriptions)
    }

    @Test("A window that closes during a write lets go of its model and does not read again")
    func closedDuringAWrite() async throws {
        var model: TeamModel? = TeamModel(repository: SteppedSwitchRepository(account))
        weak let released = model
        let run = Task { [model] in await model?.run() }
        try await account.deliver(false)
        let write = model?.setShowsOthersTasks(true)
        try #require(await eventually { account.writes == [true] })

        run.cancel()
        await run.value
        model = nil
        account.endWrite()
        await write?.value
        #expect(await eventually { released == nil })
        #expect(account.subscriptions.count == 1)
    }
}
