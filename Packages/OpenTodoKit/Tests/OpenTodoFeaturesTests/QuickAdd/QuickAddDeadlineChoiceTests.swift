import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

/// The Deadline chip's picker opens on what the device read, often before the server has
/// answered for the same line.
@Suite("Quick Add: a deadline picked while the server is still reading the line")
@MainActor
struct QuickAddDeadlineChoiceTests {
    /// The device reads "by friday" as a deadline. The server, once the test lets it answer,
    /// reads `answer` there.
    private final class StagedParser: QuickAddStagedParsing {
        static let words = "by friday"
        private let day: CalendarDay
        private let answer: QuickAddToken.Value
        private let gate: AsyncStream<Void>
        let requested: AsyncStream<Void>
        private let request: AsyncStream<Void>.Continuation

        init(device day: CalendarDay, server answer: QuickAddToken.Value, gate: AsyncStream<Void>) {
            (self.day, self.answer, self.gate) = (day, answer, gate)
            (requested, request) = AsyncStream.makeStream(of: Void.self)
        }

        var asksServer: Bool { true }

        private func reading(_ value: QuickAddToken.Value, of line: String) -> QuickAddParseResult {
            guard let words = line.range(of: Self.words) else { return QuickAddParseResult() }
            let start = line.distance(from: line.startIndex, to: words.lowerBound)
            let token = QuickAddToken(value: value, range: start..<start + Self.words.count, in: line)
            return QuickAddParseResult(tokens: [token].compactMap { $0 })
        }

        func preview(_ line: String) async -> QuickAddParseResult? { reading(.deadline(day), of: line) }

        func refined(_ line: String, preview: QuickAddParseResult?) async throws -> QuickAddParseResult? {
            request.yield()
            for await _ in gate { break }
            return reading(answer, of: line)
        }

        func parse(_ line: String) async throws -> QuickAddParseResult? {
            try await refined(line, preview: await preview(line))
        }
    }

    private nonisolated static let friday = CalendarDay(Fixtures.referenceDate, in: Fixtures.referenceCalendar)
        .adding(days: 4)

    /// The Deadline sheet marks the recognised day as the current one, and tapping it is a
    /// choice like any other. The answer comes within the budget, where only the options that
    /// were not chosen by hand still change.
    @Test(
        "The day the device read, picked by hand, stands whatever the server then reads",
        arguments: [QuickAddToken.Value.deadline(friday.adding(days: 7)), .due(.allDay(friday))])
    func confirmedDay(_ answer: QuickAddToken.Value) async throws {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let parser = StagedParser(device: Self.friday, server: answer, gate: gate)
        let model = QuickAddModel(
            repository: repository, projects: lists.projects, store: InMemoryQuickAddDraftStore(), parsing: parser,
            parseDelay: .seconds(60), serverBudget: .seconds(3_600), calendar: Fixtures.referenceCalendar,
            now: { Fixtures.referenceDate })
        model.present(in: .inbox)
        model.title = "Report by friday"
        let parsing = Task { await model.parseNow() }
        for await _ in parser.requested { break }
        try #require(model.draft.deadline == Self.friday)

        model.setDeadline(Self.friday)
        #expect(model.title == "Report", "the words are used up, as for another day")
        open.yield()
        open.finish()
        await parsing.value

        #expect(model.draft.deadline == Self.friday)
        #expect(model.due == nil)
        try #require(await model.save())
        let task = try #require(model.lastSaved?.task)
        #expect(task.title == "Report")
        #expect(task.deadline == Self.friday)
        #expect(task.due == nil)
    }
}
