import Foundation
import OpenTodoModel
import Testing

/// `CalendarDay.adding(days:)` and `days(until:)` count days without a `Calendar` from 1583 to
/// 9999 and leave everything else to it. Both ways give the answers the calendar gives alone.
@Suite("Calendar day arithmetic")
struct CalendarDayArithmeticTests {
    /// The calendar's answers: midnight in UTC, moved and compared by Foundation.
    private enum FoundationCalendar {
        static let calendar: Calendar = {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 0)!
            return calendar
        }()

        static func adding(_ days: Int, to day: CalendarDay) -> CalendarDay {
            guard let start = day.start(in: calendar),
                let moved = calendar.date(byAdding: .day, value: days, to: start)
            else { return day }
            return CalendarDay(moved, in: calendar)
        }

        static func days(from first: CalendarDay, to last: CalendarDay) -> Int {
            guard let start = first.start(in: calendar), let end = last.start(in: calendar) else { return 0 }
            return calendar.dateComponents([.day], from: start, to: end).day ?? 0
        }
    }

    private static func day(_ year: Int, _ month: Int, _ day: Int) -> CalendarDay {
        CalendarDay(year: year, month: month, day: day)
    }

    /// The next date by the length of the months, the way one reads a printed calendar.
    private static func dayAfter(_ day: CalendarDay) -> CalendarDay {
        let isLeapYear = day.year % 4 == 0 && (day.year % 100 != 0 || day.year % 400 == 0)
        let length = [31, isLeapYear ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][day.month - 1]
        if day.day < length { return self.day(day.year, day.month, day.day + 1) }
        return day.month < 12 ? self.day(day.year, day.month + 1, 1) : self.day(day.year + 1, 1, 1)
    }

    @Test("Every day from 1583 to 2400, one step and the whole way, forwards and backwards")
    func everyDay() {
        let first = Self.day(1583, 1, 1)
        var day = first
        var count = 0
        // One expectation for all days: one for each of them would take most of the test's time.
        var wrong: [String] = []
        while day.year <= 2400, wrong.count < 5 {
            let next = Self.dayAfter(day)
            if day.adding(days: 1) != next || next.adding(days: -1) != day || day.days(until: next) != 1
                || first.adding(days: count) != day || day.adding(days: -count) != first
                || first.days(until: day) != count || day.days(until: first) != -count
            {
                wrong.append("\(day), \(count) days after \(first)")
            }
            day = next
            count += 1
        }
        #expect(wrong.isEmpty)
        #expect(count == 298_769)
    }

    @Test("The calendar gives the same answers up to the year 9999, and across both ends")
    func sameAsCalendar() {
        let steps = [
            -3_100_000, -400_000, -146_097, -36_525, -1_461, -366, -365, -31, -1, 0, 1, 28, 30, 365, 366, 1_461, 36_524,
            146_097, 400_000, 3_100_000,
        ]
        var wrong: [String] = []
        // 997 is a prime: the days fall in every month and in every part of the leap cycles.
        for offset in stride(from: 0, through: 3_074_245, by: 997) where wrong.count < 5 {
            let day = FoundationCalendar.adding(offset, to: Self.day(1583, 1, 1))
            for step in steps {
                let moved = FoundationCalendar.adding(step, to: day)
                if day.adding(days: step) != moved
                    || day.days(until: moved) != FoundationCalendar.days(from: day, to: moved)
                    || moved.days(until: day) != FoundationCalendar.days(from: moved, to: day)
                {
                    wrong.append("\(day) and \(step) days")
                }
            }
        }
        #expect(wrong.isEmpty)
    }

    @Test(
        "Leap years, months and the turn of the year",
        arguments: [
            (day(2028, 2, 28), 1, day(2028, 2, 29)), (day(2028, 2, 29), 1, day(2028, 3, 1)),
            (day(2026, 2, 28), 1, day(2026, 3, 1)), (day(2028, 2, 29), 365, day(2029, 2, 28)),
            (day(2028, 2, 29), 1_461, day(2032, 2, 29)),
            // Of the full centuries only every fourth is a leap year.
            (day(1900, 2, 28), 1, day(1900, 3, 1)), (day(2000, 2, 28), 1, day(2000, 2, 29)),
            (day(2100, 2, 28), 1, day(2100, 3, 1)), (day(2400, 2, 28), 1, day(2400, 2, 29)),
            (day(1900, 3, 1), 36_525, day(2000, 3, 1)), (day(2000, 3, 1), 36_524, day(2100, 3, 1)),
            (day(1999, 12, 31), 1, day(2000, 1, 1)), (day(2026, 12, 31), 1, day(2027, 1, 1)),
            (day(2026, 12, 25), 7, day(2027, 1, 1)), (day(2026, 4, 30), 1, day(2026, 5, 1)),
            (day(2026, 12, 25), 0, day(2026, 12, 25)),
        ])
    func examples(_ earlier: CalendarDay, _ count: Int, _ later: CalendarDay) {
        #expect(earlier.adding(days: count) == later)
        #expect(later.adding(days: -count) == earlier)
        #expect(earlier.days(until: later) == count)
        #expect(later.days(until: earlier) == -count)
    }

    @Test("At both ends the calendar takes over without a gap")
    func ends() {
        // Foundation's calendar goes from the Julian 4 October 1582 to the Gregorian 15 October.
        #expect(Self.day(1583, 1, 1).adding(days: -1) == Self.day(1582, 12, 31))
        #expect(Self.day(1582, 12, 31).adding(days: 1) == Self.day(1583, 1, 1))
        #expect(Self.day(1583, 1, 1).adding(days: -79) == Self.day(1582, 10, 4))
        #expect(Self.day(1582, 10, 4).days(until: Self.day(1582, 10, 15)) == 1)
        #expect(Self.day(1582, 10, 4).days(until: Self.day(1583, 1, 1)) == 79)
        #expect(Self.day(1583, 1, 1).days(until: Self.day(1582, 10, 4)) == -79)

        #expect(Self.day(9999, 12, 31).adding(days: 1) == Self.day(10_000, 1, 1))
        #expect(Self.day(10_000, 1, 1).adding(days: -1) == Self.day(9999, 12, 31))
        #expect(Self.day(9999, 12, 31).days(until: Self.day(10_000, 1, 1)) == 1)
        #expect(Self.day(1583, 1, 1).days(until: Self.day(9999, 12, 31)) == 3_074_245)
        #expect(Self.day(1583, 1, 1).adding(days: 3_074_245) == Self.day(9999, 12, 31))
    }

    @Test(
        "A date that does not exist is still read as the calendar reads it",
        arguments: [
            day(2026, 2, 29), day(2026, 2, 30), day(1900, 2, 29), day(2026, 4, 31), day(2026, 1, 0), day(2026, 1, -5),
            day(2026, 0, 1), day(2026, 13, 1), day(2026, -3, 40), day(1582, 10, 10), day(0, 1, 1), day(-1, 6, 15),
            // Day numbers alone would be wrong here: they only reach a little past the twelve months.
            day(2026, 15, 1), day(2026, 99, 31), day(2026, -12, 1), day(9999, 25, 1),
        ])
    func impossibleDates(_ impossible: CalendarDay) {
        let today = Self.day(2026, 12, 25)
        for step in [-400, -1, 0, 1, 400] {
            #expect(impossible.adding(days: step) == FoundationCalendar.adding(step, to: impossible))
        }
        #expect(impossible.days(until: today) == FoundationCalendar.days(from: impossible, to: today))
        #expect(today.days(until: impossible) == FoundationCalendar.days(from: today, to: impossible))
        #expect(impossible.days(until: impossible) == 0)
    }

    @Test("30 February is 2 March")
    func normalizedDate() {
        #expect(Self.day(2026, 2, 30).adding(days: 0) == Self.day(2026, 3, 2))
        #expect(Self.day(2026, 2, 30).days(until: Self.day(2026, 3, 1)) == -1)
    }

    @Test(
        "A number of days no date can hold neither traps nor gives another answer",
        arguments: [
            // The day numbers reach from about -141,000 to 2,933,000: just past and just before the overflow.
            Int.max, Int.max - 100_000, Int.max - 3_000_000, Int.max / 4, Int(Int32.max),
            Int.min, Int.min + 100_000, Int.min + 3_000_000, Int.min / 4, Int(Int32.min),
        ])
    func hugeSteps(_ step: Int) {
        for day in [Self.day(1583, 1, 1), Self.day(2026, 12, 25), Self.day(9999, 12, 31), Self.day(2026, 2, 30)] {
            #expect(day.adding(days: step) == FoundationCalendar.adding(step, to: day))
        }
    }
}
