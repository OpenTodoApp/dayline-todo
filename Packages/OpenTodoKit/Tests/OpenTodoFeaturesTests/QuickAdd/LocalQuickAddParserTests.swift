import Foundation
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing

@Suite("Quick Add: local recognition")
struct LocalQuickAddParserTests {
    private static let berlin = calendar(in: "Europe/Berlin")
    private static let yearEnd = date(2026, 12, 31, hour: 10, in: berlin)
    private static let projects: [Project] = [
        Project(id: ProjectID("studio"), name: "Studio"),
        Project(id: ProjectID("studio-tools"), name: "Studio Tools"),
        Project(id: ProjectID("paper"), name: "Paper Work"),
        Project(id: ProjectID("prototypes"), name: "Prototypes", parentID: ProjectID("studio")),
        Project(id: ProjectID("other-prototypes"), name: "Prototypes", parentID: ProjectID("paper")),
        Project(id: ProjectID("lab-a"), name: "Lab A"),
        Project(id: ProjectID("lab-b"), name: "Lab B"),
        Project(id: ProjectID("encrypted"), name: "enc:v1:invented"),
    ]

    private let parser = LocalQuickAddParser(calendar: berlin, now: { yearEnd }, projects: { projects })

    private static func calendar(in zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private static func date(
        _ year: Int, _ month: Int, _ day: Int, hour: Int, minute: Int = 0, in calendar: Calendar
    ) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    @Test(
        "Relative days, weekdays and offsets cross the year boundary",
        arguments: [
            ("today", 2026, 12, 31), ("heute", 2026, 12, 31),
            ("tomorrow", 2027, 1, 1), ("morgen", 2027, 1, 1),
            ("the day after tomorrow", 2027, 1, 2), ("day after tomorrow", 2027, 1, 2),
            ("übermorgen", 2027, 1, 2),
            ("Mon", 2027, 1, 4), ("Monday", 2027, 1, 4), ("Mo", 2027, 1, 4), ("Montag", 2027, 1, 4),
            ("Thursday", 2027, 1, 7), ("Donnerstag", 2027, 1, 7),
            // "next" is the weekday of next week, as in Todoist (issue #427).
            ("next Friday", 2027, 1, 8), ("nächsten Freitag", 2027, 1, 8),
            ("in 3 days", 2027, 1, 3), ("in 3 Tagen", 2027, 1, 3),
            ("in 2 weeks", 2027, 1, 14), ("in 2 Wochen", 2027, 1, 14),
        ])
    func relativeDate(phrase: String, year: Int, month: Int, day: Int) async throws {
        let tokens = try await parser.parse("Sketch \(phrase)")?.tokens
        #expect(tokens?.map(\.value) == [.due(.allDay(year: year, month: month, day: day))])
        #expect(tokens?.map(\.text) == [phrase])
    }

    @Test(
        "Explicit dates keep a supplied year or use the next valid date",
        arguments: [
            ("12/24", 2027, 12, 24), ("24.12.", 2027, 12, 24), ("24.12.2027", 2027, 12, 24),
            ("24. Dezember", 2027, 12, 24), ("Dec 24", 2027, 12, 24), ("24 December", 2027, 12, 24),
            ("Dec 24 2025", 2025, 12, 24), ("24.12.2025", 2025, 12, 24),
            ("31. Dez.", 2026, 12, 31), ("Feb 29", 2028, 2, 29), ("29.2.", 2028, 2, 29),
        ])
    func explicitDate(phrase: String, year: Int, month: Int, day: Int) async throws {
        let tokens = try await parser.parse("Sketch \(phrase)")?.tokens
        #expect(tokens?.map(\.value) == [.due(.allDay(year: year, month: month, day: day))])
    }

    @Test(
        "English and German wall times use the named date",
        arguments: [
            ("3pm", 15, 0), ("3:30pm", 15, 30), ("3:30 PM", 15, 30),
            ("15:00", 15, 0), ("15 Uhr", 15, 0), ("15:30 Uhr", 15, 30), ("um 15 Uhr", 15, 0),
            ("at noon", 12, 0), ("mittags", 12, 0),
            ("morgens", 9, 0), ("in the morning", 9, 0),
            ("abends", 18, 0), ("in the evening", 18, 0),
            ("12am", 0, 0), ("at 12pm", 12, 0), ("0:05", 0, 5),
        ])
    func wallTime(phrase: String, hour: Int, minute: Int) async throws {
        let due = Due.floating(CalendarDay(year: 2027, month: 1, day: 1), hour: hour, minute: minute)
        for day in ["tomorrow", "morgen"] {
            let tokens = try await parser.parse("Sketch \(day) \(phrase)")?.tokens
            #expect(tokens?.map(\.text) == [day, phrase])
            #expect(tokens?.map(\.value) == [.due(due), .due(due)])
        }
    }

    @Test("A standalone wall time rolls forward after its minute passes")
    func standaloneTime() async throws {
        let sameDay = CalendarDay(year: 2026, month: 12, day: 31)
        let nextDay = CalendarDay(year: 2027, month: 1, day: 1)
        #expect(try await parser.parse("Sketch 10 Uhr")?.tokens.map(\.value) == [.due(.floating(sameDay, hour: 10))])
        #expect(try await parser.parse("Sketch at noon")?.tokens.map(\.value) == [.due(.floating(sameDay, hour: 12))])
        #expect(try await parser.parse("Sketch morgens")?.tokens.map(\.value) == [.due(.floating(nextDay, hour: 9))])
        #expect(try await parser.parse("Sketch 3am")?.tokens.map(\.value) == [.due(.floating(nextDay, hour: 3))])
    }

    @Test("Account day start and device zone determine Today at a month boundary")
    func accountDayStart() async throws {
        let moment = Self.date(2027, 2, 1, hour: 0, minute: 30, in: Self.berlin)
        let berlin = LocalQuickAddParser(calendar: Self.berlin, now: { moment }, dayStartMinutes: { 270 })
        let utc = LocalQuickAddParser(calendar: Self.calendar(in: "UTC"), now: { moment })
        let midnight = LocalQuickAddParser(calendar: Self.berlin, now: { moment })
        #expect(
            try await berlin.parse("Sketch heute")?.tokens.first?.value == .due(.allDay(year: 2027, month: 1, day: 31)))
        #expect(
            try await berlin.parse("Sketch tomorrow")?.tokens.first?.value
                == .due(.allDay(year: 2027, month: 2, day: 1)))
        #expect(
            try await utc.parse("Sketch today")?.tokens.first?.value == .due(.allDay(year: 2027, month: 1, day: 31)))
        #expect(
            try await midnight.parse("Sketch heute")?.tokens.first?.value == .due(.allDay(year: 2027, month: 2, day: 1))
        )
        let nextMorning = CalendarDay(year: 2027, month: 2, day: 1)
        #expect(try await berlin.parse("Sketch 3 Uhr")?.tokens.first?.value == .due(.floating(nextMorning, hour: 3)))
        #expect(try await berlin.parse("Sketch 9am")?.tokens.first?.value == .due(.floating(nextMorning, hour: 9)))
    }

    @Test("Relative dates and time comparisons follow the Berlin spring DST change")
    func daylightSaving() async throws {
        let moment = Self.date(2027, 3, 28, hour: 4, in: Self.berlin)
        let berlin = LocalQuickAddParser(calendar: Self.berlin, now: { moment }, dayStartMinutes: { 270 })
        #expect(
            try await berlin.parse("Sketch heute")?.tokens.first?.value == .due(.allDay(year: 2027, month: 3, day: 27)))
        let sunday = CalendarDay(year: 2027, month: 3, day: 28)
        #expect(try await berlin.parse("Sketch morgen 9 Uhr")?.tokens.first?.value == .due(.floating(sunday, hour: 9)))
        let monday = CalendarDay(year: 2027, month: 3, day: 29)
        #expect(
            try await berlin.parse("Sketch 2:30")?.tokens.first?.value == .due(.floating(monday, hour: 2, minute: 30)))
        let before = Self.date(2027, 3, 27, hour: 23, in: Self.berlin)
        let beforeTransition = LocalQuickAddParser(calendar: Self.berlin, now: { before })
        #expect(
            try await beforeTransition.parse("Sketch in 2 days 15:00")?.tokens.map(\.value)
                == [.due(.floating(monday, hour: 15)), .due(.floating(monday, hour: 15))])
    }

    @Test(
        "RepeatRule reads complete phrases and sets the first date",
        arguments: [
            ("every Monday", "every monday", 4), ("jeden Montag", "every monday", 4),
            ("every Fri", "every friday", 1), ("jeden Fr", "every friday", 1),
            ("every Monday, Wednesday and Friday", "every monday, wednesday, friday", 1),
            ("jeden Montag, Mittwoch und Freitag", "every monday, wednesday, friday", 1),
            ("every 2 weeks on Saturday", "every 2 weeks", 2),
            ("alle 2 Wochen am Samstag", "every 2 weeks", 2),
            ("every first weekday", "every 1st weekday", 1),
            ("jeden ersten Werktag", "every 1st weekday", 1),
            ("every Monday for 3 times", "every monday for 3 times", 4),
            ("jeden Montag für 3 Mal", "every monday for 3 times", 4),
        ])
    func repeatRule(phrase: String, rule: String, firstDay: Int) async throws {
        let expected = QuickAddToken.Value.recurrence(rule, firstDue: .allDay(year: 2027, month: 1, day: firstDay))
        let tokens = try await parser.parse("Sketch \(phrase)")?.tokens
        #expect(tokens?.map(\.value) == [expected])
        #expect(tokens?.map(\.text) == [phrase])
    }

    @Test("A date starts the series, and a time alone follows the rule's first day")
    func timedRepeat() async throws {
        let friday = CalendarDay(year: 2027, month: 1, day: 1)
        let monday = CalendarDay(year: 2027, month: 1, day: 4)
        let repeatValue = QuickAddToken.Value.recurrence("every monday", firstDue: nil)
        #expect(
            try await parser.parse("Sketch morgen jeden Montag")?.tokens.map(\.value)
                == [.due(.allDay(friday)), repeatValue])
        #expect(
            try await parser.parse("Sketch every Monday 3pm")?.tokens.map(\.value)
                == [repeatValue, .due(.floating(monday, hour: 15))])
        #expect(
            try await parser.parse("Sketch every Monday in the morning")?.tokens.map(\.value)
                == [repeatValue, .due(.floating(monday, hour: 9))])
        // A part of the day beside a clock time describes it, also in a series (issue #42).
        let eight = QuickAddToken.Value.due(.floating(monday, hour: 8))
        #expect(
            try await parser.parse("Sketch jeden Montag um 8 Uhr morgens")?.tokens.map(\.value)
                == [repeatValue, eight, eight])
        #expect(
            try await parser.parse("Sketch jeden Montag um 20 Uhr morgens")?.tokens.map(\.text) == ["jeden Montag"])
        #expect(
            try await parser.parse("Sketch alle 3 Tage nach Erledigung")?.tokens.first?.value
                == .recurrence("every 3 days after completion", firstDue: .allDay(year: 2026, month: 12, day: 31)))
    }

    @Test("Priority 1 to 4, in either case", arguments: [1, 2, 3, 4])
    func priority(level: Int) async throws {
        #expect(try await parser.parse("Sketch p\(level)")?.tokens.map(\.value) == [.priority(level)])
        #expect(try await parser.parse("Skizze P\(level)")?.tokens.map(\.value) == [.priority(level)])
    }

    @Test(
        "Project names use exact, unique prefix, and hierarchical matching",
        arguments: [
            ("#sTuDiO", "studio"), ("#studiot", "studio-tools"),
            ("#Paper-work", "paper"), ("#PAPER_WORK", "paper"), ("#paperwork", "paper"),
            ("#Studio/Prot", "prototypes"), ("#PaperWork/Prototypes", "other-prototypes"),
        ])
    func project(reference: String, id: String) async throws {
        let tokens = try await parser.parse("Sketch \(reference)")?.tokens
        #expect(tokens?.map(\.value) == [.project(ProjectID(id))])
        #expect(tokens?.map(\.text) == [reference])
    }

    @Test("The repository initializer reads existing projects through the local query")
    func localProjectQuery() async throws {
        let repository = makeRepository()
        let projects = await repository.projectsSnapshot()
        let project = try #require(projects.first)
        let name = project.name.filter { $0.isLetter || $0.isNumber }
        let parser = LocalQuickAddParser(repository: repository, calendar: Self.berlin, now: { Self.yearEnd })
        #expect(try await parser.parse("Sketch #\(name)")?.tokens.map(\.value) == [.project(project.id)])
    }

    @Test("Quick Add saves the offline date, repeat rule and priority with the trimmed title")
    @MainActor
    func quickAddFlow() async throws {
        let repository = makeRepository(empty: true)
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let parser = LocalFirstQuickAddParser(
            local: self.parser,
            server: ServerQuickAddParser(calendar: Self.berlin, now: { Self.yearEnd }) { _, _, _ in
                throw AppError.offline
            }, mode: { .automatic })
        let model = QuickAddModel(
            repository: repository, projects: lists.projects, store: InMemoryQuickAddDraftStore(), parsing: parser,
            calendar: Self.berlin, now: { Self.yearEnd })
        model.present(in: .inbox)
        model.title = "Skizze morgen um 15 Uhr jeden Freitag p2"
        await model.parseNow()

        #expect(await model.save())
        let task = try #require(model.lastSaved?.task)
        #expect(task.title == "Skizze")
        #expect(task.due == .floating(CalendarDay(year: 2027, month: 1, day: 1), hour: 15))
        #expect(task.serverFacts.recurrence == "every friday")
        #expect(task.priority == 2)
    }

    @Test(
        "Unknown, ambiguous, embedded and malformed text stays untouched",
        arguments: [
            "", "  ", "Sketch 3 parts", "Montagearbeiten und Morgenrot", "tomorrowland and amonday",
            "heutearbeit übermorgenplan pmorgens", "p10 p0 p5 pump1 p2_item",
            "#missing", "#lab", "#prototypes", "#Studio/Missing", "#enc", "#morgen", "@tomorrow",
            "3/4", "31.2.", "12/32", "24.12.202", "24.12.2027.2", "14pm", "24:00", "15:75", "10:5pm",
            "today or tomorrow", "morgen Freitag", "15 Uhr oder 16 Uhr", "3pm or noon", "Dec 12 am",
            "p1 p2", "#Studio #PaperWork", "every Monday and", "every Friday, Monday and",
            "every 2 Monday", "every Monday until 2026-99-99", "every Monday until 2026-12-01",
            "every Monday and every Friday", "jeden Montag und jeden Freitag",
            "Watch \"Next Friday\"", "Watch \"morgen", "Sketch https://example.invalid/tomorrow#studio",
            "Sketch name@tomorrow.invalid", "Sketch morning plan",
        ])
    func noMatch(line: String) async throws {
        // A `#name` or `@name` that is not applied comes back as a hint (issue #427), never
        // as a token. Nothing else gives a result: not a `#` inside a link or an `@` in a
        // mail address, and no line without a `#name` or `@name`.
        let result = try await parser.parse(line)
        #expect(result?.tokens ?? [] == [])
        let isReference = line.hasPrefix("#") || line.hasPrefix("@")
        #expect((result != nil) == isReference, "\(line): \(String(describing: result))")
        for hint in result?.hints ?? [] {
            #expect(
                (hint.text.hasPrefix("#") || hint.text.hasPrefix("@")) && line.contains(hint.text), "\(line): \(hint)")
        }
        #expect(result?.hints.isEmpty != true, "a result without tokens has a hint")
    }

    @Test("One conflict leaves the other words recognised (issue #427)")
    func conflictKeepsTheRest() async throws {
        #expect(try await parser.parse("3/4 p1")?.tokens.map(\.text) == ["p1"])
        #expect(try await parser.parse("#LAB tomorrow")?.tokens.map(\.text) == ["tomorrow"])
        #expect(try await parser.parse("today or tomorrow p2 #studio")?.tokens.map(\.text) == ["p2", "#studio"])
        #expect(try await parser.parse("Sketch p1 p2 tomorrow")?.tokens.map(\.text) == ["tomorrow"])
        // "and" before an ordinary word is a word of the title: the rule and `p3` are read.
        #expect(try await parser.parse("Sketch every Monday and p3")?.tokens.map(\.text) == ["every Monday", "p3"])
        // "and" before a number could still continue the rule: unfinished, the rule is not read.
        #expect(try await parser.parse("Sketch every Monday and 3")?.tokens ?? [] == [])
        #expect(try await parser.parse("p3 Sketch every Monday and")?.tokens.map(\.text) == ["p3"])
        #expect(
            try await parser.parse("Sketch every Monday until 2026-12-01 p1")?.tokens.map(\.text) == ["p1"])
    }

    @Test("Token ranges use Character offsets, preserve case and whitespace, and rebuild the title")
    func ranges() async throws {
        let line = "👩🏽‍🔬 e\u{301}  ÜBERMORGEN\t15 Uhr P4 #Studio"
        let due = Due.floating(CalendarDay(year: 2027, month: 1, day: 2), hour: 15)
        let tokens = try #require(await parser.parse(line)?.tokens)
        #expect(tokens.map(\.range) == [5..<15, 16..<22, 23..<25, 26..<33])
        #expect(tokens.map(\.text) == ["ÜBERMORGEN", "15 Uhr", "P4", "#Studio"])
        #expect(tokens.map(\.value) == [.due(due), .due(due), .priority(4), .project(ProjectID("studio"))])
        #expect(QuickAddLine.title(line, removing: tokens) == "👩🏽‍🔬 e\u{301}")
    }
}
