import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

/// Holds its answers until the test lets them go, and answers a cancelled read with nothing,
/// as the app's EventKit source does.
private actor HeldCalendarSource: CalendarEventSource {
    private let currentAccess: CalendarAccess
    private var isHeld = false
    private var held: [CheckedContinuation<Void, Never>] = []
    private(set) var requestCount = 0
    /// The answers that wait.
    var waiting: Int { held.count }

    init(access: CalendarAccess = .fullAccess) {
        currentAccess = access
    }

    func hold() { isHeld = true }

    /// Lets the oldest answer go.
    func releaseFirst() {
        if !held.isEmpty { held.removeFirst().resume() }
    }

    /// Lets every answer go, also the later ones.
    func release() {
        isHeld = false
        while !held.isEmpty { releaseFirst() }
    }

    private func pass() async {
        if isHeld { await withCheckedContinuation { held.append($0) } }
    }

    func access() async -> CalendarAccess {
        if currentAccess == .notDetermined { await pass() }
        return currentAccess
    }

    func requestAccess() async -> CalendarAccess {
        requestCount += 1
        return currentAccess
    }

    func calendars() async -> [DeviceCalendar] {
        await pass()
        return Task.isCancelled ? [] : Fixtures.deviceCalendars()
    }

    func events(in interval: Range<Date>, calendarIDs: Set<String>) async -> [CalendarEvent] {
        Task.isCancelled ? [] : Fixtures.calendarEvents(calendar: Fixtures.referenceCalendar)
    }

    nonisolated func changes() -> AsyncStream<Void> { AsyncStream { $0.finish() } }

    /// Returns once `count` answers wait; `false` when they never do.
    func waits(for count: Int) async -> Bool {
        for _ in 0..<2000 where held.count < count { try? await Task.sleep(for: .milliseconds(5)) }
        return held.count == count
    }
}

/// Calendar events in Today and Upcoming (issue #322): opt-in, access asked only after
/// the opt-in, the choice of calendars, and which days are read.
@Suite("Calendar events")
@MainActor
struct CalendarEventsModelTests {
    let calendar = Fixtures.referenceCalendar
    var today: CalendarDay { CalendarDay(Fixtures.referenceDate, in: calendar) }

    func model(
        _ source: any CalendarEventSource,
        store: InMemoryCalendarEventsPreferencesStore = InMemoryCalendarEventsPreferencesStore()
    ) -> CalendarEventsModel {
        CalendarEventsModel(store: store, source: source, now: { Fixtures.referenceDate })
    }

    func source(
        access: CalendarAccess = .fullAccess, answer: CalendarAccess = .fullAccess
    ) -> FixtureCalendarEventSource {
        FixtureCalendarEventSource(
            access: access, answer: answer, calendars: Fixtures.deviceCalendars(),
            events: Fixtures.calendarEvents(calendar: calendar))
    }

    @Test("The states: off, needs access, no calendars, on")
    func states() {
        #expect(CalendarEventsStatus.derive(isEnabled: false, access: .fullAccess, shownCalendars: 2) == .off)
        #expect(
            CalendarEventsStatus.derive(isEnabled: true, access: .notDetermined, shownCalendars: 2)
                == .needsAccess(.notDetermined))
        #expect(
            CalendarEventsStatus.derive(isEnabled: true, access: .denied, shownCalendars: 2) == .needsAccess(.denied))
        #expect(
            CalendarEventsStatus.derive(isEnabled: true, access: .writeOnly, shownCalendars: 2)
                == .needsAccess(.writeOnly))
        #expect(
            CalendarEventsStatus.derive(isEnabled: true, access: .restricted, shownCalendars: 2)
                == .needsAccess(.restricted))
        #expect(CalendarEventsStatus.derive(isEnabled: true, access: .fullAccess, shownCalendars: 0) == .noCalendars)
        #expect(CalendarEventsStatus.derive(isEnabled: true, access: .fullAccess, shownCalendars: 2) == .on(calendars: 2))

        #expect(CalendarEventsStatus.on(calendars: 1).showsEvents)
        #expect(!CalendarEventsStatus.off.showsEvents)
        #expect(!CalendarEventsStatus.noCalendars.showsEvents)
        #expect(!CalendarEventsStatus.needsAccess(.denied).showsEvents)

        #expect(CalendarEventsStatus.needsAccess(.denied).needsSystemSettings)
        #expect(CalendarEventsStatus.needsAccess(.writeOnly).needsSystemSettings)
        #expect(!CalendarEventsStatus.needsAccess(.restricted).needsSystemSettings)
        #expect(!CalendarEventsStatus.needsAccess(.notDetermined).needsSystemSettings)
        #expect(CalendarEventsStatus.needsAccess(.notDetermined).canAskForAccess)
        #expect(!CalendarEventsStatus.needsAccess(.denied).canAskForAccess)
    }

    @Test("Off by default: nothing is read and access is never asked for")
    func offByDefault() async {
        let source = source(access: .notDetermined)
        let model = model(source)
        await model.show(through: today.adding(days: 7), dayStartMinutes: 0, calendar: calendar)
        await model.refresh()
        #expect(model.status == .off)
        #expect(source.requestCount == 0)
        #expect(source.reads.isEmpty)
        #expect(model.occurrences(on: today).isEmpty)
    }

    @Test("Turning it on asks for access once, then shows the chosen calendars' events")
    func turningOnAsks() async {
        let source = source(access: .notDetermined)
        let store = InMemoryCalendarEventsPreferencesStore()
        let model = model(source, store: store)
        await model.show(through: today, dayStartMinutes: 0, calendar: calendar)
        await model.setEnabled(true)
        #expect(source.requestCount == 1)
        #expect(model.access == .fullAccess)
        #expect(model.status == .on(calendars: 4))
        #expect(store.load().isEnabled)
        #expect(
            model.occurrences(on: today).map(\.event.title)
                == ["Recycling collection", "Spring holiday", "Team stand-up", "Dentist"])

        // Off and on again: access is known, nothing is asked again.
        await model.setEnabled(false)
        #expect(model.occurrences(on: today).isEmpty)
        await model.setEnabled(true)
        #expect(source.requestCount == 1)
        #expect(model.occurrences(on: today).count == 4)
    }

    @Test("Access refused: the setting stays on and says why, nothing is shown")
    func refused() async {
        let source = source(access: .notDetermined, answer: .denied)
        let model = model(source)
        await model.show(through: today, dayStartMinutes: 0, calendar: calendar)
        await model.setEnabled(true)
        #expect(model.preferences.isEnabled)
        #expect(model.status == .needsAccess(.denied))
        #expect(model.status.needsSystemSettings)
        #expect(model.occurrences(on: today).isEmpty)
        #expect(source.reads.isEmpty)

        // Allowed later in the system Settings: the next refresh shows the events.
        source.setAccess(.fullAccess)
        await model.refresh()
        #expect(model.status == .on(calendars: 4))
        #expect(!model.occurrences(on: today).isEmpty)
    }

    @Test("A hidden calendar's events are left out; a calendar added later is shown")
    func chosenCalendars() async {
        let store = InMemoryCalendarEventsPreferencesStore(
            CalendarEventsPreferences(isEnabled: true, hiddenCalendarIDs: Fixtures.calendarEventsHiddenCalendars))
        let model = model(source(), store: store)
        await model.refresh()
        await model.show(through: today, dayStartMinutes: 0, calendar: calendar)
        #expect(model.status == .on(calendars: 3))
        #expect(model.occurrences(on: today).map(\.event.title) == ["Recycling collection", "Team stand-up", "Dentist"])
        let holidays = Fixtures.deviceCalendars().first { $0.id == Fixtures.SampleCalendar.holidays.id }!
        #expect(!model.isShown(holidays))

        await model.setShown(false, calendarID: Fixtures.SampleCalendar.personal.id)
        #expect(model.occurrences(on: today).map(\.event.title) == ["Team stand-up"])
        #expect(store.load().hiddenCalendarIDs.contains(Fixtures.SampleCalendar.personal.id))

        await model.setShown(false, calendarID: Fixtures.SampleCalendar.work.id)
        await model.setShown(false, calendarID: Fixtures.SampleCalendar.family.id)
        #expect(model.status == .noCalendars)
        #expect(model.occurrences(on: today).isEmpty)

        await model.setShown(true, calendarID: Fixtures.SampleCalendar.holidays.id)
        #expect(model.occurrences(on: today).map(\.event.title) == ["Spring holiday"])
    }

    @Test("The calendars are grouped by account in the device's order")
    func bySource() async {
        let model = model(source(), store: InMemoryCalendarEventsPreferencesStore(.init(isEnabled: true)))
        await model.refresh()
        #expect(model.calendarsBySource.map(\.source) == ["On this device", "Example account"])
        #expect(model.calendarsBySource.last?.calendars.map(\.title) == ["Work", "Family", "Holidays"])
    }

    @Test("Lists ask for their days: read from today through the latest day asked for")
    func days() async throws {
        let source = source()
        let model = model(source, store: InMemoryCalendarEventsPreferencesStore(.init(isEnabled: true)))
        await model.refresh()
        await model.show(through: today, dayStartMinutes: 0, calendar: calendar)
        #expect(model.loadedDays == today...today)
        // Upcoming asks for its week: read again for the longer range.
        await model.show(through: today.adding(days: 7), dayStartMinutes: 0, calendar: calendar)
        #expect(model.loadedDays == today...today.adding(days: 7))
        let reads = source.reads.count
        // Today asks again: already read.
        await model.show(through: today, dayStartMinutes: 0, calendar: calendar)
        #expect(source.reads.count == reads)
        #expect(model.loadedDays == today...today.adding(days: 7))
        let read = try #require(source.reads.last)
        #expect(read.lowerBound == today.start(in: calendar))
        #expect(read.upperBound == today.adding(days: 8).start(in: calendar))

        // Upcoming's later days.
        let tomorrow = model.occurrences(on: today.adding(days: 1))
        #expect(tomorrow.map(\.event.title) == ["Call with the New York office", "Night train to the coast"])
        #expect(tomorrow.last?.span.isAllDay == false)
        let dayAfter = model.occurrences(on: today.adding(days: 2))
        #expect(dayAfter.map(\.event.title) == ["Trip to the coast", "Night train to the coast"])
        #expect(model.hasEvents(on: [today.adding(days: 3)]))
        #expect(!model.hasEvents(on: [today.adding(days: 6)]))
        // A day not read lists nothing.
        #expect(model.occurrences(on: today.adding(days: 30)).isEmpty)
    }

    @Test("A day start moves the account's today and the range read")
    func dayStart() async throws {
        let source = source()
        // 02:00 on 12 March in Berlin: with 04:30, still 11 March.
        let night = Fixtures.referenceCalendar.date(
            from: DateComponents(year: 2026, month: 3, day: 12, hour: 2))!
        let model = CalendarEventsModel(
            store: InMemoryCalendarEventsPreferencesStore(.init(isEnabled: true)), source: source, now: { night })
        await model.refresh()
        await model.show(through: today, dayStartMinutes: 270, calendar: calendar)
        #expect(model.loadedDays == today...today)
        let read = try #require(source.reads.last)
        #expect(read.lowerBound == DayStart(minutes: 270).start(of: today, in: calendar))
    }

    @Test("A change on the device reads the events again")
    func changes() async throws {
        let source = source()
        let model = model(source, store: InMemoryCalendarEventsPreferencesStore(.init(isEnabled: true)))
        await model.refresh()
        await model.show(through: today, dayStartMinutes: 0, calendar: calendar)
        let running = Task { await model.run() }
        defer { running.cancel() }
        // Let `run()` subscribe.
        try await Task.sleep(for: .milliseconds(50))
        source.setEvents([])
        for _ in 0..<200 where !model.occurrences(on: today).isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.occurrences(on: today).isEmpty)
    }

    @Test("A view that goes away while its read runs leaves the events as they are")
    func cancelledCaller() async throws {
        let source = HeldCalendarSource()
        let model = model(source, store: InMemoryCalendarEventsPreferencesStore(.init(isEnabled: true)))
        await model.refresh()
        await model.show(through: today, dayStartMinutes: 0, calendar: calendar)
        #expect(model.occurrences(on: today).count == 4)

        await source.hold()
        let settings = Task { await model.refresh() }
        try #require(await source.waits(for: 1))
        settings.cancel()
        await source.release()
        await settings.value
        #expect(model.status == .on(calendars: 4))
        #expect(model.occurrences(on: today).count == 4)
    }

    @Test("A replaced read's caller waits for the newer one, also when that one's view goes away")
    func replacedRead() async throws {
        let source = HeldCalendarSource()
        let model = model(source, store: InMemoryCalendarEventsPreferencesStore(.init(isEnabled: true)))
        await model.refresh()
        await source.hold()
        let today = today
        let list = Task {
            await model.show(through: today, dayStartMinutes: 0, calendar: calendar)
            return model.occurrences(on: today).count
        }
        try #require(await source.waits(for: 1))
        let settings = Task { await model.refresh() }
        try #require(await source.waits(for: 2))
        settings.cancel()
        await source.releaseFirst()
        // The replaced read has ended; the list still has no events to go on with.
        #expect(await staysTrue { model.loadedDays == nil })
        await source.release()
        #expect(await list.value == 4)
        #expect(model.loadedDays == today...today)
    }

    @Test("Turned off before the access was read: the system's question never appears")
    func turnedOffMeanwhile() async throws {
        let source = HeldCalendarSource(access: .notDetermined)
        let model = model(source)
        await source.hold()
        let turningOn = Task { await model.setEnabled(true) }
        try #require(await source.waits(for: 1))
        await model.setEnabled(false)
        await source.release()
        await turningOn.value
        #expect(await source.requestCount == 0)
        #expect(model.status == .off)
    }

    @Test("A list that went away before it asked reads nothing")
    func cancelledBeforeAsking() async {
        let source = source()
        let model = model(source, store: InMemoryCalendarEventsPreferencesStore(.init(isEnabled: true)))
        await model.refresh()
        let today = today
        await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await model.show(through: today, dayStartMinutes: 0, calendar: calendar)
        }.value
        #expect(source.reads.isEmpty)
        #expect(model.loadedDays == nil)
        await model.show(through: today, dayStartMinutes: 0, calendar: calendar)
        #expect(model.loadedDays == today...today)
    }

    @Test("An empty list with events shows them instead of its empty state")
    func phase() {
        #expect(ListPhase.empty.showingCalendarEvents(true) == .content)
        #expect(ListPhase.empty.showingCalendarEvents(false) == .empty)
        #expect(ListPhase.loading.showingCalendarEvents(true) == .loading)
        #expect(ListPhase.content.showingCalendarEvents(false) == .content)
    }

    @Test("Preferences survive in UserDefaults")
    func userDefaults() throws {
        let defaults = try #require(UserDefaults(suiteName: "calendar-events-tests-\(UUID().uuidString)"))
        let store = UserDefaultsCalendarEventsPreferencesStore(defaults: defaults)
        #expect(store.load() == CalendarEventsPreferences())
        store.save(CalendarEventsPreferences(isEnabled: true, hiddenCalendarIDs: ["a"]))
        #expect(store.load() == CalendarEventsPreferences(isEnabled: true, hiddenCalendarIDs: ["a"]))
    }

    // MARK: - Presentation

    @Test("Each row's time line")
    func timeLine() {
        let start = Fixtures.referenceDate
        let end = start.addingTimeInterval(3600)
        let event = CalendarEvent(id: "e", calendarID: "c", calendarTitle: "C", title: "E", time: .timed(start: start, end: end))
        func line(_ span: CalendarEventSpan, _ position: CalendarEventDayPosition? = nil) -> CalendarEventTimeLine {
            CalendarEventTimeLine(CalendarEventOccurrence(event: event, day: today, span: span, position: position))
        }
        #expect(line(.allDay) == .allDay)
        let second = CalendarEventDayPosition(index: 2, count: 3)
        #expect(line(.allDay, second) == .allDayOfSeveral(second))
        #expect(line(.timed(start: start, end: end)) == .range(start: start, end: end))
        #expect(line(.starts(at: start)) == .from(start))
        #expect(line(.ends(at: end)) == .until(end))
    }

    @Test("Tapping opens Calendar: at the start on iPhone, the event itself on the Mac")
    func links() throws {
        let events = Fixtures.calendarEvents(calendar: calendar)
        let dentist = try #require(events.first { $0.title == "Dentist" })
        let dentistStart = try #require(dentist.start(in: calendar))
        #expect(
            CalendarEventLink.url(for: dentist, platform: .iPhone, calendar: calendar)?.absoluteString
                == "calshow:\(Int(dentistStart.timeIntervalSinceReferenceDate))")
        #expect(
            CalendarEventLink.url(for: dentist, platform: .mac, calendar: calendar)?.absoluteString
                == "ical://ekevent/fixture-event-dentist?method=show&options=more")
        var odd = dentist
        odd.itemIdentifier = "A1:B2/C3"
        #expect(
            CalendarEventLink.url(for: odd, platform: .mac, calendar: calendar)?.absoluteString
                == "ical://ekevent/A1%3AB2%2FC3?method=show&options=more")
        odd.itemIdentifier = nil
        #expect(CalendarEventLink.url(for: odd, platform: .mac, calendar: calendar)?.scheme == "calshow")
        // An all-day event opens at the start of its first day.
        let recycling = try #require(events.first { $0.title == "Recycling collection" })
        let midnight = try #require(today.start(in: calendar))
        #expect(
            CalendarEventLink.url(for: recycling, platform: .iPhone, calendar: calendar)?.absoluteString
                == "calshow:\(Int(midnight.timeIntervalSinceReferenceDate))")
    }

    @Test("The days after a day that list events, among the days read; none while off")
    func eventDays() async throws {
        let source = source()
        let model = model(source)
        await model.show(through: today.adding(days: 12), dayStartMinutes: 0, calendar: calendar)
        #expect(model.eventDays(after: today).isEmpty, "Off")

        await model.setEnabled(true)
        // The fixtures: tomorrow, the night train into the day after, the trip through day 4.
        #expect(model.eventDays(after: today) == (1...4).map { today.adding(days: $0) })
        #expect(model.eventDays(after: today.adding(days: 2)) == [today.adding(days: 3), today.adding(days: 4)])

        // A later event inside the days read is listed; one after them is not read.
        let later = CalendarEvent(
            id: "later", calendarID: Fixtures.deviceCalendars()[0].id, calendarTitle: "Personal", title: "Later",
            time: .allDay(first: today.adding(days: 10), last: today.adding(days: 10)))
        let tooLate = CalendarEvent(
            id: "too-late", calendarID: Fixtures.deviceCalendars()[0].id, calendarTitle: "Personal", title: "Too late",
            time: .allDay(first: today.adding(days: 20), last: today.adding(days: 20)))
        source.setEvents(Fixtures.calendarEvents(calendar: calendar) + [later, tooLate])
        await model.refresh()
        #expect(model.eventDays(after: today.adding(days: 4)) == [today.adding(days: 10)])
        #expect(model.eventDays(after: today.adding(days: 12)).isEmpty)
    }

    @Test("The fixtures are invented and in both languages")
    func fixtures() {
        let english = Fixtures.calendarEvents(.english)
        let german = Fixtures.calendarEvents(.german)
        #expect(english.count == german.count)
        #expect(Set(english.map(\.title)).isDisjoint(with: german.map(\.title)))
        #expect(Fixtures.deviceCalendars(.german).map(\.title) == ["Privat", "Arbeit", "Familie", "Feiertage"])
        #expect(Set(english.map(\.calendarID)).isSubset(of: Fixtures.deviceCalendars().map(\.id)))
    }
}
