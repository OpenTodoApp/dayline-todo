import Foundation
import OpenTodoFeatures
import OpenTodoModel
import Testing

/// Issue #42: words that only look like a date, a priority, a project or a label stay in the
/// title, and names with emoji or punctuation are read whole. English and German, read on
/// the device with a fixed clock: Thursday 10 December 2026, 09:30 in Berlin. Invented data.
@Suite("Quick Add: look-alikes and whole names (issue #42)")
struct QuickAddLookalikeTests {
    private static let berlin: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }()
    private static let now = berlin.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 9, minute: 30))!
    private static let projects: [Project] = [
        Project(id: "home", name: "Home"),
        Project(id: "home-office", name: "🏡 Home Office"),
        Project(id: "launch", name: "🚀 Launch"),
        Project(id: "house", name: "🏠"),
        Project(id: "garden", name: "Garden 🌱"),
        Project(id: "research", name: "R&D"),
        Project(id: "paper", name: "Paper Work"),
        Project(id: "trips", name: "Trips"),
        Project(id: "home-trips", name: "Trips", parentID: "home"),
    ]
    private static let labels: [TaskLabel] = [
        TaskLabel(id: "errands", name: "🛒 Errands"),
        TaskLabel(id: "waiting", name: "Waiting for"),
        TaskLabel(id: "phone", name: "Phone"),
        TaskLabel(id: "questions", name: "Q&A"),
    ]

    private let parser = LocalQuickAddParser(
        calendar: berlin, now: { now }, projects: { projects }, labels: { labels })

    /// The words read as options and the title that is saved.
    private func read(_ line: String) async -> (words: [String], title: String) {
        let tokens = await parser.preview(line)?.tokens ?? []
        return (tokens.map(\.text), QuickAddLine.title(line, removing: tokens))
    }

    private func dues(_ line: String) async -> [Due] {
        (await parser.preview(line)?.tokens ?? []).compactMap {
            if case let .due(due) = $0.value { due } else { nil }
        }
    }

    // MARK: - Quotes, mail addresses and links

    @Test(
        "Quoted words stay in the title; the priority after the quote is read",
        arguments: [
            "Read \"Call me tomorrow\"", "Read “Call me tomorrow”", "Lies „Ruf morgen an“",
            "Read «See you tomorrow»", "Lies »Bis morgen«", "Read 'tomorrow'", "Read ‘tomorrow’",
            "Lies ‚morgen‘", "Quote “#Home @Phone p1 every day”",
        ])
    func quotes(text: String) async {
        let result = await read("\(text) p3")
        #expect(result.words == ["p3"])
        #expect(result.title == text)
    }

    @Test("An apostrophe or an inch mark opens no quote")
    func noQuotes() async {
        #expect(await read("Don't call Anna tomorrow p1").words == ["tomorrow", "p1"])
        #expect(await read("Geht's morgen p1").words == ["morgen", "p1"])
        #expect(await read("Buy the 5” pipe tomorrow").words == ["tomorrow"])
    }

    @Test(
        "Mail addresses and links stay whole",
        arguments: [
            "Mail tom.o'brien@example.invalid", "Mail tom.o’brien@example.invalid",
            "Mail tom%sales@example.invalid", "Mail anna@tomorrow.example",
            "See www.example.invalid/tomorrow", "See example.com/p1", "Open message://tomorrow",
            "Open https://example.invalid/#Home?due=tomorrow",
        ])
    func addressesAndLinks(text: String) async {
        let result = await read("\(text) p2")
        #expect(result.words == ["p2"])
        #expect(result.title == text)
        #expect(await parser.preview("\(text) p2")?.hints.isEmpty == true)
    }

    // MARK: - Words that are no dates

    @Test(
        "A day inside another expression is no date",
        arguments: [
            "Print today's menu", "Print today’s menu", "Send Monday's notes", "Check monday.com",
            "Laufen jeden Morgen", "Anna am Morgen anrufen", "Guten Morgen sagen",
            "✅ Do laundry", "- Do laundry",
        ])
    func noDates(line: String) async {
        let result = await read(line)
        #expect(result.words.isEmpty)
        #expect(result.title == line)
    }

    @Test("The same words are dates when they stand alone")
    func stillDates() async {
        #expect(await read("Print the menu today").words == ["today"])
        #expect(await read("Anna morgen anrufen").words == ["morgen"])
        #expect(await read("Waschen Do").words == ["Do"])
        #expect(await read("Send the notes Monday.").words == ["Monday"])
    }

    @Test(
        "“am” before a German day belongs to the day, not to the time",
        arguments: [
            ("Treffen um 12 am Montag", "2026-12-14 12:00"), ("Treffen 12:00 am Montag", "2026-12-14 12:00"),
            ("Treffen um 14 am Freitag", "2026-12-11 14:00"), ("Treffen 15:00 am Montag", "2026-12-14 15:00"),
            ("Kapitel 3 am Montag lesen", "2026-12-14"),
            // English: the suffix of the time.
            ("Meeting at 10 am Monday", "2026-12-14 10:00"), ("Meeting 9 am Friday", "2026-12-11 09:00"),
        ])
    func germanAm(line: String, expected: String) async {
        let parts = expected.split(separator: " ").map(String.init)
        let due = Due(date: CalendarDay(parts[0])!, time: parts.count > 1 ? WallTime(parts[1]) : nil)
        let found = await dues(line)
        #expect(!found.isEmpty && found.allSatisfy { $0 == due }, "\(found)")
    }

    @Test(
        "A spoken fraction before a time is not read as the full hour",
        arguments: [
            "Arzt morgen halb 9 Uhr", "Arzt morgen Viertel nach 8 Uhr", "Arzt morgen Viertel vor 9 Uhr",
            "Arzt morgen dreiviertel 9 Uhr", "Doctor tomorrow quarter to 3pm", "Doctor tomorrow half past 3pm",
        ])
    func fractions(line: String) async {
        #expect(await dues(line) == [.allDay(year: 2026, month: 12, day: 11)])
        #expect(await read(line).words.count == 1, "The time stays in the title")
    }

    // MARK: - Emoji

    @Test("An emoji next to a word separates it like a space")
    func emoji() async {
        #expect(await read("❤️tomorrow").words == ["tomorrow"])
        #expect(await read("Kuchen 🎂morgen🎉 p1").words == ["morgen", "p1"])
        #expect(await read("☎️@Phone call").words == ["@Phone"])
    }

    // MARK: - Names of projects and labels

    @Test(
        "The longest name that fits is read whole",
        arguments: [
            ("Plan #Home Office tomorrow", "home-office", "#Home Office"),
            ("Plan #🏡 Home Office tomorrow", "home-office", "#🏡 Home Office"),
            ("Plan #Home tomorrow", "home", "#Home"),
            ("Plan #🚀 Launch tomorrow", "launch", "#🚀 Launch"),
            ("Plan #launch tomorrow", "launch", "#launch"),
            ("Plan #🏠 tomorrow", "house", "#🏠"),
            ("Plan #Garden 🌱 tomorrow", "garden", "#Garden 🌱"),
            ("Plan #R&D tomorrow", "research", "#R&D"),
            ("Plan #Paper Work, tomorrow", "paper", "#Paper Work"),
            // Two projects are called Trips: a path names one of them.
            ("Plan #/Trips tomorrow", "trips", "#/Trips"),
            ("Plan #Home/Trips tomorrow", "home-trips", "#Home/Trips"),
        ])
    func projectNames(line: String, id: String, words: String) async throws {
        let result = try #require(await parser.preview(line))
        let token = try #require(result.tokens.first)
        #expect(token.value == .project(ProjectID(id)))
        #expect(token.text == words)
        #expect(result.tokens.count == 2 && result.hints.isEmpty)
    }

    @Test(
        "A label's name is read whole, too",
        arguments: [
            ("Buy milk @🛒 Errands p1", "errands", "@🛒 Errands"), ("Buy milk @errands p1", "errands", "@errands"),
            ("Ask Sam @Q&A p1", "questions", "@Q&A"), ("Ask Sam @Waiting for, p1", "waiting", "@Waiting for"),
        ])
    func labelNames(line: String, id: String, words: String) async throws {
        let result = try #require(await parser.preview(line))
        let token = try #require(result.tokens.first)
        guard case let .label(found, _) = token.value else { Issue.record("not a label"); return }
        #expect(found == LabelID(id))
        #expect(token.text == words)
        #expect(result.tokens.count == 2 && result.hints.isEmpty)
    }

    @Test("A # or @ alone names nothing and gets no hint")
    func bareSigns() async {
        #expect(await parser.preview("Ticket # and mail @ p1")?.hints.isEmpty == true)
        #expect(await read("Ticket # and mail @ p1").title == "Ticket # and mail @")
    }

    // MARK: - Suggestions

    private func suggestions(_ line: String, offering projects: [Project] = projects) -> QuickAddCompletion? {
        QuickAddCompletion.suggestions(
            in: line, caret: line.count, labels: Self.labels, projects: projects, known: Self.projects)
    }

    @Test(
        "Every suggestion is read back as the project it was offered for",
        arguments: ["Plan #", "Plan #ho", "Plan #tri", "Plan #lau", "Plan #r", "Plan #gar"])
    func projectSuggestions(line: String) async throws {
        let completion = try #require(suggestions(line))
        #expect(completion.kind == .project)
        for item in completion.items {
            let accepted = completion.accepting(item, in: line).line
            let result = try #require(await parser.preview(accepted), "\(accepted)")
            guard result.tokens.count == 1, case let .project(id) = result.tokens[0].value else {
                Issue.record("\(accepted) → \(result)")
                continue
            }
            let project = Self.projects.first { $0.id == id }
            let parent = Self.projects.first { $0.id == project?.parentID }
            #expect(project?.name == item.name && parent?.name == item.detail, "\(accepted)")
            #expect(QuickAddLine.title(accepted, removing: result.tokens) == "Plan")
        }
    }

    @Test("Every suggested label is read back", arguments: ["Call @", "Call @err", "Call @wai", "Call @q"])
    func labelSuggestions(line: String) async throws {
        let completion = try #require(suggestions(line))
        for item in completion.items {
            let accepted = completion.accepting(item, in: line).line
            let result = try #require(await parser.preview(accepted), "\(accepted)")
            let label = try #require(Self.labels.first { $0.name == item.name })
            #expect(result.tokens.map(\.value) == [.label(label.id, name: label.name)], "\(accepted)")
            #expect(QuickAddLine.title(accepted, removing: result.tokens) == "Call")
        }
    }

    @Test("A project the user may only view is not offered, but a name it shares gets its path")
    func viewOnlyNamesake() throws {
        let writable = Self.projects.filter { $0.id != "home-trips" }
        #expect(try #require(suggestions("Plan #tri", offering: writable)).items.map(\.text) == ["/Trips"])
        #expect(try #require(suggestions("Plan #tri")).items.map(\.text) == ["/Trips", "Home/Trips"])
    }

    @Test("Nothing is suggested inside a quote, or once the line names one project")
    func noSuggestions() {
        #expect(suggestions("Read \"#ho") == nil)
        #expect(suggestions("Read “#ho") == nil)
        #expect(suggestions("Lies „@err") == nil)
        #expect(suggestions("Read \"this\" #ho") != nil)
        #expect(suggestions("Plan #Home/Trips") == nil)
        #expect(suggestions("Plan #launch") == nil)
    }
}
