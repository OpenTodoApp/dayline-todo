import Foundation
import OpenTodoAPI
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing

/// Issue #427: the gold phrases of Todoist's Quick Add, English and German, read on the
/// device with a fixed clock, and the same lines the pinned server answers were recorded
/// for (Tests/OpenTodoAPITests/Fixtures/quick-add-parse-v1.15.0.json), so that every
/// difference between the two parsers is listed with its reason.
///
/// The clock is the fixture's: Thursday 10 December 2026, 09:30, Europe/Berlin.
@Suite("Quick Add: gold phrases, on the device and against the server's answers")
struct QuickAddGoldPhraseTests {
    private static let berlin: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }()
    private static let now = berlin.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 9, minute: 30))!
    private static let work = ProjectID("00000000-0000-4000-8000-00000000000a")
    private static let home = ProjectID("00000000-0000-4000-8000-00000000000b")
    private static let projects: [Project] = [
        Project(id: work, name: "Work"),
        Project(id: home, name: "Home"),
        Project(id: ProjectID("sap"), name: "Work SAP"),
        Project(id: ProjectID("launch"), name: "🚀 Launch"),
        Project(id: ProjectID("paper"), name: "Paper Work"),
        Project(id: ProjectID("büro"), name: "Büro"),
        Project(id: ProjectID("garden-a"), name: "Garden North"),
        Project(id: ProjectID("garden-b"), name: "Garden South"),
    ]

    private static func parser(at now: Date = now, projects: [Project] = projects) -> LocalQuickAddParser {
        LocalQuickAddParser(calendar: berlin, now: { now }, projects: { projects })
    }

    /// `"2026-12-11"` or `"2026-12-11 09:00"` as a floating due date.
    private static func due(_ text: String) -> Due {
        let parts = text.split(separator: " ")
        return Due(date: CalendarDay(String(parts[0]))!, time: parts.count > 1 ? WallTime(String(parts[1])) : nil)
    }

    private static func dues(_ tokens: [QuickAddToken]) -> [Due] {
        tokens.compactMap { if case let .due(due) = $0.value { due } else { nil } }
    }

    // MARK: - Dates

    @Test(
        "Days, abbreviations, weekdays, offsets, periods and explicit dates",
        arguments: [
            // Today, tomorrow and their short forms.
            ("today", "2026-12-10"), ("tod", "2026-12-10"), ("heute", "2026-12-10"), ("heu", "2026-12-10"),
            ("tomorrow", "2026-12-11"), ("tom", "2026-12-11"), ("tmr", "2026-12-11"), ("tmrw", "2026-12-11"),
            ("morgen", "2026-12-11"), ("mor", "2026-12-11"), ("übermorgen", "2026-12-12"),
            // Weekdays: the next one after today (a Thursday).
            ("mon", "2026-12-14"), ("tue", "2026-12-15"), ("wed", "2026-12-16"), ("thu", "2026-12-17"),
            ("fri", "2026-12-11"), ("sat", "2026-12-12"), ("sun", "2026-12-13"), ("friday", "2026-12-11"),
            ("Mo", "2026-12-14"), ("Di", "2026-12-15"), ("Mi", "2026-12-16"), ("Do", "2026-12-17"),
            ("Fr", "2026-12-11"), ("Sa", "2026-12-12"), ("So", "2026-12-13"), ("Freitag", "2026-12-11"),
            // "next" is the weekday of next week.
            ("next mon", "2026-12-14"), ("next fri", "2026-12-18"), ("next thursday", "2026-12-17"),
            ("nächsten Montag", "2026-12-14"), ("nächster Freitag", "2026-12-18"), ("kommenden Freitag", "2026-12-18"),
            ("this fri", "2026-12-11"), ("diesen Freitag", "2026-12-11"),
            // Offsets.
            ("in 3 days", "2026-12-13"), ("in 3d", "2026-12-13"), ("+3d", "2026-12-13"), ("+3 days", "2026-12-13"),
            ("in 5 days", "2026-12-15"), ("+5 days", "2026-12-15"),
            ("in 3 Tagen", "2026-12-13"), ("+3 Tage", "2026-12-13"), ("in 5 Tagen", "2026-12-15"),
            ("in 2 weeks", "2026-12-24"), ("in 2w", "2026-12-24"), ("+2w", "2026-12-24"), ("in 3 weeks", "2026-12-31"),
            ("in 2 Wochen", "2026-12-24"), ("in 3 Wochen", "2026-12-31"), ("+1 Woche", "2026-12-17"),
            ("in 2 months", "2027-02-10"), ("in 2 Monaten", "2027-02-10"), ("+1mo", "2027-01-10"),
            ("in 1 year", "2027-12-10"), ("in 1 Jahr", "2027-12-10"),
            ("in 2 hours", "2026-12-10 11:30"), ("in 2 Stunden", "2026-12-10 11:30"), ("+2h", "2026-12-10 11:30"),
            ("in 45 min", "2026-12-10 10:15"), ("in 15 hours", "2026-12-11 00:30"),
            // Periods.
            ("next week", "2026-12-14"), ("nächste Woche", "2026-12-14"), ("naechste Woche", "2026-12-14"),
            ("next month", "2027-01-01"), ("nächsten Monat", "2027-01-01"),
            ("next year", "2027-01-01"), ("nächstes Jahr", "2027-01-01"),
            ("this weekend", "2026-12-12"), ("dieses Wochenende", "2026-12-12"), ("am Wochenende", "2026-12-12"),
            ("next weekend", "2026-12-19"), ("nächstes Wochenende", "2026-12-19"),
            // Fuzzy dates.
            ("end of month", "2026-12-31"), ("Monatsende", "2026-12-31"),
            ("mid january", "2027-01-15"), ("Mitte Januar", "2027-01-15"),
            ("end of february", "2027-02-28"), ("Ende Februar", "2027-02-28"),
            // Explicit dates.
            ("jan 27", "2027-01-27"), ("27 jan", "2027-01-27"), ("27. Jan", "2027-01-27"), ("27th jan", "2027-01-27"),
            ("jan 27th", "2027-01-27"), ("27th of january", "2027-01-27"), ("27. Januar 2028", "2028-01-27"),
            ("27/1", "2027-01-27"), ("1/27", "2027-01-27"), ("27/1/2028", "2028-01-27"),
            ("2026-12-27", "2026-12-27"), ("2027-01-27", "2027-01-27"),
            ("27.01.", "2027-01-27"), ("27.01.2027", "2027-01-27"),
            ("27th", "2026-12-27"), ("31st", "2026-12-31"), ("1st", "2027-01-01"), ("am 27.", "2026-12-27"),
            ("starting jan 4", "2027-01-04"), ("ab 4. Jan", "2027-01-04"),
        ])
    func date(phrase: String, expected: String) async throws {
        let line = "Call Anna \(phrase)"
        let tokens = try #require(await Self.parser().parse(line)?.tokens, "\(phrase)")
        #expect(tokens.map(\.text) == [phrase])
        #expect(tokens.map(\.value) == [.due(Self.due(expected))])
        #expect(QuickAddLine.title(line, removing: tokens) == "Call Anna")
    }

    // MARK: - Times

    @Test(
        "Times, bare hours after at/um, and parts of the day",
        arguments: [
            ("at 10", ["at 10"], "2026-12-10 10:00"), ("um 10", ["um 10"], "2026-12-10 10:00"),
            ("6pm", ["6pm"], "2026-12-10 18:00"), ("16:00", ["16:00"], "2026-12-10 16:00"),
            ("18 Uhr", ["18 Uhr"], "2026-12-10 18:00"), ("um 16:00", ["um 16:00"], "2026-12-10 16:00"),
            ("9am", ["9am"], "2026-12-11 09:00"), ("21:00", ["21:00"], "2026-12-10 21:00"),
            // 09:00 has passed at 09:30: alone it is tomorrow's.
            ("at 9", ["at 9"], "2026-12-11 09:00"), ("um 9", ["um 9"], "2026-12-11 09:00"),
            ("fri 7pm", ["fri", "7pm"], "2026-12-11 19:00"),
            ("tom at 09:00", ["tom", "at 09:00"], "2026-12-11 09:00"),
            ("mor um 9", ["mor", "um 9"], "2026-12-11 09:00"),
            ("tod at 9", ["tod", "at 9"], "2026-12-10 09:00"),
            ("in 3d at 14:00", ["in 3d", "at 14:00"], "2026-12-13 14:00"),
            // Parts of the day.
            ("tom morning", ["tom", " morning"], "2026-12-11 09:00"),
            ("tomorrow afternoon", ["tomorrow", " afternoon"], "2026-12-11 15:00"),
            ("tom night", ["tom", " night"], "2026-12-11 21:00"),
            ("fri evening", ["fri", " evening"], "2026-12-11 18:00"),
            ("morgen früh", ["morgen", " früh"], "2026-12-11 09:00"),
            ("morgen nachmittag", ["morgen", " nachmittag"], "2026-12-11 15:00"),
            ("heute abend", ["heute", " abend"], "2026-12-10 18:00"),
            ("Freitag Abend", ["Freitag", " Abend"], "2026-12-11 18:00"),
            ("in the afternoon", ["in the afternoon"], "2026-12-10 15:00"),
            ("at night", ["at night"], "2026-12-10 21:00"),
            ("nachmittags", ["nachmittags"], "2026-12-10 15:00"), ("nachts", ["nachts"], "2026-12-10 21:00"),
            ("vormittags", ["vormittags"], "2026-12-10 10:00"), ("morgens", ["morgens"], "2026-12-11 09:00"),
            ("tom noon", ["tom", "noon"], "2026-12-11 12:00"),
            // Beside a clock time that agrees, the part of the day only describes it (issue #42).
            ("tomorrow morning at 8", ["tomorrow", " morning", "at 8"], "2026-12-11 08:00"),
            ("morgen früh um 8", ["morgen", " früh", "um 8"], "2026-12-11 08:00"),
            ("heute Abend um 19:00", ["heute", " Abend", "um 19:00"], "2026-12-10 19:00"),
            ("heute Abend um 20 Uhr", ["heute", " Abend", "um 20 Uhr"], "2026-12-10 20:00"),
            ("tomorrow evening at 8pm", ["tomorrow", " evening", "at 8pm"], "2026-12-11 20:00"),
            ("8 Uhr morgens", ["8 Uhr", "morgens"], "2026-12-11 08:00"),
        ])
    func time(phrase: String, words: [String], expected: String) async throws {
        let line = "Call Anna \(phrase)"
        let tokens = try #require(await Self.parser().parse(line)?.tokens, "\(phrase)")
        #expect(tokens.map(\.text) == words)
        #expect(Self.dues(tokens) == words.map { _ in Self.due(expected) })
        #expect(QuickAddLine.title(line, removing: tokens) == "Call Anna")
    }

    @Test("`tom at 09:00` is tomorrow 09:00 before and after 09:00 (observed line 2)")
    func tomorrowBeforeAndAfterNine() async throws {
        for (hour, minute) in [(8, 0), (9, 0), (9, 30), (23, 59)] {
            let now = Self.berlin.date(
                from: DateComponents(year: 2026, month: 12, day: 10, hour: hour, minute: minute))!
            let tokens = try #require(await Self.parser(at: now).parse("parser test tom at 09:00")?.tokens)
            #expect(tokens.map(\.text) == ["tom", "at 09:00"])
            #expect(Self.dues(tokens).first == Self.due("2026-12-11 09:00"))
        }
    }

    // MARK: - Repeats

    @Test(
        "Repeat rules: single words, short starts, every other, bounds and from completion",
        arguments: [
            ("every day", "every day", "2026-12-10"), ("daily", "every day", "2026-12-10"),
            ("jeden Tag", "every day", "2026-12-10"), ("täglich", "every day", "2026-12-10"),
            ("weekly", "every week", "2026-12-10"), ("wöchentlich", "every week", "2026-12-10"),
            ("monthly", "every month", "2026-12-10"), ("monatlich", "every month", "2026-12-10"),
            ("yearly", "every year", "2026-12-10"), ("jährlich", "every year", "2026-12-10"),
            ("every 2 days", "every 2 days", "2026-12-10"), ("alle 2 Tage", "every 2 days", "2026-12-10"),
            ("every 3 months", "every 3 months", "2026-12-10"), ("alle 3 Monate", "every 3 months", "2026-12-10"),
            ("every mon, fri", "every monday, friday", "2026-12-11"),
            ("jeden Mo, Fr", "every monday, friday", "2026-12-11"),
            ("ev mon", "every monday", "2026-12-14"), ("jed Mo", "every monday", "2026-12-14"),
            ("ev day", "every day", "2026-12-10"),
            // Every other.
            ("every other week", "every 2 weeks", "2026-12-10"), ("alle zwei Wochen", "every 2 weeks", "2026-12-10"),
            ("every two weeks", "every 2 weeks", "2026-12-10"), ("jede zweite Woche", "every 2 weeks", "2026-12-10"),
            ("every other day", "every 2 days", "2026-12-10"), ("jeden zweiten Tag", "every 2 days", "2026-12-10"),
            ("jeden dritten Tag", "every 3 days", "2026-12-10"),
            // On a task due on that very weekday the stored form is the one a 1.0 client reads.
            ("every other fri", "every 2 weeks", "2026-12-11"),
            ("jeden zweiten Freitag", "every 2 weeks", "2026-12-11"),
            ("jeden zweiten Freitag im Monat", "every 2nd friday", "2026-12-11"),
            // Bounds.
            ("every day until jan 5", "every day until 2027-01-05", "2026-12-10"),
            ("jeden Tag bis 5. Jan", "every day until 2027-01-05", "2026-12-10"),
            ("every day until 2027-01-05", "every day until 2027-01-05", "2026-12-10"),
            ("daily until tomorrow", "every day until 2026-12-11", "2026-12-10"),
            ("every day for 3 weeks", "every day until 2026-12-30", "2026-12-10"),
            ("jeden Tag für 3 Wochen", "every day until 2026-12-30", "2026-12-10"),
            ("every week for 2 months", "every week until 2027-02-09", "2026-12-10"),
            ("every mon for 3 times", "every monday for 3 times", "2026-12-14"),
            // From completion, in Todoist's spelling and the server's.
            ("every! 3 days", "every 3 days after completion", "2026-12-10"),
            ("alle! 3 Tage", "every 3 days after completion", "2026-12-10"),
            ("every 3 days after completion", "every 3 days after completion", "2026-12-10"),
            ("alle 3 Tage nach Erledigung", "every 3 days after completion", "2026-12-10"),
        ])
    func repeatRule(phrase: String, rule: String, first: String) async throws {
        let line = "Water plants \(phrase)"
        let tokens = try #require(await Self.parser().parse(line)?.tokens, "\(phrase)")
        #expect(tokens.map(\.text) == [phrase])
        #expect(tokens.map(\.value) == [.recurrence(rule, firstDue: Self.due(first))])
        #expect(RepeatRule.parse(rule) != nil, "a rule the server stores")
    }

    /// "after", "in", "on", "and" and "for" can continue a rule ("after completion", "on
    /// friday"). Followed by an ordinary word they are words of the title, and the rule
    /// before them is complete: the line reads the same as it does without those words.
    @Test(
        "A complete repeat rule stands when an ordinary word follows it; the rest of the line is read",
        arguments: [
            ("Gym every day after work p1", "every day", ["every day", "p1"], "Gym after work"),
            ("Training jeden Tag nach der Arbeit p1", "every day", ["jeden Tag", "p1"], "Training nach der Arbeit"),
            ("Call home every monday in Berlin", "every monday", ["every monday"], "Call home in Berlin"),
            ("Stand-up every week on Zoom p2", "every week", ["every week", "p2"], "Stand-up on Zoom"),
            ("Tidy up every friday and relax", "every friday", ["every friday"], "Tidy up and relax"),
            ("Lunch every tuesday for Anna", "every tuesday", ["every tuesday"], "Lunch for Anna"),
            ("Water plants every day in #work", "every day", ["every day", "#work"], "Water plants in"),
        ])
    func repeatRuleBeforeAnOrdinaryWord(line: String, rule: String, words: [String], title: String) async throws {
        let tokens = try #require(await Self.parser().parse(line)?.tokens, "\(line)")
        #expect(tokens.map(\.text) == words, "\(line)")
        let rules = tokens.compactMap { token -> String? in
            if case let .recurrence(rule, _) = token.value { return rule }
            return nil
        }
        #expect(rules == [rule], "\(line)")
        #expect(QuickAddLine.title(line, removing: tokens) == title)
    }

    @Test(
        "A rule that a number, a weekday or the end of the line could still continue is unfinished",
        arguments: ["Gym every day after", "Gym every day after 3", "Gym every monday and", "Gym every week on the"])
    func unfinishedRepeatRule(line: String) async throws {
        let tokens = try await Self.parser().parse(line)?.tokens ?? []
        #expect(tokens.isEmpty, "\(line): read \(tokens.map(\.text))")
    }

    @Test("A start date begins the series: `starting`, `ab`")
    func repeatStart() async throws {
        for line in ["Review every week starting jan 4", "Prüfen jede Woche ab 4. Jan"] {
            let tokens = try #require(await Self.parser().parse(line)?.tokens)
            #expect(tokens.map(\.value) == [.recurrence("every week", firstDue: nil), .due(Self.due("2027-01-04"))])
        }
    }

    // MARK: - Priority and project

    @Test("Priority", arguments: [("p1", 1), ("p2", 2), ("p3", 3), ("p4", 4), ("P1", 1)])
    func priority(phrase: String, level: Int) async throws {
        #expect(try await Self.parser().parse("Call Anna \(phrase)")?.tokens.map(\.value) == [.priority(level)])
    }

    @Test(
        "#project: whole name, start, a word of the name, a part, several words, without accents or emoji",
        arguments: [
            ("#Work", "00000000-0000-4000-8000-00000000000a"), ("#work", "00000000-0000-4000-8000-00000000000a"),
            ("#ho", "00000000-0000-4000-8000-00000000000b"),
            ("#sap", "sap"), ("#SAP", "sap"), ("#worksap", "sap"), ("#Work SAP", "sap"), ("#work  sap", "sap"),
            ("#launch", "launch"), ("#lau", "launch"), ("#unch", "launch"),
            ("#Paper Work", "paper"), ("#paper", "paper"), ("#pap", "paper"),
            ("#Büro", "büro"), ("#buro", "büro"), ("#BÜRO", "büro"),
            ("#Garden North", "garden-a"), ("#gardens", "garden-b"), ("#south", "garden-b"),
        ])
    func project(reference: String, id: String) async throws {
        let line = "Call Anna \(reference) p2"
        let result = try #require(await Self.parser().parse(line))
        #expect(result.tokens.map(\.text) == [reference, "p2"])
        #expect(result.tokens.first?.value == .project(ProjectID(id)))
        #expect(result.hints.isEmpty)
        #expect(QuickAddLine.title(line, removing: result.tokens) == "Call Anna")
    }

    @Test("A `#name` that is not applied stays text and says why; the rest of the line is read")
    func projectHints() async throws {
        let missing = try #require(await Self.parser().parse("Call Anna #nowhere p1"))
        #expect(missing.tokens.map(\.text) == ["p1"])
        #expect(missing.hints == [QuickAddHint(text: "#nowhere", range: 10..<18, reason: .noProject)])

        let several = try #require(await Self.parser().parse("Call Anna #garden tom"))
        #expect(several.tokens.map(\.text) == ["tom"])
        #expect(several.hints.map(\.reason) == [.severalProjects(["Garden North", "Garden South"])])

        // "Work" by its whole name is not ambiguous with "Work SAP" and "Paper Work".
        let exact = try #require(await Self.parser().parse("#work"))
        #expect(exact.tokens.map(\.value) == [.project(Self.work)] && exact.hints.isEmpty)
        // "wor" starts two names.
        let prefix = try #require(await Self.parser().parse("#wor"))
        #expect(prefix.tokens.isEmpty)
        #expect(prefix.hints.map(\.reason) == [.severalProjects(["Work", "Work SAP"])])

        let two = try #require(await Self.parser().parse("Call #home #sap p3"))
        #expect(two.tokens.map(\.text) == ["p3"])
        #expect(two.hints.map(\.reason) == [.severalReferences, .severalReferences])

        let alone = try #require(await Self.parser().parse("#nowhere"))
        #expect(alone.tokens.isEmpty && alone.hints.count == 1)
    }

    @Test("The words of a project name are not read as anything else")
    func longNameShieldsItsWords() async throws {
        let projects = Self.projects + [Project(id: ProjectID("fri"), name: "Home Friday")]
        let result = try #require(await Self.parser(projects: projects).parse("Clean #Home Friday tom"))
        #expect(result.tokens.map(\.text) == ["#Home Friday", "tom"])
        #expect(result.tokens.map(\.value) == [.project(ProjectID("fri")), .due(Self.due("2026-12-11"))])
        // Without such a project "Friday" is the date.
        let plain = try #require(await Self.parser().parse("Clean #Home Friday"))
        #expect(plain.tokens.map(\.text) == ["#Home", "Friday"])
    }

    // MARK: - Whole lines

    @Test("The observed lines (issue #427)")
    func observed() async throws {
        // 2: `tom` sets the date, `#sap` finds "Work SAP"; a duration has no field yet.
        let line = "parser test tom at 09:00 p1 #sap 30m"
        let result = try #require(await Self.parser().parse(line))
        #expect(result.tokens.map(\.text) == ["tom", "at 09:00", "p1", "#sap"])
        #expect(Self.dues(result.tokens) == [Self.due("2026-12-11 09:00"), Self.due("2026-12-11 09:00")])
        #expect(result.tokens.suffix(2).map(\.value) == [.priority(1), .project(ProjectID("sap"))])
        #expect(result.hints.isEmpty)
        #expect(QuickAddLine.title(line, removing: result.tokens) == "parser test 30m")

        // 1: a German title with a priority and a project.
        let german = "Angebot für den Kunden schreiben p1 #sap"
        let found = try #require(await Self.parser().parse(german))
        #expect(found.tokens.map(\.value) == [.priority(1), .project(ProjectID("sap"))])
        #expect(QuickAddLine.title(german, removing: found.tokens) == "Angebot für den Kunden schreiben")

        // 3: the offsets.
        for (phrase, day) in [("+3d", "2026-12-13"), ("in 3d", "2026-12-13"), ("next week", "2026-12-14"),
            ("next month", "2027-01-01")]
        {
            #expect(try await Self.dues(Self.parser().parse("x \(phrase)")?.tokens ?? []) == [Self.due(day)])
        }
        let hours = try await Self.parser().parse("x in 2 hours")?.tokens ?? []
        #expect(Self.dues(hours) == [Self.due("2026-12-10 11:30")])
        #expect(
            try await Self.parser().parse("x every other week")?.tokens.map(\.value)
                == [.recurrence("every 2 weeks", firstDue: Self.due("2026-12-10"))])
    }

    @Test("Everything at once, in English and German")
    func wholeLines() async throws {
        let english = "Send report ev fri at 10 starting next week p2 #Work SAP"
        let first = try #require(await Self.parser().parse(english))
        #expect(first.tokens.map(\.text) == ["ev fri", "at 10", "starting next week", "p2", "#Work SAP"])
        #expect(Self.dues(first.tokens).first == Self.due("2026-12-14 10:00"))
        #expect(QuickAddLine.title(english, removing: first.tokens) == "Send report")

        let german = "Bericht senden jeden zweiten Freitag um 10 p2 #büro"
        let second = try #require(await Self.parser().parse(german))
        #expect(second.tokens.map(\.text) == ["jeden zweiten Freitag", "um 10", "p2", "#büro"])
        #expect(second.tokens.first?.value == .recurrence("every 2 weeks", firstDue: nil))
        #expect(Self.dues(second.tokens).first == Self.due("2026-12-11 10:00"))
    }

    /// Phrases the device deliberately leaves as text, each with its reason. Nothing here
    /// may become a token: no field is invented, and plain words stay plain.
    @Test(
        "Left as text, with the reason",
        arguments: [
            // Blocked on the server or the client's model (issue #427, "Blocked on server").
            ("Call Anna 30m", "a duration: Quick Add has no duration option yet"),
            ("Call Anna for 30m", "a duration: Quick Add has no duration option yet"),
            ("Call Anna für 30 min", "a duration: Quick Add has no duration option yet"),
            ("Call Anna from 21:00 to 22:00", "two times: a duration has no field; a conflict stays text"),
            ("Call Anna @email", "a label: Quick Add has no label option yet"),
            ("Call Anna {march 30}", "a deadline: Quick Add has no deadline option yet"),
            ("Report deadline friday", "the server reads a deadline here, not a due date"),
            ("Call Anna !30m before", "a reminder: Quick Add has no reminder option yet"),
            ("Call Anna +Anna", "an assignee: the parse route has no field for it"),
            ("Call Anna #Work /Admin", "checked below: only the project is read, the section stays"),
            ("Dinner tonight", "the server sets its evening flag, which a token cannot carry"),
            // Words that only look like phrases.
            ("Things to do", "`do` is Thursday only as German writes it: `Do`"),
            ("Review To Do list", "`To Do` in a title is not Thursday"),
            ("Support hotline 24/7", "around the clock, not 24 July"),
            ("Das ist so gut", "`so` is Sunday only as German writes it: `So`"),
            ("Do it", "a German two-letter weekday is not the first word"),
            ("Call Fr. Miller", "a title, not Friday"),
            ("Call Tom", "a name: the short forms are lowercase only"),
            ("Der Tod und das Mädchen", "a noun, capitalised"),
            ("EV charging", "an abbreviation, not `ev`"),
            ("Frau Mor anrufen", "a name: the short forms are lowercase only"),
            ("Version 3d printing", "an offset needs `in` or `+`"),
            ("Buy 3 parts at 5 %", "a bare hour is not followed by a unit sign"),
            ("Meet at 100 Main Street", "not an hour"),
            ("Postpone um 3 Tage", "a count of days, not an hour"),
            ("Chapter 3. is done", "a German day of the month needs `am`"),
            ("3/4 cup of flour", "a slash date that reads both ways needs the account's date order"),
            ("1th of never", "not an ordinal"),
            ("Good morning routine", "a part of the day needs a day before it, or `in the`"),
            ("alle Rechnungen", "`alle` without a rule"),
            ("every now and then", "`every` without a rule"),
            ("Call every Monday and", "an unfinished rule keeps its weekday from becoming a date"),
            ("today or tomorrow", "two dates"),
            ("Call Anna tomorrow morning at 8pm", "two times: 20:00 is not in the morning"),
            ("Anna anrufen heute Abend um 8", "two times: `um 8` is 08:00, not in the evening"),
            ("Tabletten morgens und um 11 Uhr", "two times, joined by `und`"),
            ("\"tom\" https://example.invalid/tom name@tom.invalid", "quotes, links and addresses are shielded"),
        ])
    func leftAsText(line: String, reason: String) async throws {
        let tokens = try await Self.parser().parse(line)?.tokens ?? []
        if line.contains("#Work /Admin") {
            #expect(tokens.map(\.text) == ["#Work"], "\(reason)")
        } else {
            #expect(tokens.isEmpty, "\(line): \(reason); read \(tokens.map(\.text))")
        }
    }

    // MARK: - Against the server's recorded answers

    /// The lines of the pinned fixture where the device reads something else than the
    /// server answered, with the reason; none today. Every other line must agree in due
    /// date, priority, project and repeat rule, as far as the client maps the answer
    /// ("Dinner tonight" sets only the server's evening flag, which is not mapped, and
    /// "Report deadline friday" only its deadline: both read as nothing on either side).
    private static let differences: [String: String] = [:]

    private struct Recorded {
        var line: String
        var answer: QuickAddParseAnswer
    }

    private static let recorded: [Recorded] = {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("OpenTodoAPITests/Fixtures/quick-add-parse-v1.15.0.json")
        guard let data = try? Data(contentsOf: url),
            let entries = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return [] }
        return entries.compactMap { entry in
            guard let line = entry["line"] as? String, entry["today"] as? String == "2026-12-10",
                entry["now"] as? String == "09:30", let raw = entry["answer"],
                let json = try? JSONSerialization.data(withJSONObject: raw),
                let answer = try? JSONDecoder().decode(QuickAddParseAnswer.self, from: json)
            else { return nil }
            return Recorded(line: line, answer: answer)
        }
    }()

    private struct Reading: Equatable {
        var due: Due?
        var priority: Int?
        var project: ProjectID?
        var recurrence: String?

        init(_ tokens: [QuickAddToken]) {
            for token in tokens {
                switch token.value {
                case let .due(value): due = value
                case let .priority(level): priority = level
                case let .project(id): project = id
                case let .recurrence(rule, firstDue):
                    recurrence = rule
                    if let firstDue, due == nil { due = firstDue }
                // The recorded lines name no labels.
                case .label: break
                }
            }
        }
    }

    @Test("The device reads the server's recorded lines the same way; every difference has a reason")
    func parity() async throws {
        #expect(Self.recorded.count >= 20, "the recordings are there, at the suite's clock")
        var differing: Set<String> = []
        for entry in Self.recorded {
            let server = Reading(QuickAddParseMapping.result(for: entry.answer, line: entry.line).tokens)
            let device = Reading(try await Self.parser().parse(entry.line)?.tokens ?? [])
            if server == device { continue }
            differing.insert(entry.line)
            #expect(Self.differences[entry.line] != nil, "\(entry.line): server \(server), device \(device)")
        }
        #expect(differing == Set(Self.differences.keys), "a listed difference that is none any more")
    }

    @Test("With the device's reading merged in, the server's recorded answers are unchanged")
    func mergeKeepsTheServersAnswer() async throws {
        for entry in Self.recorded where Self.differences[entry.line] == nil {
            let server = QuickAddParseMapping.result(for: entry.answer, line: entry.line)
            let device = try await Self.parser().parse(entry.line)
            let merged = QuickAddParseMapping.result(for: entry.answer, line: entry.line, adding: device)
            #expect(Reading(merged.tokens) == Reading(server.tokens), "\(entry.line)")
        }
    }
}
