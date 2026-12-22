import Foundation
import Observation
import OpenTodoModel
import Synchronization

// Calendar events in Today and Upcoming (issue #322, owner decision 2026-12-10): like
// Things, the day's events from the device's calendars sit above the tasks, read-only;
// tapping one opens it in Calendar. Opt-in in Settings › Today & Upcoming, with a choice
// of calendars, on iPhone and Mac. The app reads the device's calendars with EventKit
// (`App/Shared/CalendarEvents`); nothing leaves the device and nothing goes to the
// server. Access is asked for only after the user turned the setting on.

/// Access to the device's calendars, as the setting needs it.
public enum CalendarAccess: Hashable, Sendable {
    /// Never asked.
    case notDetermined
    /// Full access: events can be read.
    case fullAccess
    /// Only adding events: not enough to read them.
    case writeOnly
    /// Refused.
    case denied
    /// Not allowed on this device (parental controls, device management).
    case restricted
}

/// The device's calendars. The app implements it with EventKit; tests, previews and the
/// snapshot tests use ``FixtureCalendarEventSource``.
public protocol CalendarEventSource: Sendable {
    /// The current access.
    func access() async -> CalendarAccess
    /// Asks for full access (the system shows its question once); returns the access
    /// afterwards.
    func requestAccess() async -> CalendarAccess
    /// The calendars that hold events.
    func calendars() async -> [DeviceCalendar]
    /// The events of `calendarIDs` that overlap `interval`.
    func events(in interval: Range<Date>, calendarIDs: Set<String>) async -> [CalendarEvent]
    /// Called whenever the device's calendars or events change (another app added an
    /// event, a calendar synced). Ends when the task that iterates it is cancelled.
    func changes() -> AsyncStream<Void>
}

/// This device's choice: off by default, per device, not synced.
public struct CalendarEventsPreferences: Hashable, Sendable, Codable {
    /// "Show Calendar Events".
    public var isEnabled: Bool
    /// The calendars the user turned off. Every other calendar is shown, so a calendar
    /// added later shows up without a visit to Settings.
    public var hiddenCalendarIDs: Set<String>

    public init(isEnabled: Bool = false, hiddenCalendarIDs: Set<String> = []) {
        self.isEnabled = isEnabled
        self.hiddenCalendarIDs = hiddenCalendarIDs
    }
}

/// Where the preferences are kept.
public protocol CalendarEventsPreferencesStore: Sendable {
    func load() -> CalendarEventsPreferences
    func save(_ preferences: CalendarEventsPreferences)
}

/// Keeps the preferences in `UserDefaults` (no secrets, nothing per account: the calendars
/// belong to the device).
public struct UserDefaultsCalendarEventsPreferencesStore: CalendarEventsPreferencesStore, @unchecked Sendable {
    // UserDefaults is thread-safe; it is not marked Sendable on every platform.
    private let defaults: UserDefaults
    private let key: String

    /// The `UserDefaults` key.
    public static let key = "OpenTodoCalendarEventsPreferences"

    public init(defaults: UserDefaults = .standard, key: String = Self.key) {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> CalendarEventsPreferences {
        guard let data = defaults.data(forKey: key),
            let preferences = try? JSONDecoder().decode(CalendarEventsPreferences.self, from: data)
        else { return CalendarEventsPreferences() }
        return preferences
    }

    public func save(_ preferences: CalendarEventsPreferences) {
        guard let data = try? JSONEncoder().encode(preferences) else { return }
        defaults.set(data, forKey: key)
    }
}

/// Preferences in memory (tests, previews, snapshot tests).
public final class InMemoryCalendarEventsPreferencesStore: CalendarEventsPreferencesStore {
    private let stored: Mutex<CalendarEventsPreferences>

    public init(_ preferences: CalendarEventsPreferences = CalendarEventsPreferences()) {
        stored = Mutex(preferences)
    }

    public func load() -> CalendarEventsPreferences { stored.withLock { $0 } }
    public func save(_ preferences: CalendarEventsPreferences) { stored.withLock { $0 = preferences } }
}

/// What the setting says, and whether the lists show events.
public enum CalendarEventsStatus: Hashable, Sendable {
    /// Off (the default): nothing is read and access is never asked for.
    case off
    /// On, but the app can't read the calendars (`access` says why): nothing is shown.
    case needsAccess(CalendarAccess)
    /// On with access, but no calendar is chosen (or the device has none).
    case noCalendars
    /// On: events of `calendars` calendars are shown.
    case on(calendars: Int)

    public static func derive(isEnabled: Bool, access: CalendarAccess, shownCalendars: Int) -> CalendarEventsStatus {
        guard isEnabled else { return .off }
        guard access == .fullAccess else { return .needsAccess(access) }
        return shownCalendars > 0 ? .on(calendars: shownCalendars) : .noCalendars
    }

    /// The lists show events.
    public var showsEvents: Bool {
        if case .on = self { return true }
        return false
    }

    /// The fix is in the system Settings (the app can't ask again): access was refused or
    /// allows adding only. Restricted access can't be changed by the user at all, and a
    /// question never asked is asked by the app.
    public var needsSystemSettings: Bool {
        switch self {
        case .needsAccess(.denied), .needsAccess(.writeOnly): true
        case .off, .needsAccess, .noCalendars, .on: false
        }
    }

    /// The app may still ask (the question was never answered).
    public var canAskForAccess: Bool { self == .needsAccess(.notDetermined) }
}

/// The calendar events of Today and Upcoming, and the setting that turns them on.
///
/// - Turning the setting **on** asks for access when it was never asked, and the setting
///   is on whatever the answer; without full access ``status`` says why and nothing is
///   shown. Turning it **off** never asks and forgets the loaded events.
/// - The lists ask for the days they show (``show(through:dayStartMinutes:calendar:)``):
///   the events are read from the start of the account's today through the latest day any
///   list asked for, once, and again when the device's calendars change (``run()``), when
///   a calendar is turned on or off, and when the app becomes active (``refresh()``).
/// - A read belongs to the model, not to the view that asked: a list or Settings going away
///   never leaves a cut-off read's empty answer behind. Only a newer read, or turning the
///   setting off, cancels it.
/// - ``occurrences(on:)`` lists a day's events by ``CalendarEventGrouping``.
@Observable
@MainActor
public final class CalendarEventsModel {
    public private(set) var preferences: CalendarEventsPreferences
    /// The access as last read.
    public private(set) var access: CalendarAccess = .notDetermined
    /// The device's calendars as last read (only with full access).
    public private(set) var calendars: [DeviceCalendar] = []
    /// The system's question is being asked.
    public private(set) var isRequestingAccess = false
    /// The events read for ``loadedDays``.
    public private(set) var events: [CalendarEvent] = []
    /// The account's days the events were read for; `nil` before the first read.
    public private(set) var loadedDays: ClosedRange<CalendarDay>?

    @ObservationIgnored private let store: any CalendarEventsPreferencesStore
    @ObservationIgnored private let source: any CalendarEventSource
    @ObservationIgnored private let now: @Sendable () -> Date
    /// The account's day start and the viewer's calendar the lists asked with.
    @ObservationIgnored private var dayStart = DayStart.midnight
    @ObservationIgnored private var calendar = Calendar.autoupdatingCurrent
    /// The zone and kind of ``calendar`` when the lists asked: an auto-updating calendar
    /// equals itself after the device's time zone changed.
    @ObservationIgnored private var shownIn: CalendarKey?
    private struct CalendarKey: Equatable {
        var zone: String
        var kind: Calendar.Identifier
    }
    /// The days the lists asked for: today through this day.
    @ObservationIgnored private var requested: ClosedRange<CalendarDay>?
    /// The read that is running. Whoever replaces it cancels it, on the main actor, so a
    /// cancelled read never replaces a newer one's events.
    @ObservationIgnored private var reading: Task<Void, Never>?

    public init(
        store: any CalendarEventsPreferencesStore, source: any CalendarEventSource,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.source = source
        self.now = now
        preferences = store.load()
    }

    /// What the setting says now.
    public var status: CalendarEventsStatus {
        .derive(isEnabled: preferences.isEnabled, access: access, shownCalendars: shownCalendarIDs.count)
    }

    /// The calendars whose events are shown.
    public var shownCalendarIDs: Set<String> {
        Set(calendars.map(\.id)).subtracting(preferences.hiddenCalendarIDs)
    }

    /// Whether `calendar`'s events are shown.
    public func isShown(_ calendar: DeviceCalendar) -> Bool {
        !preferences.hiddenCalendarIDs.contains(calendar.id)
    }

    /// The calendars by account, in the order the device lists the accounts.
    public var calendarsBySource: [(source: String, calendars: [DeviceCalendar])] {
        var order: [String] = []
        var bySource: [String: [DeviceCalendar]] = [:]
        for calendar in calendars {
            if bySource[calendar.sourceTitle] == nil { order.append(calendar.sourceTitle) }
            bySource[calendar.sourceTitle, default: []].append(calendar)
        }
        return order.map { ($0, bySource[$0] ?? []) }
    }

    /// The events of the account's `day`, in list order; none while the setting is off or
    /// the calendars can't be read.
    public func occurrences(on day: CalendarDay) -> [CalendarEventOccurrence] {
        guard status.showsEvents, let loadedDays, loadedDays.contains(day) else { return [] }
        return CalendarEventGrouping.occurrences(of: events, on: day, dayStart: dayStart, calendar: calendar)
    }

    /// Whether any of `days` lists an event.
    public func hasEvents(on days: [CalendarDay]) -> Bool {
        days.contains { !occurrences(on: $0).isEmpty }
    }

    /// The days after `day` that list an event, earliest first, among the days read; none
    /// while the setting is off or the calendars can't be read. Upcoming adds the ones it
    /// doesn't list for tasks (``UpcomingSchedule/sections(_:addingEventDays:today:)``).
    public func eventDays(after day: CalendarDay) -> [CalendarDay] {
        guard status.showsEvents, let loadedDays else { return [] }
        let first = max(day.adding(days: 1), loadedDays.lowerBound)
        guard first <= loadedDays.upperBound else { return [] }
        return CalendarEventGrouping.days(
            with: events, in: first...loadedDays.upperBound, dayStart: dayStart, calendar: calendar)
    }

    // MARK: - Lists

    /// A list shows the account's days up to `lastDay`: reads the events from the account's
    /// today through the latest day asked for. A new today, day start or zone starts over.
    /// A list that went away before this began asks for nothing.
    public func show(through lastDay: CalendarDay, dayStartMinutes: Int, calendar: Calendar) async {
        guard !Task.isCancelled else { return }
        let dayStart = DayStart(minutes: dayStartMinutes)
        let today = dayStart.day(of: now(), in: calendar)
        let lastDay = max(today, lastDay)
        let shownIn = CalendarKey(zone: calendar.timeZone.identifier, kind: calendar.identifier)
        if dayStart != self.dayStart || shownIn != self.shownIn || requested?.lowerBound != today {
            self.dayStart = dayStart
            self.shownIn = shownIn
            self.calendar = calendar
            requested = today...lastDay
        } else if let requested, lastDay <= requested.upperBound {
            if loadedDays == requested { return }
        } else {
            requested = today...lastDay
        }
        await reload()
    }

    /// Follows the device's changes until cancelled: reads the events again after each.
    public func run() async {
        for await _ in source.changes() {
            await refresh()
        }
    }

    /// Reads the access, the calendars and the events again (at launch, when the app
    /// becomes active, after a change on the device).
    public func refresh() async {
        guard preferences.isEnabled else { return }
        access = await source.access()
        await reload()
    }

    // MARK: - Setting

    /// The switch was turned on or off. On asks for access when it was never asked.
    public func setEnabled(_ isEnabled: Bool) async {
        guard isEnabled != preferences.isEnabled else { return }
        var next = preferences
        next.isEnabled = isEnabled
        save(next)
        guard isEnabled else {
            stopReading()
            events = []
            loadedDays = nil
            return
        }
        let access = await source.access()
        // Turned off again meanwhile: the system's question must not appear any more.
        guard preferences.isEnabled else { return }
        self.access = access
        if access == .notDetermined {
            await askForAccess()
        } else {
            await reload()
        }
    }

    /// Asks the system for access (the setting is on and the question was never answered).
    public func askForAccess() async {
        guard !isRequestingAccess else { return }
        isRequestingAccess = true
        access = await source.requestAccess()
        isRequestingAccess = false
        await reload()
    }

    /// Shows or hides one calendar's events.
    public func setShown(_ isShown: Bool, calendarID: String) async {
        var next = preferences
        if isShown {
            next.hiddenCalendarIDs.remove(calendarID)
        } else {
            next.hiddenCalendarIDs.insert(calendarID)
        }
        guard next != preferences else { return }
        save(next)
        await reload()
    }

    private func save(_ preferences: CalendarEventsPreferences) {
        self.preferences = preferences
        store.save(preferences)
    }

    /// Replaces the running read with a new one and returns once the latest read ended: a
    /// caller whose read was replaced must not go on with the events from before it (Plan
    /// Today checks for a free time right after).
    private func reload() async {
        stopReading()
        guard preferences.isEnabled, access == .fullAccess else {
            calendars = []
            events = []
            loadedDays = nil
            return
        }
        // A task of its own: the caller is often a view's task, and the source answers a
        // cancelled one with nothing, which would then stand as the days' events.
        reading = Task { await read() }
        while let current = reading {
            await current.value
            if reading == current { reading = nil }
        }
    }

    private func stopReading() {
        reading?.cancel()
        reading = nil
    }

    /// Reads the calendars, then the events of the requested days from the shown ones. Runs
    /// as ``reading``; once cancelled it changes nothing.
    private func read() async {
        guard !Task.isCancelled else { return }
        let calendars = await source.calendars()
        guard !Task.isCancelled else { return }
        self.calendars = calendars
        let shown = shownCalendarIDs
        guard let requested, !shown.isEmpty,
            let interval = CalendarEventGrouping.interval(
                from: requested.lowerBound, through: requested.upperBound, dayStart: dayStart, calendar: calendar)
        else {
            events = []
            loadedDays = requested
            return
        }
        let events = await source.events(in: interval, calendarIDs: shown)
        guard !Task.isCancelled else { return }
        self.events = events
        loadedDays = requested
    }
}

/// A list's phase with its calendar events: a day without tasks but with events is not
/// empty, so its events are not hidden behind the empty state.
extension ListPhase {
    public func showingCalendarEvents(_ hasEvents: Bool) -> ListPhase {
        self == .empty && hasEvents ? .content : self
    }
}

/// Calendars and events from fixed values (tests, previews, the snapshot tests and the
/// prototype). Nothing is read from the device.
public final class FixtureCalendarEventSource: CalendarEventSource {
    private struct State {
        var access: CalendarAccess
        var answer: CalendarAccess
        var calendars: [DeviceCalendar]
        var events: [CalendarEvent]
        var requests = 0
        var reads: [Range<Date>] = []
        var continuations: [Int: AsyncStream<Void>.Continuation] = [:]
        var nextContinuation = 0
    }

    private let state: Mutex<State>

    /// - Parameters:
    ///   - access: The access before the question.
    ///   - answer: The access after the question.
    public init(
        access: CalendarAccess = .fullAccess, answer: CalendarAccess = .fullAccess, calendars: [DeviceCalendar],
        events: [CalendarEvent]
    ) {
        state = Mutex(State(access: access, answer: answer, calendars: calendars, events: events))
    }

    /// How often access was asked for.
    public var requestCount: Int { state.withLock { $0.requests } }
    /// The intervals read, in order.
    public var reads: [Range<Date>] { state.withLock { $0.reads } }

    public func access() async -> CalendarAccess { state.withLock { $0.access } }

    public func requestAccess() async -> CalendarAccess {
        state.withLock { state in
            state.requests += 1
            if state.access == .notDetermined { state.access = state.answer }
            return state.access
        }
    }

    public func calendars() async -> [DeviceCalendar] { state.withLock { $0.calendars } }

    public func events(in interval: Range<Date>, calendarIDs: Set<String>) async -> [CalendarEvent] {
        state.withLock { state in
            state.reads.append(interval)
            return state.events.filter { event in
                guard calendarIDs.contains(event.calendarID) else { return false }
                switch event.time {
                case let .timed(start, end):
                    return start < interval.upperBound && max(start, end) >= interval.lowerBound
                case .allDay:
                    return true
                }
            }
        }
    }

    public func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let key = state.withLock { state in
            state.nextContinuation += 1
            state.continuations[state.nextContinuation] = continuation
            return state.nextContinuation
        }
        continuation.onTermination = { [weak self] _ in
            _ = self?.state.withLock { $0.continuations.removeValue(forKey: key) }
        }
        return stream
    }

    /// Replaces the events and reports a change, as EventKit does after an edit elsewhere.
    public func setEvents(_ events: [CalendarEvent]) {
        let continuations = state.withLock { state in
            state.events = events
            return Array(state.continuations.values)
        }
        for continuation in continuations { continuation.yield() }
    }

    /// Changes the access, as the system Settings would.
    public func setAccess(_ access: CalendarAccess) {
        state.withLock { $0.access = access }
    }
}
