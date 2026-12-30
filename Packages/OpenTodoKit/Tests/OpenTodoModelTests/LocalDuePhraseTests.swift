import Foundation
import OpenTodoModel
import Testing

/// Dates and times found in a line on the device (issue #350): the task detail's
/// suggestion and the Watch's dictation read them with Quick Add's offline grammar.
@Suite("Local due phrase")
struct LocalDuePhraseTests {
    private static let berlin: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }()

    /// Thursday 10 December 2026, 10:00 in Berlin.
    private static let now = date(2026, 12, 10, hour: 10)

    private static func date(_ year: Int, _ month: Int, _ day: Int, hour: Int, minute: Int = 0) -> Date {
        berlin.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func phrase(_ line: String, now: Date = now, dayStart: DayStart = .midnight) -> LocalDuePhrase? {
        LocalDuePhrase(in: line, now: now, calendar: Self.berlin, dayStart: dayStart)
    }

    @Test(
        "A time attached to a deadline alone never schedules a task for today",
        arguments: ["Call by Friday at 5pm", "Anrufen bis Freitag um 17 Uhr"])
    func deadlineTime(_ line: String) {
        #expect(phrase(line) == nil)
    }

    @Test(
        "Dates in English and German",
        arguments: [
            ("today", 2026, 12, 10), ("heute", 2026, 12, 10),
            ("tomorrow", 2026, 12, 11), ("morgen", 2026, 12, 11),
            ("the day after tomorrow", 2026, 12, 12), ("übermorgen", 2026, 12, 12),
            ("Friday", 2026, 12, 11), ("Freitag", 2026, 12, 11),
            ("Thursday", 2026, 12, 17), ("Donnerstag", 2026, 12, 17),
            // "next" is the weekday of next week, as in Todoist (issue #427).
            ("next Friday", 2026, 12, 18), ("nächsten Freitag", 2026, 12, 18),
            ("in 3 days", 2026, 12, 13), ("in 3 Tagen", 2026, 12, 13),
            ("in 2 weeks", 2026, 12, 24), ("in 2 Wochen", 2026, 12, 24),
            ("12/24", 2026, 12, 24), ("24.12.", 2026, 12, 24), ("24. Dezember", 2026, 12, 24),
            ("December 24", 2026, 12, 24), ("1.12.", 2027, 12, 1),
        ])
    func dates(words: String, year: Int, month: Int, day: Int) throws {
        let found = try #require(phrase("Call Anna \(words)"))
        #expect(found.due == .allDay(year: year, month: month, day: day))
        #expect(found.words == [words])
        #expect(found.title == "Call Anna")
    }

    @Test(
        "Times in English and German",
        arguments: [
            ("3pm", 15, 0), ("3:30pm", 15, 30), ("15:00", 15, 0), ("15 Uhr", 15, 0), ("um 15 Uhr", 15, 0),
            ("at noon", 12, 0), ("mittags", 12, 0), ("abends", 18, 0), ("in the evening", 18, 0),
            ("at 14:00", 14, 0),
        ])
    func times(words: String, hour: Int, minute: Int) throws {
        let found = try #require(phrase("Call Anna \(words)"))
        // Later today: the next occurrence of that minute.
        #expect(found.due == .floating(CalendarDay(year: 2026, month: 12, day: 10), hour: hour, minute: minute))
        #expect(found.due.timeZoneIdentifier == nil, "A floating time, as on the parse route")
        #expect(found.words == [words])
        #expect(found.title == "Call Anna")
    }

    @Test("A date and a time together, in the line's order")
    func dateAndTime() throws {
        let english = try #require(phrase("Call Anna on Friday at 14:00 about the offer"))
        #expect(english.due == .floating(CalendarDay(year: 2026, month: 12, day: 11), hour: 14))
        #expect(english.words == ["Friday", "at 14:00"])
        #expect(english.title == "Call Anna about the offer")

        let german = try #require(phrase("Anna anrufen am Freitag um 14 Uhr"))
        #expect(german.due == .floating(CalendarDay(year: 2026, month: 12, day: 11), hour: 14))
        #expect(german.words == ["Freitag", "um 14 Uhr"])
        #expect(german.title == "Anna anrufen")

        let timeFirst = try #require(phrase("9am tomorrow Standup"))
        #expect(timeFirst.due == .floating(CalendarDay(year: 2026, month: 12, day: 11), hour: 9))
        #expect(timeFirst.words == ["9am", "tomorrow"])
        #expect(timeFirst.title == "Standup")
    }

    @Test("A time that has passed today means tomorrow")
    func passedTime() throws {
        let found = try #require(phrase("Call Anna 9:00"))
        #expect(found.due == .floating(CalendarDay(year: 2026, month: 12, day: 11), hour: 9))
    }

    @Test("Today follows the device's zone and the account's day start")
    func dayStartAndZone() throws {
        // 02:00 on Friday with a 04:30 day start is still Thursday.
        let early = Self.date(2026, 12, 11, hour: 2)
        let found = try #require(phrase("Call Anna tomorrow", now: early, dayStart: DayStart(minutes: 270)))
        #expect(found.due == .allDay(year: 2026, month: 12, day: 11))
        #expect(phrase("Call Anna tomorrow", now: early)?.due == .allDay(year: 2026, month: 12, day: 12))

        // 23:30 in Berlin is already Friday in Auckland.
        var auckland = Calendar(identifier: .gregorian)
        auckland.timeZone = TimeZone(identifier: "Pacific/Auckland")!
        let late = Self.date(2026, 12, 10, hour: 23, minute: 30)
        let there = try #require(LocalDuePhrase(in: "Call Anna today", now: late, calendar: auckland))
        #expect(there.due == .allDay(year: 2026, month: 12, day: 11))
    }

    @Test("Only a date keeps the line as the title")
    func onlyADate() throws {
        let found = try #require(phrase(" tomorrow "))
        #expect(found.title == "tomorrow")
        #expect(found.due == .allDay(year: 2026, month: 12, day: 11))
    }

    @Test("A lead-in word goes only when it is a word of its own before the date")
    func leadIn() throws {
        #expect(phrase("Dinner on Friday")?.title == "Dinner")
        #expect(phrase("Salmon Friday")?.title == "Salmon")
        #expect(phrase("Program Freitag")?.title == "Program")
        // "am" of a time is the time's, not a lead-in of the date.
        let time = try #require(phrase("Run 9 am Friday"))
        #expect(time.words == ["9 am", "Friday"])
        #expect(time.title == "Run")
    }

    @Test("“am” before a German day is the day's, not the time's (issue #42)")
    func germanAm() throws {
        let monday = CalendarDay(year: 2026, month: 12, day: 14)
        let noon = try #require(phrase("Treffen um 12 am Montag"))
        #expect(noon.due == .floating(monday, hour: 12) && noon.words == ["um 12", "Montag"])
        #expect(noon.title == "Treffen")
        let chapter = try #require(phrase("Kapitel 3 am Montag"))
        #expect(chapter.due == .allDay(monday) && chapter.title == "Kapitel 3")
    }

    // MARK: - A part of the day beside a clock time (issue #42)

    struct Described: Sendable, CustomTestStringConvertible {
        var line: String
        var words: [String]
        var title: String
        var day = 11
        var hour: Int
        var minute = 0
        var testDescription: String { line }
    }

    /// Tomorrow is Friday 11 December, today the 10th at 10:00.
    static let described: [Described] = [
        Described(
            line: "Call Anna tomorrow morning at 8", words: ["tomorrow", " morning", "at 8"], title: "Call Anna",
            hour: 8),
        Described(
            line: "Zahnarzt morgen früh um 8", words: ["morgen", " früh", "um 8"], title: "Zahnarzt", hour: 8),
        Described(
            line: "Zahnarzt morgen früh um 8:30 Uhr", words: ["morgen", " früh", "um 8:30 Uhr"], title: "Zahnarzt",
            hour: 8, minute: 30),
        Described(
            line: "Zahnarzt am Freitag Vormittag um 10:30", words: ["Freitag", " Vormittag", "um 10:30"],
            title: "Zahnarzt", hour: 10, minute: 30),
        Described(
            line: "Essen morgen Mittag um 12:30", words: ["morgen", " Mittag", "um 12:30"], title: "Essen", hour: 12,
            minute: 30),
        Described(
            line: "Call Anna tomorrow afternoon at 3pm", words: ["tomorrow", " afternoon", "at 3pm"],
            title: "Call Anna", hour: 15),
        Described(
            line: "Abendessen heute Abend um 19:00 mit Anna", words: ["heute", " Abend", "um 19:00"],
            title: "Abendessen mit Anna", day: 10, hour: 19),
        Described(
            line: "Concert Friday night at 9:30pm", words: ["Friday", " night", "at 9:30pm"], title: "Concert",
            hour: 21, minute: 30),
        // In any order, also with words between them.
        Described(
            line: "Dentist at 8 tomorrow morning", words: ["at 8", "tomorrow", " morning"], title: "Dentist", hour: 8),
        Described(
            line: "Dentist tomorrow at 8 in the morning", words: ["tomorrow", "at 8", "in the morning"],
            title: "Dentist", hour: 8),
        Described(
            line: "Morgen früh Zahnarzt um 8", words: ["Morgen", " früh", "um 8"], title: "Zahnarzt", hour: 8),
        // The hour the part of the day means by itself: none of its words is left over.
        Described(
            line: "Call Anna tomorrow morning at 9", words: ["tomorrow", " morning", "at 9"], title: "Call Anna",
            hour: 9),
        Described(
            line: "Essen heute Abend um 18 Uhr", words: ["heute", " Abend", "um 18 Uhr"], title: "Essen", day: 10,
            hour: 18),
        // Without a day: the next occurrence of the clock time.
        Described(line: "Wake up at 8 in the morning", words: ["at 8", "in the morning"], title: "Wake up", hour: 8),
        Described(
            line: "Tabletten um 11 Uhr morgens", words: ["um 11 Uhr", "morgens"], title: "Tabletten", day: 10, hour: 11),
        Described(line: "Ofen prüfen nachts um 2", words: ["nachts", "um 2"], title: "Ofen prüfen", hour: 2),
    ]

    @Test("A part of the day that agrees with a clock time describes it: the clock time counts", arguments: described)
    func partOfDayWithClockTime(described: Described) throws {
        let found = try #require(phrase(described.line))
        let day = CalendarDay(year: 2026, month: 12, day: described.day)
        #expect(found.due == .floating(day, hour: described.hour, minute: described.minute))
        #expect(found.words == described.words)
        #expect(found.title == described.title)
    }

    @Test(
        "A part of the day that contradicts the clock time, or stands beside it as another time: nothing is read",
        arguments: [
            "Call Anna tomorrow morning at 8pm", "Anna anrufen morgen früh um 20 Uhr",
            "Call Anna tomorrow morning at noon", "Call Anna tomorrow afternoon at 9:00",
            "Anna anrufen morgen Vormittag um 15 Uhr", "Tabletten morgens und abends um 19 Uhr",
            // "At 8" is 08:00, here as everywhere: never guessed to be 20:00.
            "Dinner tomorrow evening at 8", "Essen heute Abend um 8",
            // Two clock times, or two times joined by "and" or "or".
            "Meet tomorrow morning at 8 or 9am", "Treffen morgen früh um 8 oder um 9",
            "Tabletten morgens und um 11 Uhr", "Meet tomorrow morning or at 10", "Meet at 10 or tomorrow morning",
            "Anna treffen morgens oder morgen um 10",
            // After midnight, "Friday night" can be Friday or Saturday.
            "Party Friday night at 1am", "Wecker morgen Nacht um 1 Uhr",
            // Two days stay two days.
            "Meet tomorrow morning or Friday at 8",
        ])
    func contradictingPartOfDay(line: String) {
        #expect(phrase(line) == nil)
    }

    @Test("Quoted words and words that only look like a part of the day stay in the title")
    func partOfDayInOtherText() throws {
        #expect(phrase("Read “tomorrow morning at 8”") == nil)
        #expect(phrase("Lies „morgen früh um 8“") == nil)

        let german = try #require(phrase("Lies „morgen früh um 8“ heute Abend um 19:00"))
        #expect(german.due == .floating(CalendarDay(year: 2026, month: 12, day: 10), hour: 19))
        #expect(german.title == "Lies „morgen früh um 8“")
        // The quoted time contradicts nothing.
        let english = try #require(phrase("Print \"in the evening\" tomorrow morning at 8"))
        #expect(english.due == .floating(CalendarDay(year: 2026, month: 12, day: 11), hour: 8))
        #expect(english.title == "Print \"in the evening\"")

        let routine = try #require(phrase("Good morning routine tomorrow at 8pm"))
        #expect(routine.words == ["tomorrow", "at 8pm"] && routine.title == "Good morning routine")
        let breakfast = try #require(phrase("Frühstück und Abendbrot planen morgen früh um 8"))
        #expect(breakfast.words == ["morgen", " früh", "um 8"] && breakfast.title == "Frühstück und Abendbrot planen")
    }

    @Test(
        "Nothing is found in plain, ambiguous, repeating or shielded lines",
        arguments: [
            "Call Anna", "", "Pay 3/4 of the bill", "Meet Monday or Tuesday", "Water plants every Monday",
            "Jeden Montag Blumen gießen", "Read \"tomorrow never dies\"", "Open https://example.com/tomorrow",
            "File under #tomorrow", "Version 1.2.3",
            // Issue #42: typographic quotes, links without https, mail addresses, possessives, mornings.
            "Read “tomorrow never dies”", "Lies „Ruf morgen an“", "See www.example.invalid/tomorrow",
            "Mail tom.o'brien@example.invalid", "Print today's menu", "Laufen jeden Morgen",
        ])
    func nothing(line: String) {
        #expect(phrase(line) == nil)
    }
}
