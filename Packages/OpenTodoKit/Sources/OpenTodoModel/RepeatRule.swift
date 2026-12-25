import Foundation

/// A repeat rule as OpenTodo stores it in a task's `recurrence` (issue #312): a short
/// English phrase, `every <pattern> [after completion] [until YYYY-MM-DD | for N times]`.
///
/// Written from upstream's documentation, not its code (upstream is AGPL, docs/design.md):
/// docs/recurrence.md v1.15.0, "Grammar", "Completion-relative rules", "End conditions",
/// "Rules older devices read" and "A rule set on a task without a due date gives it one".
/// The server and the web app compute the dates; this client only reads a typed rule,
/// stores its canonical form, finds the first date for an undated task and writes the
/// form a 1.0 client reads.
///
/// - Rules are case-insensitive, extra whitespace is ignored, at most 200 characters.
/// - The canonical form is "lowercase, single spaces, weekday names spelled out, ordinals
///   with the correct suffix": `Every  2nd  Tuesday` is stored as `every 2nd tuesday`;
///   `every week on tuesday` as `every tuesday`; `every first weekday` as
///   `every 1st weekday`; `every 2nd monday in oct` as `every 2nd monday of october`.
public struct RepeatRule: Hashable, Sendable {
    /// What repeats.
    public enum Pattern: Hashable, Sendable {
        /// `every day`, `every 3 weeks`, `every 6 months`, `every 2 years` (1–999).
        case interval(Int, Unit)
        /// `every weekday`: Monday to Friday.
        case workdays
        /// `every monday`, `every mon, wed, fri`, `every 2 weeks on saturday`: ISO weekdays
        /// (1 = Monday … 7 = Sunday), every `weeks` weeks (1 = every week).
        case weekdays(Set<Int>, weeks: Int)
        /// `every 15th`: that day of each month, the last day in shorter months.
        case dayOfMonth(Int)
        /// `every last day`.
        case lastDayOfMonth
        /// `every 2nd weekday`, `every last weekday`: the n-th Monday-to-Friday of each
        /// month (1–4, or -1 for the last).
        case workdayOfMonth(Int)
        /// `every 2nd tuesday`, `every last friday`; with a month (1–12) once a year,
        /// `every last sunday of march`. Ordinal 1–4, or -1 for the last.
        case weekdayOfMonth(Int, weekday: Int, month: Int?)
    }

    /// The unit of an interval.
    public enum Unit: String, Hashable, Sendable, CaseIterable {
        case day, week, month, year
    }

    /// How a series ends.
    public enum End: Hashable, Sendable {
        case never
        /// `until YYYY-MM-DD`: no occurrence after that date.
        case until(CalendarDay)
        /// `for N times` (1–10,000 occurrences in total).
        case count(Int)
    }

    /// Why a text is not a rule.
    public enum ParseError: Error, Hashable, Sendable {
        /// Longer than ``maximumLength`` characters.
        case tooLong
        /// Does not start with `every`.
        case missingEvery
        /// A word the grammar does not expect there.
        case unexpected(String)
        /// Nothing after `every`, or a list or phrase that stops early.
        case incomplete
        /// A number out of range: an interval over 999, an ordinal weekday over the 4th, a
        /// count over 10,000.
        case outOfRange(String)
        /// `after completion` on a rule that is not a day, week, month or year interval.
        case afterCompletionNeedsInterval
    }

    public static let maximumLength = 200
    static let maximumInterval = 999
    static let maximumCount = 10_000

    public var pattern: Pattern
    /// `after completion`: counted from the day the task is completed (intervals only).
    public var afterCompletion: Bool
    public var end: End

    public init(_ pattern: Pattern, afterCompletion: Bool = false, end: End = .never) {
        self.pattern = pattern
        self.afterCompletion = afterCompletion
        self.end = end
    }

    // MARK: - Reading

    /// The rule `text` means.
    /// - Throws: ``ParseError``.
    public init(parsing text: String) throws(ParseError) {
        guard text.count <= Self.maximumLength else { throw .tooLong }
        var reader = Reader(text)
        guard reader.take() == "every" else { throw .missingEvery }
        pattern = try reader.pattern()
        afterCompletion = false
        end = .never
        if reader.peek() == "after" {
            reader.skip()
            guard reader.take() == "completion" else { throw .unexpected(reader.previous ?? "") }
            guard case .interval = pattern else { throw .afterCompletionNeedsInterval }
            afterCompletion = true
        }
        if reader.peek() == "until" {
            reader.skip()
            guard let word = reader.take() else { throw .incomplete }
            guard let day = CalendarDay(word) else { throw .unexpected(word) }
            end = .until(day)
        } else if reader.peek() == "for" {
            reader.skip()
            guard let word = reader.take(), let count = Self.positive(word, maximum: Self.maximumCount) else {
                throw .outOfRange(reader.previous ?? "")
            }
            guard let unit = reader.take(), unit == "times" || unit == "time" else { throw .incomplete }
            end = .count(count)
        }
        if let rest = reader.peek() { throw .unexpected(rest) }
    }

    /// `text` as a rule, or `nil` when it is not one.
    public static func parse(_ text: String) -> RepeatRule? {
        try? RepeatRule(parsing: text)
    }

    // MARK: - Writing

    /// The canonical form, the text that is stored.
    public var canonical: String {
        var text = "every "
        switch pattern {
        case let .interval(count, unit):
            text += count == 1 ? unit.rawValue : "\(count) \(unit.rawValue)s"
        case .workdays:
            text += "weekday"
        case let .weekdays(days, weeks):
            if weeks > 1 { text += "\(weeks) weeks on " }
            text += days.sorted().map { Self.weekdayNames[$0] }.joined(separator: ", ")
        case let .dayOfMonth(day):
            text += Self.ordinal(day)
        case .lastDayOfMonth:
            text += "last day"
        case let .workdayOfMonth(ordinal):
            text += (ordinal < 0 ? "last" : Self.ordinal(ordinal)) + " weekday"
        case let .weekdayOfMonth(ordinal, weekday, month):
            text += (ordinal < 0 ? "last" : Self.ordinal(ordinal)) + " " + Self.weekdayNames[weekday]
            if let month { text += " of " + Self.monthNames[month] }
        }
        if afterCompletion { text += " after completion" }
        switch end {
        case .never: break
        case let .until(day): text += " until \(day)"
        case let .count(count): text += count == 1 ? " for 1 time" : " for \(count) times"
        }
        return text
    }

    /// The text a writer stores for a task due on `due`: the canonical form, except that
    /// `every N weeks on <day>` on a task due on that very day is stored as `every N weeks`,
    /// which a 1.0 client reads and which gives the same dates (docs/recurrence.md, "Rules
    /// older devices read"). Several weekdays, a due date on another weekday or no due date
    /// keep the weekday form.
    public func stored(due: CalendarDay?) -> String {
        guard case let .weekdays(days, weeks) = pattern, weeks > 1, let due, days == [due.isoWeekday] else {
            return canonical
        }
        return RepeatRule(.interval(weeks, .week), afterCompletion: afterCompletion, end: end).canonical
    }

    /// The canonical text of `text`, or `nil` when it is not a rule.
    public static func canonical(_ text: String) -> String? {
        parse(text)?.canonical
    }

    // MARK: - Dates

    /// The due date a task without one gets with this rule: "the first matching date from
    /// today on" (docs/recurrence.md, "A rule set on a task without a due date gives it
    /// one"). An interval starts on `day` itself; `every 2 weeks on saturday` on the
    /// nearest Saturday, which then sets the rhythm.
    public func firstOccurrence(onOrAfter day: CalendarDay) -> CalendarDay {
        let start = day.dayNumber
        switch pattern {
        case .interval:
            return day
        case .workdays:
            return CalendarDay(dayNumber: Self.firstDay(from: start) { (1...5).contains(Self.isoWeekday($0)) })
        case let .weekdays(days, _):
            return CalendarDay(dayNumber: Self.firstDay(from: start) { days.contains(Self.isoWeekday($0)) })
        case let .weekdayOfMonth(ordinal, weekday, month?):
            let thisYear = Self.weekdayOfMonth(ordinal, weekday: weekday, year: day.year, month: month)
            return CalendarDay(
                dayNumber: thisYear >= start
                    ? thisYear : Self.weekdayOfMonth(ordinal, weekday: weekday, year: day.year + 1, month: month))
        case .dayOfMonth, .lastDayOfMonth, .workdayOfMonth, .weekdayOfMonth:
            let thisMonth = monthly(year: day.year, month: day.month)
            if thisMonth >= start { return CalendarDay(dayNumber: thisMonth) }
            let next = day.month == 12 ? (day.year + 1, 1) : (day.year, day.month + 1)
            return CalendarDay(dayNumber: monthly(year: next.0, month: next.1))
        }
    }

    /// The day this monthly pattern falls on in a month.
    private func monthly(year: Int, month: Int) -> Int {
        let length = CalendarDay.length(ofMonth: month, year: year)
        switch pattern {
        case let .dayOfMonth(day):
            return CalendarDay(year: year, month: month, day: min(day, length)).dayNumber
        case .lastDayOfMonth:
            return CalendarDay(year: year, month: month, day: length).dayNumber
        case let .workdayOfMonth(ordinal):
            if ordinal < 0 {
                var day = CalendarDay(year: year, month: month, day: length).dayNumber
                while Self.isoWeekday(day) > 5 { day -= 1 }
                return day
            }
            var day = CalendarDay(year: year, month: month, day: 1).dayNumber - 1
            var found = 0
            while found < ordinal {
                day += 1
                if Self.isoWeekday(day) <= 5 { found += 1 }
            }
            return day
        case let .weekdayOfMonth(ordinal, weekday, _):
            return Self.weekdayOfMonth(ordinal, weekday: weekday, year: year, month: month)
        case .interval, .workdays, .weekdays:
            return CalendarDay(year: year, month: month, day: 1).dayNumber
        }
    }

    private static func weekdayOfMonth(_ ordinal: Int, weekday: Int, year: Int, month: Int) -> Int {
        if ordinal < 0 {
            let last = CalendarDay(year: year, month: month, day: CalendarDay.length(ofMonth: month, year: year))
                .dayNumber
            return last - (isoWeekday(last) - weekday + 7) % 7
        }
        let first = CalendarDay(year: year, month: month, day: 1).dayNumber
        return first + (weekday - isoWeekday(first) + 7) % 7 + 7 * (ordinal - 1)
    }

    private static func firstDay(from start: Int, where matches: (Int) -> Bool) -> Int {
        var day = start
        while !matches(day) { day += 1 }
        return day
    }

    /// ISO weekday of a day number (day 0 is 1970-01-01, a Thursday): 1 = Monday … 7 = Sunday.
    static func isoWeekday(_ dayNumber: Int) -> Int {
        ((dayNumber % 7) + 7 + 3) % 7 + 1
    }

    // MARK: - Words

    static let weekdayNames = ["", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]
    static let monthNames = [
        "", "january", "february", "march", "april", "may", "june", "july", "august", "september", "october",
        "november", "december",
    ]

    /// Weekday names and their three-letter forms.
    static let weekdays: [String: Int] = {
        var names: [String: Int] = [:]
        for (index, name) in weekdayNames.enumerated() where index > 0 {
            names[name] = index
            names[String(name.prefix(3))] = index
        }
        return names
    }()

    /// Month names, their three-letter forms, and `sept`.
    static let months: [String: Int] = {
        var names: [String: Int] = ["sept": 9]
        for (index, name) in monthNames.enumerated() where index > 0 {
            names[name] = index
            names[String(name.prefix(3))] = index
        }
        return names
    }()

    static let wordOrdinals = ["first": 1, "second": 2, "third": 3, "fourth": 4, "last": -1]

    /// `1st`, `2nd`, `3rd`, `4th`, `11th`, `21st`, …
    static func ordinal(_ number: Int) -> String {
        let suffix: String
        if (11...13).contains(number % 100) {
            suffix = "th"
        } else {
            switch number % 10 {
            case 1: suffix = "st"
            case 2: suffix = "nd"
            case 3: suffix = "rd"
            default: suffix = "th"
            }
        }
        return "\(number)\(suffix)"
    }

    /// A number written with its correct suffix, 1st–31st.
    static func numericOrdinal(_ word: String) -> Int? {
        let digits = word.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 2, digits.first != "0", let number = Int(digits),
            (1...31).contains(number), ordinal(number) == word
        else { return nil }
        return number
    }

    /// A whole number from 1 to `maximum`, digits only.
    static func positive(_ word: String, maximum: Int) -> Int? {
        guard !word.isEmpty, word.allSatisfy({ $0.isASCII && $0.isNumber }), word.first != "0",
            word.count <= 6, let number = Int(word), number <= maximum
        else { return nil }
        return number
    }

    /// The words of a rule, lowercased, commas as words of their own.
    private struct Reader {
        private var words: [String]
        private var index = 0

        init(_ text: String) {
            words = text.lowercased().replacingOccurrences(of: ",", with: " , ")
                .split(whereSeparator: \.isWhitespace).map(String.init)
        }

        func peek(_ offset: Int = 0) -> String? {
            index + offset < words.count ? words[index + offset] : nil
        }

        var previous: String? { index > 0 && index <= words.count ? words[index - 1] : nil }

        mutating func skip(_ count: Int = 1) { index += count }

        mutating func take() -> String? {
            defer { index += 1 }
            return peek()
        }

        /// `name ((, | and | , and) name)*`.
        mutating func weekdayList() throws(ParseError) -> Set<Int> {
            var days = Set<Int>()
            while true {
                guard let word = peek() else { throw .incomplete }
                guard let day = RepeatRule.weekdays[word] else { throw .unexpected(word) }
                days.insert(day)
                skip()
                var next = index
                if next < words.count, words[next] == "," { next += 1 }
                if next < words.count, words[next] == "and" { next += 1 }
                if next == index { return days }
                guard next < words.count else { throw .incomplete }
                index = next
            }
        }

        mutating func pattern() throws(ParseError) -> Pattern {
            guard let word = peek() else { throw .incomplete }
            if let unit = Unit(rawValue: word) {
                skip()
                if unit == .week, peek() == "on" {
                    skip()
                    return .weekdays(try weekdayList(), weeks: 1)
                }
                return .interval(1, unit)
            }
            if word == "weekday" || word == "weekdays" {
                skip()
                return .workdays
            }
            if word.allSatisfy({ $0.isASCII && $0.isNumber }) {
                guard let count = RepeatRule.positive(word, maximum: RepeatRule.maximumInterval) else {
                    throw .outOfRange(word)
                }
                guard let unitWord = peek(1) else { throw .incomplete }
                let singular = unitWord.hasSuffix("s") ? String(unitWord.dropLast()) : unitWord
                guard let unit = Unit(rawValue: singular) else { throw .unexpected(unitWord) }
                skip(2)
                if unit == .week, peek() == "on" {
                    skip()
                    return .weekdays(try weekdayList(), weeks: count)
                }
                return .interval(count, unit)
            }
            if word == "last", peek(1) == "day" || peek(1) == "weekday" {
                let isDay = peek(1) == "day"
                skip(2)
                return isDay ? .lastDayOfMonth : .workdayOfMonth(-1)
            }
            if RepeatRule.weekdays[word] != nil {
                return .weekdays(try weekdayList(), weeks: 1)
            }
            let number = RepeatRule.numericOrdinal(word)
            guard let ordinal = number ?? RepeatRule.wordOrdinals[word] else { throw .unexpected(word) }
            let next = peek(1)
            if next == "weekday" {
                guard ordinal <= 4 else { throw .outOfRange(word) }
                skip(2)
                return .workdayOfMonth(ordinal)
            }
            if let next, let weekday = RepeatRule.weekdays[next] {
                guard ordinal <= 4 else { throw .outOfRange(word) }
                skip(2)
                var month: Int?
                if peek() == "of" || peek() == "in", let name = peek(1), let found = RepeatRule.months[name] {
                    month = found
                    skip(2)
                }
                return .weekdayOfMonth(ordinal, weekday: weekday, month: month)
            }
            guard let number else { throw next.map { .unexpected($0) } ?? .incomplete }
            skip()
            return .dayOfMonth(number)
        }
    }
}

// Day numbers: a date as a running count of days, for the repeat rules, `CalendarDay.adding(days:)`
// and `CalendarDay.days(until:)`. Whole numbers only, no `Calendar`.
//
// Years start on 1 March here. The leap day is then the last day of its year and moves no other
// date. The Gregorian rules repeat after an era of 400 years. Every 4th year has a leap day (100),
// but of the full centuries (4) only one, so an era has 400 * 365 + 97 = 146,097 days.
//
// - A date's number adds up the days of the eras, years and months before it. From March on, the
//   months have 31, 30, 31, 30, 31 days, then the same again: 153 days in five months, which
//   `(153 * month + 2) / 5` spreads correctly.
// - The way back takes the same steps in reverse. Without leap days every year has 365 days, so
//   `yearOfEra` first corrects for the leap days after 4, 100 and 400 years and then divides.
// - 719,468 days lie between 1 March of the year 0 and 1 January 1970, which has the number 0.
//
// Apart from the era the calculation is the same every 400 years. CalendarDayArithmeticTests checks
// each day of two eras.
extension CalendarDay {
    /// Days since 1970-01-01 in the proleptic Gregorian calendar (negative before). Not checked:
    /// the date has to exist.
    var dayNumber: Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }

    /// The day `dayNumber` days after 1970-01-01, in the same calendar.
    init(dayNumber: Int) {
        let z = dayNumber + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let dayOfEra = z - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1_460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let mp = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * mp + 2) / 5 + 1
        let month = mp < 10 ? mp + 3 : mp - 9
        self.init(year: yearOfEra + era * 400 + (month <= 2 ? 1 : 0), month: month, day: day)
    }

    /// ISO weekday: 1 = Monday … 7 = Sunday.
    public var isoWeekday: Int { RepeatRule.isoWeekday(dayNumber) }

    /// The number of days in `month` of `year`.
    static func length(ofMonth month: Int, year: Int) -> Int {
        switch month {
        case 2: (year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)) ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }
}
