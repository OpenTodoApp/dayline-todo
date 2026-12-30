import Foundation
import OpenTodoAPI
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing

/// Issue #313: Quick Add's live parser, mapped from answers produced by upstream v1.15.0's
/// own route code (Tests/OpenTodoAPITests/Fixtures/quick-add-parse-v1.15.0.json).
@Suite("Quick Add: the server's parse route")
@MainActor
struct QuickAddServerParserTests {
    /// The recorded answers by line.
    static let recorded: [String: QuickAddParseAnswer] = {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("OpenTodoAPITests/Fixtures/quick-add-parse-v1.15.0.json")
        guard let data = try? Data(contentsOf: url),
            let entries = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return [:] }
        var answers: [String: QuickAddParseAnswer] = [:]
        for entry in entries {
            guard let line = entry["line"] as? String, let raw = entry["answer"],
                let json = try? JSONSerialization.data(withJSONObject: raw),
                let answer = try? JSONDecoder().decode(QuickAddParseAnswer.self, from: json)
            else { continue }
            answers[line] = answer
        }
        return answers
    }()

    private static let work = ProjectID("00000000-0000-4000-8000-00000000000a")
    private static let home = ProjectID("00000000-0000-4000-8000-00000000000b")
    private static let friday = CalendarDay(year: 2026, month: 12, day: 11)

    private func mapped(_ line: String) throws -> [QuickAddToken] {
        let answer = try #require(Self.recorded[line], "recorded answer for \(line)")
        return QuickAddParseMapping.result(for: answer, line: line).tokens
    }

    @Test("The recordings are there")
    func recordings() {
        #expect(Self.recorded.count >= 15)
    }

    @Test("Date, time, priority and project: every recognised word, the time included")
    func fullLine() throws {
        let line = "Call Anna tomorrow 3pm p1 #Work"
        let tokens = try mapped(line)
        let due = Due.floating(Self.friday, hour: 15)
        #expect(tokens.map(\.text) == ["tomorrow", "3pm", "p1", "#Work"])
        #expect(tokens.map(\.range) == [10..<18, 19..<22, 23..<25, 26..<31])
        #expect(tokens.map(\.value) == [.due(due), .due(due), .priority(1), .project(Self.work)])
        #expect(QuickAddLine.title(line, removing: tokens) == "Call Anna")
    }

    @Test("Whole-line previews recorded over HTTP from v1.15.0")
    func wholeLinePreviews() throws {
        let tokens = try mapped("tomorrow 3pm p1 #Work")
        #expect(tokens.map(\.text) == ["tomorrow", "3pm", "p1", "#Work"])
        #expect(tokens.map(\.value) == [.due(.floating(Self.friday, hour: 15)), .due(.floating(Self.friday, hour: 15)),
            .priority(1), .project(Self.work)])
        let monday = CalendarDay(year: 2026, month: 12, day: 14)
        #expect(try mapped("jeden Montag").map(\.value) == [.recurrence("every monday", firstDue: .allDay(monday))])
    }

    @Test("An explicit p4 is shown and can be kept as text even though 4 is the default")
    func explicitDefaultPriority() async throws {
        let line = "Review p4"
        let answer = try #require(Self.recorded[line])
        let (model, run) = makeModel(makeRepository()) { _, _, _ in answer }
        defer { run.cancel() }
        #expect(!model.showsPriorityValue)
        model.title = line
        await model.parseNow()
        #expect(model.priority == 4 && model.showsPriorityValue)
        #expect(model.recognisedWords(for: .priority) == "p4" && model.savedTitle == "Review")
        model.clear(.priority)
        #expect(!model.showsPriorityValue && model.savedTitle == line)
    }

    @Test("UTF-16 positions become characters: an emoji before the words")
    func emoji() throws {
        let tokens = try mapped("Café ☕️ tomorrow p2")
        #expect(tokens.map(\.text) == ["tomorrow", "p2"])
        #expect(tokens.map(\.range) == [7..<15, 16..<18])
    }

    @Test("A repeated time: the parser's (the first) is recognised, the second stays in the title")
    func repeatedTime() throws {
        let line = "Call tomorrow 3pm 3pm"
        let tokens = try mapped(line)
        #expect(tokens.map(\.range) == [5..<13, 14..<17])
        #expect(QuickAddLine.title(line, removing: tokens) == "Call 3pm")
    }

    @Test("German: date and time words, project and priority")
    func german() throws {
        let line = "Heizung entlüften morgen 9 Uhr #Home p1"
        let tokens = try mapped(line)
        #expect(tokens.map(\.text) == ["morgen", "9", "Uhr", "#Home", "p1"])
        #expect(QuickAddLine.title(line, removing: tokens) == "Heizung entlüften")
        #expect(tokens.first?.value == .due(.floating(Self.friday, hour: 9)))
    }

    @Test("Unmatched projects, quoted words and not yet mapped kinds stay in the title")
    func stayInTitle() throws {
        #expect(try mapped("Plan trip #Garden friday").map(\.text) == ["friday"])
        #expect(try mapped("Read \"tomorrow\" p3").map(\.text) == ["p3"])
        #expect(try mapped("Dinner tonight").isEmpty, "evening is not mapped")
        #expect(try mapped("Report deadline friday").map(\.value) == [.deadline(Self.friday)])
        #expect(try mapped("Buy milk").isEmpty)
        #expect(try mapped("Fix bug 4pm #Work").map(\.text) == ["4pm", "#Work"])
    }

    /// Lines with double quotes are left out: the server drops the quote characters from its
    /// title, Quick Add keeps what was typed.
    @Test("Where every chip is mapped, the saved title is the server's title")
    func titlesAgree() throws {
        let mappedKinds: Set<String> = ["due", "deadline", "priority", "project", "recurrence", "unmatched"]
        var checked = 0
        for (line, answer) in Self.recorded
        where !line.contains("\"") && answer.chips.allSatisfy({ mappedKinds.contains($0.kind) }) {
            let tokens = QuickAddParseMapping.result(for: answer, line: line).tokens
            let expected = answer.title.isEmpty ? line : answer.title
            #expect(QuickAddLine.title(line, removing: tokens) == expected, "\(line)")
            checked += 1
        }
        #expect(checked >= 8)
    }

    @Test("A repeat phrase: the rule, and its first date when the line names no date (issue #312)")
    func recurrence() throws {
        let monday = CalendarDay(year: 2026, month: 12, day: 14)
        let water = try mapped("Water plants every Monday")
        #expect(water.map(\.text) == ["every Monday"])
        #expect(water.map(\.range) == [13..<25])
        #expect(water.map(\.value) == [.recurrence("every monday", firstDue: .allDay(monday))])

        let gym = try mapped("Gym every weekday at 7am")
        #expect(gym.map(\.text) == ["every weekday", "at 7am"])
        #expect(gym.map(\.value) == [
            .recurrence("every weekday", firstDue: nil), .due(.floating(Self.friday, hour: 7)),
        ])

        let lunch = try mapped("Team lunch every mon, wed, fri")
        #expect(lunch.map(\.value) == [
            .recurrence("every monday, wednesday, friday", firstDue: .allDay(Self.friday)),
        ])
        #expect(try mapped("Müll rausbringen jeden Montag").map(\.text) == ["jeden Montag"])
        #expect(try mapped("Backup every last friday p2 #Home").map(\.option) == [.recurrence, .priority, .project])
    }

    @Test("A chip outside the line or without its field is left out")
    func brokenChips() {
        let answer = QuickAddParseAnswer(
            title: "Buy",
            fields: .init(priority: 1),
            chips: [
                .init(kind: "priority", text: "P1", start: 4, end: 40),
                .init(kind: "due", text: "x", start: 0, end: 3),
                .init(kind: "priority", text: "P1", start: 3, end: 3),
            ])
        #expect(QuickAddParseMapping.result(for: answer, line: "Buy p1").tokens.isEmpty)
    }

    // MARK: - In Quick Add

    private final class Asked: Sendable {
        let calls = Mutex<[(String, CalendarDay, WallTime)]>([])
    }

    private func makeModel(
        _ repository: FixtureRepository, ask: @escaping ServerQuickAddParser.Ask
    ) -> (QuickAddModel, Task<Void, Never>) {
        let (lists, run) = makeLists(repository)
        let parser = ServerQuickAddParser(
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate }, ask: ask)
        let model = QuickAddModel(
            repository: repository, projects: lists.projects, store: InMemoryQuickAddDraftStore(), parsing: parser,
            parseDelay: .seconds(60), calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        return (model, run)
    }

    @Test("Typing the line shows the date, priority and project, and saves them with the short title")
    func savesRecognised() async throws {
        // The device has the server's project and no other "Work", so it doesn't matter whether the window lists
        // it before the answer or after it. Without it the text would wait for a sync (issue #81).
        let repository = FixtureRepository(
            projects: [Project(id: Self.work, name: "Work")], calendar: Fixtures.referenceCalendar,
            now: { Fixtures.referenceDate })
        let line = "Call Anna tomorrow 3pm p1 #Work"
        let answer = try #require(Self.recorded[line])
        let asked = Asked()
        let (model, run) = makeModel(repository) { line, today, now in
            asked.calls.withLock { $0.append((line, today, now)) }
            return answer
        }
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = line
        await model.parseNow()

        let call = try #require(asked.calls.withLock { $0.first })
        let reference = Fixtures.referenceCalendar.dateComponents([.hour, .minute], from: Fixtures.referenceDate)
        #expect(call.0 == line)
        #expect(call.1 == CalendarDay(Fixtures.referenceDate, in: Fixtures.referenceCalendar))
        #expect(call.2 == WallTime(hour: reference.hour ?? -1, minute: reference.minute ?? -1))

        #expect(model.due == .floating(Self.friday, hour: 15))
        #expect(model.priority == 1)
        #expect(model.projectID == Self.work)
        #expect(model.recognisedWords(for: .due) == "tomorrow 3pm")
        #expect(model.savedTitle == "Call Anna")
        #expect(await model.save())
        let task = try #require(await repository.task(model.lastSaved!.task.id))
        #expect(task.title == "Call Anna")
        #expect(task.due == .floating(Self.friday, hour: 15))
        #expect(task.priority == 1)
        #expect(task.projectID == Self.work)
    }

    @Test("A typed repeat rule saves the rule with its first date (issue #312)")
    func savesRepeat() async throws {
        let repository = makeRepository()
        let line = "Water plants every Monday"
        let answer = try #require(Self.recorded[line])
        let (model, run) = makeModel(repository) { _, _, _ in answer }
        defer { run.cancel() }
        model.present(in: .today)
        model.title = line
        await model.parseNow()

        let monday = CalendarDay(year: 2026, month: 12, day: 14)
        #expect(model.recurrence == "every monday")
        #expect(model.due == .allDay(monday), "the rule's first date replaces the context's today")
        #expect(model.recognisedWords(for: .recurrence) == "every Monday")
        #expect(model.repeatChoices.current == .weekly)
        #expect(await model.save())
        let task = try #require(await repository.task(model.lastSaved!.task.id))
        #expect(task.title == "Water plants")
        #expect(task.due == .allDay(monday))
        #expect(task.serverFacts.recurrence == "every monday")
    }

    @Test("Keeping the repeat words as text drops the rule and its date; a date chosen by hand stays")
    func repeatKeptAsText() async throws {
        let repository = makeRepository()
        let line = "Water plants every Monday"
        let answer = try #require(Self.recorded[line])
        let (model, run) = makeModel(repository) { _, _, _ in answer }
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = line
        await model.parseNow()
        #expect(model.due != nil)
        model.clear(.recurrence)
        #expect(model.recurrence == nil)
        #expect(model.due == nil)
        #expect(model.savedTitle == line)

        // A date chosen by hand first: the rule comes, the date stays.
        let (other, otherRun) = makeModel(repository) { _, _, _ in answer }
        defer { otherRun.cancel() }
        other.present(in: .inbox)
        let day = CalendarDay(year: 2026, month: 12, day: 20)
        other.setDueDay(day)
        other.title = line
        await other.parseNow()
        #expect(other.recurrence == "every monday")
        #expect(other.due == .allDay(day))
    }

    @Test("Every parse failure leaves saving available without a Quick Add error", arguments: [
        AppError.offline, .rateLimited(retryAfter: 30), .accessGate, .contract(), .server(statusCode: 500),
    ])
    func failureSavesAsTyped(error: AppError) async throws {
        let repository = makeRepository()
        let (model, run) = makeModel(repository) { _, _, _ in throw error }
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Call Anna tomorrow 3pm p1 #Work"
        await model.parseNow()
        #expect(model.failure == nil)
        #expect(model.tokens.isEmpty)
        #expect(model.due == nil)
        #expect(await model.save())
        #expect(model.lastSaved?.task.title == "Call Anna tomorrow 3pm p1 #Work")
    }

    @Test("Fixture data has no server: nothing is asked, nothing recognised")
    func fixtureRepository() async throws {
        let repository = makeRepository()
        let parser = ServerQuickAddParser(repository: repository)
        #expect(try await parser.parse("Call Anna tomorrow") == nil)
    }
}
