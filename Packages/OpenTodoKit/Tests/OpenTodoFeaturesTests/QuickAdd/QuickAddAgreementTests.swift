import Foundation
import OpenTodoAPI
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing

/// What Quick Add shows and what it saves agree, with and without a connection: the same
/// English and German lines through the real parsers (``LocalQuickAddParser`` and
/// ``LocalFirstQuickAddParser``) and ``QuickAddModel``, with a server that is offline, that
/// has not answered when the task is saved, or that answers in time. Then the same after
/// the user changed a chip by hand.
///
/// The clock is ``Fixtures/referenceDate``: Wednesday 11 March 2026, 11:00 in Berlin.
@Suite("Quick Add: the words, the chips and the saved task agree, offline and on a slow connection")
@MainActor
struct QuickAddAgreementTests {
    private nonisolated static let garden = Project(id: "garden", name: "Garden")
    private nonisolated static let balcony = Project(id: "balkon", name: "Balkon")
    private nonisolated static let garage = Project(id: "garage", name: "Garage")

    private nonisolated static func day(_ text: String) -> CalendarDay { CalendarDay(text)! }

    /// One line and what it means.
    struct Line: Sendable, CustomTestStringConvertible {
        var text: String
        var title: String
        var due: Due?
        var priority = TaskItem.defaultPriority
        var project: ProjectID?
        var recurrence: String?
        /// The words that set each option, for the server's answer.
        var words: [QuickAddOption: String] = [:]

        var testDescription: String { text }
    }

    nonisolated static let lines: [Line] = [
        Line(
            text: "Water the plants tomorrow at 9 p2 #Garden", title: "Water the plants",
            due: Due(date: day("2026-03-12"), time: WallTime(hour: 9)), priority: 2, project: garden.id,
            words: [.due: "tomorrow at 9", .priority: "p2", .project: "#Garden"]),
        Line(
            text: "Blumen gießen morgen um 9 p2 #Balkon", title: "Blumen gießen",
            due: Due(date: day("2026-03-12"), time: WallTime(hour: 9)), priority: 2, project: balcony.id,
            words: [.due: "morgen um 9", .priority: "p2", .project: "#Balkon"]),
        Line(
            text: "Call the plumber in 3 days p1", title: "Call the plumber", due: .allDay(day("2026-03-14")),
            priority: 1, words: [.due: "in 3 days", .priority: "p1"]),
        Line(
            text: "Klempner anrufen in 3 Tagen p1", title: "Klempner anrufen", due: .allDay(day("2026-03-14")),
            priority: 1, words: [.due: "in 3 Tagen", .priority: "p1"]),
        Line(
            text: "Pay the rent mar 27 #Garage", title: "Pay the rent", due: .allDay(day("2026-03-27")),
            project: garage.id, words: [.due: "mar 27", .project: "#Garage"]),
        Line(
            text: "Miete zahlen 27. März #Garage", title: "Miete zahlen", due: .allDay(day("2026-03-27")),
            project: garage.id, words: [.due: "27. März", .project: "#Garage"]),
        Line(
            text: "Water the plants every monday p3 #Garden", title: "Water the plants",
            due: .allDay(day("2026-03-16")), priority: 3, project: garden.id, recurrence: "every monday",
            words: [.recurrence: "every monday", .priority: "p3", .project: "#Garden"]),
        Line(
            text: "Blumen gießen jeden Montag p3 #Balkon", title: "Blumen gießen",
            due: .allDay(day("2026-03-16")), priority: 3, project: balcony.id, recurrence: "every monday",
            words: [.recurrence: "jeden Montag", .priority: "p3", .project: "#Balkon"]),
    ]

    enum Connection: String, CaseIterable, Sendable {
        /// The request fails at once.
        case offline
        /// The request is still on its way when the task is saved.
        case slow
        /// The server answers with its own reading of the same words.
        case online
    }

    /// The parse route: fails, waits for ``answer()``, or answers at once.
    private final class Server: Sendable {
        private let state = Mutex(State())
        private let connection: Connection
        private let line: Line?

        private struct State {
            var asked = 0
            var open = false
            var waiting: [CheckedContinuation<Void, Never>] = []
        }

        init(_ connection: Connection, reading line: Line? = nil) {
            self.connection = connection
            self.line = line
            state.withLock { $0.open = connection != .slow }
        }

        var asked: Int { state.withLock { $0.asked } }

        func answer() {
            let waiting = state.withLock { state in
                state.open = true
                defer { state.waiting = [] }
                return state.waiting
            }
            for continuation in waiting { continuation.resume() }
        }

        func ask(_ text: String) async throws -> QuickAddParseAnswer? {
            await withCheckedContinuation { continuation in
                let open = state.withLock { state in
                    state.asked += 1
                    if !state.open { state.waiting.append(continuation) }
                    return state.open
                }
                if open { continuation.resume() }
            }
            if connection == .offline { throw AppError.offline }
            guard let line, line.text == text else { return QuickAddParseAnswer(title: text, fields: .init(), chips: []) }
            // The server names the option of each run of words (its chips, UTF-16 offsets).
            let kinds: [QuickAddOption: String] = [
                .due: "due", .priority: "priority", .project: "project", .recurrence: "recurrence",
            ]
            let chips = line.words.compactMap { option, words -> QuickAddParseAnswer.Chip? in
                guard let range = text.range(of: words), let kind = kinds[option] else { return nil }
                return QuickAddParseAnswer.Chip(
                    kind: kind, text: words, start: text.utf16.distance(from: text.startIndex, to: range.lowerBound),
                    end: text.utf16.distance(from: text.startIndex, to: range.upperBound))
            }
            return QuickAddParseAnswer(
                title: line.title,
                fields: .init(
                    due: line.due, priority: line.words[.priority] == nil ? nil : line.priority,
                    projectID: line.project, recurrence: line.recurrence),
                chips: chips.sorted { $0.start < $1.start })
        }
    }

    private func makeModel(_ server: Server, serverBudget: Duration = .milliseconds(800)) -> (QuickAddModel, Task<Void, Never>) {
        let projects = [Self.garden, Self.balcony, Self.garage]
        let repository = FixtureRepository(
            projects: projects, tasks: [], calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        let (lists, run) = makeLists(repository)
        let now: @Sendable () -> Date = { Fixtures.referenceDate }
        let local = LocalQuickAddParser(calendar: Fixtures.referenceCalendar, now: now, projects: { projects })
        let remote = ServerQuickAddParser(calendar: Fixtures.referenceCalendar, now: now) { text, _, _ in
            try await server.ask(text)
        }
        let model = QuickAddModel(
            repository: repository, projects: lists.projects, store: InMemoryQuickAddDraftStore(),
            parsing: LocalFirstQuickAddParser(local: local, server: remote, mode: { .automatic }),
            parseDelay: .seconds(60),
            serverBudget: serverBudget, calendar: Fixtures.referenceCalendar, now: now)
        return (model, run)
    }

    /// Types `text` and lets recognition run as far as `server` allows: to its end, or,
    /// with a server that waits, until the request is on its way.
    private func type(_ text: String, into model: QuickAddModel, server: Server, expecting requests: Int = 1) async
        -> Task<Void, Never>
    {
        model.title = text
        let parsing = Task { await model.parseNow() }
        #expect(await eventually { server.asked == requests })
        return parsing
    }

    /// What is saved is what the model shows.
    private func save(_ model: QuickAddModel) async throws -> TaskItem {
        let shown = (model.savedTitle, model.due, model.priority, model.projectID, model.recurrence)
        #expect(await model.save())
        let task = try #require(model.lastSaved?.task)
        #expect(task.title == shown.0)
        #expect(task.due == shown.1)
        #expect(task.priority == shown.2)
        #expect(task.projectID == shown.3)
        #expect((task.serverFacts.recurrence != nil) == (shown.4 != nil), "a repeat chip is a repeat rule on the task")
        return task
    }

    // MARK: - The same reading with and without the server

    @Test("Every line reads the same offline, before a slow answer and online", arguments: lines, Connection.allCases)
    func agreement(line: Line, connection: Connection) async throws {
        let server = Server(connection, reading: line)
        let (model, run) = makeModel(server)
        defer { run.cancel() }
        let parsing = await type(line.text, into: model, server: server)
        if connection != .slow { await parsing.value }

        #expect(model.savedTitle == line.title)
        #expect(model.due == line.due)
        #expect(model.priority == line.priority)
        #expect(model.projectID == line.project)
        #expect(model.recurrence == line.recurrence)
        // Every option a word set is marked as recognised, and its words are highlighted.
        for (option, words) in line.words {
            #expect(model.isRecognised(option), "\(option) of \(line.text)")
            // One run of words or several ("tomorrow" and "at 9"): together, exactly these.
            let highlighted = model.tokens.filter { $0.option == option }.map(\.text).joined(separator: " ")
            #expect(highlighted == words, "\(words) in \(line.text)")
        }
        #expect(model.projectHint == nil)

        let task = try await save(model)
        #expect(task.title == line.title && task.due == line.due && task.priority == line.priority)
        #expect(task.projectID == line.project && task.serverFacts.recurrence == line.recurrence)
        // A slow answer for the saved line arrives afterwards and changes nothing.
        server.answer()
        await parsing.value
        #expect(model.title.isEmpty && model.projectID == nil)
    }

    // MARK: - A chip changed by hand

    @Test("A priority chosen by hand wins; its words stay in the title; the other words still count", arguments: Connection.allCases)
    func priorityByHand(connection: Connection) async throws {
        let line = Self.lines[0]
        let server = Server(connection, reading: line)
        // Any answer that comes after the choice is late.
        let (model, run) = makeModel(server, serverBudget: .zero)
        defer { run.cancel() }
        let parsing = await type(line.text, into: model, server: server)
        if connection != .slow { await parsing.value }

        model.priority = 1
        server.answer()
        await parsing.value
        #expect(model.priority == 1 && !model.isRecognised(.priority))
        #expect(model.savedTitle == "Water the plants p2", "the words that no longer set the priority are text")
        #expect(model.due == line.due && model.projectID == line.project)

        let task = try await save(model)
        #expect(task.title == "Water the plants p2" && task.priority == 1)
        #expect(task.due == line.due && task.projectID == line.project)
    }

    @Test("A date chosen by hand while the server is silent is not replaced by its late answer")
    func dateByHandBeforeALateAnswer() async throws {
        let line = Self.lines[0]
        let server = Server(.slow, reading: line)
        let (model, run) = makeModel(server, serverBudget: .zero)
        defer { run.cancel() }
        let parsing = await type(line.text, into: model, server: server)
        #expect(model.due == line.due, "the device's reading is shown while the server is silent")

        let friday = Self.day("2026-03-13")
        model.setDueDay(friday)
        server.answer()
        await parsing.value
        #expect(model.due == .allDay(friday))
        #expect(model.savedTitle == "Water the plants tomorrow at 9")
        #expect(model.priority == 2 && model.projectID == Self.garden.id)

        let task = try await save(model)
        #expect(task.due == .allDay(friday) && task.title == "Water the plants tomorrow at 9")
    }

    @Test("A project chip removed by hand stays removed when the server answers in time", arguments: Connection.allCases)
    func projectClearedByHand(connection: Connection) async throws {
        let line = Self.lines[0]
        let server = Server(connection, reading: line)
        // In time: the answer applies, but not to the words the user kept as text.
        let (model, run) = makeModel(server, serverBudget: .seconds(3_600))
        defer { run.cancel() }
        let parsing = await type(line.text, into: model, server: server)
        if connection != .slow { await parsing.value }

        model.clear(.project)
        server.answer()
        await parsing.value
        #expect(model.projectID == nil)
        #expect(model.savedTitle == "Water the plants #Garden")
        #expect(model.due == line.due && model.priority == 2)

        let task = try await save(model)
        #expect(task.projectID == nil && task.title == "Water the plants #Garden")
    }

    // MARK: - A project that was not applied

    @Test("An unknown or ambiguous #project says why, stays in the title and can be corrected", arguments: Connection.allCases)
    func unappliedProject(connection: Connection) async throws {
        let server = Server(connection)
        let (model, run) = makeModel(server)
        defer { run.cancel() }

        // "#Gar" starts Garden and Garage.
        var parsing = await type("Water the plants p2 #Gar", into: model, server: server)
        if connection != .slow { await parsing.value }
        #expect(model.projectHint?.text == "#Gar")
        #expect(model.projectHint?.reason == .severalProjects(["Garden", "Garage"]), "\(String(describing: model.projectHint))")
        #expect(model.projectID == nil && model.priority == 2)
        #expect(model.savedTitle == "Water the plants #Gar")

        // The words are still text: typing the rest of the name applies the project.
        server.answer()
        await parsing.value
        parsing = await type("Water the plants p2 #Garden", into: model, server: server, expecting: 2)
        server.answer()
        await parsing.value
        #expect(model.projectHint == nil)
        #expect(model.projectID == Self.garden.id && model.savedTitle == "Water the plants")

        // A name no project has.
        parsing = await type("Water the plants p2 #Shed", into: model, server: server, expecting: 3)
        server.answer()
        await parsing.value
        #expect(model.projectHint?.reason == .noProject && model.projectHint?.text == "#Shed")
        #expect(model.projectID == nil)
        if connection == .offline {
            // Only the server could say that it has no such project either, so the user decides (issue #81).
            #expect(await model.save() == false)
            #expect(model.failure == .projectUnavailable && model.title == "Water the plants p2 #Shed")
            model.shownProject = nil
        }

        let task = try await save(model)
        #expect(task.title == "Water the plants #Shed" && task.priority == 2 && task.projectID == nil)
    }

    /// The hint is about the words that were not applied, also when another `#name` on
    /// the line set the project; it goes once a project is chosen by hand.
    @Test("A #name that was not applied is explained next to one that was", arguments: Connection.allCases)
    func unappliedProjectNextToAnAppliedOne(connection: Connection) async throws {
        let server = Server(connection)
        let (model, run) = makeModel(server)
        defer { run.cancel() }
        let parsing = await type("Water the plants #Garden #Shed", into: model, server: server)
        server.answer()
        await parsing.value
        #expect(model.projectID == Self.garden.id, "\(model.tokens) \(model.hints)")
        #expect(model.projectHint?.text == "#Shed" && model.projectHint?.reason == .noProject)
        #expect(model.savedTitle == "Water the plants #Shed")

        model.projectID = Self.garage.id
        #expect(model.projectHint == nil, "a project chosen by hand answers the question")
        let task = try await save(model)
        #expect(task.projectID == Self.garage.id && task.title == "Water the plants #Garden #Shed")
    }
}
