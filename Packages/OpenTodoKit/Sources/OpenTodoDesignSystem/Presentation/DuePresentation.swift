import Foundation
import OpenTodoModel

/// The text of a due date as ``DueLabel`` shows it. Pure, so it is tested on Linux.
///
/// Rules (docs/design.md, docs/server-contract.md "Today bucketing"):
/// - Days are compared in the viewer's calendar and zone (`calendar`), exactly like
///   ``TodayBucketing``: a zoned due is converted to the viewer's zone first, all-day
///   and floating dues use their stored date and time as they are.
/// - "Today" is the account's day (``DayStart``, `user_prefs.day_start`), as in the Today
///   list: with 04:30, at 02:00 on Thursday a due on Wednesday still reads "Today" and a
///   due on Tuesday "Overdue since yesterday" (issue #218).
/// - Overdue is always said in words: "Overdue since yesterday", "Overdue for 3 days".
///   Colour is only added on top (``isOverdue``).
/// - All-day dues show only the day ("Today"); timed dues add the time in the
///   locale's format ("Today, 18:00" or "Today, 6:00 PM").
/// - A zoned due whose wall time differs in the viewer's zone also carries
///   ``timeZoneHint`` with the original time and place ("06:00 in Tokyo"). The place
///   is the system's localized city name of the zone ("Tokio" in German).
/// - A list that already names the day (Today, a day under Upcoming) passes it as
///   `omittingDay`: a due on that day then shows only its time ("18:00"), and an
///   all-day due on it is ``isImpliedByContext`` (the row shows no date at all).
///   Overdue is still said in words.
/// - Completed tasks are never called overdue; their past dates read "Yesterday" or
///   as a date.
/// - ``shortText`` is a shorter form for a task row too narrow for ``text`` on one line
///   (iPhone Duo's cover display, large text): "Thu" for "Thursday", "13 Mar" for
///   "Fri 13 Mar", "3 days overdue" for "Overdue for 3 days". Overdue stays in words.
///   VoiceOver always reads the full text.
public struct DuePresentation: Hashable, Sendable {
    /// The main text, for example "Overdue since yesterday" or "Tomorrow, 09:30".
    public var text: String
    /// A shorter form of ``text`` ("Thu, 09:30", "1 day overdue"), or `nil` when there
    /// is none ("Today", "18:00").
    public var shortText: String?
    /// For a due in another time zone: the original wall time and place.
    public var timeZoneHint: String?
    /// Where the due falls relative to today, in the viewer's calendar.
    public var bucket: DueBucket
    /// `true` when the task is open and due before today. Drives the extra colour.
    public var isOverdue: Bool
    /// A compact visual date beneath the Overdue heading. The spoken date stays explicit.
    public var overdueGroupText: String?
    /// SF Symbol name for the label's icon.
    public var symbolName: String
    /// What VoiceOver reads: "Overdue since yesterday", or "Due: Today, 18:00",
    /// followed by the time zone hint.
    public var accessibilityLabel: String
    /// `true` when the due is an all-day due on `omittingDay` and not overdue: the
    /// list already says the day, so the row leaves the date out.
    public var isImpliedByContext: Bool

    /// - Parameters:
    ///   - due: The due date.
    ///   - now: The current instant. Injected so tests and snapshots are stable.
    ///   - calendar: The viewer's calendar and time zone.
    ///   - locale: Language of the words and format of dates, times and numbers.
    ///   - isCompleted: Whether the task is done; done tasks are never overdue.
    ///   - omittingDay: The day the surrounding list already names (Today, an
    ///     Upcoming day heading), in the viewer's calendar, or `nil`.
    ///   - dayStartMinutes: The account's day start (``DayStart``) in minutes after
    ///     midnight: before it, today is still the previous day. 0 is midnight.
    public init(
        due: Due,
        now: Date,
        calendar: Calendar,
        locale: Locale = .current,
        isCompleted: Bool = false,
        omittingDay: CalendarDay? = nil,
        dayStartMinutes: Int = 0,
        underOverdueHeading: Bool = false
    ) {
        let text = Localizer(locale: locale)
        let local = due.local(in: calendar)
        // The list rules only ask which day "now" is on: the account's day.
        let dayNow = DayStart(minutes: dayStartMinutes).accountTime(now, in: calendar)
        let today = CalendarDay(dayNow, in: calendar)
        let dayOffset = today.days(until: local.date)
        let time = local.time.map { DueFormatting.time($0, calendar: calendar, locale: locale) }

        bucket = TodayBucketing.bucket(for: due, now: dayNow, calendar: calendar)
        isOverdue = bucket == .overdue && !isCompleted
        let onOmittedDay = !isOverdue && omittingDay == local.date
        isImpliedByContext = onOmittedDay && time == nil

        var short: String?
        overdueGroupText = nil
        if isOverdue {
            let days = TodayBucketing.daysOverdue(due, now: dayNow, calendar: calendar)
            self.text = days <= 1 ? text(.overdueSinceYesterday) : text(.overdueForDays, days)
            short = days <= 1 ? text(.overdueShortOneDay) : text(.overdueShortDays, days)
            if underOverdueHeading {
                overdueGroupText = DueFormatting.overdueGroupText(
                    days: days, day: local.date, calendar: calendar, locale: locale)
            }
        } else if onOmittedDay, let time {
            self.text = time
        } else {
            switch (dayOffset, time) {
            case (0, nil): self.text = text(.today)
            case let (0, time?): self.text = text(.todayAtTime, time)
            case (1, nil): self.text = text(.tomorrow)
            case let (1, time?): self.text = text(.tomorrowAtTime, time)
            case (-1, nil): self.text = text(.yesterday)
            case let (-1, time?): self.text = text(.yesterdayAtTime, time)
            default:
                // Within the coming week the weekday is enough; otherwise a short date.
                // The short form abbreviates the weekday, or leaves it out of the date.
                let isThisWeek = (2...6).contains(dayOffset)
                let day = isThisWeek
                    ? DueFormatting.weekday(local.date, calendar: calendar, locale: locale)
                    : DueFormatting.date(local.date, today: today, calendar: calendar, locale: locale)
                let shortDay = isThisWeek
                    ? DueFormatting.shortWeekday(local.date, calendar: calendar, locale: locale)
                    : DueFormatting.shortDate(local.date, today: today, calendar: calendar, locale: locale)
                self.text = time.map { text(.dateAtTime, day, $0) } ?? day
                short = time.map { text(.dateAtTime, shortDay, $0) } ?? shortDay
            }
        }
        // Only a form that is really shorter.
        let fullText = self.text
        shortText = short.flatMap { $0.count < fullText.count ? $0 : nil }

        timeZoneHint = Self.timeZoneHint(for: due, local: local, now: now, calendar: calendar, locale: locale)

        if isOverdue {
            symbolName = "calendar.badge.exclamationmark"
        } else if due.isAllDay {
            symbolName = "calendar"
        } else {
            symbolName = "clock"
        }

        let spoken = isOverdue ? self.text : text(.dueAccessibility, self.text)
        accessibilityLabel = [spoken, timeZoneHint].compactMap { $0 }.joined(separator: ", ")
    }

    /// The text and hint in one line, as ``DueLabel`` shows them.
    public var displayText: String {
        [overdueGroupText ?? text, timeZoneHint].compactMap { $0 }.joined(separator: " · ")
    }

    /// ``shortText`` and the hint in one line, or `nil` when there is no short form.
    /// The time zone hint is kept: the row says it nowhere else.
    public var shortDisplayText: String? {
        guard overdueGroupText == nil else { return nil }
        return shortText.map { [$0, timeZoneHint].compactMap { $0 }.joined(separator: " · ") }
    }

    /// The place an IANA time zone is named after, in `locale`'s language, as in
    /// ``timeZoneHint``: "Asia/Tokyo" → "Tokyo", "Tokio" in German.
    public static func placeName(ofTimeZone identifier: String, locale: Locale, at date: Date) -> String {
        DueFormatting.place(ofZone: identifier, locale: locale, at: date)
    }

    private static func timeZoneHint(
        for due: Due,
        local: (date: CalendarDay, time: WallTime?),
        now: Date,
        calendar: Calendar,
        locale: Locale
    ) -> String? {
        guard due.isZoned, let wallTime = due.time, let identifier = due.timeZoneIdentifier else { return nil }
        // Same wall time in the viewer's zone: the hint would only repeat the text.
        if due.timeZone != nil, local.date == due.date, local.time == wallTime { return nil }
        let time = DueFormatting.time(wallTime, calendar: calendar, locale: locale)
        let place = DueFormatting.place(ofZone: identifier, locale: locale, at: now)
        return Localizer(locale: locale)(.timeInZone, time, place)
    }
}

/// Locale-aware formatting of the calendar values in ``Due``.
///
/// ``CalendarDay`` and ``WallTime`` are wall values, not instants, so they are
/// formatted in UTC from a Gregorian date: no daylight-saving gap can shift them. The
/// viewer's calendar system (for example Buddhist or Japanese) is still used for the
/// output.
enum DueFormatting {
    /// The heading supplies the overdue status. Both due dates and deadlines keep
    /// their distinct symbol and full spoken date.
    static func overdueGroupText(days: Int, day: CalendarDay, calendar: Calendar, locale: Locale) -> String {
        let text = Localizer(locale: locale)
        switch days {
        case ...1: return text(.yesterday)
        case 4...6:
            return text(.overdueGroupSince, shortWeekday(day, calendar: calendar, locale: locale))
        default: return text(.overdueGroupDaysAgo, days)
        }
    }

    /// "18:00" or "6:00 PM", following the locale's 12/24-hour preference.
    static func time(_ time: WallTime, calendar: Calendar, locale: Locale) -> String {
        let instant = utcInstant(CalendarDay(year: 2001, month: 1, day: 1), time)
        return WallDateFormatters.string(from: instant, template: "jmm", calendar: calendar, locale: locale)
    }

    /// "Friday" / "Freitag".
    static func weekday(_ day: CalendarDay, calendar: Calendar, locale: Locale) -> String {
        WallDateFormatters.string(from: utcInstant(day), template: "EEEE", calendar: calendar, locale: locale)
    }

    /// "Fri 13 Mar" / "Fr. 13. März", with the year when it is not the current one.
    static func date(_ day: CalendarDay, today: CalendarDay, calendar: Calendar, locale: Locale) -> String {
        let template = day.year == today.year ? "EEEdMMM" : "EEEdMMMy"
        return WallDateFormatters.string(
            from: utcInstant(day), template: template, calendar: calendar, locale: locale)
    }

    /// "Fri" / "Fr.": the short form of ``weekday(_:calendar:locale:)``.
    static func shortWeekday(_ day: CalendarDay, calendar: Calendar, locale: Locale) -> String {
        WallDateFormatters.string(from: utcInstant(day), template: "EEE", calendar: calendar, locale: locale)
    }

    /// "13 Mar" / "13. März": ``date(_:today:calendar:locale:)`` without the weekday,
    /// with the year when it is not the current one.
    static func shortDate(_ day: CalendarDay, today: CalendarDay, calendar: Calendar, locale: Locale) -> String {
        let template = day.year == today.year ? "dMMM" : "dMMMy"
        return WallDateFormatters.string(
            from: utcInstant(day), template: template, calendar: calendar, locale: locale)
    }

    /// A readable place for an IANA zone in `locale`'s language, from the system's
    /// time-zone names (CLDR exemplar city): "Asia/Tokyo" → "Tokyo" in English,
    /// "Tokio" in German; "Europe/Kyiv" → "Kyiv" / "Kiew".
    ///
    /// Zones without a city use the short localized GMT format at `date`
    /// ("Etc/GMT+5" → "GMT-5"), or "UTC" at offset zero. Unknown identifiers fall back to the identifier's last
    /// part with spaces ("America/Argentina/Buenos_Aires" → "Buenos Aires").
    ///
    /// `Date.FormatStyle`, not `DateFormatter`: on Linux, `DateFormatter` crashes for
    /// alias identifiers such as "Europe/Kiev".
    static func place(ofZone identifier: String, locale: Locale, at date: Date) -> String {
        let fallback = (identifier.split(separator: "/").last.map(String.init) ?? identifier)
            .replacingOccurrences(of: "_", with: " ")
        guard let zone = TimeZone(identifier: identifier) else { return fallback }
        let style = Date.FormatStyle(locale: locale, timeZone: zone)
        if identifier.contains("/"), !identifier.hasPrefix("Etc/") {
            let city = date.formatted(style.timeZone(.exemplarLocation))
            if !city.isEmpty, city != unknownCity(locale, at: date) { return city }
        }
        // "UTC" reads better than the GMT format's bare "GMT".
        if zone.secondsFromGMT(for: date) == 0 { return "UTC" }
        let offset = date.formatted(style.timeZone(.localizedGMT(.short)))
        return offset.isEmpty ? fallback : offset
    }

    /// What the system calls a zone without a known city ("Unknown City" /
    /// "Unbekannt"), so it is never shown.
    private static func unknownCity(_ locale: Locale, at date: Date) -> String {
        date.formatted(Date.FormatStyle(locale: locale, timeZone: utc).timeZone(.exemplarLocation))
    }

    private static func utcInstant(_ day: CalendarDay, _ time: WallTime = WallTime(hour: 12)) -> Date {
        let components = DateComponents(
            year: day.year, month: day.month, day: day.day, hour: time.hour, minute: time.minute)
        return utcGregorian.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    private static let utc = TimeZone(identifier: "UTC") ?? TimeZone(secondsFromGMT: 0) ?? .current

    private static let utcGregorian: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        return calendar
    }()
}
