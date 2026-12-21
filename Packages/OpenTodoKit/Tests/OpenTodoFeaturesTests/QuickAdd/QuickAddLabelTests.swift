import Foundation
import OpenTodoAPI
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing

@Suite("Quick Add: @labels")
struct QuickAddLabelTests {
    private static let berlin: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }()
    private static let now = berlin.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 10))!
    private static let labels: [TaskLabel] = [
        TaskLabel(id: LabelID("errands"), name: "Errands"),
        TaskLabel(id: LabelID("phone"), name: "Phone"),
        TaskLabel(id: LabelID("photos"), name: "Photos"),
        TaskLabel(id: LabelID("waiting"), name: "Waiting for"),
        TaskLabel(id: LabelID("encrypted"), name: "enc:v1:invented"),
    ]

    private let parser = LocalQuickAddParser(
        calendar: berlin, now: { now }, projects: { [Project(id: ProjectID("studio"), name: "Studio")] },
        labels: { labels })

    @Test(
        "An @name finds the one label it names",
        arguments: [
            ("Buy milk @errands", "errands", "@errands"),
            ("Buy milk @Errands", "errands", "@Errands"),
            ("Buy milk @err", "errands", "@err"),
            ("Call Sam @phone", "phone", "@phone"),
            ("Call Sam @Waiting for", "waiting", "@Waiting for"),
        ])
    func matches(line: String, id: String, words: String) async throws {
        let result = try #require(try await parser.parse(line))
        let token = try #require(result.tokens.first { $0.option == .labels })
        guard case let .label(found, _) = token.value else { Issue.record("not a label"); return }
        #expect(found == LabelID(id))
        #expect(token.text == words)
        #expect(result.hints.isEmpty)
    }

    @Test("Several labels, a project, a date and a priority in one line")
    func severalOptions() async throws {
        let result = try #require(try await parser.parse("Call Sam @phone tomorrow #Studio @errands p2"))
        #expect(result.tokens.map(\.text) == ["@phone", "tomorrow", "#Studio", "@errands", "p2"])
        let labels = result.tokens.compactMap { token -> LabelID? in
            if case let .label(id, _) = token.value { return id }
            return nil
        }
        #expect(labels == [LabelID("phone"), LabelID("errands")])
    }

    @Test("An unknown or ambiguous @name stays text with a hint; no label is created")
    func unknownAndAmbiguous() async throws {
        let unknown = try #require(try await parser.parse("Buy milk @nowhere"))
        #expect(unknown.tokens.isEmpty)
        #expect(unknown.hints.map(\.reason) == [.noLabel])
        #expect(unknown.hints.map(\.text) == ["@nowhere"])

        let ambiguous = try #require(try await parser.parse("Sort @ph"))
        #expect(ambiguous.tokens.isEmpty)
        #expect(ambiguous.hints.map(\.reason) == [.severalLabels(["Phone", "Photos"])])

        #expect(try await parser.parse("Read enc:v1 @enc")?.tokens.isEmpty == true)
    }

    @Test("A mail address is not a label")
    func mailAddress() async throws {
        #expect(try await parser.parse("Write to sam@errands.invalid") == nil)
    }

    @Test("The server's reading keeps the device's labels")
    func serverMerge() async throws {
        let line = "Buy milk @errands tomorrow"
        let preview = try await parser.parse(line)
        let answer = QuickAddParseAnswer(
            title: "Buy milk",
            fields: QuickAddParseAnswer.Fields(due: .allDay(year: 2027, month: 1, day: 1)),
            chips: [
                QuickAddParseAnswer.Chip(kind: "label", text: "errands", start: 9, end: 17),
                QuickAddParseAnswer.Chip(kind: "due", text: "Tomorrow", start: 18, end: 26),
            ])
        let result = QuickAddParseMapping.result(for: answer, line: line, adding: preview)
        #expect(result.tokens.map(\.text) == ["@errands", "tomorrow"])
        #expect(result.tokens.first?.option == .labels)
    }

    @Test("Quick Add saves the labels with the title, and × keeps the words as text")
    @MainActor
    func saveAndClear() async throws {
        let repository = makeRepository(empty: true)
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let model = QuickAddModel(
            repository: repository, projects: lists.projects, store: InMemoryQuickAddDraftStore(), parsing: parser,
            calendar: Self.berlin, now: { Self.now })
        model.present(in: .inbox)
        model.title = "Buy milk @errands @phone @errands"
        await model.parseNow()
        #expect(model.labels.map(\.name) == ["Errands", "Phone"])
        #expect(model.savedTitle == "Buy milk")

        model.clear(.labels)
        #expect(model.labels.isEmpty)
        #expect(model.savedTitle == "Buy milk @errands @phone @errands")

        // Words kept as text stay text while they are in the line; other words are read.
        model.title = "Buy bread @Err"
        await model.parseNow()
        #expect(await model.save())
        let task = try #require(model.lastSaved?.task)
        #expect(task.title == "Buy bread")
        #expect(task.labelIDs == [LabelID("errands")])
    }

    @Test("Drafts stored before labels existed still load")
    func oldDraft() throws {
        let json = #"{"title":"Old","priority":4}"#
        let draft = try JSONDecoder().decode(TaskDraft.self, from: Data(json.utf8))
        #expect(draft.labelIDs.isEmpty)
    }
}
