import Foundation
import OpenTodoAPI
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing

/// Issues #4, #23 and #42: Return right after typing or pasting, before recognition ran,
/// saves the same task as after a pause. The device reads the last text; the server is
/// neither asked nor waited for, and what the user chose by hand stays.
///
/// The clock is ``Fixtures/referenceDate``: Wednesday 11 March 2026, 11:00 in Berlin.
@Suite("Quick Add: saving before typing paused")
@MainActor
struct QuickAddImmediateSaveTests {
    private nonisolated static let garden = Project(id: "garden", name: "Garden 🌱")
    private nonisolated static let garage = Project(id: "garage", name: "Garage")

    private nonisolated static func day(_ text: String) -> CalendarDay { CalendarDay(text)! }

    struct Line: Sendable, CustomTestStringConvertible {
        var text: String
        var title: String
        var due: Due?
        var priority = TaskItem.defaultPriority
        var project: ProjectID?
        var recurrence: String?

        var testDescription: String { text }
    }

    nonisolated static let lines: [Line] = [
        Line(text: "Call Anna tomorrow p2", title: "Call Anna", due: .allDay(day("2026-03-12")), priority: 2),
        Line(text: "Anna morgen anrufen p2", title: "Anna anrufen", due: .allDay(day("2026-03-12")), priority: 2),
        Line(text: "Call Anna Friday p2", title: "Call Anna", due: .allDay(day("2026-03-13")), priority: 2),
        Line(
            text: "Anna morgen 8Uhr anrufen", title: "Anna anrufen",
            due: .floating(day("2026-03-12"), hour: 8, minute: 0)),
        Line(
            text: "Anna morgen 8 Uhr anrufen", title: "Anna anrufen",
            due: .floating(day("2026-03-12"), hour: 8, minute: 0)),
        Line(
            text: "👩🏽‍🌾 Water the plants in 3 days p1 #Garden", title: "👩🏽‍🌾 Water the plants",
            due: .allDay(day("2026-03-14")), priority: 1, project: garden.id),
        Line(
            text: "Blumen gießen jeden Montag p3", title: "Blumen gießen", due: .allDay(day("2026-03-16")),
            priority: 3, recurrence: "every monday"),
        Line(text: "Read \"Call me tomorrow\" p3", title: "Read \"Call me tomorrow\"", priority: 3),
        // Without the quotes it could be Garden or Garage: `QuickAddUnansweredProjectTests.ambiguous`.
        Line(text: "Mail anna.p2@example.com \"#Gar\"", title: "Mail anna.p2@example.com \"#Gar\""),
    ]

    /// The parse route: counts the requests and answers none until ``answer()``.
    private final class SilentServer: Sendable {
        private let state = Mutex((asked: [String](), waiting: [CheckedContinuation<Void, Never>]()))

        var asked: [String] { state.withLock { $0.asked } }

        func answer() {
            let waiting = state.withLock { state in
                defer { state.waiting = [] }
                return state.waiting
            }
            for continuation in waiting { continuation.resume() }
        }

        func ask(_ line: String) async throws -> QuickAddParseAnswer? {
            await withCheckedContinuation { continuation in
                state.withLock {
                    $0.asked.append(line)
                    $0.waiting.append(continuation)
                }
            }
            // Its own reading of any line: priority 1.
            return QuickAddParseAnswer(
                title: line, fields: .init(priority: 1),
                chips: [.init(kind: "priority", text: line, start: 0, end: line.utf16.count)])
        }
    }

    /// The device's clock, which a test can move.
    private final class Clock: Sendable {
        private let date = Mutex(Fixtures.referenceDate)
        var now: Date { date.withLock { $0 } }
        func advance(by seconds: TimeInterval) { date.withLock { $0 += seconds } }
    }

    private let server = SilentServer()
    private let clock = Clock()
    private let repository = FixtureRepository(
        projects: [garden, garage], tasks: [], calendar: Fixtures.referenceCalendar,
        now: { Fixtures.referenceDate })

    private func makeModel(
        store: any QuickAddDraftStore = InMemoryQuickAddDraftStore(), parsing: (any QuickAddParsing)? = nil,
        recognitionEnabled: @escaping @MainActor () -> Bool = { true }
    ) -> (QuickAddModel, Task<Void, Never>) {
        let (lists, run) = makeLists(repository)
        let clock = clock
        let server = server
        let now: @Sendable () -> Date = { clock.now }
        let local = LocalQuickAddParser(
            calendar: Fixtures.referenceCalendar, now: now, projects: { [Self.garden, Self.garage] })
        let remote = ServerQuickAddParser(calendar: Fixtures.referenceCalendar, now: now) { line, _, _ in
            try await server.ask(line)
        }
        let model = QuickAddModel(
            repository: repository, projects: lists.projects, store: store,
            parsing: parsing
                ?? LocalFirstQuickAddParser(
                    local: local, server: remote, timeout: .seconds(3_600), mode: { .automatic }),
            recognitionEnabled: recognitionEnabled,
            // Typing never pauses long enough in these tests.
            parseDelay: .seconds(3_600), calendar: Fixtures.referenceCalendar, now: now)
        return (model, run)
    }

    private func save(_ model: QuickAddModel) async throws -> TaskItem {
        #expect(await model.save())
        return try #require(model.lastSaved?.task)
    }

    @Test("A line saved at once is read on the device, as after a pause, without a request", arguments: lines)
    func immediate(line: Line) async throws {
        let (model, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = line.text
        #expect(model.tokens.isEmpty, "Nothing was read yet")
        let task = try await save(model)
        #expect(task.title == line.title && task.due == line.due && task.priority == line.priority)
        #expect(task.projectID == line.project && task.serverFacts.recurrence == line.recurrence)
        #expect(server.asked.isEmpty)
        #expect(model.title.isEmpty && model.due == nil && model.tokens.isEmpty && model.hints.isEmpty)

        // After a pause: the same task.
        model.title = line.text
        let parsing = Task { await model.parseNow() }
        #expect(await eventually { server.asked == [line.text] })
        let paused = try await save(model)
        #expect(paused.title == task.title && paused.due == task.due && paused.priority == task.priority)
        #expect(paused.projectID == task.projectID)
        #expect(paused.serverFacts.recurrence == task.serverFacts.recurrence)

        // The answer for the saved line changes nothing afterwards.
        server.answer()
        await parsing.value
        #expect(model.title.isEmpty && model.priority == TaskItem.defaultPriority)
    }

    @Test("The last text counts: words changed or deleted after a pause are read again")
    func changedAfterPause() async throws {
        let (model, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Call Anna tomorrow p2"
        let parsing = Task { await model.parseNow() }
        #expect(await eventually { server.asked.count == 1 })
        #expect(model.due == .allDay(Self.day("2026-03-12")))

        model.title = "Call Anna Friday"
        let task = try await save(model)
        #expect(task.title == "Call Anna" && task.due == .allDay(Self.day("2026-03-13")))
        #expect(task.priority == TaskItem.defaultPriority)
        server.answer()
        await parsing.value
    }

    @Test("Words deleted and typed again before saving are read again")
    func retyped() async throws {
        let (model, run) = makeModel()
        defer { run.cancel() }
        model.title = "Call Anna p2"
        let parsing = Task { await model.parseNow() }
        #expect(await eventually { server.asked.count == 1 })
        model.title = "Call Anna "
        model.title = "Call Anna p2"
        let task = try await save(model)
        #expect(task.title == "Call Anna" && task.priority == 2)
        server.answer()
        await parsing.value
    }

    @Test("Options chosen by hand before the line was read stay; their words stay in the title")
    func choicesByHand() async throws {
        let (model, run) = makeModel()
        defer { run.cancel() }
        let friday = Self.day("2026-03-13")
        model.present(in: .inbox)
        model.title = "Call Anna tomorrow p2 #Garden"
        model.setDueDay(friday)
        model.priority = 3
        model.projectID = Self.garage.id
        // Typed on before the first pause.
        model.title = "Call Anna tomorrow p2 #Garden now"
        let task = try await save(model)
        #expect(task.due == .allDay(friday) && task.priority == 3 && task.projectID == Self.garage.id)
        #expect(task.title == "Call Anna tomorrow p2 #Garden now")

        // The choices belonged to that task only.
        model.title = "Call Anna tomorrow p2"
        let next = try await save(model)
        #expect(next.due == .allDay(Self.day("2026-03-12")) && next.priority == 2 && next.title == "Call Anna")
    }

    @Test("A date removed by hand before the line was read stays removed, with the rule that needs it")
    func clearedByHand() async throws {
        let (model, run) = makeModel()
        defer { run.cancel() }
        model.present(in: .today)
        model.title = "Water the plants every monday p2"
        model.clear(.due)
        let task = try await save(model)
        #expect(task.due == nil && task.serverFacts.recurrence == nil && task.priority == 2)
        #expect(task.title == "Water the plants every monday")
    }

    @Test("With recognition off the words stay text, also when it was switched off just before saving")
    func recognitionOff() async throws {
        let enabled = Mutex(true)
        let (model, run) = makeModel(recognitionEnabled: { enabled.withLock { $0 } })
        defer { run.cancel() }
        model.title = "Call Anna tomorrow p2"
        enabled.withLock { $0 = false }
        let task = try await save(model)
        #expect(task.title == "Call Anna tomorrow p2" && task.due == nil)
        #expect(task.priority == TaskItem.defaultPriority)
    }

    @Test("A restored draft saved at once is read on the day it is saved; a read line keeps its day")
    func dayRollover() async throws {
        let store = InMemoryQuickAddDraftStore(draft: QuickAddDraft(context: .inbox, title: "Call Anna tomorrow"))
        clock.advance(by: 86_400)
        let (restored, restoredRun) = makeModel(store: store)
        defer { restoredRun.cancel() }
        #expect(try await save(restored).due == .allDay(Self.day("2026-03-13")))

        // What the chip shows is what is saved, also past midnight.
        restored.title = "Call Anna tomorrow"
        let parsing = Task { await restored.parseNow() }
        #expect(await eventually { server.asked.count == 1 })
        clock.advance(by: 86_400)
        #expect(try await save(restored).due == .allDay(Self.day("2026-03-13")))
        server.answer()
        await parsing.value
    }

    /// A device parser the test holds back, to type and save again meanwhile.
    private final class HeldDeviceParser: QuickAddDeviceReading {
        private let state = Mutex((lines: [String](), waiting: [CheckedContinuation<Void, Never>]()))
        private let parser = LocalQuickAddParser(calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        var lines: [String] { state.withLock { $0.lines } }

        func release() {
            let waiting = state.withLock { state in
                defer { state.waiting = [] }
                return state.waiting
            }
            for continuation in waiting { continuation.resume() }
        }

        func preview(_ line: String) async -> QuickAddParseResult? {
            await withCheckedContinuation { continuation in
                state.withLock {
                    $0.lines.append(line)
                    $0.waiting.append(continuation)
                }
            }
            return await parser.preview(line)
        }

        func parse(_ line: String) async throws -> QuickAddParseResult? { await preview(line) }
    }

    @Test("Text typed and a chip set while the device reads are part of the saved task; only one is saved")
    func changesWhileReading() async throws {
        let parser = HeldDeviceParser()
        let (model, run) = makeModel(parsing: parser)
        defer { run.cancel() }
        model.title = "Call Anna p2"
        let saving = Task { await model.save() }
        #expect(await eventually { parser.lines.count == 1 })
        #expect(model.isSaving && !model.canSave)
        #expect(await !model.save())
        model.title = "Call Anna p2 tomorrow"
        parser.release()
        #expect(await eventually { parser.lines == ["Call Anna p2", "Call Anna p2 tomorrow"] })
        model.priority = 1
        parser.release()
        #expect(await saving.value)
        let task = try #require(model.lastSaved?.task)
        #expect(task.title == "Call Anna p2" && task.priority == 1)
        #expect(task.due == .allDay(Self.day("2026-03-12")))
        #expect(await repository.allTasks().count == 1)
    }

    @Test(
        "8Uhr is 8 Uhr, with and without um, in any case",
        arguments: ["8Uhr", "8uhr", "8UHR", "um 8Uhr", "08Uhr", "8:00Uhr"])
    func germanTimeWithoutSpace(_ phrase: String) async throws {
        let parser = LocalQuickAddParser(calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        let spaced = try #require(await parser.preview("Anna morgen 8 Uhr anrufen"))
        let reading = try #require(await parser.preview("Anna morgen \(phrase) anrufen"))
        #expect(reading.tokens.map(\.value) == spaced.tokens.map(\.value))
        #expect(reading.tokens.map(\.text) == ["morgen", phrase])
        // Past 8:00 today, the time alone means tomorrow.
        #expect(
            await parser.preview("Anna anrufen \(phrase)")?.tokens.map(\.value)
                == [.due(.floating(Self.day("2026-03-12"), hour: 8, minute: 0))])
    }

    @Test("A server that reads only the day of morgen 8Uhr does not take the time away")
    func germanTimeWithServer() async throws {
        let line = "Anna morgen 8Uhr anrufen"
        let now: @Sendable () -> Date = { Fixtures.referenceDate }
        let parser = LocalFirstQuickAddParser(
            local: LocalQuickAddParser(calendar: Fixtures.referenceCalendar, now: now),
            server: ServerQuickAddParser(calendar: Fixtures.referenceCalendar, now: now) { _, _, _ in
                QuickAddParseAnswer(
                    title: "Anna 8Uhr anrufen", fields: .init(due: .allDay(Self.day("2026-03-12"))),
                    chips: [.init(kind: "due", text: "morgen", start: 5, end: 11)])
            }, mode: { .automatic })
        let (model, run) = makeModel(parsing: parser)
        defer { run.cancel() }
        model.title = line
        await model.parseNow()
        #expect(model.due == .floating(Self.day("2026-03-12"), hour: 8, minute: 0))
        let task = try await save(model)
        #expect(task.title == "Anna anrufen" && task.due == .floating(Self.day("2026-03-12"), hour: 8, minute: 0))
    }
}
