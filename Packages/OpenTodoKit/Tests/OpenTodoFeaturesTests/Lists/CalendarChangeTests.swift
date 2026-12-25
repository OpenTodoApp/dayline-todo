import Foundation
import Observation
import OpenTodoCredentials
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// A device whose calendar changes by hand, with the signal the system sends.
private final class Device: Sendable {
    private let calendar: Mutex<Calendar>
    private let listeners = Mutex<[AsyncStream<Void>.Continuation]>([])

    init(_ calendar: Calendar) { self.calendar = Mutex(calendar) }

    var provider: CalendarProvider {
        CalendarProvider(
            changes: {
                let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
                self.listeners.withLock { $0.append(continuation) }
                return stream
            }, current: { self.calendar.withLock { $0 } })
    }

    var listenerCount: Int { listeners.withLock { $0.count } }

    func travel(to zone: String) {
        calendar.withLock { $0.timeZone = TimeZone(identifier: zone)! }
        signal()
    }

    /// Another kind of calendar is chosen in the settings.
    func use(_ other: Calendar) {
        calendar.withLock { $0 = other }
        signal()
    }

    private func signal() {
        for listener in listeners.withLock({ $0 }) { listener.yield() }
    }
}

private func calendar(_ zone: String, _ identifier: Calendar.Identifier = .gregorian) -> Calendar {
    var calendar = Calendar(identifier: identifier)
    calendar.timeZone = TimeZone(identifier: zone)!
    return calendar
}

/// The screen models and the reminder buttons follow the device's calendar: its time zone
/// while the app runs, and any kind of calendar without changing which day is stored.
@Suite("Calendar changes")
@MainActor
struct CalendarChangeTests {
    /// 13:00 on 11 March in Berlin, 01:00 on 12 March in Auckland.
    nonisolated static let now = Fixtures.referenceDate.addingTimeInterval(2 * 60 * 60)
    nonisolated static let march11 = CalendarDay(year: 2026, month: 3, day: 11)

    @Test("Upcoming's today moves with the time zone, although no task changed")
    func upcoming() async {
        let device = Device(calendar("Europe/Berlin"))
        // The repository keeps its zone: only the model's own signal can move the day.
        let repository = FixtureRepository(tasks: [], calendar: calendar("Europe/Berlin"), now: { Self.now })
        let lists = TaskLists(repository: repository, now: { Self.now }, calendars: device.provider)
        let run = Task { await lists.run() }
        defer { run.cancel() }
        #expect(lists.upcoming.today == Self.march11)
        #expect(await eventually { device.listenerCount == 3 && lists.upcoming.hasLoaded })
        device.travel(to: "Pacific/Auckland")
        #expect(await eventually { lists.upcoming.today == Self.march11.adding(days: 1) })
        #expect(lists.upcoming.stripDays.first?.day == Self.march11.adding(days: 2))
    }

    @Test("Assigned to me orders zoned and floating times again")
    func ordering() {
        let zoned = TaskItem(
            id: "zoned", title: "Zoned",
            due: .zoned(Self.march11, hour: 12, timeZone: TimeZone(identifier: "Europe/Berlin")!), createdAt: Self.now)
        let floating = TaskItem(
            id: "floating", title: "Floating", due: .floating(Self.march11, hour: 10), createdAt: Self.now)
        func order(_ zone: String) -> [TaskID] {
            AssignedModel.ordered([zoned, floating], calendar: calendar(zone)).map(\.id)
        }
        #expect(order("Europe/Berlin") == ["floating", "zoned"])
        #expect(order("America/New_York") == ["zoned", "floating"])
    }

    @Test("A project's order by date moves with the time zone, although no task changed; the others stay")
    func projectOrder() async throws {
        let device = Device(calendar("Europe/Berlin"))
        let zoned = TaskItem(
            id: "zoned", title: "Zoned",
            due: .zoned(Self.march11, hour: 12, timeZone: try #require(TimeZone(identifier: "Europe/Berlin"))),
            projectID: "p", createdAt: Self.now, position: 1)
        let floating = TaskItem(
            id: "floating", title: "Floating", due: .floating(Self.march11, hour: 10), projectID: "p",
            createdAt: Self.now, position: 2)
        // The repository keeps its zone: only the model's own signal can change the order.
        let repository = FixtureRepository(
            projects: [Project(id: "p", name: "Travel")], tasks: [zoned, floating], calendar: calendar("Europe/Berlin"),
            now: { Self.now })
        let lists = TaskLists(repository: repository, now: { Self.now }, calendars: device.provider)
        let model = lists.projectSectionsModel("p")
        model.sort = .date
        let run = Task { await model.run() }
        defer { run.cancel() }
        func order() -> [TaskID] { model.outline(in: lists.tree).taskIDs }
        #expect(await eventually { device.listenerCount == 1 && order() == ["floating", "zoned"] })

        // Whoever shows the kept order is told, without a new list from the repository.
        let told = Mutex(false)
        withObservationTracking {
            _ = order()
        } onChange: {
            told.withLock { $0 = true }
        }
        var builds = model.layoutBuilds
        device.travel(to: "America/New_York")
        #expect(await eventually { told.withLock { $0 } })
        #expect(order() == ["zoned", "floating"])
        #expect(model.sections[0].tasks.map(\.id) == order() && model.tasks.map(\.id) == order())
        #expect(model.layoutBuilds == builds + 1)

        // Another kind of calendar in the same zone, and another zone while sorted by hand or by
        // priority, sort nothing again.
        builds = model.layoutBuilds
        device.use(calendar("America/New_York", .buddhist))
        #expect(order() == ["zoned", "floating"])
        #expect(model.layoutBuilds == builds)
        for sort in [ProjectTaskSort.manual, .priority] {
            model.sort = sort
            #expect(order() == ["zoned", "floating"])
            builds = model.layoutBuilds
            device.travel(to: "Europe/Berlin")
            #expect(order() == ["zoned", "floating"])
            #expect(model.layoutBuilds == builds)
        }
        // Back by date, in the zone of now and not in the one it was sorted in last.
        model.sort = .date
        #expect(order() == ["floating", "zoned"])
    }

    @Test("Tomorrow Morning is 09:00 where the device is when the button is used")
    func snooze() async {
        let owner = AccountID(rawValue: "account-a")
        let center = FakeNotificationCenter()
        let repository = FixtureRepository(
            tasks: [reminderTask("t")], reminders: [timeReminder("r", task: "t", fireAt: reminderNow)],
            now: { reminderNow })
        let device = Device(calendar("Europe/Berlin"))
        let handler = ReminderResponseHandler(center: center, now: { reminderNow }, calendars: device.provider)
        handler.follow(repository, account: owner)
        let request = ReminderNotificationRequest(
            reminderID: "r", taskID: "t", fireAt: reminderNow, title: nil, accountID: owner)
        let response = ReminderNotificationResponse(
            identifier: request.identifier, action: .snoozeTomorrowMorning, request: request)
        // 11:00 on 8 December in Berlin; 05:00 in New York.
        let tomorrow = CalendarDay(year: 2026, month: 12, day: 9)
        for zone in ["Europe/Berlin", "America/New_York"] {
            device.travel(to: zone)
            let until = tomorrow.instant(at: WallTime(hour: 9), in: calendar(zone))!
            #expect(await handler.handle(response) == .snoozed("t", until: until))
        }
    }

    @Test("Calendar events are read again in another time zone")
    func calendarEvents() async {
        let source = FixtureCalendarEventSource(
            access: .fullAccess, answer: .fullAccess, calendars: Fixtures.deviceCalendars(),
            events: Fixtures.calendarEvents(calendar: Fixtures.referenceCalendar))
        let model = CalendarEventsModel(
            store: InMemoryCalendarEventsPreferencesStore(.init(isEnabled: true)), source: source,
            now: { Fixtures.referenceDate })
        await model.refresh()
        for zone in ["Europe/Berlin", "America/New_York"] {
            await model.show(through: Self.march11, dayStartMinutes: 0, calendar: calendar(zone))
            #expect(source.reads.last?.lowerBound == Self.march11.start(in: calendar(zone)))
        }
    }

    // MARK: - Other kinds of calendar

    nonisolated static let identifiers: [Calendar.Identifier] = [
        .buddhist, .japanese, .islamicUmmAlQura, .persian, .hebrew,
    ]

    @Test("The When choices write Gregorian days", arguments: identifiers)
    func whenChoices(_ identifier: Calendar.Identifier) {
        func planner(_ identifier: Calendar.Identifier) -> WhenPlanner {
            var calendar = calendar("Europe/Berlin", identifier)
            calendar.firstWeekday = 2
            return WhenPlanner(now: Self.now, calendar: calendar, dayStartMinutes: 270)
        }
        let choices: [WhenChoice] = [.today, .thisEvening, .tomorrow, .weekend, .nextWeek]
        let expected = choices.map { planner(.gregorian).day(for: $0) }
        #expect(choices.map { planner(identifier).day(for: $0) } == expected)
        #expect(expected.first == Self.march11)
        // A zoned due moves to the viewer's day and is written back in its own zone.
        let tokyo = Due.zoned(Self.march11, hour: 2, timeZone: TimeZone(identifier: "Asia/Tokyo")!)
        #expect(
            planner(identifier).due(for: .tomorrow, existing: tokyo)
                == .zoned(Self.march11.adding(days: 2), hour: 2, timeZone: TimeZone(identifier: "Asia/Tokyo")!))
    }

    @Test("A date is shown in the user's calendar, for the right day")
    func display() {
        let planner = WhenPlanner(now: Self.now, calendar: calendar("Asia/Bangkok", .buddhist))
        let label = planner.accessibilityLabel(
            for: WhenOption(choice: .date(CalendarDay(year: 2027, month: 1, day: 5)), day: CalendarDay(year: 2027, month: 1, day: 5)),
            title: "", locale: Locale(identifier: "en_US"))
        #expect(label.contains("2570"), "\(label)")
        #expect(label.contains("January 5"), "\(label)")
        #expect(label.contains("Tuesday"), "\(label)")
    }

    @Test("A notification's second line names the same day and time", arguments: identifiers)
    func notificationBody(_ identifier: Calendar.Identifier) {
        let today = CalendarDay(reminderNow, in: calendar("Europe/Berlin"))
        func text(_ due: Due) -> String {
            let request = ReminderNotificationRequest(
                reminderID: "r", taskID: "t", fireAt: reminderNow, title: nil, due: due)
            return ReminderNotificationBody.text(
                for: request, shownAt: reminderNow, calendar: calendar("Europe/Berlin", identifier),
                locale: Locale(identifier: "de_DE"),
                words: ReminderNotificationWords(today: "Heute", tomorrow: "Morgen", inbox: "Eingang"))
        }
        #expect(text(.floating(today, hour: 13, minute: 15)) == "Heute 13:15")
        #expect(text(.floating(today.adding(days: 1), hour: 13, minute: 15)) == "Morgen 13:15")
    }

    @Test("The offline Quick Add parser and the default task day stay Gregorian", arguments: identifiers)
    func quickAdd(_ identifier: Calendar.Identifier) async throws {
        let parser = LocalQuickAddParser(
            calendar: calendar("Europe/Berlin", identifier), now: { Self.now }, dayStartMinutes: { 0 }, projects: { [] })
        let result = try #require(try await parser.parse("Call Anna tomorrow"))
        #expect(result.tokens.contains { $0.value == .due(.allDay(Self.march11.adding(days: 1))) })
    }
}
