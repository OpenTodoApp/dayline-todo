import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

#if os(macOS)
import AppKit
#endif

/// One calendar event above a day's tasks (issue #322), as in Things: the calendar's
/// colour as a bar in the completion circle's column, so the titles line up with the tasks'
/// titles, the title, and the time below it ("09:30 – 09:45", "All day", "From 22:30").
/// Read-only: there is no circle, swipe or menu. A tap opens the event in Calendar.
///
/// VoiceOver reads it as one button: "Calendar event: Dentist, 15:00 – 16:00, calendar
/// Personal", with the hint that it opens Calendar. The colour is decoration; the calendar's
/// name is in the label.
struct CalendarEventRow: View {
    let occurrence: CalendarEventOccurrence

    @Environment(\.openURL) private var openURL
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @ScaledMetric(relativeTo: .subheadline) private var barWidth: CGFloat = 4
    /// The completion circle's column, scaled as the circle is (design review L-2).
    @ScaledMetric(relativeTo: .title2) private var circleColumn: CGFloat = CompletionButton.circleSize

    var body: some View {
        let title = CalendarEventStrings.title(occurrence.event, locale: locale)
        let time = CalendarEventStrings.time(CalendarEventTimeLine(occurrence), locale: locale, calendar: calendar)
        Button {
            CalendarApp.open(occurrence.event, openURL: openURL, calendar: calendar)
        } label: {
            HStack(alignment: .center, spacing: CompletionButton.titleSpacing) {
                Capsule()
                    .fill(UserColorStyle(occurrence.event.color))
                    .frame(width: barWidth)
                    .padding(.vertical, 2)
                    .frame(width: circleColumn)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: time)
                        .font(.footnote)
                        .foregroundStyle(.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .typesettingLanguage(locale.language)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            Text(
                verbatim: CalendarEventStrings.accessibilityLabel(
                    title: title, time: time, calendarTitle: occurrence.event.calendarTitle, locale: locale))
        )
        .accessibilityHint(Text("Opens the event in Calendar", tableName: "CalendarEvents"))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("calendar-event-\(occurrence.event.id)")
    }

}

/// Apple's Calendar app, where the rows and Today's timeline open an event.
@MainActor
enum CalendarApp {
    /// Opens the event in Calendar: on iPhone the day at its start, on the Mac the event.
    static func open(_ event: CalendarEvent, openURL: OpenURLAction, calendar: Calendar) {
        #if os(macOS)
        open(event, calendar: calendar) { url, completion in
            // Passed on as it is: a closure written here would belong to the main actor.
            openURL(url, completion: completion)
        } openCalendar: {
            open()
        }
        #else
        guard let url = CalendarEventLink.url(for: event, platform: .iPhone, calendar: calendar) else { return }
        openURL(url)
        #endif
    }

    #if os(macOS)
    /// Opens the event's address with `openURL`, and Calendar itself when nothing takes it.
    ///
    /// The system calls the completion on a background queue, whether or not it opened the
    /// address. So the completion is `@Sendable`, which keeps it off the main actor: one that
    /// belongs to the main actor stops the app there. Only `openCalendar` goes back to it.
    static func open(
        _ event: CalendarEvent, calendar: Calendar,
        openURL: (URL, _ completion: @escaping @Sendable (_ accepted: Bool) -> Void) -> Void,
        openCalendar: @escaping @MainActor () -> Void
    ) {
        guard let url = CalendarEventLink.url(for: event, platform: .mac, calendar: calendar) else {
            openCalendar()
            return
        }
        openURL(url, onURLRefused(openCalendar))
    }

    /// Calendar itself, when it does not answer an event's address.
    static func open() {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") else { return }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
    }
    #endif
}

/// The words of an event's row, from the `CalendarEvents` String Catalog. The keys are
/// ``CalendarEventText/localizationKeys``, checked on Linux.
enum CalendarEventStrings {
    /// The event's title, or "Untitled event".
    static func title(_ event: CalendarEvent, locale: Locale) -> String {
        let title = event.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? String(localized: "Untitled event", table: "CalendarEvents", locale: locale) : title
    }

    /// "All day", "All day · Day 2 of 3", "09:30 – 09:45", "From 22:30", "Until 06:15", with
    /// the times on the viewer's clock.
    static func time(_ line: CalendarEventTimeLine, locale: Locale, calendar: Calendar) -> String {
        let clock = Date.FormatStyle(
            date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        switch line {
        case .allDay:
            return String(localized: "All day", table: "CalendarEvents", locale: locale)
        case let .allDayOfSeveral(position):
            return String(
                localized: "All day · Day \(position.index) of \(position.count)", table: "CalendarEvents",
                locale: locale)
        case let .range(start, end) where end <= start:
            return start.formatted(clock)
        case let .range(start, end):
            let interval = Date.IntervalFormatStyle(
                date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            return (start..<end).formatted(interval)
        case let .from(start):
            return String(localized: "From \(start.formatted(clock))", table: "CalendarEvents", locale: locale)
        case let .until(end):
            return String(localized: "Until \(end.formatted(clock))", table: "CalendarEvents", locale: locale)
        }
    }

    /// "Calendar event: Dentist, 15:00 – 16:00, calendar Personal".
    static func accessibilityLabel(title: String, time: String, calendarTitle: String, locale: Locale) -> String {
        String(
            localized: "Calendar event: \(title), \(time), calendar \(calendarTitle)", table: "CalendarEvents",
            locale: locale)
    }
}

/// Asks the calendar events for the account's days a list shows, whenever they change:
/// the day, the account's day start, the zone or the last day.
struct CalendarEventDays: ViewModifier {
    let model: CalendarEventsModel?
    let lastDay: CalendarDay

    @Environment(\.calendar) private var calendar
    @Environment(\.accountDayStartMinutes) private var dayStartMinutes

    private struct Request: Hashable {
        var lastDay: CalendarDay
        var dayStartMinutes: Int
        var zone: String
        var isEnabled: Bool
    }

    func body(content: Content) -> some View {
        content.task(
            id: Request(
                lastDay: lastDay, dayStartMinutes: dayStartMinutes, zone: calendar.timeZone.identifier,
                isEnabled: model?.preferences.isEnabled ?? false)
        ) {
            await model?.show(through: lastDay, dayStartMinutes: dayStartMinutes, calendar: calendar)
        }
    }
}

extension View {
    /// Reads the calendar events through `lastDay` (from the account's today) for this list.
    func calendarEventDays(_ model: CalendarEventsModel?, through lastDay: CalendarDay) -> some View {
        modifier(CalendarEventDays(model: model, lastDay: lastDay))
    }
}

/// A day's events as rows of a task list, above the day's tasks: on iPhone with the task
/// rows' insets, on the Mac out of the list's selection (an event is not a task: Space,
/// ⌘A and the context menu never reach it).
struct CalendarEventListRows: View {
    let occurrences: [CalendarEventOccurrence]

    var body: some View {
        ForEach(occurrences) { occurrence in
            CalendarEventRow(occurrence: occurrence)
                #if os(iOS)
                // The list's own side margins, as the task rows have (design review L-2).
                .listRowInsets(.vertical, 6)
                #else
                .selectionDisabled()
                #endif
        }
    }
}
