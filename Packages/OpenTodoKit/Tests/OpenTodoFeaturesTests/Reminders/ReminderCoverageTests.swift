import Foundation
import OpenTodoCredentials
import OpenTodoModel
import Synchronization
import Testing
@testable import OpenTodoFeatures

private let alpha = AccountID(rawValue: "account-alpha")
private let beta = AccountID(rawValue: "account-beta")
private let now = milliseconds(reminderNow)
private let end = now + 7 * 86_400_000

private func milliseconds(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1_000).rounded()) }

/// An account's copy with one open task "t": its reminders at `minutes` from now, and its cursor.
private final class CoveredCopy: ReminderSource {
    struct State {
        var minutes: [Int]
        var cursor: Int64 = 1
        /// Known to the server, but left out of the schedule here.
        var unscheduled: [Int] = []
        var isReadable = true
        var revision: UInt64 = 1
        var basisReads = 0
        var duringBasis: (@Sendable @MainActor () -> Void)?
    }
    private struct Closed: Error {}

    let state: Mutex<State>
    private let changes = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))

    init(_ minutes: [Int], cursor: Int64 = 1, unscheduled: [Int] = []) {
        state = Mutex(State(minutes: minutes, cursor: cursor, unscheduled: unscheduled))
    }

    var reminderRevision: UInt64 { state.withLock { $0.revision } }
    func reminderChanges() -> AsyncStream<Void> { changes.stream }

    func reminderSnapshot() async throws -> ReminderSnapshot {
        let state = state.withLock { $0 }
        guard state.isReadable else { throw Closed() }
        return ReminderSnapshot(
            tasks: [reminderTask("t")],
            reminders: state.minutes.map {
                timeReminder("r\($0)", task: "t", fireAt: reminderNow.adding(minutes: Double($0)))
            })
    }

    func reminderCoverageBasis() async throws -> ReminderCoverageBasis? {
        let (state, hook) = state.withLock { state in
            state.basisReads += 1
            defer { state.duringBasis = nil }
            return (state, state.duringBasis)
        }
        await hook?()
        guard state.isReadable else { throw Closed() }
        return ReminderCoverageBasis(
            cursor: state.cursor,
            entries: (state.minutes + state.unscheduled).map {
                ReminderCoverageBasis.Entry(
                    ReminderCoverageBasis.Firing(ReminderID("r\($0)"), at: now + Int64($0) * 60_000))
            })
    }

    func update(_ change: (inout State) -> Void) {
        state.withLock {
            change(&$0)
            $0.revision += 1
        }
        changes.continuation.yield()
    }
}

/// What the notifications that are really pending are reported to cover.
@MainActor
@Suite("Reminder coverage reports")
struct ReminderCoverageTests {
    @MainActor
    private final class Reports {
        var all: [ReminderCoverage] = []
        /// How many notifications were pending when each came.
        var pending: [Int] = []
        func of(_ account: AccountID) -> [ReminderCoverage] { all.filter { $0.account == account } }
    }

    private let center = FakeNotificationCenter()
    private let settings: ReminderSettingsModel
    private let coordinator: ReminderCoordinator
    private let reports = Reports()

    init() {
        settings = ReminderSettingsModel(
            store: InMemoryReminderPreferencesStore(ReminderPreferences(isEnabled: true)), center: center)
        coordinator = ReminderCoordinator(
            scheduler: ReminderScheduler(center: center, now: { reminderNow }, limit: 4), settings: settings)
    }

    private func watch(_ accounts: Set<AccountID>) {
        let (reports, center) = (reports, center)
        coordinator.reportCoverage(of: accounts) { report in
            reports.all.append(report)
            reports.pending.append(center.pendingRequests.count)
        }
    }

    private func open(_ copy: CoveredCopy?, as account: AccountID? = alpha) async {
        coordinator.follow(copy, account: account)
        await settle()
    }

    private func settle() async {
        await coordinator.rescheduleNow()
        await coordinator.waitUntilIdle()
    }

    private func scheduled(_ cursor: Int64, until: Int64, _ account: AccountID = alpha) -> ReminderCoverage {
        ReminderCoverage(account: account, state: .scheduled, cursor: cursor, untilMilliseconds: until)
    }

    private func nothing(_ state: ReminderCoverage.State, _ account: AccountID = alpha) -> ReminderCoverage {
        ReminderCoverage(account: account, state: state)
    }

    private func before(_ minutes: Int64) -> Int64 { now + minutes * 60_000 - 1 }

    // MARK: - Off

    @Test("Off by default and after opting out: nothing is read, nothing is called")
    func off() async {
        let copy = CoveredCopy([10])
        await open(copy)
        #expect(copy.state.withLock { $0.basisReads } == 0)
        let calls = center.calls
        #expect(calls.filter { $0 == "pending" }.count == 1, "Only the plan's own look at the queue")

        watch([alpha])
        await coordinator.waitUntilIdle()
        #expect(reports.all == [scheduled(1, until: end)], "Opting in reports without a change")

        coordinator.reportCoverage(of: [], to: nil)
        let reads = copy.state.withLock { $0.basisReads }
        copy.update { $0.minutes = [20] }
        await settle()
        #expect(copy.state.withLock { $0.basisReads } == reads)
        #expect(reports.all.count == 1)
    }

    @Test("Asked before any account is followed: the first report comes with the first plan")
    func beforeFollow() async {
        watch([alpha])
        await coordinator.waitUntilIdle()
        #expect(reports.all.isEmpty)
        await open(CoveredCopy([10]))
        #expect(reports.all.last == scheduled(1, until: end))
    }

    // MARK: - Partial

    @Test("Over the limit: covered up to the first reminder without a slot")
    func limit() async {
        watch([alpha])
        await open(CoveredCopy([10, 20, 30, 40, 50, 60]))
        #expect(reports.all.last == scheduled(1, until: before(50)))
    }

    @Test("The system refused one: covered up to it, and again beyond once it took it")
    func refused() async {
        center.state.withLock { $0.refused = ["r20"] }
        watch([alpha])
        await open(CoveredCopy([10, 20, 30]))
        #expect(center.pendingRequests.map(\.reminderID) == ["r10", "r30"])
        #expect(reports.all.last == scheduled(1, until: before(20)))

        center.state.withLock { $0.refused = [] }
        await coordinator.rescheduleNow(reconcileSince: .now)
        #expect(reports.all.last == scheduled(1, until: end))
    }

    @Test("What the schedule leaves out but the server fires is not covered")
    func unscheduled() async {
        watch([alpha])
        await open(CoveredCopy([10, 40], unscheduled: [30]))
        #expect(reports.all.last == scheduled(1, until: before(30)))
    }

    // MARK: - Changes

    @Test("Each plan reports its own cursor, also a lower one after a server restore; an equal report is left out")
    func cursors() async {
        let copy = CoveredCopy([10], cursor: 800)
        await open(copy)
        watch([alpha])
        await settle()
        await settle()
        #expect(reports.all == [scheduled(800, until: end)])
        // No task or reminder changed, so nothing plans by itself. The app asks after a sync run.
        copy.state.withLock { $0.cursor = 810 }
        await coordinator.reschedule().value
        copy.state.withLock { $0.cursor = 3 }
        await coordinator.reschedule().value
        #expect(reports.all.map(\.cursor) == [800, 810, 3])
    }

    @Test("Data that changes while a report is made: the last report has it")
    func changedMeanwhile() async {
        let copy = CoveredCopy([10])
        await open(copy)
        copy.state.withLock { state in
            state.duringBasis = {
                copy.update {
                    $0.minutes = [10, 20]
                    $0.cursor = 2
                }
            }
        }
        watch([alpha])
        await coordinator.waitUntilIdle()
        #expect(center.pendingRequests.count == 2)
        #expect(reports.all.last == scheduled(2, until: end))
    }

    @Test("An account closed while its report is made: its last report covers nothing")
    func closedMeanwhile() async {
        let copy = CoveredCopy([10])
        await open(copy)
        let coordinator = coordinator
        copy.state.withLock { state in
            state.duringBasis = { coordinator.follow(nil) }
        }
        watch([alpha])
        await settle()
        #expect(reports.all == [nothing(.unavailable)])
        #expect(reports.pending == [1], "Said before its notifications went")
        #expect(center.pendingRequests.isEmpty)
    }

    // MARK: - Nothing covered

    @Test("Data that cannot be read covers nothing, whatever is pending")
    func unreadable() async {
        let copy = CoveredCopy([10])
        watch([alpha])
        await open(copy)
        copy.update { $0.isReadable = false }
        await settle()
        #expect(center.pendingRequests.count == 1)
        #expect(reports.all.last == nothing(.unavailable))
    }

    @Test("Reminders turned off: said before they are removed. Without permission: nothing is covered")
    func offAndDenied() async {
        watch([alpha])
        await open(CoveredCopy([10]))
        await settings.setRemindersEnabled(false)
        await coordinator.waitUntilIdle()
        #expect(reports.all.last == nothing(.remindersOff))
        #expect(reports.pending.last == 1)

        await settings.setRemindersEnabled(true)
        await settle()
        #expect(reports.all.last == scheduled(1, until: end))
        center.setAuthorization(.denied)
        await coordinator.rescheduleNow(reconcileSince: .now)
        #expect(reports.all.last == nothing(.notPermitted))
    }

    // MARK: - Several accounts

    @Test("Accounts with equal reminder IDs: each is measured with its own notifications and cursor")
    func accounts() async {
        // Beta's copy cannot give its reminders now. Alpha's of the same name do not stand in.
        let other = CoveredCopy([10, 20], cursor: 70)
        other.state.withLock { $0.isReadable = false }
        coordinator.connect(
            ConnectedReminderAccounts(
                known: { ConnectedReminderAccounts.Known(accounts: [alpha, beta]) }, sources: { [beta: other] }))
        watch([alpha, beta])
        await open(CoveredCopy([10, 20], cursor: 5))
        #expect(reports.of(alpha).last == scheduled(5, until: end))
        #expect(reports.of(beta).last == nothing(.unavailable, beta))

        other.update { $0.isReadable = true }
        await settle()
        #expect(center.pendingRequests.count == 4)
        #expect(reports.of(alpha).last == scheduled(5, until: end))
        #expect(reports.of(beta).last == scheduled(70, until: end, beta))

        // One of them takes the last slots from the other.
        other.update { $0.minutes = [1, 2, 3] }
        await settle()
        #expect(center.pendingRequests.map(\.accountID) == [beta, beta, beta, alpha])
        #expect(reports.of(alpha).last == scheduled(5, until: before(20)))
        #expect(reports.of(beta).last == scheduled(70, until: end, beta))
    }
}
