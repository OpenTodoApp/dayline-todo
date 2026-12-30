import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoRepository

/// Quick Add's live parser (issue #313): the server's `POST /api/v1/quick-add/parse`
/// through the account's repository (``Repository/parseQuickAdd(_:today:now:)``), which
/// keeps to the route's 60 requests a minute. `today` and `now` come from the device, as
/// upstream asks ("send `today` and `now` from the device", docs/api.md v1.15.0,
/// "Quick-add parse"): the account's day after its day start and the wall-clock time in
/// `calendar`'s zone, read as ``LocalQuickAddParser`` reads them, from the same kind of
/// ``DayContextSource`` (``DayContextSource/quickAddMoment()``, finding D-1).
///
/// **Before the day start** (with 04:00, at 01:30 on Thursday) `today` is Wednesday while
/// the clock shows Thursday's 01:30. The route reads the two as one moment, so the words
/// that count from the clock would be dated a day early: a time alone ("9pm") and an
/// offset in hours or minutes ("in 2 hours"). For a due chip on such words the device's
/// date is taken (``QuickAddParseMapping/datingClockWords(of:in:at:)``); date words ("tomorrow",
/// "Friday") keep the server's date, which counts from the account's day. A repeat rule
/// with such a time ("every day at 9pm") starts on the rule's first day from that date on,
/// as ``LocalQuickAddParser`` dates it.
///
/// The answer is mapped to Quick Add's tokens by ``QuickAddParseMapping``. A failure throws
/// so ``LocalFirstQuickAddParser`` keeps what the device read.
public struct ServerQuickAddParser: QuickAddParsing {
    /// Asks the server about one line, with the account's day and the device's wall time.
    public typealias Ask = @Sendable (_ line: String, _ today: CalendarDay, _ now: WallTime) async throws
        -> QuickAddParseAnswer?

    private let ask: Ask
    /// The account's day (``DayContext``): the same source as the device's parser.
    private let dayContexts: DayContextSource

    /// The app's parser, on the account's repository and its synced day start.
    public init(
        repository: any Repository, calendar: Calendar = .autoupdatingCurrent, now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.init(
            dayContexts: repository.dayContexts(calendars: .fixed(calendar), now: now),
            ask: { line, today, wallTime in try await repository.parseQuickAdd(line, today: today, now: wallTime) })
    }

    /// A parser that asks `ask` (tests and previews).
    /// - Parameter dayStartMinutes: The account's day start in minutes after midnight.
    public init(
        calendar: Calendar = .autoupdatingCurrent, now: @escaping @Sendable () -> Date = { Date() },
        dayStartMinutes: @escaping @Sendable () -> Int = { 0 }, ask: @escaping Ask
    ) {
        self.init(
            dayContexts: DayContextSource(calendars: .fixed(calendar), now: now, dayStartMinutes: dayStartMinutes),
            ask: ask)
    }

    /// A parser that reads the account's day from `dayContexts` and asks `ask`.
    public init(dayContexts: DayContextSource, ask: @escaping Ask) {
        self.ask = ask
        self.dayContexts = dayContexts
    }

    public func parse(_ line: String) async throws -> QuickAddParseResult? {
        guard let answer = try await answer(for: line) else { return nil }
        return QuickAddParseMapping.result(for: answer, line: line)
    }

    /// The route's answer for `line` as sent; `nil` for a line that is not sent.
    public func answer(for line: String) async throws -> QuickAddParseAnswer? {
        let moment = dayContexts.quickAddMoment()
        guard let answer = try await ask(line, moment.today, moment.wallTime) else { return nil }
        return QuickAddParseMapping.datingClockWords(of: answer, in: line, at: moment)
    }
}

extension QuickAddParseMapping {
    /// `answer` with the date of a due chip on words that count from the clock taken from
    /// the device, when it was asked before the day start (see ``ServerQuickAddParser``).
    /// Otherwise, and for every other answer, `answer` itself.
    ///
    /// The chip's words, taken from `line` (the line that was sent) at the chip's position,
    /// are read as ``LocalDuePhrase`` reads them: a time alone is dated as the device dates
    /// it (its next occurrence, ``LocalQuickAddGrammar``), with the server's time; an offset
    /// in hours or minutes is dated by the device's clock. Words the device does not read,
    /// or reads as a day, keep the server's date. A due chip's `text` is the route's label
    /// of the due ("Thu 12 Mar 21:00"), not the words, so it is never read.
    ///
    /// With a repeat rule ("every Wednesday at 9pm") that date is only the earliest: the
    /// series starts on the rule's first day from it on, and its stored rule is written for
    /// that day, as ``LocalQuickAddParser`` does (``series(of:in:from:at:)``).
    public static func datingClockWords(of answer: QuickAddParseAnswer, in line: String, at moment: QuickAddMoment)
        -> QuickAddParseAnswer
    {
        guard moment.isBeforeDayStart, let due = answer.fields.due, let time = due.time,
            let chip = answer.chips.first(where: { $0.kind == "due" }),
            let words = UTF16Offsets(line).words(of: chip, in: line),
            let phrase = LocalDuePhrase(
                in: words, now: moment.now, calendar: moment.calendar, dayStart: moment.dayStart),
            phrase.due.time != nil
        else { return answer }
        var day: CalendarDay
        if !phrase.namesDay {
            day = LocalQuickAddGrammar.day(
                forTimeAlone: time, today: moment.today, dayStart: moment.dayStart, now: moment.now,
                calendar: moment.calendar)
        } else if phrase.words.count == 1 {
            // "in 2 hours": the day and the time from the same words.
            day = phrase.due.date
        } else {
            return answer
        }
        var dated = answer
        if answer.fields.recurrence != nil {
            guard let series = series(of: answer, in: line, from: day, at: moment) else { return answer }
            (day, dated.fields.recurrence) = (series.first, series.rule)
        }
        dated.fields.due = Due(date: day, time: time, timeZoneIdentifier: due.timeZoneIdentifier)
        return dated
    }

    /// The first day of the series `answer` sets, on or after `earliest`, and its rule as
    /// stored for that day. `nil` when the device does not read the `recurrence` chip's words
    /// (the user's own) as the rule the route stored for its own first day, or when the series
    /// would end before it starts: the route's answer then stands.
    private static func series(
        of answer: QuickAddParseAnswer, in line: String, from earliest: CalendarDay, at moment: QuickAddMoment
    ) -> (first: CalendarDay, rule: String)? {
        guard let stored = answer.fields.recurrence, let routeDay = answer.fields.due?.date,
            let chip = answer.chips.first(where: { $0.kind == "recurrence" }),
            let words = UTF16Offsets(line).words(of: chip, in: line),
            let repetition = LocalQuickAddGrammar(
                line: words, today: moment.today, now: moment.now, calendar: moment.calendar
            ).phrases().repetition?.value,
            // The route's stored form depends on its first day: "every 2 weeks on wednesday"
            // is stored as "every 2 weeks" for a Wednesday.
            repetition.rule(startingOn: routeDay).stored(due: routeDay) == stored
        else { return nil }
        let first = repetition.rule.firstOccurrence(onOrAfter: earliest)
        let rule = repetition.rule(startingOn: first)
        if case let .until(lastDay) = rule.end, first > lastDay { return nil }
        return (first, rule.stored(due: first))
    }
}

/// How an answer of the parse route becomes Quick Add's tokens (issue #313).
///
/// - **Chips carry the positions.** Each chip names the part of the line it comes from in
///   UTF-16 code units (upstream internal/httpapi/quickadd.go v1.15.0, `utf16Index`); they
///   are converted to the `Character` offsets of ``QuickAddToken/range``. A `due` chip
///   becomes a due token with `fields.due`, a `priority` chip a priority token with
///   `fields.priority`, a `project` chip a project token with `fields.project_id`, a
///   `recurrence` chip a repeat token with `fields.recurrence` (issue #312), and, when no
///   due chip names a date, `fields.due` as the rule's first date. A chip whose field is
///   missing, or whose span is not in the line, is left out. Other kinds (evening,
///   day part, someday, sector, labels, energy, estimate, reminders, links,
///   unmatched) are not mapped yet: their words stay in the title.
/// - **One recognised part has no chip.** When a line has a date *and* a time ("tomorrow
///   3pm"), the server writes one due chip on the date's words and none for the time's
///   ("the date chip already shows the time", upstream `chipsOf`), yet the time leaves the
///   answer's `title`. The time's words are found as upstream's web client knows them
///   from its own parser: the words the line has and `title` lacks. The line's words are
///   matched with the title's from the end, so a repeated word ("3pm 3pm") is taken where
///   the parser took it, at its first occurrence; words under a chip and `~energy` words
///   are not counted. Those words become due tokens as well. When the words cannot be
///   matched with the title, only the chips are used.
public enum QuickAddParseMapping {
    /// The tokens `answer` recognises in `line`, the line that was sent.
    public static func result(for answer: QuickAddParseAnswer, line: String) -> QuickAddParseResult {
        let offsets = UTF16Offsets(line)
        var tokens: [QuickAddToken] = []
        var dueChip = false
        let datedWords = answer.chips.contains { $0.kind == "due" }
        for chip in answer.chips {
            guard let value = value(of: chip, fields: answer.fields, datedWords: datedWords),
                let range = offsets.characters(chip)
            else {
                continue
            }
            if case .due = value { dueChip = true }
            if let token = QuickAddToken(value: value, range: range, in: line) { tokens.append(token) }
        }
        if dueChip, let due = answer.fields.due, due.time != nil {
            let covered = answer.chips.filter { $0.kind != "unmatched" }.compactMap(offsets.characters)
            for range in unchippedWords(in: line, title: answer.title, covered: covered) {
                if let token = QuickAddToken(value: .due(due), range: range, in: line) { tokens.append(token) }
            }
        }
        return QuickAddParseResult(tokens: tokens.sorted { $0.range.lowerBound < $1.range.lowerBound })
    }

    /// The server's reading of `line` with the device's (`local`) for the words the server
    /// left alone (issue #427, "merge, do not replace"):
    ///
    /// - Every token of the server stays. Words under any of its chips, mapped or not
    ///   (`estimate`, …), are the server's; only an `unmatched` chip, a `#name`
    ///   that didn't set the project, and a `label` chip, whose `@name` the device reads with
    ///   the labels it knows, are free.
    /// - For an option the server did not set, the device's tokens are added when all of
    ///   their words are free: `tom` when the server does not know it, or the device's own
    ///   match for an unmatched `#name`.
    /// - A due date the device read from more words than the server (the server's date
    ///   words plus free ones, as in "tom at 09:00" when the server reads only the time)
    ///   replaces the server's: one date from all the words, not two from parts.
    /// - A hint of the device about words the server did read is dropped.
    public static func result(for answer: QuickAddParseAnswer, line: String, adding local: QuickAddParseResult?)
        -> QuickAddParseResult
    {
        var result = result(for: answer, line: line)
        guard let local else { return result }
        let offsets = UTF16Offsets(line)
        // Labels are the device's: the server's `label` chips are not mapped (they may name a
        // label the server would create), so their words are free for the device's `@name`.
        let claimed =
            answer.chips.filter { $0.kind != "unmatched" && $0.kind != "label" }.compactMap(offsets.characters)
            + result.tokens.map(\.range)
        func isFree(_ token: QuickAddToken) -> Bool { !claimed.contains { $0.overlaps(token.range) } }
        for option in QuickAddOption.allCases {
            let device = local.tokens.filter { $0.option == option }
            let server = result.tokens.filter { $0.option == option }
            guard !device.isEmpty else { continue }
            if server.isEmpty {
                if device.allSatisfy(isFree) { result.tokens += device }
            } else if option == .due {
                let coversServer = server.allSatisfy { token in device.contains { $0.range.overlaps(token.range) } }
                let onlyOwnWords = device.allSatisfy { token in
                    isFree(token) || server.contains { $0.range.overlaps(token.range) }
                }
                if coversServer, onlyOwnWords, device.contains(where: isFree) {
                    result.tokens.removeAll { $0.option == .due }
                    result.tokens += device
                }
            }
        }
        result.tokens.sort { $0.range.lowerBound < $1.range.lowerBound }
        result.hints = local.hints.filter { hint in !result.tokens.contains { $0.range.overlaps(hint.range) } }
        return result
    }

    /// What `chip` sets. A `recurrence` chip carries `fields.due` as the rule's first date
    /// when no due chip names a date (`datedWords`): the route then dates the task by the
    /// rule alone ("Water plants every Monday" is due on the next Monday).
    private static func value(of chip: QuickAddParseAnswer.Chip, fields: QuickAddParseAnswer.Fields, datedWords: Bool)
        -> QuickAddToken.Value?
    {
        switch chip.kind {
        case "due": fields.due.map { .due($0) }
        case "deadline": fields.deadline.map { .deadline($0) }
        case "priority": fields.priority.map { .priority($0) }
        case "project": fields.projectID.map { .project($0) }
        case "recurrence": fields.recurrence.map { .recurrence($0, firstDue: datedWords ? nil : fields.due) }
        default: nil
        }
    }

    /// The words of `line` (as `Character` ranges) that `title` lacks and no chip covers.
    /// Empty when the line's other words do not spell out `title`.
    static func unchippedWords(in line: String, title: String, covered: [Range<Int>]) -> [Range<Int>] {
        let characters = Array(line)
        var words: [(range: Range<Int>, text: String)] = []
        var start: Int?
        for index in 0...characters.count {
            let isSpace = index == characters.count || characters[index].isWhitespace
            if isSpace, let begin = start {
                // The quote characters leave the title (upstream `stripSpans`).
                let text = String(characters[begin..<index].filter { $0 != "\"" })
                if !text.isEmpty { words.append((begin..<index, text)) }
                start = nil
            } else if !isSpace, start == nil {
                start = index
            }
        }
        var titleWords = title.split(whereSeparator: \.isWhitespace).map(String.init)
        var removed: [Range<Int>] = []
        for word in words.reversed() {
            if covered.contains(where: { $0.overlaps(word.range) }) { continue }
            if titleWords.last == word.text {
                titleWords.removeLast()
            } else if !word.text.hasPrefix("~") {
                removed.append(word.range)
            }
        }
        guard titleWords.isEmpty else { return [] }
        return removed.reversed()
    }

    /// Converts UTF-16 offsets of a line to `Character` offsets.
    private struct UTF16Offsets {
        /// The UTF-16 offset each `Character` starts at, and the line's length last.
        private let starts: [Int]

        init(_ line: String) {
            var starts: [Int] = []
            var offset = 0
            for character in line {
                starts.append(offset)
                offset += character.utf16.count
            }
            starts.append(offset)
            self.starts = starts
        }

        /// The characters `chip` spans: from the one its start falls in to the one its
        /// end falls in. `nil` for an empty or reversed span, or one outside the line.
        func characters(_ chip: QuickAddParseAnswer.Chip) -> Range<Int>? {
            guard chip.start >= 0, chip.end > chip.start, let total = starts.last, chip.end <= total,
                let lower = starts.lastIndex(where: { $0 <= chip.start }),
                let upper = starts.firstIndex(where: { $0 >= chip.end })
            else { return nil }
            return lower..<upper
        }

        /// The words of `line` that `chip` spans; `nil` when its span is not in the line.
        func words(of chip: QuickAddParseAnswer.Chip, in line: String) -> String? {
            characters(chip).map { String(Array(line)[$0]) }
        }
    }
}
