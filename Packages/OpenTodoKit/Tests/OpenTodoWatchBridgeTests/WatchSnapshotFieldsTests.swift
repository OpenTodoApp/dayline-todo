import Foundation
import OpenTodoModel
import Synchronization
import Testing
@testable import OpenTodoWatchBridge

// Issue #113: the snapshot carries each task's priority, whether it is in This Evening,
// and the account's day start. All three are optional on the wire and keep
// `WatchSchema.version` at 1, so every test here covers both directions: an older Watch
// app with a newer iPhone app, and a newer Watch app with an older iPhone app.

/// The `TodaySnapshot` body exactly as schema version 1 defined it before issue #113 (the
/// shape an older Watch or iPhone app decodes and encodes). Synthesized `Codable`, as in
/// those builds.
private struct LegacySnapshot: Codable, Equatable {
    struct Item: Codable, Equatable {
        var id: TaskID
        var title: String
        var due: Due?
        var deadline: CalendarDay?
        var isOverdue: Bool
        var isCompleted: Bool
        var completedAt: Date?
    }

    var generatedAt: Date
    var items: [Item]
    var totalCount: Int
    var appliedCommandIDs: [CommandID]?
}

/// Invented tasks around ``Times``: a P1 task today, an evening task, an overdue P2 task.
private enum Planned {
    static let urgent = TaskItem(
        id: "task-urgent", title: "Task urgent", due: .allDay(Times.today), priority: 1, createdAt: Times.at(-86_400))
    static let evening = TaskItem(
        id: "task-evening", title: "Task evening", due: .allDay(Times.today), evening: true,
        createdAt: Times.at(-86_400))
    static let late = TaskItem(
        id: "task-late", title: "Task late", due: .allDay(Times.today.adding(days: -1)), priority: 2, evening: true,
        createdAt: Times.at(-86_400))

    static var buckets: TodayBuckets {
        TodayBucketing.buckets(for: [urgent, evening, late], now: Times.now, calendar: Times.calendar)
    }

    /// What a new iPhone sends: day start 04:30.
    static func snapshot(dayStart: Int? = 270, completed: [TodaySnapshot.Item] = []) -> TodaySnapshot {
        TodaySnapshot(generatedAt: Times.now, buckets: buckets, completed: completed, dayStartMinutes: dayStart)
    }
}

/// The next day (12 March, Berlin) at `hour`:`minute`.
private func nextDay(_ hour: Int, _ minute: Int = 0) -> Date {
    // Times.now is 11 March, 11:00; midnight is 13 h later.
    Times.at(TimeInterval(13 * 3_600 + hour * 3_600 + minute * 60))
}

private func jsonObject(_ data: Data) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

@Suite("Watch snapshot: priority, This Evening and the day start (issue #113)")
struct WatchSnapshotFieldsTests {
    // MARK: The iPhone fills the fields

    @Test("Items carry the task's priority and whether it is in This Evening")
    func itemsCarryTheFields() throws {
        let snapshot = Planned.snapshot()
        #expect(snapshot.items.map(\.id) == [Planned.late.id, Planned.urgent.id, Planned.evening.id])
        #expect(snapshot.items.map(\.priority) == [2, 1, 4])
        // The overdue evening task keeps its mark; `isOverdue` lists it in Overdue all the same.
        #expect(snapshot.items.map(\.isEvening) == [true, false, true])
        #expect(snapshot.items.map(\.isOverdue) == [true, false, false])
        #expect(snapshot.dayStartMinutes == 270)
    }

    @Test("On the wire: three optional keys, and nothing new when a value is missing")
    func wireShape() throws {
        let body = try jsonObject(WatchMessageCoder.encode(Planned.snapshot()))
        #expect(body["dayStartMinutes"] as? Int == 270)
        let items = try #require(body["items"] as? [[String: Any]])
        #expect(items.map { $0["priority"] as? Int } == [2, 1, 4])
        #expect(items.map { $0["isEvening"] as? Bool } == [true, false, true])

        // An item or snapshot without the values encodes exactly the keys of before.
        let bare = TodaySnapshot(
            generatedAt: Times.now, items: [TodaySnapshot.Item(id: "t", title: "T", due: nil, isOverdue: false)])
        let bareBody = try jsonObject(WatchMessageCoder.encode(bare))
        #expect(Set(bareBody.keys) == ["generatedAt", "items", "totalCount", "appliedCommandIDs"])
        let bareItem = try #require((bareBody["items"] as? [[String: Any]])?.first)
        #expect(Set(bareItem.keys) == ["id", "title", "isOverdue", "isCompleted"])
    }

    @Test("Planning fields round-trip in the current snapshot envelope")
    func schemaVersion() throws {
        let envelope = try WatchEnvelope.snapshot(Planned.snapshot())
        #expect(envelope.schemaVersion == WatchSchema.version)
        #expect(envelope.decode() == .snapshot(Planned.snapshot()))
    }

    // MARK: Older Watch, newer iPhone

    @Test("An older Watch reads a new iPhone's snapshot and ignores the new keys")
    func olderWatchReadsNewSnapshot() throws {
        var done = TodaySnapshot.Item(Planned.evening, isOverdue: false, isEvening: true)
        done.id = "task-done"
        done.isCompleted = true
        done.completedAt = Times.now
        let snapshot = Planned.snapshot(completed: [done])
        let envelope = try WatchEnvelope.snapshot(snapshot)
        // Through the property-list dictionary, as WatchConnectivity carries it.
        let received = try #require(WatchEnvelope(dictionary: envelope.dictionary))
        let legacy = try WatchMessageCoder.decode(LegacySnapshot.self, from: received.body)
        #expect(legacy.generatedAt == snapshot.generatedAt)
        #expect(legacy.totalCount == snapshot.totalCount)
        #expect(legacy.items.map(\.id) == snapshot.items.map(\.id))
        #expect(legacy.items.map(\.isOverdue) == snapshot.items.map(\.isOverdue))
        #expect(legacy.items.map(\.isCompleted) == [false, false, false, true])
        #expect(legacy.items.map(\.due) == snapshot.items.map(\.due))
        #expect(legacy.items.last?.completedAt == Times.now)
    }

    // MARK: Newer Watch, older iPhone

    @Test("A new Watch reads an older iPhone's snapshot: priority 4, no evening, midnight")
    func newWatchReadsOldSnapshot() throws {
        let old = LegacySnapshot(
            generatedAt: Times.now,
            items: [
                .init(id: "task-a", title: "Task a", due: .allDay(Times.today), isOverdue: false, isCompleted: false),
                .init(id: "task-b", title: "Task b", due: .allDay(Times.today), isOverdue: false, isCompleted: false),
            ],
            totalCount: 2, appliedCommandIDs: nil)
        let envelope = WatchEnvelope(kind: .snapshot, body: try WatchMessageCoder.encode(old))
        guard case let .snapshot(snapshot) = envelope.decode() else {
            Issue.record("expected a snapshot, got \(envelope.decode())")
            return
        }
        #expect(snapshot.dayStartMinutes == nil)
        #expect(snapshot.items.allSatisfy { $0.priority == nil && $0.isEvening == nil })
        #expect(snapshot.items.allSatisfy { $0.priorityLevel == TaskItem.defaultPriority && !$0.isInEvening })

        let content = WatchTodayContent(
            snapshot: snapshot.rebucketed(now: Times.now, calendar: Times.calendar), queue: .init(), now: Times.now,
            calendar: Times.calendar)
        #expect(content.today.map(\.id) == ["task-a", "task-b"])
        #expect(content.evening.isEmpty)
        #expect(content.allRows.allSatisfy { $0.priority == TaskItem.defaultPriority })
        // Without a day start the day turns at midnight.
        let afterMidnight = snapshot.rebucketed(now: nextDay(0, 1), calendar: Times.calendar)
        #expect(afterMidnight.items.allSatisfy { $0.isOverdue })
        #expect(snapshot.start(of: Times.today.adding(days: 1), in: Times.calendar) == nextDay(0))
    }

    @Test("The Watch's day turns at the day start on the wall clock, also on a daylight-saving night")
    func dayStartDaylightSaving() {
        // Berlin, 29 March 2026: clocks go forward at 02:00, so 04:30 is 02:30 UTC.
        let snapshot = TodaySnapshot(
            generatedAt: Times.now,
            items: [.init(Tasks.task("t", due: .allDay(CalendarDay(year: 2026, month: 3, day: 28))), isOverdue: false)],
            dayStartMinutes: 270)
        let start = Date(timeIntervalSince1970: 1_774_751_400)
        let day29 = CalendarDay(year: 2026, month: 3, day: 29)
        #expect(snapshot.start(of: day29, in: Times.calendar) == start)
        #expect(snapshot.accountDay(start.addingTimeInterval(-60), in: Times.calendar) == day29.adding(days: -1))
        #expect(snapshot.accountDay(start, in: Times.calendar) == day29)
        // At 05:00 summer time the 28th's task is overdue on the Watch, as in the iPhone's Today.
        let fiveAM = start.addingTimeInterval(30 * 60)
        #expect(snapshot.rebucketed(now: fiveAM, calendar: Times.calendar).items.allSatisfy { $0.isOverdue })
        #expect(!snapshot.rebucketed(now: start.addingTimeInterval(-60), calendar: Times.calendar).items[0].isOverdue)
    }

    @Test("A day start outside 00:00…06:00 reads as midnight", arguments: [-1, 361, 1_440])
    func dayStartOutOfRange(minutes: Int) throws {
        let json = #"{"generatedAt":0,"totalCount":0,"items":[],"dayStartMinutes":\#(minutes)}"#
        let snapshot = try WatchMessageCoder.decode(TodaySnapshot.self, from: Data(json.utf8))
        #expect(snapshot.dayStartMinutes == nil)
        #expect(TodaySnapshot(generatedAt: Times.now, items: [], dayStartMinutes: minutes).dayStartMinutes == nil)
        #expect(TodaySnapshot(generatedAt: Times.now, items: [], dayStartMinutes: 360).dayStartMinutes == 360)
    }

    @Test("Priorities outside 1…4 are shown as the nearest level")
    func priorityLevels() {
        func level(_ priority: Int?) -> Int {
            TodaySnapshot.Item(id: "t", title: "T", due: nil, isOverdue: false, priority: priority).priorityLevel
        }
        #expect([nil, 0, 1, 2, 3, 4, 9].map(level) == [4, 1, 1, 2, 3, 4, 4])
    }
}

@Suite("Watch snapshot: This Evening on the Watch")
struct WatchEveningTests {
    @Test("This Evening follows Today; an evening task that became overdue moves to Overdue")
    func eveningGroup() {
        let snapshot = Planned.snapshot(dayStart: nil)
        let content = WatchTodayContent(
            snapshot: snapshot.rebucketed(now: Times.now, calendar: Times.calendar), queue: .init(), now: Times.now,
            calendar: Times.calendar)
        #expect(content.overdue.map(\.id) == [Planned.late.id])
        #expect(content.today.map(\.id) == [Planned.urgent.id])
        #expect(content.evening.map(\.id) == [Planned.evening.id])
        #expect(content.allRows.map(\.id) == [Planned.late.id, Planned.urgent.id, Planned.evening.id])
        #expect(content.row(for: Planned.urgent.id)?.priority == 1)
        #expect(!content.isTodayEmpty)

        // Re-bucketing keeps the fields; the next day the evening task is overdue.
        let nextMorning = snapshot.rebucketed(now: nextDay(7), calendar: Times.calendar)
        #expect(nextMorning.items.map(\.isEvening) == snapshot.items.map(\.isEvening))
        #expect(nextMorning.items.map(\.priority) == snapshot.items.map(\.priority))
        let later = WatchTodayContent(snapshot: nextMorning, queue: .init(), now: nextDay(7), calendar: Times.calendar)
        #expect(later.evening.isEmpty)
        #expect(later.overdue.map(\.id) == [Planned.late.id, Planned.urgent.id, Planned.evening.id])
    }

    /// Overdue only by its deadline (10 March): planned for the evening of 13 March.
    private static let passedDeadline = TaskItem(
        id: "task-passed", title: "Task passed", due: .allDay(Times.today.adding(days: 2)),
        deadline: Times.today.adding(days: -1), evening: true, createdAt: Times.at(-86_400))

    @Test(
        "An evening task overdue only by its deadline is in This Evening on its due day",
        arguments: [nil, 270] as [Int?])
    func eveningAfterPassedDeadline(dayStart: Int?) throws {
        let timed = TaskItem(
            id: "task-timed", title: "Task timed", due: .floating(Times.today.adding(days: 2), hour: 15),
            createdAt: Times.at(-86_400))
        let ahead = TodayAhead(tasks: [Self.passedDeadline, timed], through: Times.today.adding(days: 6))
        let sent = TodaySnapshot(at: Times.now, ahead: ahead, calendar: Times.calendar, dayStartMinutes: dayStart)
        let snapshot = try WatchMessageCoder.decode(TodaySnapshot.self, from: WatchMessageCoder.encode(sent))
        func content(at moment: Date) -> WatchTodayContent {
            WatchTodayContent(
                snapshot: snapshot.rebucketed(now: moment, calendar: Times.calendar), queue: .init(), now: moment,
                calendar: Times.calendar)
        }
        // Until the day of its due date begins, it is overdue and nowhere else.
        let turn = nextDay(24, dayStart ?? 0)
        for moment in [Times.now, nextDay(7), turn.addingTimeInterval(-60)] {
            #expect(content(at: moment).allRows.map(\.id) == ["task-passed"])
            #expect(content(at: moment).overdue.map(\.id) == ["task-passed"])
        }
        // On that day the iPhone lists it in This Evening, after the day's tasks.
        let dueDay = content(at: turn)
        #expect(dueDay.overdue.isEmpty)
        #expect(dueDay.today.map(\.id) == ["task-timed"])
        #expect(dueDay.evening.map(\.id) == ["task-passed"])
        let complication = WatchComplicationSnapshot(
            snapshot: snapshot, queue: .init(), now: Times.now, calendar: Times.calendar)
        guard case let .day(day) = complication.display(at: turn, calendar: Times.calendar) else {
            Issue.record("The complication has nothing for the due day")
            return
        }
        #expect(day.next.map(\.id) == ["task-timed", "task-passed"])
        // The day after, its due date has passed as well.
        #expect(content(at: turn.addingTimeInterval(86_400)).evening.isEmpty)
    }

    @Test("An evening task overdue in one time zone is in This Evening where it is still its day")
    func eveningAfterTravellingWest() {
        // 12 March, 00:30 in Berlin; 11 March, 19:30 in New York.
        let snapshot = TodaySnapshot(
            generatedAt: nextDay(0, 30),
            buckets: TodayBucketing.buckets(for: [Planned.evening], now: nextDay(0, 30), calendar: Times.calendar))
        #expect(snapshot.items.map(\.isOverdue) == [true])
        var newYork = Times.calendar
        newYork.timeZone = TimeZone(identifier: "America/New_York")!
        let content = WatchTodayContent(
            snapshot: snapshot.rebucketed(now: nextDay(0, 31), calendar: newYork), queue: .init(), now: nextDay(0, 31),
            calendar: newYork)
        #expect(content.overdue.isEmpty && content.today.isEmpty)
        #expect(content.evening.map(\.id) == [Planned.evening.id])
    }

    @Test("A completed evening task stays in This Evening; only evening tasks fill the group")
    func completedEvening() {
        let evening = WatchTodayContent(
            snapshot: TodaySnapshot(
                generatedAt: Times.now,
                items: [
                    TodaySnapshot.Item(
                        id: "done", title: "Done", due: .allDay(Times.today), isOverdue: false, isCompleted: true,
                        completedAt: Times.now, isEvening: true)
                ]),
            queue: .init(), now: Times.now, calendar: Times.calendar)
        #expect(evening.evening.map(\.id) == ["done"])
        #expect(evening.today.isEmpty)
        #expect(!evening.isTodayEmpty)
    }
}

@Suite("Watch snapshot: the account's day start")
@MainActor
struct WatchDayStartTests {
    @Test("With 04:30 the Watch's day turns at 04:30, not at midnight")
    func rebucketsAtDayStart() {
        let done = TodaySnapshot.Item(
            id: "task-done", title: "Task done", due: .allDay(Times.today), isOverdue: false, isCompleted: true,
            completedAt: Times.at(11 * 3_600))  // 11 March, 22:00
        let snapshot = Planned.snapshot(completed: [done])
        // 02:00 on 12 March still belongs to 11 March.
        let night = snapshot.rebucketed(now: nextDay(2), calendar: Times.calendar)
        #expect(night == snapshot)
        let content = WatchTodayContent(snapshot: night, queue: .init(), now: nextDay(2), calendar: Times.calendar)
        #expect(content.today.map(\.id) == [Planned.urgent.id, "task-done"])
        #expect(content.row(for: Planned.late.id)?.due == .overdue(days: 1))
        // At 04:30 the day turns: today's tasks are overdue, yesterday's completion leaves.
        let morning = snapshot.rebucketed(now: nextDay(4, 30), calendar: Times.calendar)
        #expect(morning.items.map(\.id) == [Planned.late.id, Planned.urgent.id, Planned.evening.id])
        #expect(morning.items.allSatisfy { $0.isOverdue })
        let later = WatchTodayContent(snapshot: morning, queue: .init(), now: nextDay(4, 30), calendar: Times.calendar)
        #expect(later.row(for: Planned.late.id)?.due == .overdue(days: 2))

        // The same snapshot from an older iPhone (no day start) turns at midnight.
        var old = snapshot
        old.dayStartMinutes = nil
        #expect(old.rebucketed(now: nextDay(2), calendar: Times.calendar).items.count == 3)
        #expect(old.rebucketed(now: nextDay(2), calendar: Times.calendar).items.allSatisfy { $0.isOverdue })
    }

    @Test("A completion before the day start counts for the previous day")
    func completionBeforeDayStart() {
        let done = TodaySnapshot.Item(
            id: "task-done", title: "Task done", due: .allDay(Times.today), isOverdue: false, isCompleted: true,
            completedAt: nextDay(1))  // 12 March, 01:00: still 11 March for the account
        let snapshot = TodaySnapshot(generatedAt: nextDay(1), items: [done], dayStartMinutes: 270)
        #expect(snapshot.rebucketed(now: nextDay(3), calendar: Times.calendar).items.map(\.id) == ["task-done"])
        #expect(snapshot.rebucketed(now: nextDay(5), calendar: Times.calendar).items.isEmpty)
    }

    @Test("The Watch store wakes and turns the day at the day start the iPhone sent")
    func storeDay() {
        let clock = TestClock()
        let store = WatchTodayStore.inMemory(calendar: Times.calendar, now: clock.closure)
        #expect(store.nextDayStart == nextDay(0))
        store.receive(.snapshot(Planned.snapshot()))
        #expect(store.day == Times.today)
        #expect(store.nextDayStart == nextDay(4, 30))
        clock.advance(by: 15 * 3_600)  // 12 March, 02:00
        #expect(!store.refreshDay())
        #expect(store.content().today.map(\.id) == [Planned.urgent.id])
        #expect(store.content().evening.map(\.id) == [Planned.evening.id])
        #expect(store.nextWake(maximumWait: 86_400, isPhoneReachable: true) == 2.5 * 3_600)
        clock.advance(by: 2.5 * 3_600)  // 04:30
        #expect(store.refreshDay())
        #expect(store.day == Times.today.adding(days: 1))
        #expect(store.content().today.isEmpty)
        #expect(store.content().evening.isEmpty)
        #expect(store.nextDayStart == nextDay(24 + 4, 30))
    }

    @Test("A snapshot with another day start moves the Watch's day at once")
    func dayStartChanges() {
        let clock = TestClock()
        clock.advance(by: 15 * 3_600)  // 12 March, 02:00
        let store = WatchTodayStore.inMemory(calendar: Times.calendar, now: clock.closure)
        store.receive(.snapshot(TodaySnapshot(generatedAt: clock.now, items: [], dayStartMinutes: nil)))
        #expect(store.day == Times.today.adding(days: 1))
        store.receive(.snapshot(TodaySnapshot(generatedAt: clock.now, items: [], dayStartMinutes: 180)))
        #expect(store.day == Times.today)
        #expect(store.nextDayStart == nextDay(3))
    }

    @Test("A final change stays on the Watch until the account's day is over")
    func pruneAtDayStart() {
        var queue = WatchCommandQueue()
        let late = Times.at(12 * 3_600)  // 11 March, 23:00
        queue.enqueue(.complete(Planned.urgent.id, id: "c1", issuedAt: late), now: late)
        queue.apply(.received("c1"), now: late)
        queue.apply(.synced("c1"), now: late)
        let reflecting = TodaySnapshot(
            generatedAt: late, items: [], appliedCommandIDs: ["c1"], dayStartMinutes: 270)
        // 02:00 is still the change's day: its row keeps "Synced".
        let prunedAtNight = queue.prune(now: nextDay(2), calendar: Times.calendar, snapshot: reflecting)
        #expect(!prunedAtNight)
        #expect(queue.changes.map(\.id) == ["c1"])
        // From the day start on it may leave.
        let prunedAtDayStart = queue.prune(now: nextDay(4, 30), calendar: Times.calendar, snapshot: reflecting)
        #expect(prunedAtDayStart)
        #expect(queue.changes.isEmpty)

        // Without a day start, at midnight.
        var midnightQueue = WatchCommandQueue()
        midnightQueue.enqueue(.complete(Planned.urgent.id, id: "c1", issuedAt: late), now: late)
        midnightQueue.apply(.synced("c1"), now: late)
        var old = reflecting
        old.dayStartMinutes = nil
        let prunedAtMidnight = midnightQueue.prune(now: nextDay(0, 1), calendar: Times.calendar, snapshot: old)
        #expect(prunedAtMidnight)
    }
}

@Suite("iPhone bridge: priority, This Evening and the day start")
struct PhoneSnapshotFieldsTests {
    /// The repository's day start, as `LiveRepository.dayStartMinutes` reports it.
    final class DayStart: Sendable {
        private let minutes = Mutex<Int?>(270)
        var value: Int? { minutes.withLock { $0 } }
        func set(_ value: Int?) { minutes.withLock { $0 = value } }
    }

    let transport = FakeTransport()
    let fake = FakePort()
    let dayStart = DayStart()

    func makeBridge(now: @escaping @Sendable () -> Date = { Times.now }) -> PhoneWatchBridge {
        var port = fake.port
        port.dayStartMinutes = { [dayStart] in dayStart.value }
        return PhoneWatchBridge(
            transport: transport, storage: InMemoryWatchBridgeStorage(), port: port, accountKey: fixtureAccountKey, calendar: Times.calendar,
            timing: .immediate, now: now)
    }

    @Test("The published snapshot carries priorities, This Evening and the day start")
    func publishes() async throws {
        let bridge = makeBridge()
        await bridge.todayChanged(Planned.buckets)
        let snapshot = try #require(transport.snapshots.last)
        #expect(snapshot.dayStartMinutes == 270)
        #expect(snapshot.items.map(\.priority) == [2, 1, 4])
        #expect(snapshot.items.map(\.isEvening) == [true, false, true])
    }

    @Test("Without a day start (fixtures) the snapshot has none, and the wire has no key")
    func noDayStart() async throws {
        dayStart.set(nil)
        let bridge = makeBridge()
        await bridge.todayChanged(Planned.buckets)
        let snapshot = try #require(transport.snapshots.last)
        #expect(snapshot.dayStartMinutes == nil)
        let envelope = try #require(transport.drain().last?.envelope)
        #expect(try jsonObject(envelope.body)["dayStartMinutes"] == nil)
    }

    @Test("A changed day start alone publishes a new snapshot")
    func dayStartChangePublishes() async throws {
        let bridge = makeBridge()
        await bridge.todayChanged(Planned.buckets)
        #expect(transport.snapshots.count == 1)
        await bridge.todayChanged(Planned.buckets)
        #expect(transport.snapshots.count == 1)
        dayStart.set(360)
        await bridge.todayChanged(Planned.buckets)
        #expect(transport.snapshots.map(\.dayStartMinutes) == [270, 360])
    }

    @Test("Completed rows keep This Evening and the priority; a Watch completion too")
    func completedRows() async throws {
        let bridge = makeBridge()
        await bridge.todayChanged(Planned.buckets)
        // Completed on the iPhone.
        var doneOnPhone = Planned.evening
        doneOnPhone.completedAt = Times.now
        // Completed on the Watch.
        await bridge.receive(commandsEnvelope(.complete(Planned.urgent.id, id: "cmd-1", issuedAt: Times.now)))
        await bridge.todayChanged(TodayBuckets(overdue: [Planned.late]))
        await bridge.completedTodayChanged([doneOnPhone])
        let snapshot = try #require(transport.snapshots.last)
        let evening = try #require(snapshot.items.first { $0.id == Planned.evening.id })
        #expect(evening.isCompleted && evening.isEvening == true && evening.priority == 4)
        let urgent = try #require(snapshot.items.first { $0.id == Planned.urgent.id })
        #expect(urgent.isCompleted && urgent.isEvening == false && urgent.priority == 1)
    }

    @Test("Before the day start, yesterday's completions are still today's")
    func completionsFollowTheDayStart() async throws {
        let clock = TestClock()
        clock.advance(by: 15 * 3_600)  // 12 March, 02:00: 11 March for the account
        let bridge = makeBridge(now: clock.closure)
        var done = Planned.urgent
        done.completedAt = Times.at(11 * 3_600)  // 11 March, 22:00
        await bridge.todayChanged(TodayBuckets())
        await bridge.completedTodayChanged([done])
        #expect(transport.snapshots.last?.items.map(\.id) == [Planned.urgent.id])
        // Midnight would have dropped it.
        dayStart.set(0)
        await bridge.todayChanged(TodayBuckets())
        #expect(transport.snapshots.last?.items.isEmpty == true)
    }
}
