import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing

/// A stand-in for the server's parse route, for tests only: it "recognises" a fixed
/// list of words wherever they occur. The app has no parser (WP-05).
private final class FakeParser: QuickAddParsing {
    struct Rule: Sendable {
        var words: String
        var value: QuickAddToken.Value
    }

    private let rules: [Rule]
    private let fails: Bool
    private let state = Mutex(State())

    private struct State {
        var calls: [String] = []
        var gate: AsyncStream<Void>?
    }

    init(_ rules: [Rule], fails: Bool = false, gate: AsyncStream<Void>? = nil) {
        self.rules = rules
        self.fails = fails
        state.withLock { $0.gate = gate }
    }

    /// The lines parsed so far.
    var calls: [String] { state.withLock { $0.calls } }

    func parse(_ line: String) async throws -> QuickAddParseResult? {
        let gate = state.withLock { state in
            state.calls.append(line)
            return state.gate
        }
        if let gate {
            for await _ in gate { break }
        }
        if fails { throw AppError.offline }
        let characters = Array(line)
        var tokens: [QuickAddToken] = []
        for rule in rules {
            let words = Array(rule.words)
            guard words.count <= characters.count else { continue }
            for start in 0...(characters.count - words.count) {
                let range = start..<start + words.count
                guard Array(characters[range]) == words,
                    let token = QuickAddToken(value: rule.value, range: range, in: line)
                else { continue }
                tokens.append(token)
            }
        }
        return tokens.isEmpty ? nil : QuickAddParseResult(tokens: tokens)
    }
}

@Suite("Quick Add: one line and recognised words")
@MainActor
struct QuickAddRecognitionTests {
    let repository = makeRepository()
    let store = InMemoryQuickAddDraftStore()

    private var today: CalendarDay { CalendarDay(Fixtures.referenceDate, in: Fixtures.referenceCalendar) }

    private var rules: [FakeParser.Rule] {
        [
            .init(words: "tomorrow", value: .due(.allDay(today.adding(days: 1)))),
            .init(words: "p1", value: .priority(1)),
            .init(words: "#Home", value: .project(P.home.en)),
        ]
    }

    private func makeModel(
        parsing: (any QuickAddParsing)?,
        recognitionEnabled: @escaping @MainActor () -> Bool = { true },
        parseDelay: Duration = .seconds(60)
    ) -> (QuickAddModel, Task<Void, Never>) {
        let (lists, run) = makeLists(repository)
        let model = QuickAddModel(
            repository: repository, projects: lists.projects, store: store, parsing: parsing,
            recognitionEnabled: recognitionEnabled, parseDelay: parseDelay, calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        return (model, run)
    }

    @Test("A typed deadline survives Add, even before the typing pause", arguments: [false, true])
    func byJanuary(_ waitForParsing: Bool) async throws {
        let parser = LocalQuickAddParser(calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate }, projects: { [] })
        let (model, run) = makeModel(parsing: parser)
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "do this thing by jan 21"
        if waitForParsing { await model.parseNow() }
        try #require(await model.save())
        let added = try #require(model.lastSaved)
        let task = try #require(await repository.task(added.task.id))
        #expect(task.title == "do this thing")
        #expect(task.due == nil)
        #expect(task.deadline == CalendarDay(year: 2027, month: 1, day: 21))
    }

    @Test("Picking a new deadline replaces its words and keeps the separate schedule and priority")
    func replaceDeadline() async throws {
        let parser = LocalQuickAddParser(calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        let (model, run) = makeModel(parsing: parser)
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "📦 Report tomorrow by jan 21 p1"
        await model.parseNow()
        let old = try #require(model.draft.deadline)
        model.setDeadline(old)
        #expect(model.title == "📦 Report tomorrow by jan 21 p1")
        let chosen = today.adding(days: 3)
        model.setDeadline(chosen)
        #expect(model.title == "📦 Report tomorrow p1")
        model.title += " please"
        await model.parseNow()
        try #require(await model.save())
        let added = try #require(model.lastSaved)
        let task = try #require(await repository.task(added.task.id))
        #expect(task.title == "📦 Report please")
        #expect(task.due == .allDay(today.adding(days: 1)))
        #expect(task.deadline == chosen)
        #expect(task.priority == 1)
    }

    @Test("A deadline-only title remains usable after a manual choice")
    func onlyDeadline() async throws {
        let parser = LocalQuickAddParser(calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        let (model, run) = makeModel(parsing: parser)
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "by jan 21"
        await model.parseNow()
        model.setDeadline(today)
        await model.parseNow()
        #expect(model.savedTitle == "by jan 21")
        #expect(model.draft.deadline == today)
        model.setDeadline(nil)
        #expect(model.draft.deadline == nil)
        #expect(model.savedTitle == "by jan 21")
    }

    @Test("Removing a deadline keeps its words and the separate due date")
    func keepDeadlineWords() async throws {
        let parser = LocalQuickAddParser(calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        let (model, run) = makeModel(parsing: parser)
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Anrufen morgen bis 21. Januar"
        await model.parseNow()
        #expect(model.savedTitle == "Anrufen")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = FileQuickAddDraftStore(url: url)
        store.save(model.draft)
        let draft = try #require(FileQuickAddDraftStore(url: url).load())
        #expect(draft == model.draft)
        let data = try Data(contentsOf: url)
        let file = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let old = try #require(file["draft"] as? [String: Any])
        for key in ["optionsFromWords", "tokens", "keptAsText"] {
            let array = try #require(old[key] as? [Any])
            let bytes = try JSONSerialization.data(withJSONObject: array)
            #expect(!String(decoding: bytes, as: UTF8.self).contains("deadline"))
        }
        #expect(draft.taskDraft.deadline == CalendarDay(year: 2027, month: 1, day: 21))
        model.clear(.deadline)
        model.title += " p1"
        await model.parseNow()
        #expect(model.savedTitle == "Anrufen bis 21. Januar")
        store.save(model.draft)
        #expect(FileQuickAddDraftStore(url: url).load() == model.draft)
        #expect(model.draft.deadline == nil)
        #expect(model.due == .allDay(today.adding(days: 1)))
    }

    @Test("The device choice persists, governs an existing model and preserves manual options")
    func recognitionPreference() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let parser = FakeParser(rules)
        let (model, run) = makeModel(parsing: parser, recognitionEnabled: {
            QuickAddRecognitionPreference.isEnabled(in: defaults)
        })
        defer { run.cancel() }
        #expect(QuickAddRecognitionPreference.isEnabled(in: defaults))
        model.title = "Review tomorrow p1"
        await model.parseNow()
        #expect(model.tokens.count == 2)
        model.projectID = P.home.en
        defaults.set(false, forKey: QuickAddRecognitionPreference.key)
        let reopened = try #require(UserDefaults(suiteName: suite))
        #expect(!QuickAddRecognitionPreference.isEnabled(in: reopened))
        model.recognitionPreferenceChanged()
        model.title = "Review tomorrow p2"
        await model.parseNow()
        #expect(parser.calls == ["Review tomorrow p1"])
        #expect(model.tokens.isEmpty && model.due == nil && model.projectID == P.home.en)
        #expect(await model.save())
        #expect(model.lastSaved?.task.title == "Review tomorrow p2")
        defaults.set(true, forKey: QuickAddRecognitionPreference.key)
        model.title = "Review p1"
        await model.parseNow()
        #expect(model.priority == 1)
    }

    @Test("A pending debounce rechecks the switch before asking the parser")
    func disabledDuringDebounce() async throws {
        let enabled = Mutex(true)
        let parser = FakeParser(rules)
        let (model, run) = makeModel(
            parsing: parser, recognitionEnabled: { enabled.withLock { $0 } }, parseDelay: .milliseconds(10))
        defer { run.cancel() }
        model.title = "Review tomorrow"
        enabled.withLock { $0 = false }
        try await Task.sleep(for: .milliseconds(100))
        #expect(parser.calls.isEmpty)
        enabled.withLock { $0 = true }
        model.recognitionPreferenceChanged()
        #expect(await eventually { model.due != nil })
        #expect(parser.calls == ["Review tomorrow"])
    }

    @Test("Switching off during a request drops the late response")
    func disabledDuringParse() async {
        let enabled = Mutex(true)
        let (gate, continuation) = AsyncStream<Void>.makeStream()
        let parser = FakeParser(rules, gate: gate)
        let (model, run) = makeModel(parsing: parser, recognitionEnabled: { enabled.withLock { $0 } })
        defer { run.cancel() }
        model.title = "Review tomorrow"
        let pending = Task { await model.parseNow() }
        #expect(await eventually { !parser.calls.isEmpty })
        enabled.withLock { $0 = false }
        model.recognitionPreferenceChanged()
        continuation.finish()
        await pending.value
        #expect(model.tokens.isEmpty && model.savedTitle == model.title)
    }

    // MARK: - The line

    @Test("Typing without line breaks is kept as it is")
    func plainTyping() {
        #expect(QuickAddLine.input(old: "Buy mil", new: "Buy milk") == .init(line: "Buy milk", submits: false))
    }

    @Test("Return at the end saves and isn't kept", arguments: ["\n", "\r\n"])
    func returnAtEnd(_ lineBreak: String) {
        #expect(
            QuickAddLine.input(old: "Buy milk", new: "Buy milk" + lineBreak) == .init(line: "Buy milk", submits: true))
    }

    @Test("Return in the middle of the line saves and leaves the line as it was")
    func returnInMiddle() {
        #expect(QuickAddLine.input(old: "Buy milk", new: "Buy\n milk") == .init(line: "Buy milk", submits: true))
    }

    @Test("Line breaks in pasted text become spaces; one at the end still saves")
    func pastedLineBreaks() {
        #expect(
            QuickAddLine.input(old: "", new: "Buy milk\nand bread") == .init(line: "Buy milk and bread", submits: false))
        #expect(QuickAddLine.input(old: "", new: "Buy milk \n") == .init(line: "Buy milk", submits: true))
    }

    @Test("The saved title leaves out recognised words and extra spaces")
    func titleWithoutTokens() throws {
        let line = "Call the plumber tomorrow p1 about the leak"
        let due = try #require(QuickAddToken(value: .due(.allDay(today)), range: 17..<25, in: line))
        let priority = try #require(QuickAddToken(value: .priority(1), range: 26..<28, in: line))
        #expect(due.text == "tomorrow")
        #expect(priority.text == "p1")
        #expect(QuickAddLine.title(line, removing: [due, priority]) == "Call the plumber about the leak")
        #expect(QuickAddLine.title(line, removing: []) == line)
    }

    @Test("A line of nothing but recognised words is saved as typed")
    func onlyTokens() throws {
        let token = try #require(QuickAddToken(value: .due(.allDay(today)), range: 0..<8, in: "tomorrow"))
        #expect(QuickAddLine.title("tomorrow", removing: [token]) == "tomorrow")
    }

    @Test("A token outside the line, or over spaces only, isn't made")
    func invalidTokens() {
        #expect(QuickAddToken(value: .priority(1), range: 4..<9, in: "Buy milk") == nil)
        #expect(QuickAddToken(value: .priority(1), range: 3..<4, in: "Buy milk") == nil)
        #expect(QuickAddToken(value: .priority(1), range: 2..<2, in: "Buy milk") == nil)
    }

    @Test("Tokens follow their words when the line is edited, and go when the words do")
    func relocate() throws {
        let line = "Buy milk tomorrow"
        let token = try #require(QuickAddToken(value: .due(.allDay(today)), range: 9..<17, in: line))
        #expect(QuickAddLine.relocate([token], in: line + " please") == [token], "Typing at the end")
        let moved = QuickAddLine.relocate([token], in: "Please buy milk tomorrow")
        #expect(moved.map(\.range) == [16..<24], "Typing before the words")
        #expect(QuickAddLine.relocate([token], in: "Buy milk tomorow").isEmpty, "The words changed")
    }

    @Test("Overlapping tokens keep only the first")
    func overlapping() throws {
        let line = "Buy milk tomorrow"
        let first = try #require(QuickAddToken(value: .due(.allDay(today)), range: 9..<17, in: line))
        let second = try #require(QuickAddToken(value: .priority(1), range: 13..<17, in: line))
        #expect(QuickAddLine.relocate([first, second], in: line) == [first])
    }

    // MARK: - Without a parser (the app today)

    @Test("Without a parser nothing is recognised and the line is saved as typed")
    func noParser() async {
        let (model, run) = makeModel(parsing: nil)
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Call the plumber tomorrow p1"
        await model.parseNow()
        #expect(model.tokens.isEmpty)
        #expect(model.due == nil)
        #expect(model.priority == TaskItem.defaultPriority)
        #expect(await model.save())
        #expect(model.lastSaved?.task.title == "Call the plumber tomorrow p1")
    }

    // MARK: - With a parser (tests and previews only)

    @Test("Recognised words set their options, are highlighted and left out of the title")
    func recognisedWords() async {
        let (model, run) = makeModel(parsing: FakeParser(rules))
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Call the plumber tomorrow p1 #Home"
        await model.parseNow()

        #expect(model.tokens.map(\.text) == ["tomorrow", "p1", "#Home"])
        #expect(model.due == .allDay(today.adding(days: 1)))
        #expect(model.priority == 1)
        #expect(model.projectID == P.home.en)
        #expect([QuickAddOption.due, .priority, .project].allSatisfy(model.isRecognised))
        #expect(model.recognisedWords(for: .due) == "tomorrow")
        #expect(model.savedTitle == "Call the plumber")

        #expect(await model.save())
        let task = await repository.task(model.lastSaved!.task.id)
        #expect(task?.title == "Call the plumber")
        #expect(task?.due == .allDay(today.adding(days: 1)))
        #expect(task?.priority == 1)
        #expect(task?.projectID == P.home.en)
    }

    @Test("A #project the user may only view isn't applied; its words stay in the title (issue #334)")
    func viewerProjectToken() async {
        let viewer = ProjectMembership(projectID: P.home.en, role: .viewer)
        await repository.setTeam(Team(me: "u-me", memberships: [viewer]))
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let model = QuickAddModel(
            repository: repository, projects: lists.projects, store: store, parsing: FakeParser(rules),
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        model.team = lists.team
        #expect(await eventually { lists.team.isReadOnly(P.home.en) })
        model.present(in: .inbox)
        model.title = "Call the plumber p1 #Home"
        await model.parseNow()

        #expect(model.tokens.map(\.text) == ["p1"])
        #expect(model.projectID == nil)
        #expect(!model.isRecognised(.project))
        #expect(!model.projectOptions.contains { $0.id == P.home.en })
        #expect(model.savedTitle == "Call the plumber #Home")
        #expect(await model.save())
        #expect(await repository.task(model.lastSaved!.task.id)?.projectID == nil)
    }

    @Test("× on a chip clears the option and keeps the words as text, also after parsing again")
    func clearKeepsWordsAsText() async {
        let (model, run) = makeModel(parsing: FakeParser(rules))
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Water the plants tomorrow p1"
        await model.parseNow()
        #expect(model.due != nil)

        model.clear(.due)
        #expect(model.due == nil)
        #expect(!model.isRecognised(.due))
        #expect(model.tokens.map(\.text) == ["p1"])
        #expect(model.savedTitle == "Water the plants tomorrow")

        model.title += " please"
        await model.parseNow()
        #expect(model.due == nil, "Kept words aren't recognised again")
        #expect(model.priority == 1)
        #expect(model.savedTitle == "Water the plants tomorrow please")
    }

    @Test("× on a chip without recognised words just clears the option")
    func clearWithoutWords() async {
        let (model, run) = makeModel(parsing: nil)
        defer { run.cancel() }
        model.present(in: .today)
        #expect(model.due == .allDay(today))
        model.priority = 2
        model.clear(.due)
        model.clear(.priority)
        #expect(model.due == nil)
        #expect(model.priority == TaskItem.defaultPriority)
    }

    @Test("Choosing an option by hand keeps the recognised words for it as text")
    func manualChoiceWins() async {
        let (model, run) = makeModel(parsing: FakeParser(rules))
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Renew passport p1"
        await model.parseNow()
        #expect(model.priority == 1)

        model.priority = 2
        #expect(!model.isRecognised(.priority))
        #expect(model.tokens.isEmpty)
        await model.parseNow()
        #expect(model.priority == 2)
        #expect(model.savedTitle == "Renew passport p1")
    }

    @Test("Deleting recognised words puts the option back to how the context started")
    func deletedWordsReset() async {
        let (model, run) = makeModel(parsing: FakeParser(rules))
        defer { run.cancel() }
        model.present(in: .today)
        model.title = "Call the bank tomorrow"
        await model.parseNow()
        #expect(model.due == .allDay(today.adding(days: 1)))

        model.title = "Call the bank"
        #expect(model.tokens.isEmpty, "The highlight goes with the words at once")
        await model.parseNow()
        #expect(model.due == .allDay(today), "Back to Today, where capture started")
        #expect(!model.isRecognised(.due))
    }

    @Test("A failing parser changes nothing; the line is saved as typed")
    func failingParser() async {
        let (model, run) = makeModel(parsing: FakeParser(rules, fails: true))
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Buy milk tomorrow"
        await model.parseNow()
        #expect(model.tokens.isEmpty)
        #expect(model.due == nil)
        #expect(await model.save())
        #expect(model.lastSaved?.task.title == "Buy milk tomorrow")
    }

    @Test("An answer for a line that has changed since is dropped")
    func staleAnswer() async {
        let (gate, open) = AsyncStream<Void>.makeStream()
        let parser = FakeParser(rules, gate: gate)
        let (model, run) = makeModel(parsing: parser)
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Buy milk tomorrow"
        let parsing = Task { await model.parseNow() }
        #expect(await eventually { parser.calls.count == 1 })
        model.title = "Buy milk"
        open.yield()
        await parsing.value
        #expect(model.tokens.isEmpty)
        #expect(model.due == nil)
    }

    @Test("The line is parsed once typing pauses, not on every keystroke")
    func debounced() async {
        let parser = FakeParser(rules)
        let (model, run) = makeModel(parsing: parser, parseDelay: .milliseconds(50))
        defer { run.cancel() }
        model.present(in: .inbox)
        for line in ["B", "Bu", "Buy", "Buy milk", "Buy milk tomorrow"] {
            model.title = line
        }
        #expect(await eventually { model.due != nil })
        #expect(parser.calls == ["Buy milk tomorrow"])
        #expect(model.tokens.map(\.text) == ["tomorrow"])
    }

    @Test("Recognised and kept words survive termination with the draft")
    func persistence() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuickAddRecognitionTests-\(UUID().uuidString)/draft.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let fileStore = FileQuickAddDraftStore(url: url)
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let model = QuickAddModel(
            repository: repository, projects: lists.projects, store: fileStore, parsing: FakeParser(rules),
            parseDelay: .seconds(60), calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        model.present(in: .inbox)
        model.title = "Call mum tomorrow p1"
        await model.parseNow()
        model.clear(.priority)

        let restored = try #require(fileStore.load())
        #expect(restored.tokens.map(\.text) == ["tomorrow"])
        #expect(restored.keptAsText.map(\.text) == ["p1"])
        #expect(restored.optionsFromWords == [.due])
        #expect(restored.savedTitle == "Call mum p1")
    }

    @Test("A draft stored before recognised words existed still loads")
    func legacyDraft() throws {
        let draft = QuickAddDraft(context: .inbox, title: "Buy milk")
        let data = try JSONEncoder().encode(draft)
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "tokens")
        object.removeValue(forKey: "keptAsText")
        object.removeValue(forKey: "optionsFromWords")
        let legacy = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(QuickAddDraft.self, from: legacy)
        #expect(decoded == draft)
    }
}
