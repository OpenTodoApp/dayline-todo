import Foundation

/// The account's day start (`user_prefs.day_start`): when a new day begins, and the one
/// rule every "today" of this client follows (issues #139, #218).
///
/// "The day start `day_start` … is read on each device as a rule for which calendar day is
/// "today"" (upstream docs/sync.md v1.15.0, "Date and time preferences"); with 04:00, at
/// 01:30 Thursday it is still Wednesday (docs/server-contract.md, "Day start").
///
/// **The rule.** The account's day `D` runs from ``start(of:in:)`` of `D` up to the start
/// of the next day: `D` at the day start on the wall clock of `calendar`'s zone. An
/// instant before the day start belongs to the previous day. The lists, the due labels,
/// the When picker, completed today and the Completed list's day headings all ask this
/// type, so they never disagree about which day it is. Of `calendar` only the time zone
/// counts: days are Gregorian (``Foundation/Calendar/storage``).
///
/// **Daylight saving.** Everything is worked out on the wall clock with `Calendar`, never
/// by subtracting seconds, so a 23- or 25-hour day still starts at the day start: on the
/// spring-forward Sunday in Berlin a 04:30 day start is 04:30 summer time. A day start
/// that falls into a spring-forward gap (02:30 in New York) starts the day at the first
/// instant after the gap; in an autumn overlap the first occurrence starts it, and the day
/// does not turn back when the clock repeats the hour.
public struct DayStart: Hashable, Sendable {
    /// The latest day start the server allows: "`"HH:MM"` from `"00:00"` to `"06:00"`"
    /// (docs/sync.md, "Schema (v1)").
    public static let latestMinutes = 6 * 60
    /// Midnight: the calendar day, as without a day start.
    public static let midnight = DayStart(minutes: 0)

    /// The server's HH:MM preference, defaulting to midnight when malformed.
    package static func parseMinutes(_ text: String) -> Int {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count == 2, parts[1].count == 2,
            let hour = Int(parts[0]), let minute = Int(parts[1]),
            (0...23).contains(hour), (0...59).contains(minute)
        else { return 0 }
        let minutes = hour * 60 + minute
        return minutes <= latestMinutes ? minutes : 0
    }

    /// Minutes after midnight, 0…360.
    public let minutes: Int

    /// - Parameter minutes: Minutes after midnight; outside 0…360 reads as midnight, as
    ///   upstream reads an out-of-range `day_start`.
    public init(minutes: Int) {
        self.minutes = (0...Self.latestMinutes).contains(minutes) ? minutes : 0
    }

    /// The wall time the day starts at.
    public var wallTime: WallTime { WallTime(hour: minutes / 60, minute: minutes % 60) }

    /// When the account's `day` begins in `calendar`'s zone: `day` at the day start.
    public func start(of day: CalendarDay, in calendar: Calendar) -> Date? {
        calendar.resolve(day, wallTime)
    }

    /// The account's day `instant` belongs to in `calendar`'s zone.
    public func day(of instant: Date, in calendar: Calendar) -> CalendarDay {
        let parts = calendar.storage.dateComponents([.year, .month, .day, .hour, .minute], from: instant)
        let date = CalendarDay(year: parts.year ?? 0, month: parts.month ?? 0, day: parts.day ?? 0)
        let wall = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        // At or after the day start on the wall clock, the day has begun.
        guard wall < minutes else { return date }
        // Before it on the wall clock: the previous day, unless the clock went back after the
        // day began (an autumn overlap that repeats the day start).
        if let start = start(of: date, in: calendar), instant >= start { return date }
        return date.adding(days: -1)
    }

    /// The account's day that `instant` belongs to, from its start up to the start of the
    /// next day. At least one second long, whatever the zone does.
    public func interval(containing instant: Date, in calendar: Calendar) -> Range<Date> {
        let day = day(of: instant, in: calendar)
        let lower = start(of: day, in: calendar) ?? instant
        let upper = start(of: day.adding(days: 1), in: calendar) ?? lower
        return lower..<max(upper, lower.addingTimeInterval(1))
    }

    /// `instant` moved back by the day start on the wall clock: an instant whose calendar
    /// day in `calendar` is the account's day of `instant` (``day(of:in:)``). Rules that
    /// only ask which calendar day "now" falls on (``TodayBucketing``, ``UpcomingGrouping``,
    /// ``OpenTaskCounts``, the due labels) take this in place of `now`. With 04:30, 02:00
    /// on Thursday becomes 21:30 on Wednesday; 09:00 becomes 04:30.
    public func accountTime(_ instant: Date, in calendar: Calendar) -> Date {
        guard minutes > 0 else { return instant }
        let day = day(of: instant, in: calendar)
        let parts = calendar.dateComponents([.hour, .minute, .second, .nanosecond], from: instant)
        let minutesPerDay = 24 * 60
        let wall = ((parts.hour ?? 0) * 60 + (parts.minute ?? 0) - minutes + minutesPerDay) % minutesPerDay
        let seconds = Double(parts.second ?? 0) + Double(parts.nanosecond ?? 0) / 1_000_000_000
        guard let shifted = calendar.resolve(day, WallTime(hour: wall / 60, minute: wall % 60)) else {
            return instant
        }
        let moved = shifted.addingTimeInterval(seconds)
        if CalendarDay(moved, in: calendar) == day { return moved }
        // The moved-back wall time does not exist on that day: any instant of it will do.
        return CalendarDay(shifted, in: calendar) == day ? shifted : (day.start(in: calendar) ?? instant)
    }
}
