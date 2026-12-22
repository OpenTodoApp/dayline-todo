import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoWatchBridge

// The Watch Today screen's rows, due lines, formatting and notices (issue #42's list:
// row building, due text, formatting). The Watch views only turn these into text.

private let now = Fixtures.referenceDate
private let calendar = Fixtures.referenceCalendar
private let language = FixtureLanguage.english

/// The snapshot the iPhone would send for the fixture account.
private func fixtureSnapshot(empty: Bool = false) -> TodaySnapshot {
    guard !empty else { return TodaySnapshot(generatedAt: now, items: []) }
    let data = Fixtures.sample(language, now: now, calendar: calendar)
    let buckets = TodayBucketing.buckets(for: data.tasks, now: now, calendar: calendar)
    return TodaySnapshot(generatedAt: now, buckets: buckets)
}

@Suite("Watch Today content")
struct WatchTodayContentTests {
    let snapshot = fixtureSnapshot()

    @Test("Overdue first, then Today, then This Evening; the freshness comes from the snapshot")
    func overdueFirstThenToday() {
        let content = WatchTodayContent(snapshot: snapshot, queue: .init(), now: now, calendar: calendar)
        #expect(
            content.overdue.map(\.id) == [
                Fixtures.SampleTask.electricityBill.id(language),
                Fixtures.SampleTask.renewPassport.id(language),
                // Due later, but its deadline passed.
                Fixtures.SampleTask.cancelMembership.id(language),
                Fixtures.SampleTask.expenseReport.id(language),
            ])
        #expect(content.today.first?.id == Fixtures.SampleTask.callPlumber.id(language))
        #expect(content.today.map(\.id).contains(Fixtures.SampleTask.tokyoCall.id(language)))
        // Issue #113: the evening tasks get their own group after Today, not in it.
        let eveningIDs = [Fixtures.SampleTask.packGymBag.id(language), Fixtures.SampleTask.callParents.id(language)]
        #expect(content.evening.map(\.id) == eveningIDs)
        #expect(content.today.allSatisfy { !eveningIDs.contains($0.id) })
        #expect(content.allRows.map(\.id) == snapshot.items.map(\.id))
        #expect(content.addedToInbox.isEmpty)
        #expect(content.hiddenCount == 0)
        #expect(content.updatedAt == now)
        #expect(!content.isWaitingForPhone)
        #expect(content.allRows.allSatisfy { $0.change == nil })
    }

    @Test("Every row shows its task's priority from the snapshot")
    func priorities() throws {
        let tasks = Fixtures.sample(language, now: now, calendar: calendar).tasks
        let content = WatchTodayContent(snapshot: snapshot, queue: .init(), now: now, calendar: calendar)
        for row in content.allRows {
            let task = try #require(tasks.first { $0.id == row.id })
            #expect(row.priority == task.priority)
        }
        // A P1 task and a P2 task are among them, so the tint shows with live data.
        #expect(content.row(for: Fixtures.SampleTask.expenseReport.id(language))?.priority == 1)
        #expect(content.row(for: Fixtures.SampleTask.renewPassport.id(language))?.priority == 2)
    }

    @Test("Due lines: days overdue, all day, a time converted to the Watch's zone")
    func dueSummaries() throws {
        let content = WatchTodayContent(snapshot: snapshot, queue: .init(), now: now, calendar: calendar)
        let bill = try #require(content.row(for: Fixtures.SampleTask.electricityBill.id(language)))
        #expect(bill.due == .overdue(days: 7))
        let report = try #require(content.row(for: Fixtures.SampleTask.expenseReport.id(language)))
        #expect(report.due == .overdue(days: 1))
        let plumber = try #require(content.row(for: Fixtures.SampleTask.callPlumber.id(language)))
        #expect(plumber.due == .todayAllDay)
        // Zoned: tomorrow 06:00 Tokyo = today 22:00 Berlin.
        let tokyo = try #require(content.row(for: Fixtures.SampleTask.tokyoCall.id(language)))
        guard case let .today(at: date) = tokyo.due else {
            Issue.record("expected a timed due today, got \(tokyo.due)")
            return
        }
        let components = calendar.dateComponents([.day, .hour, .minute], from: date)
        #expect(components.day == 11 && components.hour == 22 && components.minute == 0)
        let dictated = TodaySnapshot.Item(id: "task-new", title: "Task new", due: nil, isOverdue: false)
        #expect(WatchDueSummary(item: dictated, now: now, calendar: calendar) == .noDueDate)
    }

    @Test("A due time today is the same instant in a Buddhist calendar")
    func dueInstantInAnotherCalendar() {
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = calendar.timeZone
        let due = Due.floating(CalendarDay(now, in: calendar), hour: 18)
        let item = TodaySnapshot.Item(id: "t", title: "Task", due: due, isOverdue: false)
        #expect(
            WatchDueSummary(item: item, now: now, calendar: buddhist)
                == WatchDueSummary(item: item, now: now, calendar: calendar))
    }

    @Test("The Watch's own changes are overlaid, and dictated tasks listed under Added to Inbox")
    func overlaysChangesAndDictation() throws {
        var snapshot = self.snapshot
        snapshot.accountKey = fixtureAccountKey
        var queue = WatchCommandQueue()
        let plumber = Fixtures.SampleTask.callPlumber.id(language)
        queue.enqueue(.complete(plumber, id: "c1"), now: now)
        queue.enqueue(
            .createFromDictation(title: "Buy stamps", taskID: "new-1", id: "c2", accountKey: fixtureAccountKey), now: now)
        queue.apply(.received("c1"), now: now)
        let content = WatchTodayContent(snapshot: snapshot, queue: queue, now: now, calendar: calendar)
        let row = try #require(content.row(for: plumber))
        #expect(row.isCompleted)
        #expect(row.change == .sentToPhone)
        #expect(content.addedToInbox.map(\.item.title) == ["Buy stamps"])
        #expect(content.addedToInbox.first?.change == .savedOnWatch)
        #expect(content.addedToInbox.first?.due == WatchDueSummary.noDueDate)
        // A dictated task has no priority until the iPhone's snapshot lists it.
        #expect(content.addedToInbox.first?.priority == TaskItem.defaultPriority)
        #expect(!content.isTodayEmpty)
    }

    @Test("A change the snapshot reflects is not overlaid again; the row keeps its state label")
    func reflectedChange() throws {
        var queue = WatchCommandQueue()
        let plumber = Fixtures.SampleTask.callPlumber.id(language)
        queue.enqueue(.complete(plumber, id: "c1"), now: now)
        queue.apply(.synced("c1"), now: now)
        // The iPhone reopened the task after applying the Watch's completion.
        let reflecting = TodaySnapshot(
            generatedAt: now.addingTimeInterval(60), items: snapshot.items, appliedCommandIDs: ["c1"])
        let content = WatchTodayContent(snapshot: reflecting, queue: queue, now: now, calendar: calendar)
        let row = try #require(content.row(for: plumber))
        #expect(!row.isCompleted)
        #expect(row.change == .synced)
    }

    @Test("Empty Today, and tasks that did not fit")
    func emptyAndTruncated() {
        let empty = WatchTodayContent(
            snapshot: fixtureSnapshot(empty: true), queue: .init(), now: now, calendar: calendar)
        #expect(empty.isTodayEmpty)
        #expect(!empty.isWaitingForPhone)
        let big = TodaySnapshot(generatedAt: now, items: snapshot.items, totalCount: snapshot.items.count + 5)
        #expect(WatchTodayContent(snapshot: big, queue: .init(), now: now, calendar: calendar).hiddenCount == 5)
    }

    @Test("Before the first snapshot the Watch is waiting for the iPhone, not showing an empty Today")
    func waitingForPhone() {
        var queue = WatchCommandQueue()
        queue.enqueue(.createFromDictation(title: "Buy stamps", taskID: "new-1", id: "c1"), now: now)
        let content = WatchTodayContent(
            snapshot: TodaySnapshot.none.rebucketed(now: now, calendar: calendar), queue: queue, now: now,
            calendar: calendar)
        #expect(content.isWaitingForPhone)
        // Dictation works while waiting: the task waits on the Watch, for no account yet.
        #expect(content.unassigned.map(\.item.title) == ["Buy stamps"])
        #expect(content.addedToInbox.isEmpty)
    }
}

@Suite("Watch formatting, symbols and notices")
struct WatchFormattingTests {
    let berlin = Fixtures.referenceCalendar

    func date(day: Int, hour: Int, minute: Int) throws -> Date {
        try #require(berlin.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour, minute: minute)))
    }

    @Test("Short times follow the locale")
    func shortTime() throws {
        let date = try date(day: 11, hour: 14, minute: 2)
        let german = WatchFormatting.shortTime(
            date, locale: Locale(identifier: "de_DE"), calendar: berlin, timeZone: berlin.timeZone)
        #expect(german == "14:02")
        let english = WatchFormatting.shortTime(
            date, locale: Locale(identifier: "en_US"), calendar: berlin, timeZone: berlin.timeZone)
        #expect(english.hasPrefix("2:02") && english.hasSuffix("PM"))
    }

    @Test("Updated: only the time on the same day, with the date on an earlier day")
    func updatedTime() throws {
        let german = Locale(identifier: "de_DE")
        let snapshotTime = try date(day: 10, hour: 23, minute: 10)
        let sameEvening = try date(day: 10, hour: 23, minute: 50)
        let nextMorning = try date(day: 11, hour: 7, minute: 0)
        let sameDay = WatchFormatting.updatedTime(snapshotTime, now: sameEvening, locale: german, calendar: berlin)
        #expect(sameDay == "23:10")
        let older = WatchFormatting.updatedTime(snapshotTime, now: nextMorning, locale: german, calendar: berlin)
        #expect(older.contains("23:10"))
        #expect(older.contains("10.3") || older.contains("10.03"))
    }

    @Test("Every sync state has a symbol next to its text")
    func symbols() {
        #expect(WatchSyncSymbol.name(for: .savedOnWatch) == "applewatch")
        #expect(WatchSyncSymbol.name(for: .sentToPhone) == "iphone")
        #expect(WatchSyncSymbol.name(for: .synced) == "checkmark.icloud")
        #expect(WatchSyncSymbol.name(for: .notSynced) == "arrow.triangle.2.circlepath", "Waiting, not failed")
        #expect(WatchSyncSymbol.name(for: .failed(.offline)) == "exclamationmark.icloud")
        #expect(WatchSyncSymbol.name(for: .rejected(reason: "forbidden")) == "exclamationmark.icloud")
    }

    @Test("The older app is the one to update")
    func updateNotice() {
        #expect(WatchPeerCompatibility.unknown.updateNotice == nil)
        #expect(WatchPeerCompatibility.compatible.updateNotice == nil)
        #expect(WatchPeerCompatibility.incompatible(peerVersion: WatchSchema.version - 1).updateNotice == .updatePhone)
        #expect(WatchPeerCompatibility.incompatible(peerVersion: WatchSchema.version + 1).updateNotice == .updateWatch)
    }
}
