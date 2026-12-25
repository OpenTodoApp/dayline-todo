import Foundation

/// When a task is due, as defined in docs/server-contract.md ("Due date, time and
/// time zone").
///
/// Wire format: `{"date": "YYYY-MM-DD", "time": "HH:MM"?, "tz": "Area/City"?}`. The
/// `Codable` conformance uses exactly that shape.
///
/// - **All-day** (`time == nil`): a calendar date, always floating. There is no
///   all-day flag on the server; ``isAllDay`` is computed.
/// - **Floating timed** (`time` set, no zone): the same date and wall-clock time
///   wherever it is viewed.
/// - **Zoned** (`time` and `timeZoneIdentifier` set): the instant at that wall time in
///   that zone. A zone is only allowed together with a time; the initialiser drops it
///   otherwise, as the server does when the time is cleared.
public struct Due: Hashable, Sendable, Codable {
    /// The calendar date (`date`). Per server-contract.md.
    public var date: CalendarDay
    /// The wall-clock time (`time`), or `nil` for an all-day due. Per server-contract.md.
    public var time: WallTime?
    /// IANA zone (`tz`), only together with `time`. Per server-contract.md.
    public var timeZoneIdentifier: String?

    public init(date: CalendarDay, time: WallTime? = nil, timeZoneIdentifier: String? = nil) {
        self.date = date
        self.time = time
        self.timeZoneIdentifier = time == nil ? nil : timeZoneIdentifier
    }

    /// An all-day due on a calendar date.
    public static func allDay(_ date: CalendarDay) -> Due {
        Due(date: date)
    }

    /// An all-day due on a calendar date.
    public static func allDay(year: Int, month: Int, day: Int) -> Due {
        Due(date: CalendarDay(year: year, month: month, day: day))
    }

    /// A floating timed due: the same date and wall time in every zone.
    public static func floating(_ date: CalendarDay, hour: Int, minute: Int = 0) -> Due {
        Due(date: date, time: WallTime(hour: hour, minute: minute))
    }

    /// A zoned due: the instant at `hour:minute` on `date` in `timeZone`.
    public static func zoned(_ date: CalendarDay, hour: Int, minute: Int = 0, timeZone: TimeZone) -> Due {
        Due(date: date, time: WallTime(hour: hour, minute: minute), timeZoneIdentifier: timeZone.identifier)
    }

    /// `true` when the due has no time.
    public var isAllDay: Bool { time == nil }

    /// `true` when the due has a time and a zone.
    public var isZoned: Bool { time != nil && timeZoneIdentifier != nil }

    /// The zone `timeZoneIdentifier` names, if it is known on this device.
    public var timeZone: TimeZone? {
        timeZoneIdentifier.flatMap(TimeZone.init(identifier:))
    }

    /// The exact instant of a zoned due, resolved with the zone's rules on that date:
    /// a time inside a spring-forward gap becomes the first valid instant after the
    /// gap, an autumn overlap resolves to its first occurrence (server-contract.md).
    /// `nil` for all-day and floating dues, or an unknown zone.
    public var zonedInstant: Date? {
        guard let time, let zone = timeZone else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.resolve(date, time)
    }

    /// The date and time as seen by a viewer using `calendar` (the user's calendar and
    /// zone). Floating values are used as they are; a zoned value is converted to the
    /// viewer's zone first (server-contract.md, "Today bucketing"). The date is Gregorian
    /// whatever `calendar` is (``Foundation/Calendar/storage``).
    public func local(in calendar: Calendar) -> (date: CalendarDay, time: WallTime?) {
        guard let instant = zonedInstant else { return (date, time) }
        let c = calendar.storage.dateComponents([.year, .month, .day, .hour, .minute], from: instant)
        return (
            CalendarDay(year: c.year ?? date.year, month: c.month ?? date.month, day: c.day ?? date.day),
            WallTime(hour: c.hour ?? 0, minute: c.minute ?? 0)
        )
    }

    private enum CodingKeys: String, CodingKey {
        case date, time, tz
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            date: try container.decode(CalendarDay.self, forKey: .date),
            time: try container.decodeIfPresent(WallTime.self, forKey: .time),
            timeZoneIdentifier: try container.decodeIfPresent(String.self, forKey: .tz)
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(date, forKey: .date)
        try container.encodeIfPresent(time, forKey: .time)
        try container.encodeIfPresent(timeZoneIdentifier, forKey: .tz)
    }
}

/// A calendar date (year, month, day), without a time or a time zone.
/// Encodes as `"YYYY-MM-DD"`, the server's date format.
public struct CalendarDay: Hashable, Sendable, Codable, Comparable, CustomStringConvertible {
    public var year: Int
    public var month: Int
    public var day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    /// The day that contains `date` in `calendar`'s time zone. Always Gregorian, the
    /// server's date format: of `calendar` only the time zone counts
    /// (``Foundation/Calendar/storage``).
    public init(_ date: Date, in calendar: Calendar) {
        let c = calendar.storage.dateComponents([.year, .month, .day], from: date)
        self.init(year: c.year ?? 0, month: c.month ?? 0, day: c.day ?? 0)
    }

    /// Parses `"YYYY-MM-DD"`. Returns `nil` for any other format or a date that does
    /// not exist.
    public init?(_ string: String) {
        // Read fixed-width ASCII fields without splitting the string for every task row.
        let bytes = string.utf8
        guard bytes.count == 10 else { return nil }
        var value = 0
        for (index, byte) in bytes.enumerated() {
            if index == 4 || index == 7 {
                guard byte == UInt8(ascii: "-") else { return nil }
            } else if byte == UInt8(ascii: "+") && (index == 0 || index == 5 || index == 8) {
                // Preserve the leading "+" accepted by Int on a fixed-width field.
                value *= 10
            } else {
                let digit = byte &- UInt8(ascii: "0")
                guard digit < 10 else { return nil }
                value = value * 10 + Int(digit)
            }
        }
        self.init(year: value / 10_000, month: value / 100 % 100, day: value % 100)
        guard isValid else { return nil }
    }

    /// `true` when this date exists in the Gregorian calendar.
    public var isValid: Bool {
        // Use Foundation for historical dates and years outside the four-digit format.
        // Modern date-only values need no midnight or daylight-saving resolution.
        if Self.countedYears.contains(year) { return isCounted }
        guard let start = start(in: Calendar.utcGregorian) else { return false }
        return CalendarDay(start, in: Calendar.utcGregorian) == self
    }

    /// Midnight at the start of this day in `calendar`'s time zone.
    public func start(in calendar: Calendar) -> Date? {
        calendar.resolve(self, WallTime(hour: 0, minute: 0))
    }

    /// The instant of this day at `time` in `calendar`'s time zone; noon unless given, which
    /// names the same day whatever the zone's rules do at midnight. Use it, never
    /// `DateComponents` with the user's calendar, to hand a stored day to a formatter or a
    /// date picker: a Buddhist calendar reads the year 2026 as 1483.
    public func instant(at time: WallTime = WallTime(hour: 12), in calendar: Calendar) -> Date? {
        calendar.resolve(self, time)
    }

    /// The day `days` days after this one (negative for earlier days).
    ///
    /// From 1583 to 9999 this is an addition of day numbers. Foundation's calendar answers the
    /// rest: a date that does not exist, and a start or a result outside those years.
    public func adding(days: Int) -> CalendarDay {
        if let number = countedDayNumber {
            // The range also keeps `init(dayNumber:)` from overflowing.
            let (moved, overflow) = number.addingReportingOverflow(days)
            if !overflow, Self.countedDayNumbers.contains(moved) { return CalendarDay(dayNumber: moved) }
        }
        return calendarAdding(days: days)
    }

    /// Whole days from this day to `other` (positive when `other` is later). Counted or asked
    /// as in ``adding(days:)``.
    public func days(until other: CalendarDay) -> Int {
        if let first = countedDayNumber, let last = other.countedDayNumber { return last - first }
        return calendarDays(until: other)
    }

    // The calendar's answers. Kept out of line: a function with Foundation's `Date` and `Calendar`
    // in it makes room for them on every call, which takes longer than counting does.

    @inline(never)
    private func calendarAdding(days: Int) -> CalendarDay {
        let calendar = Calendar.utcGregorian
        guard let start = start(in: calendar),
              let moved = calendar.date(byAdding: .day, value: days, to: start)
        else { return self }
        return CalendarDay(moved, in: calendar)
    }

    @inline(never)
    private func calendarDays(until other: CalendarDay) -> Int {
        let calendar = Calendar.utcGregorian
        guard let a = start(in: calendar), let b = other.start(in: calendar) else { return 0 }
        return calendar.dateComponents([.day], from: a, to: b).day ?? 0
    }

    /// The years with plain Gregorian rules: from the first full year after the change from the
    /// Julian calendar in October 1582, which Foundation's calendar follows and `dayNumber`
    /// does not, to the last year with four digits.
    private static let countedYears = 1583...9999

    private static let countedDayNumbers: ClosedRange<Int> = {
        let first = CalendarDay(year: countedYears.lowerBound, month: 1, day: 1)
        let last = CalendarDay(year: countedYears.upperBound, month: 12, day: 31)
        return first.dayNumber...last.dayNumber
    }()

    /// `true` when this date exists and is in ``countedYears``.
    private var isCounted: Bool {
        Self.countedYears.contains(year) && (1...12).contains(month)
            && day >= 1 && day <= Self.length(ofMonth: month, year: year)
    }

    private var countedDayNumber: Int? { isCounted ? dayNumber : nil }

    public static func < (lhs: CalendarDay, rhs: CalendarDay) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    public var description: String {
        String(year).leftPadded(to: 4) + "-" + String(month).leftPadded(to: 2) + "-"
            + String(day).leftPadded(to: 2)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let string = try container.decode(String.self)
        guard let value = CalendarDay(string) else {
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "Expected a date as YYYY-MM-DD")
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

/// A wall-clock time (hour 0–23, minute 0–59). Encodes as `"HH:MM"`, the server's
/// time format.
public struct WallTime: Hashable, Sendable, Codable, Comparable, CustomStringConvertible {
    public var hour: Int
    public var minute: Int

    public init(hour: Int, minute: Int = 0) {
        self.hour = hour
        self.minute = minute
    }

    /// Parses `"HH:MM"` (00:00–23:59).
    public init?(_ string: String) {
        let parts = string.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count == 2, parts[1].count == 2,
              let h = Int(parts[0]), let m = Int(parts[1]), (0...23).contains(h), (0...59).contains(m)
        else { return nil }
        self.init(hour: h, minute: m)
    }

    public static func < (lhs: WallTime, rhs: WallTime) -> Bool {
        (lhs.hour, lhs.minute) < (rhs.hour, rhs.minute)
    }

    public var description: String {
        String(hour).leftPadded(to: 2) + ":" + String(minute).leftPadded(to: 2)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let string = try container.decode(String.self)
        guard let value = WallTime(string) else {
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "Expected a time as HH:MM")
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

extension Calendar {
    static let utcGregorian: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? TimeZone(secondsFromGMT: 0) ?? .current
        return calendar
    }()

    /// The instant of `day` at `time` in this calendar's zone, with the server's DST
    /// rules: a time in a spring-forward gap becomes the first valid instant after the
    /// gap; an autumn overlap resolves to its first occurrence. `day` is Gregorian, so the
    /// fields are read with ``storage``.
    func resolve(_ day: CalendarDay, _ time: WallTime) -> Date? {
        let calendar = storage
        let wanted = DateComponents(year: day.year, month: day.month, day: day.day,
                                    hour: time.hour, minute: time.minute)
        guard var instant = calendar.date(from: wanted) else { return nil }
        let fields: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute]
        func matches(_ date: Date) -> Bool {
            let c = calendar.dateComponents(fields, from: date)
            return c.year == day.year && c.month == day.month && c.day == day.day
                && c.hour == time.hour && c.minute == time.minute
        }
        if matches(instant) {
            // Overlap: prefer an earlier instant with the same wall time.
            for offset in [-7_200.0, -3_600.0, -1_800.0] {
                let earlier = instant.addingTimeInterval(offset)
                if matches(earlier) { instant = earlier; break }
            }
            return instant
        }
        // Gap: the wall time does not exist; use the transition that skipped it.
        if let transition = timeZone.nextDaylightSavingTimeTransition(
            after: instant.addingTimeInterval(-86_400)),
            transition <= instant.addingTimeInterval(86_400)
        {
            return transition
        }
        return instant
    }
}

extension String {
    fileprivate func leftPadded(to length: Int) -> String {
        count >= length ? self : String(repeating: "0", count: length - count) + self
    }
}
