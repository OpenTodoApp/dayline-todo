import Foundation

/// A date, a time, or both, found in a line of text on the device (issue #350): what the
/// task detail offers as a suggestion while its title is edited, and what a task dictated
/// on the Watch gets.
///
/// The words are read by the same grammar as Quick Add's on-device parser
/// (`LocalQuickAddParser`, OpenTodoFeatures), in English and German: today, tomorrow and
/// their short forms, weekdays, "next Friday", offsets ("in 3 days", "+3d", "in 2 hours"),
/// "next week", explicit dates (12/24, 24.12., 24. Dezember, 2026-12-24, 24th) and times
/// (3pm, 15:00, 15 Uhr, at 10, at noon, mittags, abends); the list is in
/// docs/architecture.md, "Quick Add". The rules are the parser's too:
///
/// - Today is the account's day: `calendar`'s zone and the day start decide it.
/// - A weekday is its next occurrence after today, with "next" the weekday of next week;
///   a date without a year is the next valid one on or after today.
/// - A time alone is the next occurrence of that wall-clock minute. A timed due is
///   floating, as on the server's parse route.
/// - A part of the day that agrees with a clock time beside it describes that time: "tomorrow
///   morning at 8" is 08:00.
/// - Nothing is found when the line names two dates or two different times, or holds
///   repeat words ("every Monday"): a rule is more than a date, and neither surface sets
///   one. A slash date that could be read both ways (3/4) is not a date.
/// - Quotes, links and `#`/`@` references shield their contents.
public struct LocalDuePhrase: Hashable, Sendable {
    /// What the words mean.
    public let due: Due
    /// `true` when the words name a day ("Friday", "24.12."); `false` when they are a
    /// time alone, whose day is only its next occurrence.
    public let namesDay: Bool
    /// The recognised words as written, in the line's order: `["Friday", "at 14:00"]`.
    public let words: [String]
    /// The line without the recognised words, and without an "on" or "am" that only led
    /// to the date ("Call Anna on Friday" → "Call Anna"); runs of spaces collapsed and
    /// trimmed. The trimmed line itself when nothing else would remain.
    public let title: String

    /// - Parameters:
    ///   - line: The text to read.
    ///   - now: The current time.
    ///   - calendar: The device's calendar; only its time zone is used (due dates are
    ///     Gregorian).
    ///   - dayStart: The account's day start.
    public init?(in line: String, now: Date, calendar: Calendar, dayStart: DayStart = .midnight) {
        let gregorian = calendar.storage
        let today = dayStart.day(of: now, in: gregorian)
        let phrases = LocalQuickAddGrammar(line: line, today: today, now: now, calendar: gregorian).phrases()
        guard !phrases.hasDueConflict, !phrases.hasRepeatWords else { return nil }
        let date = phrases.date
        let time = phrases.time

        let day: CalendarDay
        if let date {
            day = date.value
        } else if let time {
            day = LocalQuickAddGrammar.day(
                forTimeAlone: time.value, today: today, dayStart: dayStart, now: now, calendar: gregorian)
        } else {
            return nil
        }
        due = Due(date: day, time: time?.value)
        namesDay = date != nil

        // "in 2 hours" is the day and the time in the same words.
        let ranges = (date?.range == time?.range ? [date?.range] : [date?.range, time?.range]).compactMap { $0 }
        let found = (ranges + phrases.partsBesideTime).sorted { $0.lowerBound < $1.lowerBound }
        words = found.map { String(line[$0]) }

        var removed = found
        if let date, let lead = Self.leadIn(before: date.range.lowerBound, in: line),
            !found.contains(where: { $0.overlaps(lead) })
        {
            removed.append(lead)
        }
        title = Self.title(of: line, removing: removed)
    }

    /// "on " or "am " right before `index`, as a word of its own, with its spaces.
    private static func leadIn(before index: String.Index, in line: String) -> Range<String.Index>? {
        func isBlank(_ character: Character) -> Bool { character == " " || character == "\t" }
        func isWordCharacter(_ character: Character) -> Bool {
            character.isLetter || character.isNumber || character == "_"
        }
        var end = index
        while end > line.startIndex, isBlank(line[line.index(before: end)]) { end = line.index(before: end) }
        guard end < index else { return nil }
        var start = end
        while start > line.startIndex, isWordCharacter(line[line.index(before: start)]) {
            start = line.index(before: start)
        }
        guard ["on", "am"].contains(line[start..<end].lowercased()) else { return nil }
        return start..<index
    }

    private static func title(of line: String, removing ranges: [Range<String.Index>]) -> String {
        var result = ""
        var index = line.startIndex
        while index < line.endIndex {
            if let range = ranges.first(where: { $0.contains(index) }) {
                // A removed phrase still separates the words around it.
                if let last = result.last, !last.isWhitespace { result.append(" ") }
                index = range.upperBound
                continue
            }
            let character = line[index]
            if character.isWhitespace {
                if let last = result.last, !last.isWhitespace { result.append(" ") }
            } else {
                result.append(character)
            }
            index = line.index(after: index)
        }
        let title = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? line.trimmingCharacters(in: .whitespacesAndNewlines) : title
    }
}
