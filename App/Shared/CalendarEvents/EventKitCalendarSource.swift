import CoreGraphics
import EventKit
import Foundation
import OpenTodoFeatures
import OpenTodoModel

/// The device's calendars through EventKit (issue #322): read-only. The app asks for full
/// access only after the user turned Settings › Today & Upcoming › Show Calendar Events on
/// (``CalendarEventsModel/setEnabled(_:)``); it never adds, changes or deletes an event,
/// and what it reads stays in memory on the device: never stored, logged or sent.
///
/// The usage text is `NSCalendarsFullAccessUsageDescription` in `Config/OpenTodo-Info.plist`
/// (German in `App/Shared/InfoPlist.xcstrings`); the Mac's sandbox has the calendars
/// entitlement.
///
/// The event store is made when the calendars are first read or asked for, not with the
/// source: connecting to the system's calendar service takes time, and the app makes its
/// source at launch, also for everyone who never turned calendar events on (issue #414).
actor EventKitCalendarSource: CalendarEventSource {
    // All synchronous access, including conversion of EventKit objects to values, is
    // serialized here. Only the permission callback can outlive an actor turn. It
    // returns no EventKit object and never touches the actor's mutable state.
    private var created: EKEventStore?
    var hasCreatedStore: Bool { created != nil }

    private let notifications: NotificationCenter

    /// - Parameter notifications: where the system reports changes (tests pass their own).
    init(notifications: NotificationCenter = .default) {
        self.notifications = notifications
    }

    private var store: EKEventStore {
        if let created { return created }
        let store = EKEventStore()
        created = store
        return store
    }

    func access() async -> CalendarAccess {
        Self.access(EKEventStore.authorizationStatus(for: .event))
    }

    func requestAccess() async -> CalendarAccess {
        guard !Task.isCancelled else { return await access() }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            store.requestFullAccessToEvents { @Sendable _, _ in continuation.resume() }
        }
        return await access()
    }

    func calendars() async -> [DeviceCalendar] {
        guard !Task.isCancelled else { return [] }
        return store.calendars(for: .event).map { calendar in
            DeviceCalendar(
                id: calendar.calendarIdentifier, title: calendar.title, sourceTitle: calendar.source?.title ?? "",
                color: Self.hex(calendar.cgColor))
        }
    }

    func events(in interval: Range<Date>, calendarIDs: Set<String>) async -> [CalendarEvent] {
        guard !Task.isCancelled, !calendarIDs.isEmpty, !interval.isEmpty else { return [] }
        let calendars = store.calendars(for: .event).filter { calendarIDs.contains($0.calendarIdentifier) }
        guard !calendars.isEmpty else { return [] }
        let predicate = store.predicateForEvents(
            withStart: interval.lowerBound, end: interval.upperBound, calendars: calendars)
        // All-day events float: EventKit gives their dates in the device's zone.
        let deviceCalendar = Calendar.current
        let events = store.events(matching: predicate)
        guard !Task.isCancelled else { return [] }
        return events.map { event in
            let start: Date = event.startDate
            let end: Date = event.endDate ?? start
            let identifier = event.eventIdentifier ?? event.calendarItemIdentifier
            return CalendarEvent(
                id: "\(identifier)@\(start.timeIntervalSinceReferenceDate)",
                itemIdentifier: event.calendarItemIdentifier,
                calendarID: event.calendar?.calendarIdentifier ?? "",
                calendarTitle: event.calendar?.title ?? "",
                title: event.title ?? "",
                time: event.isAllDay
                    ? .allDay(start: start, end: end, in: deviceCalendar) : .timed(start: start, end: end),
                color: event.calendar.flatMap { Self.hex($0.cgColor) })
        }
    }

    /// Observes before it returns: the model reads the events right after it asked for the
    /// changes, so one that came while a task was still starting would be lost.
    nonisolated func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        // From any event store: the app has this one only, and it may not exist yet.
        // The token is opaque and only handed back to the thread-safe center that made it.
        nonisolated(unsafe) let token = notifications.addObserver(
            forName: .EKEventStoreChanged, object: nil, queue: nil
        ) { _ in
            continuation.yield()
        }
        continuation.onTermination = { [notifications] _ in notifications.removeObserver(token) }
        return stream
    }

    static func access(_ status: EKAuthorizationStatus) -> CalendarAccess {
        switch status {
        case .notDetermined: .notDetermined
        case .fullAccess: .fullAccess
        case .writeOnly: .writeOnly
        case .denied: .denied
        case .restricted: .restricted
        // `.authorized` (deprecated) has `.fullAccess`'s value; anything newer can't read.
        default: .denied
        }
    }

    /// A calendar's colour as `#rrggbb` in sRGB.
    static func hex(_ color: CGColor?) -> String? {
        guard let color, let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
            let converted = color.converted(to: sRGB, intent: .defaultIntent, options: nil),
            let components = converted.components, components.count >= 3
        else { return nil }
        let bytes = components.prefix(3).map { Int((min(max($0, 0), 1) * 255).rounded()) }
        return "#" + bytes.map { String(format: "%02x", $0) }.joined()
    }
}
