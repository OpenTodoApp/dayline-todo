import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoWatchBridge
import Synchronization
@testable import OpenTodoWatch

// Helpers for the Watch app's logic tests (issue #42). The Watch's queue, rows, due
// lines and formatting live in OpenTodoWatchBridge and are tested on Linux
// (Packages/OpenTodoKit/Tests/OpenTodoWatchBridgeTests); these tests cover what only the
// Watch app has: its launch options, the fixture feed, the pretend iPhone and the Today
// model that ties a store to a link.

/// The fixtures' reference time: Wednesday 11 March 2026, 11:00 in Berlin.
let referenceNow = Fixtures.referenceDate
let referenceCalendar = Fixtures.referenceCalendar
let fixtureLanguage = FixtureLanguage.english

/// The Today snapshot the iPhone would send for the fixture account at `date`: Today
/// buckets → ``TodaySnapshot``, as App/iOS/WatchLink builds it.
func fixtureSnapshot(at date: Date = referenceNow) -> TodaySnapshot {
    let data = Fixtures.sample(fixtureLanguage, now: date, calendar: referenceCalendar)
    let buckets = TodayBucketing.buckets(for: data.tasks, now: date, calendar: referenceCalendar)
    return TodaySnapshot(generatedAt: date, buckets: buckets, accountKey: "fixtures")
}

/// A task that is in Today in the fixtures (all day, due today).
let plumberID = Fixtures.SampleTask.callPlumber.id(fixtureLanguage)

/// A clock tests can move. The store and its outbox read it.
final class TestClock: Sendable {
    private let value = Mutex(referenceNow)

    var now: Date { value.withLock { $0 } }

    func advance(by seconds: TimeInterval) {
        value.withLock { $0 = $0.addingTimeInterval(seconds) }
    }

    var closure: @Sendable () -> Date { { self.now } }
}

/// A link that only records what the model hands it, and lets a test play the iPhone.
@MainActor
final class RecordingLink: WatchPhoneLink {
    var isPhoneReachable: Bool
    var inboundHandler: (@MainActor (WatchInbound) -> Void)?
    var reachabilityHandler: (@MainActor (Bool) -> Void)?
    private(set) var deliveries: [WatchDelivery] = []
    private(set) var snapshotRequests: [WatchSnapshotRequest] = []
    var noticeHandler: (@MainActor (ProtectedWatchNotice) -> Void)?
    /// The iPhone's answers about an encrypted account; `nil` for no answer.
    var answer: @MainActor (ProtectedWatchRequest) async -> ProtectedWatchReply? = { _ in nil }
    private(set) var asked: [ProtectedWatchRequest] = []
    /// How often the model took back what the system still held.
    private(set) var cancelCount = 0

    init(isPhoneReachable: Bool = true) {
        self.isPhoneReachable = isPhoneReachable
    }

    func send(_ delivery: WatchDelivery) {
        deliveries.append(delivery)
    }

    func requestSnapshot(_ request: WatchSnapshotRequest) {
        snapshotRequests.append(request)
    }

    func ask(_ request: ProtectedWatchRequest) async -> ProtectedWatchReply? {
        asked.append(request)
        return await answer(request)
    }

    func cancelQueuedCommands() {
        cancelCount += 1
    }

    /// The command IDs of each delivery, in order.
    var sentIDs: [[CommandID]] { deliveries.map { $0.commands.map(\.id) } }

    /// A message from the iPhone.
    func receive(_ inbound: WatchInbound) {
        inboundHandler?(inbound)
    }

    /// The iPhone comes into range or leaves it.
    func setPhoneReachable(_ reachable: Bool) {
        isPhoneReachable = reachable
        reachabilityHandler?(reachable)
    }
}

/// Waits (at most two seconds) until `condition` holds; the pretend iPhone answers from
/// tasks of its own.
@MainActor
func waitUntil(_ condition: () -> Bool) async {
    for _ in 0..<200 where !condition() {
        try? await Task.sleep(for: .milliseconds(10))
    }
}
