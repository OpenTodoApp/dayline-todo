import Foundation

/// The local phrase grammar. Each result still points to the original input, including its
/// case and spacing. Quotes, URLs and hash/label references shield their contents.
///
/// It lives in OpenTodoModel, with package access, so that Quick Add's on-device parser
/// (`LocalQuickAddParser`, OpenTodoFeatures) and the Watch's dictation
/// (``LocalDuePhrase``, used by OpenTodoWatchBridge, which links no feature code) read
/// the same phrases (issue #350).
///
/// The phrases follow Todoist's Quick Add in English and German (issue #427); the list is
/// in docs/architecture.md, "Quick Add". One conflict (two dates, two priorities, an
/// unfinished repeat rule) leaves only the words in conflict as text; everything else on
/// the line is still read.
package struct LocalQuickAddGrammar {
    package struct Phrase<Value> {
        package let value: Value
        package let range: Range<String.Index>
    }

    /// A repeat rule as typed. `span` is "for 3 weeks": the series ends that long after its
    /// first date, which only the reader of the first date can turn into `until`.
    package struct Repetition {
        package let rule: RepeatRule
        package let span: (count: Int, unit: RepeatRule.Unit)?

        /// The rule for a series starting on `firstDay`, `span` written as its `until` date.
        package func rule(startingOn firstDay: CalendarDay) -> RepeatRule {
            guard let span else { return rule }
            var bounded = rule
            let end: CalendarDay
            switch span.unit {
            case .day: end = firstDay.adding(days: span.count)
            case .week: end = firstDay.adding(days: span.count * 7)
            case .month: end = LocalQuickAddGrammar.adding(months: span.count, to: firstDay)
            case .year: end = LocalQuickAddGrammar.adding(months: span.count * 12, to: firstDay)
            }
            // "for 3 weeks" from a Monday ends on the Sunday three weeks later.
            bounded.end = .until(end.adding(days: -1))
            return bounded
        }
    }

    package struct Phrases {
        /// The day the line names. `nil` when it names none, or several (``hasDueConflict``).
        package let date: Phrase<CalendarDay>?
        /// An explicit deadline is independent of the scheduled day and has no time.
        package let deadline: Phrase<CalendarDay>?
        /// The wall time the line names. "in 2 hours" is a day and a time at once: both
        /// phrases then have the same range.
        package let time: Phrase<WallTime>?
        /// The words of a part of the day that only describe ``time``: "früh" in "morgen früh
        /// um 8". Empty when the part of the day is itself the time ("morgen früh").
        package let partsBesideTime: [Range<String.Index>]
        package let repetition: Phrase<Repetition>?
        package let priority: Phrase<Int>?
        /// Every `#name` reference, without the `#`. Empty for a `#` that no letter or number
        /// follows: a name can start with an emoji ("#🚀 Launch"), which only the reader who
        /// knows the names can tell.
        package let projects: [Phrase<String>]
        /// Every `@name` reference, without the `@`; empty as for ``projects``.
        package let labels: [Phrase<String>]
        /// Two dates, two times, or a date and a time in the same words: left as text. A part of
        /// the day and a clock time are two times only when they contradict each other.
        package let hasDueConflict: Bool
        /// The line has repeat words, whether they make a rule or not.
        package let hasRepeatWords: Bool
    }

    package let line: String
    package let today: CalendarDay
    private let now: Date?
    private let calendar: Calendar?
    private let language: Locale.Language

    /// - Parameters:
    ///   - now: The current time, for offsets in hours and minutes ("in 2 hours"). Without
    ///     it (or `calendar`) those are not read.
    ///   - calendar: A Gregorian calendar in the device's time zone.
    package init(
        line: String, today: CalendarDay, now: Date? = nil, calendar: Calendar? = nil,
        language: Locale.Language = Locale.current.language
    ) {
        self.language = language
        self.line = line
        self.today = today
        self.now = now
        self.calendar = calendar
    }

    /// The day a time without a date means: the next occurrence of that wall-clock minute.
    /// A time before the day start still belongs to the account's today, on the next
    /// calendar day.
    package static func day(
        forTimeAlone time: WallTime, today: CalendarDay, dayStart: DayStart, now: Date, calendar: Calendar
    ) -> CalendarDay {
        let day = time < dayStart.wallTime ? today.adding(days: 1) : today
        let instant = Due(date: day, time: time, timeZoneIdentifier: calendar.timeZone.identifier).zonedInstant
        let currentMinute = calendar.dateInterval(of: .minute, for: now)?.start ?? now
        return instant.map { $0 < currentMinute } == true ? day.adding(days: 1) : day
    }

    /// Whether `index` is in a part of `line` that is never read: a quote, a link, a mail
    /// address or `{…}`.
    package static func isShielded(_ index: String.Index, in line: String) -> Bool {
        protected.matches(in: line, range: NSRange(line.startIndex..<line.endIndex, in: line))
            .contains { Range($0.range, in: line)?.contains(index) == true }
    }

    /// Reads the line.
    /// - Parameter shielded: Parts of the line that are already taken (a project name of
    ///   several words): nothing is read inside them.
    package func phrases(shielding shielded: [Range<String.Index>] = []) -> Phrases {
        let protected = matches(Self.protected).map(\.range) + shielded
        let references = matches(Self.references, excluding: protected)
        let projects = references.filter { $0[0].hasPrefix("#") }.map {
            Phrase(value: String($0[0].dropFirst()), range: $0.range)
        }
        let labels = references.filter { $0[0].hasPrefix("@") }.map {
            Phrase(value: String($0[0].dropFirst()), range: $0.range)
        }
        let literal = protected + references.map(\.range)
        let repeats = repeatPhrases(excluding: literal)
        let repeatRanges = literal + repeats.blocked + repeats.found.map(\.range)
        let local = QuickAddVocabulary.read(self, language: language, excluding: repeatRanges)
        let rules = repeats.found + local.rules
        var repetition = repeats.blocked.isEmpty && rules.count == 1 ? rules.first : nil
        // Repeat words that make no single rule are not read as anything else either.
        let reserved = repeatRanges + local.ranges

        var dates: [(day: CalendarDay, time: WallTime?, range: Range<String.Index>)] = []
        let prefixes = matches(Self.deadlinePrefix, excluding: repeatRanges)
        var deadlines = local.deadlines
        func readDate(_ day: CalendarDay, time: WallTime?, range: Range<String.Index>) {
            guard time == nil, let lead = prefixes.first(where: { $0.range.upperBound == range.lowerBound }) else {
                dates.append((day, time, range))
                return
            }
            var words = lead.range.lowerBound..<range.upperBound
            if words.lowerBound > line.startIndex, line[line.index(before: words.lowerBound)] == "(",
                words.upperBound < line.endIndex, line[words.upperBound] == ")"
            {
                words = line.index(before: words.lowerBound)..<line.index(after: words.upperBound)
            }
            deadlines.append(Phrase(value: day, range: words))
        }
        for day in local.days { readDate(day.value, time: nil, range: day.range) }
        for match in matches(Self.dates, excluding: reserved) {
            if let value = date(match) { readDate(value.day, time: value.time, range: match.range) }
        }
        let taken = reserved + deadlines.map(\.range)
        let parts = dates.count == 1 ? matches(Self.partAfterDate, excluding: taken) : []
        var times = matches(Self.times, excluding: taken).compactMap { match -> TimeWords? in
            Self.time(match).map { TimeWords(value: $0.value, part: $0.part, range: match.range) }
        }
        times += local.times.map { TimeWords(value: $0.value, part: nil, range: $0.range) }
        // A trailing clock belongs to the date-only deadline unless a different
        // date intervenes. Never turn "by Friday, 5pm" into a reminder for today.
        if !deadlines.isEmpty {
            times.removeAll { time in
                deadlines.contains { limit in
                    guard limit.range.upperBound <= time.range.lowerBound else { return false }
                    return !dates.contains {
                        $0.range.lowerBound >= limit.range.upperBound && $0.range.upperBound <= time.range.lowerBound
                    }
                }
            }
        }
        // "tom night", "morgen früh", "Freitag Abend": a part of the day right after a day.
        if dates.count == 1, dates[0].time == nil,
            let part = parts.first(where: { $0.range.lowerBound == dates[0].range.upperBound }),
            let meaning = Self.partsOfDay[part["part"]],
            !times.contains(where: { $0.range.overlaps(part.range) })
        {
            times.append(TimeWords(value: WallTime(hour: meaning.hour), part: meaning, range: part.range))
        }
        let priorities = matches(Self.priorities, excluding: reserved).compactMap { match in
            Int(match[1]).map { Phrase(value: $0, range: match.range) }
        }

        let named = oneTime(of: times, day: dates.first?.range, onNamedDay: !dates.isEmpty || !rules.isEmpty)

        var date = dates.first.map { Phrase(value: $0.day, range: $0.range) }
        var time = named?.time
        // An intervening clock can separate "jeden Montag" from "bis …".
        // Never start an unbounded series when its end wasn't understood.
        let unclearEnd =
            repetition.map { rule in
                deadlines.contains {
                    $0.range.lowerBound > rule.range.upperBound && line[$0.range].lowercased().hasPrefix("bis ")
                }
            } ?? false
        let ambiguous =
            unclearEnd
            || (deadlines.first.map { limit in
                dates.contains { isRangeOrAlternative($0.range, limit.range) }
            } ?? false)
        if unclearEnd { repetition = nil }
        var conflict = ambiguous || dates.count > 1 || (named == nil && !times.isEmpty)
        if let found = dates.first, let moment = found.time {
            // "in 2 hours" names the time itself; another time contradicts it.
            if times.isEmpty { time = Phrase(value: moment, range: found.range) } else { conflict = true }
        } else if let date, let time, date.range.overlaps(time.range) {
            conflict = true
        }
        if conflict {
            date = nil
            time = nil
        }
        return Phrases(
            date: date, deadline: !ambiguous && deadlines.count == 1 ? deadlines.first : nil,
            time: time, partsBesideTime: conflict ? [] : named?.parts ?? [], repetition: repetition,
            priority: priorities.count == 1 ? priorities.first : nil, projects: projects, labels: labels,
            hasDueConflict: conflict, hasRepeatWords: !rules.isEmpty || !repeats.blocked.isEmpty)
    }

    private static let deadlinePrefix = pattern(
        #"\#(wordStart)(?:(?<!\bstop\h)by(?:\h+the)?\h+|bis(?:\h+(?:zum|spätestens))?\h+|(?:deadline|frist)(?:\h*:\h*|\h+))"#)

    private func isRangeOrAlternative(_ date: Range<String.Index>, _ deadline: Range<String.Index>) -> Bool {
        let (first, last) = date.lowerBound < deadline.lowerBound ? (date, deadline) : (deadline, date)
        let between = line[first.upperBound..<last.lowerBound].trimmingCharacters(in: .whitespaces).lowercased()
        if ["or", "oder", "and", "und"].contains(between) { return true }
        guard first == date, let lead = precedingWord(at: first.lowerBound) else { return false }
        return ["von", "vom", "from"].contains(lead.lowercased())
    }

    // MARK: - Dates

    private func date(_ match: Match) -> (day: CalendarDay, time: WallTime?)? {
        if let day = day(match) { return day.year <= 9999 ? (day, nil) : nil }
        guard let count = Int(match["count"]), count > 0, let unit = Self.offsetUnits[match["unit"]] else { return nil }
        let day: CalendarDay
        switch unit {
        case .minute, .hour:
            guard let now, let calendar else { return nil }
            let moment = now.addingTimeInterval(Double(count) * (unit == .hour ? 3_600 : 60))
            let clock = calendar.dateComponents([.hour, .minute], from: moment)
            let day = CalendarDay(moment, in: calendar)
            guard day.year <= 9999 else { return nil }
            return (day, WallTime(hour: clock.hour ?? 0, minute: clock.minute ?? 0))
        case .day: day = today.adding(days: count)
        case .week: day = today.adding(days: count * 7)
        case .month: day = Self.adding(months: count, to: today)
        case .year: day = Self.adding(months: count * 12, to: today)
        }
        return day.year <= 9999 ? (day, nil) : nil
    }

    private func day(_ match: Match) -> CalendarDay? {
        switch match["relative"] {
        case "": break
        case "today", "tod", "heute", "heu": return today
        case "tomorrow", "tom", "tmr", "tmrw", "morgen", "mor": return today.adding(days: 1)
        default: return today.adding(days: 2)  // (the) day after tomorrow, übermorgen
        }
        let nextMonday = today.adding(days: 8 - today.isoWeekday)
        if !match["nextWeek"].isEmpty { return nextMonday }
        if !match["nextMonth"].isEmpty { return Self.adding(months: 1, to: today.with(day: 1)) }
        if !match["nextYear"].isEmpty { return CalendarDay(year: today.year + 1, month: 1, day: 1) }
        if !match["weekend"].isEmpty { return today.isoWeekday >= 6 ? today : today.adding(days: 6 - today.isoWeekday) }
        if !match["nextWeekend"].isEmpty { return nextMonday.adding(days: 5) }
        if !match["monthEnd"].isEmpty { return Self.lastDay(ofMonth: today.month, year: today.year) }
        if let month = Self.months[match["partMonth"]] {
            let middle = match["monthPart"].hasPrefix("mi")
            var year = today.year
            while true {
                let day =
                    middle ? CalendarDay(year: year, month: month, day: 15) : Self.lastDay(ofMonth: month, year: year)
                if day >= today { return day }
                year += 1
            }
        }
        if let weekday = Self.weekdays[match["weekday"]] {
            // Todoist: "next fri" is the Friday of next week, "fri" the next one after today.
            if !match["nextDay"].isEmpty { return nextMonday.adding(days: weekday - 1) }
            let days = (weekday - today.isoWeekday + 7) % 7
            return today.adding(days: days == 0 ? 7 : days)
        }
        if let year = Int(match["isoYear"]), let month = Int(match["isoMonth"]), let day = Int(match["isoDay"]) {
            return explicitDate(month: month, day: day, year: year)
        }
        if let first = Int(match["slashA"]), let second = Int(match["slashB"]) {
            // Without the account's date order only a pair that reads one way is a date.
            let year = Int(match["slashYear"])
            // "24/7" is "around the clock", not 24 July; with a year it is a date.
            if first == 24, second == 7, year == nil { return nil }
            if first > 12, second <= 12 { return explicitDate(month: second, day: first, year: year) }
            if second > 12 || first == second { return explicitDate(month: first, day: second, year: year) }
            return nil
        }
        if let day = Int(match["dotDay"]), let month = Int(match["dotMonth"]) {
            return explicitDate(month: month, day: day, year: Int(match["dotYear"]))
        }
        if let month = Self.months[match["monthFirst"]], let day = Int(match["dayAfterMonth"]) {
            guard Self.hasValidSuffix(match["suffixAfterMonth"], day: day) else { return nil }
            return explicitDate(month: month, day: day, year: Int(match["yearAfterDay"]))
        }
        if let day = Int(match["dayFirst"]), let month = Self.months[match["monthAfterDay"]] {
            guard Self.hasValidSuffix(match["suffixBeforeMonth"], day: day) else { return nil }
            return explicitDate(month: month, day: day, year: Int(match["yearAfterMonth"]))
        }
        if let day = Int(match["ordinalDay"]) {
            guard Self.hasValidSuffix(match["ordinalSuffix"], day: day) else { return nil }
            return dayOfMonth(day)
        }
        if let day = Int(match["dotOnlyDay"]) { return dayOfMonth(day) }
        return nil
    }

    /// "1st", "22nd", "3." and a bare number are fine; "1th" is not a date.
    private static func hasValidSuffix(_ suffix: String, day: Int) -> Bool {
        suffix.isEmpty || suffix == "." || RepeatRule.ordinal(day).hasSuffix(suffix)
    }

    /// The next day with this number, from today on, in a month that has it.
    private func dayOfMonth(_ day: Int) -> CalendarDay? {
        guard (1...31).contains(day) else { return nil }
        var month = today.with(day: 1)
        while true {
            let date = CalendarDay(year: month.year, month: month.month, day: day)
            if date.isValid, date >= today { return date }
            month = Self.adding(months: 1, to: month)
        }
    }

    func explicitDate(month: Int, day: Int, year: Int?) -> CalendarDay? {
        if let year {
            let date = CalendarDay(year: year, month: month, day: day)
            return year > 0 && date.isValid ? date : nil
        }
        // Check a leap year first so impossible month/day pairs never roll forward.
        guard CalendarDay(year: 2000, month: month, day: day).isValid else { return nil }
        var date = CalendarDay(year: today.year, month: month, day: day)
        while date < today || !date.isValid { date.year += 1 }
        return date.year <= 9999 ? date : nil
    }

    /// `day` moved by whole months; a day the month lacks becomes its last day.
    fileprivate static func adding(months: Int, to day: CalendarDay) -> CalendarDay {
        let index = day.year * 12 + (day.month - 1) + months
        let year = index / 12
        let month = index % 12 + 1
        return CalendarDay(year: year, month: month, day: min(day.day, CalendarDay.length(ofMonth: month, year: year)))
    }

    private static func lastDay(ofMonth month: Int, year: Int) -> CalendarDay {
        CalendarDay(year: year, month: month, day: CalendarDay.length(ofMonth: month, year: year))
    }

    private func beforeSpaces(at index: String.Index) -> String.Index {
        var end = index
        while end > line.startIndex, line[line.index(before: end)].isWhitespace { line.formIndex(before: &end) }
        return end
    }

    /// The word right before `index`, if separated by whitespace.
    private func precedingWord(at index: String.Index) -> Substring? {
        let end = beforeSpaces(at: index)
        guard end < index, end > line.startIndex else { return nil }
        var start = end
        while start > line.startIndex, !line[line.index(before: start)].isWhitespace { line.formIndex(before: &start) }
        return line[start..<end]
    }

    // MARK: - Times

    /// Words that name a time: a clock time, or a part of the day.
    private struct TimeWords {
        let value: WallTime
        /// `nil` for a clock time; "noon" is one, too.
        let part: PartOfDay?
        let range: Range<String.Index>
    }

    /// What a part of the day means.
    private struct PartOfDay {
        /// The hour it means without a clock time.
        let hour: Int
        /// The hours of a clock time that it can describe. From 24 on they are after midnight.
        let clockHours: Range<Int>

        /// Whether `time` is in this part of the day, so that both are one time.
        /// - Parameter onNamedDay: The line names a day or a repeat rule. Then an hour after
        ///   midnight is not read: "Friday night at 1am" can be Friday or Saturday.
        func agrees(with time: WallTime, onNamedDay: Bool) -> Bool {
            clockHours.contains(time.hour) || (!onNamedDay && clockHours.contains(time.hour + 24))
        }
    }

    /// The one time that `times` name together, and the parts of the day that only describe it:
    /// "tomorrow morning at 8" is 08:00. `nil` when they are two times ("tomorrow morning at
    /// 8pm"), or none.
    /// - Parameter day: The words of the day the line names.
    private func oneTime(
        of times: [TimeWords], day: Range<String.Index>?, onNamedDay: Bool
    ) -> (time: Phrase<WallTime>, parts: [Range<String.Index>])? {
        let clockTimes = times.filter { $0.part == nil }
        let named = clockTimes.isEmpty ? times : clockTimes
        // The same time twice is no conflict: the first is taken, as on the server ("Call
        // tomorrow 3pm 3pm" keeps the second "3pm" in the title).
        guard let first = named.first, named.allSatisfy({ $0.value == first.value }) else { return nil }
        let time = Phrase(value: first.value, range: first.range)
        guard !clockTimes.isEmpty else { return (time, []) }
        var parts: [Range<String.Index>] = []
        for words in times {
            guard let part = words.part else { continue }
            guard part.agrees(with: first.value, onNamedDay: onNamedDay),
                !isListed(words.range, with: first.range, day: day)
            else { return nil }
            parts.append(words.range)
        }
        return (time, parts)
    }

    /// Whether "and" or "or" stands right before the later of two time phrases: "morgens und um
    /// 11", "at 10 or tomorrow morning" are two times, also when each could describe the other.
    private func isListed(
        _ first: Range<String.Index>, with second: Range<String.Index>, day: Range<String.Index>?
    ) -> Bool {
        var start = max(first.lowerBound, second.lowerBound)
        // The day right before a time belongs to it.
        if let day, day.upperBound <= start, line[day.upperBound..<start].allSatisfy(\.isWhitespace) {
            start = day.lowerBound
        }
        guard let before = precedingWord(at: start) else { return false }
        return Self.conjunctions.contains(before.lowercased())
    }

    private static let conjunctions: Set<String> = ["and", "or", "und", "oder", "&"]

    private static func time(_ match: Match) -> (value: WallTime, part: PartOfDay?)? {
        if let part = partsOfDay[match["germanPart"] + match["partOfDay"] + match["atNight"]] {
            return (WallTime(hour: part.hour), part)
        }
        guard let time = clockTime(match) else { return nil }
        return (time, nil)
    }

    private static func clockTime(_ match: Match) -> WallTime? {
        if !match["namedTime"].isEmpty { return WallTime(hour: 12) }
        if let hour = Int(match["bareHour"]) { return hour < 24 ? WallTime(hour: hour) : nil }
        guard let hour = Int(match["hour"]) else { return nil }
        let minute = Int(match["minute"]) ?? 0
        let suffix = match["suffix"]
        guard minute < 60 else { return nil }
        if suffix == "am" || suffix == "pm" {
            guard (1...12).contains(hour) else { return nil }
            return WallTime(hour: hour % 12 + (suffix == "pm" ? 12 : 0), minute: minute)
        }
        guard hour < 24, !match["minute"].isEmpty || suffix == "uhr" else { return nil }
        return WallTime(hour: hour, minute: minute)
    }

    /// Neighbours overlap where people draw the line differently: 18:00 is afternoon or evening,
    /// and an English night begins with the evening. "At 8" is 08:00 as everywhere in the grammar,
    /// so it does not agree with an evening.
    private static let partsOfDay: [String: PartOfDay] = {
        let spellings: [(PartOfDay, [String])] = [
            (PartOfDay(hour: 9, clockHours: 0..<12), ["morning", "morgens", "früh", "frueh"]),
            (PartOfDay(hour: 10, clockHours: 6..<12), ["vormittags", "vormittag"]),
            (PartOfDay(hour: 12, clockHours: 11..<15), ["mittags", "mittag"]),
            (PartOfDay(hour: 15, clockHours: 12..<19), ["afternoon", "nachmittags", "nachmittag"]),
            (PartOfDay(hour: 18, clockHours: 17..<24), ["evening", "abends", "abend"]),
            (PartOfDay(hour: 21, clockHours: 18..<30), ["night", "nachts", "nacht"]),
        ]
        var result: [String: PartOfDay] = [:]
        for (part, names) in spellings {
            for name in names { result[name] = part }
        }
        return result
    }()

    // MARK: - Repetition

    private typealias Word = (text: String, source: Int)

    private func repeatPhrases(
        excluding reserved: [Range<String.Index>]
    ) -> (found: [Phrase<Repetition>], blocked: [Range<String.Index>]) {
        var found: [Phrase<Repetition>] = []
        var blocked: [Range<String.Index>] = []
        for start in matches(Self.repeatStart, excluding: reserved) {
            let lower = start.range.lowerBound
            // A start inside an unfinished phrase before it was read there.
            if blocked.contains(where: { $0.contains(lower) }) { continue }
            let boundary = reserved.lazy.map(\.lowerBound).filter { $0 > lower }.min() ?? line.endIndex
            switch repeatPhrase(from: start, upTo: boundary) {
            case let .rule(phrase): found.append(phrase)
            case .unfinished:
                // In Italian "alle 15" is a complete time. A complete German
                // rule such as "alle 2 Wochen" already won in the branch above.
                if language.languageCode?.identifier == "it", start[0].lowercased() == "alle" { continue }
                blocked.append(lower..<boundary)
            case .none: break
            }
        }
        if found.count > 1 {
            // Two rules contradict each other: neither is applied.
            blocked += found.map(\.range)
            found = []
        }
        return (found, blocked)
    }

    private enum RepeatReading {
        case rule(Phrase<Repetition>)
        /// Repeat words that make no rule; a weekday among them must not become a due date.
        case unfinished
        /// Not a repeat phrase at all ("alle Rechnungen").
        case none
    }

    private func repeatPhrase(from start: Match, upTo boundary: String.Index) -> RepeatReading {
        let lower = start.range.lowerBound
        let headEnd = start.range.upperBound
        let limit = line.index(lower, offsetBy: RepeatRule.maximumLength + 1, limitedBy: line.endIndex) ?? line.endIndex
        let sources = matches(Self.repeatWord, in: headEnd..<max(headEnd, min(limit, boundary)))
        let head = start[0]
        let german = !["every", "every!", "ev", "daily", "weekly", "monthly", "yearly"].contains(head)
        var words: [Word] = (Self.repeatHeads[head] ?? ["every"]).map { ($0, -1) }
        words += Self.normalized(sources.map { $0[0] }, german: german)

        func end(of word: Word) -> String.Index { word.source < 0 ? headEnd : sources[word.source].range.upperBound }
        func text(upTo index: Int) -> String { words[...index].map(\.text).joined(separator: " ") }

        // Only RepeatRule decides whether a phrase is complete. Try its longest prefix
        // first so modifiers like "after completion" and "for 3 times" stay with the rule.
        let prefix = words.indices.dropFirst().reversed().first { index in
            line.distance(from: lower, to: end(of: words[index])) <= RepeatRule.maximumLength
                && RepeatRule.parse(text(upTo: index)) != nil
        }
        guard let prefix, var rule = RepeatRule.parse(text(upTo: prefix)) else {
            // Incomplete rules must not turn a weekday in the same phrase into a due date.
            guard let next = words.dropFirst().first else { return .none }
            let startsRule =
                Int(next.text) != nil || RepeatRule.weekdays[next.text] != nil || Self.repeatUnits.contains(next.text)
            return startsRule ? .unfinished : .none
        }
        if head.hasSuffix("!") {
            // Todoist's "every! 3 days": counted from the day the task is completed.
            guard case .interval = rule.pattern else { return .unfinished }
            rule.afterCompletion = true
        }
        var upper = end(of: words[prefix])
        var span: (count: Int, unit: RepeatRule.Unit)?
        var remainder = words.dropFirst(prefix + 1)
        if remainder.first?.text == "," {
            remainder = remainder.dropFirst()
            if let next = remainder.first, RepeatRule.weekdays[next.text] != nil { return .unfinished }
        }
        if let next = remainder.first, Self.repeatContinuation.contains(next.text) {
            let following = remainder.dropFirst().first
            if next.text == "until", rule.end == .never, let day = untilDay(after: end(of: next), upTo: boundary) {
                // "until aug 3", "bis 3. Aug": any date the grammar reads.
                rule.end = .until(day.value)
                upper = day.range.upperBound
            } else if next.text == "for", rule.end == .never, let following,
                let count = RepeatRule.positive(following.text, maximum: RepeatRule.maximumInterval),
                let unitWord = remainder.dropFirst(2).first, let unit = Self.unit(unitWord.text)
            {
                // "for 3 weeks", "für 3 Wochen".
                span = (count, unit)
                upper = end(of: unitWord)
            } else {
                // "in 2 days" and "in the morning" can follow a complete rule as due phrases.
                // A month after "in" belongs to the rule and was consumed if valid.
                let number = following.flatMap { Int($0.text) } != nil
                let duePhrase = next.text == "in" && (number || following?.text == "the")
                // An ordinary word after it ("every day after work", "every Monday in
                // Berlin", "every week on Zoom"), or a `#project`, makes the word a word of
                // the title: the rule before it is complete. Only a word that could still
                // become part of a rule, or the end of the line while it is typed, leaves
                // the rule unfinished.
                let continuesRule = following.map { Self.isRepeatVocabulary($0.text) } ?? (boundary == line.endIndex)
                if !duePhrase, continuesRule { return .unfinished }
            }
        }
        return .rule(Phrase(value: Repetition(rule: rule, span: span), range: lower..<upper))
    }

    /// The date right after "until"/"bis".
    private func untilDay(after index: String.Index, upTo boundary: String.Index) -> Phrase<CalendarDay>? {
        guard index < boundary else { return nil }
        let first = line[index..<boundary].firstIndex { !$0.isWhitespace } ?? boundary
        guard first < boundary, let match = matches(Self.dates, in: first..<boundary).first,
            match.range.lowerBound == first, let value = date(match), value.time == nil
        else { return nil }
        return Phrase(value: value.day, range: match.range)
    }

    private static func unit(_ word: String) -> RepeatRule.Unit? {
        RepeatRule.Unit(rawValue: word.hasSuffix("s") ? String(word.dropLast()) : word)
    }

    /// The words after the repeat start in the stored grammar's English: German words
    /// translated, number words as digits, "other" and German "zweiten" as an interval.
    private static func normalized(_ sources: [String], german: Bool) -> [Word] {
        func english(_ word: String) -> String { german ? germanRepeatWords[word] ?? word : word }
        var words: [Word] = []
        var index = 0
        while index < sources.count {
            let word = sources[index]
            let next = index + 1 < sources.count ? sources[index + 1] : nil
            if index == 0, let step = german ? germanSteps[word] : (word == "other" ? 2 : nil), let next {
                if let unit = unit(english(next)) {
                    // "every other week", "jeden zweiten Tag", "jede dritte Woche".
                    words += [("\(step)", index), (unit.rawValue + "s", index + 1)]
                    index += 2
                    continue
                }
                // "every other friday", "jeden zweiten Freitag": every 2 weeks. "Jeden zweiten
                // Freitag im Monat" stays the second Friday of each month.
                let ofMonth = index + 2 < sources.count && ["im", "des", "of", "in"].contains(sources[index + 2])
                if step == 2, let day = weekdays[next], !ofMonth {
                    words += [("2", index), ("weeks", index), ("on", index), (englishWeekdays[day - 1], index + 1)]
                    index += 2
                    continue
                }
            }
            // "im Monat", "des Monats" after an ordinal weekday add nothing to the rule, but
            // belong to its words.
            if german, (word == "im" && next == "monat") || (word == "des" && next == "monats"), !words.isEmpty {
                words[words.count - 1].source = index + 1
                index += 2
                continue
            }
            words.append((numberWords[word].map { "\($0)" } ?? english(word), index))
            index += 1
        }
        return words
    }

    private static let repeatContinuation: Set<String> = ["after", "until", "for", "on", "and", "of", "in"]
    /// Whether `word` (as ``normalized(_:german:)`` leaves it) could be part of a repeat
    /// rule after one of ``repeatContinuation``: a number, an ordinal, a weekday, a unit, a
    /// month, or one of the rule's own words.
    private static func isRepeatVocabulary(_ word: String) -> Bool {
        if word.first?.isNumber == true { return true }
        if RepeatRule.weekdays[word] != nil || months[word] != nil || unit(word) != nil { return true }
        return repeatUnits.contains(word) || repeatContinuation.contains(word)
            || ["the", "completion", "second", "third", "fourth", "fifth", "other", "every", "times", "time", "weekend"]
                .contains(word)
    }
    private static let repeatUnits: Set<String> = ["day", "week", "month", "year", "weekday", "first", "last"]
    private static let repeatHeads: [String: [String]] = [
        "daily": ["every", "day"], "täglich": ["every", "day"], "taeglich": ["every", "day"],
        "weekly": ["every", "week"], "wöchentlich": ["every", "week"], "woechentlich": ["every", "week"],
        "monthly": ["every", "month"], "monatlich": ["every", "month"],
        "yearly": ["every", "year"], "jährlich": ["every", "year"], "jaehrlich": ["every", "year"],
    ]
    private static let numberWords: [String: Int] = [
        "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "eleven": 11, "twelve": 12,
        "zwei": 2, "drei": 3, "vier": 4, "fünf": 5, "fuenf": 5, "sechs": 6, "sieben": 7, "acht": 8, "neun": 9,
        "zehn": 10, "elf": 11, "zwölf": 12, "zwoelf": 12,
    ]
    /// "jeden zweiten", "jede dritte": every second, third … one.
    private static let germanSteps: [String: Int] = {
        var steps: [String: Int] = [:]
        for (stem, step) in ["zweite": 2, "dritte": 3, "vierte": 4, "fünfte": 5, "sechste": 6] {
            for ending in ["", "n", "s", "r"] { steps[stem + ending] = step }
        }
        return steps
    }()
    private static let germanRepeatWords: [String: String] = {
        var words = [
            "tag": "day", "tage": "days", "tagen": "days", "woche": "week", "wochen": "weeks",
            "monat": "month", "monate": "months", "monaten": "months", "jahr": "year", "jahre": "years",
            "jahren": "years", "werktag": "weekday", "werktage": "weekdays",
            "am": "on", "und": "and", "nach": "after", "erledigung": "completion",
            "bis": "until", "für": "for", "fuer": "for", "mal": "times", "im": "in",
            "ersten": "first", "zweiten": "second", "dritten": "third", "vierten": "fourth", "letzten": "last",
        ]
        for (name, day) in weekdays { words[name] = englishWeekdays[day - 1] }
        for (name, month) in months { words[name] = englishMonths[month - 1] }
        return words
    }()

    // MARK: - Phrase patterns

    private static let englishWeekdays = [
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
    ]
    private static let germanWeekdays = [
        "montag", "dienstag", "mittwoch", "donnerstag", "freitag", "samstag", "sonntag",
    ]
    private static let englishMonths = [
        "january", "february", "march", "april", "may", "june",
        "july", "august", "september", "october", "november", "december",
    ]
    private static let germanMonths = [
        "januar", "februar", "märz", "april", "mai", "juni",
        "juli", "august", "september", "oktober", "november", "dezember",
    ]

    private static let weekdays: [String: Int] = {
        var result = ["sonnabend": 6]
        for (index, name) in englishWeekdays.enumerated() {
            let german = germanWeekdays[index]
            for spelling in [name, String(name.prefix(3)), german, String(german.prefix(2))] {
                result[spelling] = index + 1
            }
        }
        return result
    }()

    private static let months: [String: Int] = {
        var result = ["sept": 9, "maerz": 3]
        for (index, name) in englishMonths.enumerated() {
            let german = germanMonths[index]
            for spelling in [name, String(name.prefix(3)), german, String(german.prefix(3))] {
                result[spelling] = index + 1
            }
        }
        return result
    }()

    private enum OffsetUnit { case minute, hour, day, week, month, year }

    private static let offsetUnits: [String: OffsetUnit] = {
        let spellings: [(OffsetUnit, [String])] = [
            (.minute, ["minutes", "minute", "minuten", "mins", "min"]),
            (.hour, ["hours", "hour", "hrs", "hr", "h", "stunden", "stunde", "std"]),
            (.day, ["days", "day", "d", "tagen", "tage", "tag"]),
            (.week, ["weeks", "week", "wks", "wk", "w", "wochen", "woche"]),
            (.month, ["months", "month", "mo", "monaten", "monate", "monat"]),
            (.year, ["years", "year", "yrs", "yr", "y", "jahren", "jahre", "jahr"]),
        ]
        var result: [String: OffsetUnit] = [:]
        for (unit, names) in spellings {
            for name in names { result[name] = unit }
        }
        return result
    }()

    /// Longest first, so "days" is not read as "d".
    private static func alternation(_ words: some Sequence<String>) -> String {
        words.sorted { ($0.count, $0) > ($1.count, $1) }.joined(separator: "|")
    }

    private static let word = #"[\p{L}\p{M}\p{N}_]"#
    /// No word right before. The last mark of "❤️" or "1️⃣" belongs to the emoji, not to a word,
    /// so "❤️tomorrow" is read like "🏠tomorrow".
    private static let wordStart = #"(?<![[\p{L}\p{M}\p{N}_]--[\x{FE0F}\x{20E3}]])"#
    private static let protected: NSRegularExpression = {
        let mail = #"[\p{L}\p{M}\p{N}_.+-]"#
        return pattern(
            [
                // Quotes, straight and as keyboards with smart punctuation write them: “…”, „…“.
                // One that is still open covers the rest of the line.
                #""[^"]*(?:"|$)"#, #"[“„][^“”„"]*(?:[“”"]|$)"#,
                // «…», »…« and single quotes only as a pair: » is an arrow, too, and ' an apostrophe.
                #"«[^«»]*»|»[^«»]*«|「[^」]*(?:」|$)|『[^』]*(?:』|$)"#,
                #"\#(wordStart)['‘‚](?:[^'‘’‚]|['’](?=\#(word)))+['‘’](?!\#(word))"#,
                // Links, also without their scheme when a path follows.
                #"[a-z][a-z0-9+.-]*://\S+|\#(wordStart)www\.\S+"#,
                #"\#(wordStart)(?:[\p{L}\p{N}-]+\.)+\p{L}{2,}/\S*"#,
                // Mail addresses, with an apostrophe in the name as well ("tom.o'brien@…").
                #"(?!\p{M})\#(mail)+(?:['’%&=]\#(mail)+)*@[\p{L}\p{M}\p{N}.-]+"#,
                // Brace-delimited text stays literal.
                #"\{[^{}]*\}"#,
            ].joined(separator: "|"))
    }()
    private static let references = bounded(##"[#@][\p{L}\p{M}\p{N}_/-]*"##)
    private static let priorities = bounded(#"p([1-4])"#)
    /// The short forms are lowercase only: "EV" and "Jed" are words of their own.
    private static let repeatStart = pattern(
        #"\#(wordStart)(?:(?:every|alle)!(?=\h)|(?:every|jede[ns]?|alle|(?-i:ev|jed)|daily|weekly|monthly|yearly"#
            + #"|t(?:ä|ae)glich|w(?:ö|oe)chentlich|monatlich|j(?:ä|ae)hrlich)(?!\#(word)))"#)
    private static let repeatWord = pattern(#"[\p{L}\p{M}\p{N}]+(?:-[\p{L}\p{M}\p{N}]+)*|[^\s]"#)

    /// The German two-letter weekdays, as German writes them: "Mo", "Di".
    private static let shortWeekdays = germanWeekdays.map { String($0.prefix(2)).capitalized }.joined(separator: "|")

    private static let dates: NSRegularExpression = {
        // The German two-letter forms are words of other languages too ("to do", "so", "mi"):
        // as a date they are capitalised as in German, not the first word (an emoji or a dash
        // before it is no word), and no "Fr." title. Not after "to" either: "To Do" in a title
        // is not Thursday.
        let weekday =
            alternation(weekdays.keys.filter { $0.count > 2 })
            + #"|(?<=\h)(?<!\b[Tt][Oo]\h)(?<!^[^\p{L}\p{N}]{1,24})(?-i:\#(shortWeekdays))(?!\.)"#
        let month = alternation(months.keys)
        let unit = alternation(offsetUnits.keys)
        let next = #"n(?:ä|ae)chste"#
        let numeric = #"(?<![0-9][./:-])"#
        // The short forms are lowercase only: "Tom" is a name and "Tod" a German noun.
        // "jeden Morgen", "am Morgen" and "guten Morgen" are the morning, not tomorrow.
        let alternatives = [
            #"(?<relative>today|heute|(?:the\h+)?day\h+after\h+tomorrow|tomorrow"#
                + #"|(?<!\b(?:jede[nm]|diesen|guten|am)\h)morgen|übermorgen|uebermorgen"#
                + #"|(?-i:tod|tom|tmrw|tmr|heu|mor))"#,
            #"(?<nextWeek>next\h+week|(?:\#(next)|kommende)\h+woche)"#,
            #"(?<nextMonth>next\h+month|(?:\#(next)n|kommenden)\h+monat)"#,
            #"(?<nextYear>next\h+year|(?:\#(next)s|kommendes)\h+jahr)"#,
            #"(?<nextWeekend>next\h+weekend|(?:\#(next)s|kommendes)\h+wochenende)"#,
            #"(?<weekend>this\h+weekend|(?:dieses|am)\h+wochenende)"#,
            #"(?<monthEnd>end\h+of\h+(?:the\h+)?month|monatsende|ende\h+des\h+monats)"#,
            #"(?<monthPart>mid|mitte|end\h+of|ende)\h+(?<partMonth>\#(month))"#,
            #"(?:(?<nextDay>next|\#(next)[nrsm]?|kommende[nrsm]?)\h+|(?:this|diese[nrsm]?)\h+)?(?<weekday>\#(weekday))"#,
            #"(?:in\h+|\+\h?)(?<count>[0-9]{1,4})\h?(?<unit>\#(unit))"#,
            #"\#(numeric)(?<isoYear>[0-9]{4})-(?<isoMonth>[0-9]{2})-(?<isoDay>[0-9]{2})(?![./:-]?[0-9])"#,
            #"\#(numeric)(?<slashA>[0-9]{1,2})/(?<slashB>[0-9]{1,2})(?:/(?<slashYear>[0-9]{4}))?(?![./:-][0-9]|/)"#,
            #"\#(numeric)(?<dotDay>[0-9]{1,2})\.(?<dotMonth>[0-9]{1,2})\.(?<dotYear>[0-9]{4})?(?![./:-][0-9])"#,
            #"(?<monthFirst>\#(month))\.?\h+(?<dayAfterMonth>[0-9]{1,2})(?<suffixAfterMonth>st|nd|rd|th)?"#
                + #"(?:,?\h+(?<yearAfterDay>[0-9]{4}))?(?![./:-][0-9])"#,
            #"\#(numeric)(?<dayFirst>[0-9]{1,2})(?<suffixBeforeMonth>st|nd|rd|th|\.)?\h+(?:of\h+)?"#
                + #"(?<monthAfterDay>\#(month))(?:\.?\h+(?<yearAfterMonth>[0-9]{4}))?"#,
            // "27th" alone; "3rd friday" belongs to a repeat pattern, not to a date.
            #"\#(numeric)(?<ordinalDay>[0-9]{1,2})(?<ordinalSuffix>st|nd|rd|th)"#
                + #"(?!\h+(?:\#(alternation(weekdays.keys))|weekday)(?!\#(word)))"#,
            // "am 27.": the German day of the month needs its "am"; "27." alone ends a sentence.
            #"am\h+(?<dotOnlyDay>[0-9]{1,2})\.(?![0-9]|\h*(?:\#(month))(?!\#(word)))"#,
        ]
        // "starting aug 3", "ab 3. Aug": the first date of a series is the due date.
        // "Today's menu" and "monday.com" are names, not dates.
        return pattern(
            #"\#(wordStart)(?:(?:starting|ab)\h+)?(?:"# + alternatives.joined(separator: "|")
                + #")(?!\#(word)|['’]\#(word)|\.(?-i:[a-z]{2}))"#)
    }()

    private static let times: NSRegularExpression = {
        let unit = alternation(offsetUnits.keys)
        // "um 12 am Montag", "Kapitel 3 am 24.12.": the German "am" belongs to the day after it.
        let germanDay =
            #"(?:\#(germanWeekdays.joined(separator: "|"))|sonnabend|wochenende|monatsende|[0-9]{1,2}\."#
            + #"|(?:n(?:ä|ae)chsten|kommenden|diesen)\h|(?-i:\#(shortWeekdays))(?!\#(word)))"#
        let suffix = #"am(?!\h+\#(germanDay))|pm|uhr"#
        // "halb 9 Uhr" is 8:30 and "quarter to 3pm" 2:45: not read rather than read wrongly.
        let fraction = #"(?<!\b(?:halb|(?:drei)?viertel(?:\h(?:vor|nach))?|half(?:\hpast)?|quarter\h(?:to|past))\h)"#
        return bounded(
            [
                #"(?:at\h+)?(?<namedTime>noon|midday)"#,
                #"(?<germanPart>morgens|vormittags|mittags|nachmittags|abends|nachts)"#,
                #"in\h+the\h+(?<partOfDay>morning|afternoon|evening)|at\h+(?<atNight>night)"#,
                #"(?:(?:at|um)\h+)?(?<![0-9][.:/+-])\#(fraction)(?=[0-9]{1,2}(?::|\h*(?:\#(suffix))))"#
                    + #"(?<hour>[0-9]{1,2})(?::(?<minute>[0-9]{2}))?(?:\h*(?<suffix>\#(suffix)))?(?![.:/+-][0-9])"#,
                // "at 10", "um 9": a bare hour needs its preposition, and no unit after it.
                #"(?:at|um)\h+(?<bareHour>[0-9]{1,2})(?![0-9]|[.,:/+-][0-9]|\h*(?:[%€$]|(?:\#(unit))(?!\#(word))))"#,
            ].joined(separator: "|"))
    }()

    /// A part of the day right after a day: "tom night", "morgen früh", "Freitag Abend".
    private static let partAfterDate = pattern(
        #"\h+(?:(?:in\h+the|am)\h+)?(?<part>morning|afternoon|evening|night|fr(?:ü|ue)h|vormittag|mittag|nachmittag"#
            + #"|abend|nacht)(?!\#(word))"#)

    private static func bounded(_ source: String) -> NSRegularExpression {
        pattern("\(wordStart)(?:\(source))(?!\(word))")
    }

    static func pattern(_ source: String) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: source, options: .caseInsensitive)
        } catch {
            preconditionFailure("Invalid local Quick Add grammar: \(error)")
        }
    }

    private struct Match {
        let range: Range<String.Index>
        let line: String
        let result: NSTextCheckingResult

        subscript(_ index: Int) -> String { text(in: result.range(at: index)) }
        subscript(_ name: String) -> String { text(in: result.range(withName: name)) }

        private func text(in range: NSRange) -> String {
            Range(range, in: line).map { String(line[$0]).lowercased() } ?? ""
        }
    }

    private func matches(
        _ pattern: NSRegularExpression, in region: Range<String.Index>? = nil,
        excluding reserved: [Range<String.Index>] = []
    ) -> [Match] {
        let range = NSRange(region ?? line.startIndex..<line.endIndex, in: line)
        return pattern.matches(in: line, range: range).compactMap { match in
            guard let span = Range(match.range, in: line), !reserved.contains(where: { $0.overlaps(span) }) else {
                return nil
            }
            return Match(range: span, line: line, result: match)
        }
    }
}

extension CalendarDay {
    fileprivate func with(day: Int) -> CalendarDay { CalendarDay(year: year, month: month, day: day) }
}
