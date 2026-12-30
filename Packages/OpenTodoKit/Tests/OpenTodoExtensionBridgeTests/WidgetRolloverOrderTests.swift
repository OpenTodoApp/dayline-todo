import Foundation
import OpenTodoModel
import OpenTodoWatchBridge
import Testing
@testable import OpenTodoExtensionBridge

// After the day turned without new data, the tasks of the new day stood below everything the widget
// already had, and yesterday's evening below yesterday's day. The app sorts both by date and time, so
// the Lock Screen named another first task than the app, and a small widget that was full of started
// tasks had no row left for the day's appointment.
@Suite("Today widget: the order after the day turned")
struct WidgetRolloverOrderTests {
    /// Berlin, where the clock goes forward on Sunday, 29 March 2026.
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .current
        return calendar
    }()
    private let saturday = CalendarDay(year: 2026, month: 3, day: 28)
    private var sunday: CalendarDay { saturday.adding(days: 1) }
    private let dayStart = DayStart(minutes: 4 * 60)

    private func task(
        _ id: TaskID, due: Due? = nil, deadline: CalendarDay? = nil, start: CalendarDay? = nil, evening: Bool = false
    ) -> TaskItem {
        TaskItem(
            id: id, title: id.rawValue, due: due, deadline: deadline, start: start.map(StartValue.date),
            evening: evening, createdAt: Date(timeIntervalSince1970: 0))
    }

    /// What the app writes at `moment` when these are all its tasks.
    private func state(_ tasks: [TaskItem], at moment: Date) -> SharedTodayState {
        let through = DayContext(at: moment, calendar: calendar, dayStart: dayStart).today
            .adding(days: TodayAhead.sharedDays)
        return SharedTodayState(
            account: SharedAccount(id: "account-1"),
            today: TodaySnapshot(
                at: moment, ahead: TodayAhead(tasks: tasks, through: through), calendar: calendar,
                dayStartMinutes: dayStart.minutes))
    }

    /// The rows of the timeline made on Saturday at noon, at its entry for Sunday, and those the app
    /// would have written for that moment.
    private func onSunday(_ tasks: [TaskItem]) throws
        -> (widget: [WidgetTodayContent.Row], app: [WidgetTodayContent.Row]) {
        let noon = try #require(saturday.instant(in: calendar))
        let start = try #require(dayStart.start(of: sunday, in: calendar))
        let timeline = WidgetTodayTimeline.make(
            state: .state(state(tasks, at: noon)), completions: .read([]), now: noon, calendar: calendar)
        let entry = try #require(timeline.entries.first { $0.date == start })
        let app = WidgetTodayContent.make(
            state: state(tasks, at: start), queued: [], now: start, calendar: calendar)
        return (entry.content.rows, app.rows)
    }

    @Test("The new day's dated tasks come before the started ones that were there already")
    func datedBeforeStarted() throws {
        let rows = try onSunday([
            task("read", start: saturday.adding(days: -1)), task("sort", start: saturday),
            task("dentist", due: .floating(sunday, hour: 9)), task("birthday", due: .allDay(sunday)),
        ])
        #expect(rows.widget.map(\.id) == ["birthday", "dentist", "read", "sort"])
        #expect(rows.widget == rows.app)
    }

    @Test("This Evening is sorted the same way, below the day")
    func evening() throws {
        let rows = try onSunday([
            task("knit", start: saturday, evening: true), task("film", due: .floating(sunday, hour: 20), evening: true),
            task("lunch", due: .floating(sunday, hour: 12)),
        ])
        #expect(rows.widget.map(\.id) == ["lunch", "film", "knit"])
        #expect(rows.widget == rows.app)
    }

    @Test("An evening task with a missed deadline leaves Overdue for This Evening on its due day")
    func eveningAfterDeadline() throws {
        let rows = try onSunday([
            task("film", due: .allDay(sunday), deadline: saturday.adding(days: -1), evening: true),
            task("lunch", due: .floating(sunday, hour: 12)),
        ])
        #expect(rows.widget.map(\.id) == ["lunch", "film"])
        #expect(rows.widget.map(\.isEvening) == [false, true])
        #expect(rows.widget == rows.app)
    }

    @Test("What became overdue is sorted by its day and time, a passed deadline by its own day")
    func overdue() throws {
        let rows = try onSunday([
            task("late", due: .floating(saturday, hour: 21)),
            task("tonight", due: .floating(saturday, hour: 18), evening: true),
            task("tax", due: .allDay(sunday.adding(days: 3)), deadline: saturday),
            task("old", due: .allDay(saturday.adding(days: -4))),
        ])
        #expect(rows.widget.map(\.id) == ["old", "tax", "tonight", "late"])
        #expect(rows.widget.map(\.isOverdue) == [true, true, true, true])
        #expect(rows.widget == rows.app)
    }

    @Test("Rows the date and time do not tell apart stay as the app wrote them")
    func ties() throws {
        let noon = try #require(saturday.instant(in: calendar))
        let ids: [TaskID] = ["z", "a", "m"]
        let items =
            ids.map { TodaySnapshot.Item(task($0, due: .allDay(saturday)), isOverdue: false) }
            + ids.map {
                TodaySnapshot.Item(id: TaskID("undated-\($0.rawValue)"), title: "", due: nil, isOverdue: false)
            }
        let state = SharedTodayState(
            account: SharedAccount(id: "account-1"), today: TodaySnapshot(generatedAt: noon, items: items))
        let content = WidgetTodayContent.make(state: state, queued: [], now: noon, calendar: calendar)
        #expect(content.rows.map(\.id) == items.map(\.id))
    }
}
