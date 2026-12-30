import Foundation
import OpenTodoAPI
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing

/// Issue #427: the device first, the server within its time limit, and the two readings
/// merged.
@Suite("Quick Add: device first, server within a budget")
struct LocalFirstQuickAddParserTests {
    private static let berlin: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }()
    /// Thursday 10 December 2026, 09:30.
    private static let now = berlin.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 9, minute: 30))!
    private static let sap = ProjectID("sap")
    private static let work = ProjectID("work")
    private static let projects = [Project(id: work, name: "Work"), Project(id: sap, name: "Work SAP")]
    private static let local = LocalQuickAddParser(calendar: berlin, now: { now }, projects: { projects })

    private static func due(_ text: String) -> Due {
        let parts = text.split(separator: " ")
        return Due(date: CalendarDay(String(parts[0]))!, time: parts.count > 1 ? WallTime(String(parts[1])) : nil)
    }

    private static func chip(_ kind: String, _ words: String, in line: String) -> QuickAddParseAnswer.Chip {
        let range = line.range(of: words)!
        return QuickAddParseAnswer.Chip(
            kind: kind, text: words, start: line.utf16.distance(from: line.startIndex, to: range.lowerBound),
            end: line.utf16.distance(from: line.startIndex, to: range.upperBound))
    }

    private func merged(_ line: String, _ answer: QuickAddParseAnswer) async throws -> QuickAddParseResult {
        QuickAddParseMapping.result(for: answer, line: line, adding: try await Self.local.parse(line))
    }

    // MARK: - Merging

    @Test("The server confirms a deadline without dropping it or creating a due date")
    func deadlineAfterPreview() async throws {
        let line = "📬 do this thing by jan 21"
        let day = CalendarDay(year: 2027, month: 1, day: 21)
        let preview = try await Self.local.parse(line)
        #expect(preview?.tokens.map(\.value) == [.deadline(day)])
        let answer = QuickAddParseAnswer(
            title: "📬 do this thing", fields: .init(deadline: day),
            chips: [Self.chip("deadline", "by jan 21", in: line)])
        let final = try await merged(line, answer)
        #expect(final.tokens == preview?.tokens)
        #expect(QuickAddLine.title(line, removing: final.tokens) == answer.title)
    }

    @Test(
        "The time after a deadline stays in the title",
        arguments: [
            ("Call by Friday at 5pm", "Call at 5pm"),
            ("Anrufen bis Freitag um 17 Uhr", "Anrufen um 17 Uhr"),
            ("Call by Friday morning at 9", "Call morning at 9"),
            ("Anrufen bis Freitag früh um 9", "Anrufen früh um 9"),
        ])
    func clockAfterDeadline(_ line: String, expected: String) async throws {
        let result = try #require(try await Self.local.parse(line))
        #expect(result.tokens.map(\.value) == [.deadline(CalendarDay(year: 2026, month: 12, day: 11))])
        let title = QuickAddLine.title(line, removing: result.tokens)
        #expect(title == expected)
    }

    @Test(
        "A deadline with punctuation or a modifier never schedules today",
        arguments: [
            "Report by Friday, 5pm", "Bericht bis Freitag spätestens 17 Uhr",
            "Report by Friday (5pm)", "Bericht bis Freitag - 17 Uhr", "Call by Friday, morning at 9",
            "Report by Friday, please finish before 5pm",
        ])
    func trailingClock(_ line: String) async throws {
        let result = try #require(try await Self.local.parse(line))
        #expect(result.tokens.map(\.value) == [.deadline(CalendarDay(year: 2026, month: 12, day: 11))])
        let combined = try await merged(line, QuickAddParseAnswer(title: line))
        #expect(combined.tokens == result.tokens)
    }

    @Test(
        "English and German deadline introductions belong to the deadline",
        arguments: [
            "bis zum 21. Januar", "bis spätestens Freitag", "by the 21st", "by the end of January",
            "Deadline: Friday", "Frist: Freitag", "(bis Freitag)",
        ])
    func deadlineIntroductions(_ words: String) async throws {
        let line = "Report " + words
        let result = try #require(try await Self.local.parse(line))
        #expect(result.tokens.map(\.option) == [.deadline])
        #expect(QuickAddLine.title(line, removing: result.tokens) == "Report")
    }

    @Test(
        "Ranges, alternatives and ambiguous series ends stay text",
        arguments: [
            "Urlaub vom 3.2. bis 5.2.", "Urlaub von Montag bis Freitag",
            "Bericht bis Montag oder Dienstag", "Report by Monday or Tuesday", "Report by Monday by Tuesday",
            "Training jeden Montag um 18 Uhr bis 31. März",
        ])
    func ambiguousDeadline(_ line: String) async throws {
        let result = try await Self.local.parse(line)
        #expect(result?.tokens.isEmpty != false)
    }

    @Test(
        "A relative clock and the verb stop by still schedule the task",
        arguments: ["Fertig bis in 2 Stunden", "Stop by tomorrow at 3pm"])
    func ordinarySchedules(_ line: String) async throws {
        let result = try #require(try await Self.local.parse(line))
        #expect(Set(result.tokens.map(\.option)) == [.due])
    }

    @Test("A separate schedule keeps its own time before the deadline")
    func scheduleAndDeadlineTimes() async throws {
        let line = "Report tomorrow at 9 by Friday   at 5pm"
        let result = try #require(try await Self.local.parse(line))
        #expect(result.tokens.map(\.text) == ["tomorrow", "at 9", "by Friday"])
        #expect(QuickAddLine.title(line, removing: result.tokens) == "Report at 5pm")
    }

    @Test("Observed line 2 online: the server reads the time and the priority, the device adds `tom` and `#sap`")
    func observedLineOnline() async throws {
        let line = "parser test tom at 09:00 p1 #sap 30m"
        // What a server that knows neither `tom` nor a partial project name answers at 09:30:
        // the time alone is tomorrow's, `#sap` is unmatched, `30m` an estimate.
        let answer = QuickAddParseAnswer(
            title: "parser test tom #sap",
            fields: .init(due: Self.due("2026-12-11 09:00"), priority: 1),
            chips: [
                Self.chip("due", "at 09:00", in: line), Self.chip("priority", "p1", in: line),
                Self.chip("unmatched", "#sap", in: line), Self.chip("estimate", "30m", in: line),
            ], unmatched: ["#sap"])
        let result = try await merged(line, answer)
        #expect(result.tokens.map(\.text) == ["tom", "at 09:00", "p1", "#sap"])
        #expect(result.tokens.last?.value == .project(Self.sap))
        #expect(result.hints.isEmpty)
        // `30m` is under the server's estimate chip, which the client does not map: text.
        #expect(QuickAddLine.title(line, removing: result.tokens) == "parser test 30m")
    }

    @Test("A date word only the device knows gives one due date from all the words, not two from parts")
    func deviceDateWithServerTime() async throws {
        // 08:00: the server reads "at 09:00" alone as today.
        let early = Self.berlin.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 8))!
        let local = LocalQuickAddParser(calendar: Self.berlin, now: { early })
        let line = "Standup tom at 09:00"
        let answer = QuickAddParseAnswer(
            title: "Standup tom", fields: .init(due: Self.due("2026-12-10 09:00")),
            chips: [Self.chip("due", "at 09:00", in: line)])
        let result = QuickAddParseMapping.result(for: answer, line: line, adding: try await local.parse(line))
        #expect(result.tokens.map(\.text) == ["tom", "at 09:00"])
        #expect(result.tokens.map(\.value) == [.due(Self.due("2026-12-11 09:00")), .due(Self.due("2026-12-11 09:00"))])
    }

    @Test("The server wins for the words it read, whatever the device makes of them")
    func serverWins() async throws {
        // The same words, another date: the server's.
        let line = "Call friday p2"
        let answer = QuickAddParseAnswer(
            title: "Call", fields: .init(due: Self.due("2026-12-18"), priority: 3),
            chips: [Self.chip("due", "friday", in: line), Self.chip("priority", "p2", in: line)])
        let result = try await merged(line, answer)
        #expect(result.tokens.map(\.value) == [.due(Self.due("2026-12-18")), .priority(3)])

        // Words under a chip the client does not map are the server's too: no due date
        // from "friday" in the server's deadline, none from "tonight" (its evening flag).
        let deadline = "Report deadline friday at 5pm"
        let chips = [Self.chip("deadline", "deadline friday", in: deadline)]
        let unmapped = try await merged(deadline, QuickAddParseAnswer(title: "Report at 5pm", chips: chips))
        #expect(unmapped.tokens.isEmpty, "A clock after a deadline stays in the title")
        let separate = "Report at 5pm deadline friday"
        let partial = try await merged(
            separate,
            QuickAddParseAnswer(
                title: "Report at 5pm", chips: [Self.chip("deadline", "deadline friday", in: separate)]))
        #expect(partial.tokens.map(\.text) == ["at 5pm"])

        // A project the server matched stays, and the device's hint about that word goes.
        let project = "Call #nowhere"
        let matched = try await merged(
            project,
            QuickAddParseAnswer(
                title: "Call", fields: .init(projectID: Self.work),
                chips: [Self.chip("project", "#nowhere", in: project)]))
        #expect(matched.tokens.map(\.value) == [.project(Self.work)])
        #expect(matched.hints.isEmpty)
    }

    @Test("An empty answer leaves the line to the device; a `#name` nobody matches keeps its hint")
    func emptyAnswer() async throws {
        let line = "Call tmr #nowhere"
        let answer = QuickAddParseAnswer(
            title: line, chips: [Self.chip("unmatched", "#nowhere", in: line)], unmatched: ["#nowhere"])
        let result = try await merged(line, answer)
        #expect(result.tokens.map(\.text) == ["tmr"])
        #expect(result.hints.map(\.reason) == [.noProject])
        #expect(QuickAddParseMapping.result(for: answer, line: line, adding: nil).tokens.isEmpty)
    }

    @Test("The device's repeat rule is added only when the server set none and left its words alone")
    func repeats() async throws {
        let line = "Water plants daily"
        let added = try await merged(line, QuickAddParseAnswer(title: line))
        #expect(added.tokens.map(\.value) == [.recurrence("every day", firstDue: Self.due("2026-12-10"))])

        let known = "Water plants every monday"
        let answer = QuickAddParseAnswer(
            title: "Water plants", fields: .init(due: Self.due("2026-12-14"), recurrence: "every monday"),
            chips: [Self.chip("recurrence", "every monday", in: known)])
        let kept = try await merged(known, answer)
        #expect(kept.tokens.map(\.value) == [.recurrence("every monday", firstDue: Self.due("2026-12-14"))])
    }

    @Test("An already started reply cannot refine the preview after opting out")
    func optOutDuringRequest() async throws {
        let enabled = Mutex(true)
        let now: @Sendable () -> Date = { Self.now }
        let server = ServerQuickAddParser(calendar: Self.berlin, now: now) { line, _, _ in
            enabled.withLock { $0 = false }
            return QuickAddParseAnswer(
                title: "Call", fields: .init(priority: 1), chips: [Self.chip("priority", "p2", in: line)])
        }
        let parser = LocalFirstQuickAddParser(local: Self.local, server: server) {
            enabled.withLock { $0 } ? .automatic : .onDevice
        }
        let preview = try #require(await parser.preview("Call p2"))
        let result = try #require(try await parser.refined("Call p2", preview: preview))
        #expect(!enabled.withLock { $0 })
        #expect(result.tokens == preview.tokens)
    }

    // MARK: - The two steps

    private final class Counter: Sendable {
        let count = Mutex(0)
    }

    /// A server that answers at once, or fails.
    private func parser(
        failing error: (any Error & Sendable)? = nil, mode: QuickAddRecognitionMode = .automatic,
        asked: Counter? = nil
    ) -> LocalFirstQuickAddParser {
        let now: @Sendable () -> Date = { Self.now }
        let server = ServerQuickAddParser(calendar: Self.berlin, now: now) { line, _, _ in
            asked?.count.withLock { $0 += 1 }
            if let error { throw error }
            return QuickAddParseAnswer(
                title: "Call", fields: .init(priority: 1), chips: [Self.chip("priority", "p2", in: line)])
        }
        return LocalFirstQuickAddParser(local: Self.local, server: server, mode: { mode })
    }

    @Test("In time, the server's answer is merged; the preview is the device's")
    func inTime() async throws {
        let parser = parser()
        let preview = await parser.preview("Call tom p2")
        #expect(preview?.tokens.map(\.value) == [.due(Self.due("2026-12-11")), .priority(2)])
        let refined = try await parser.refined("Call tom p2", preview: preview)
        #expect(refined?.tokens.map(\.value) == [.due(Self.due("2026-12-11")), .priority(1)])
        #expect(try await parser.parse("Call tom p2") == refined)
    }

    /// How a request to the slow server ended.
    private enum RequestEnd { case answered, cancelled }

    /// The server needs 2 s, less than the default timeout: a parser that waits for it, or
    /// ignores `timeout`, gets the answer. The 2 s are many short waits, so a machine that
    /// stands still holds them up along with the timeout, and the answer cannot win by that.
    @Test("A server slower than the timeout is given up; the device's reading stands")
    func timeout() async throws {
        let ends = Mutex<[RequestEnd]>([])
        let now: @Sendable () -> Date = { Self.now }
        let server = ServerQuickAddParser(calendar: Self.berlin, now: now) { line, _, _ in
            do {
                for _ in 0..<20 { try await Task.sleep(for: .milliseconds(100)) }
            } catch {
                ends.withLock { $0.append(.cancelled) }
                throw error
            }
            ends.withLock { $0.append(.answered) }
            return QuickAddParseAnswer(
                title: "Call", fields: .init(priority: 1), chips: [Self.chip("priority", "p2", in: line)])
        }
        let parser = LocalFirstQuickAddParser(
            local: Self.local, server: server, timeout: .milliseconds(20), mode: { .automatic })
        let preview = await parser.preview("Call tom p2")
        await #expect(throws: AppError.timeout(cfRay: nil)) {
            try await parser.refined("Call tom p2", preview: preview)
        }
        #expect(ends.withLock { $0 } == [.cancelled], "the request is stopped, neither awaited nor left running")
        #expect(try await parser.parse("Call tom p2") == preview)
        #expect(ends.withLock { $0 } == [.cancelled, .cancelled])
    }

    @Test(
        "Every server failure keeps the device's reading, sign-in and refusals included",
        arguments: [
            AppError.offline, .tunnelUnavailable(cfRay: "test"), .timeout(cfRay: "test"), .unauthorized, .expired,
            .insufficientScope, .accessGate, .accessExpired, .accessDenied(cfRay: "test"), .challenge(cfRay: "test"),
            .server(statusCode: 500), .rateLimited(retryAfter: 30), .contract(),
        ])
    func failures(error: AppError) async throws {
        let parser = parser(failing: error)
        let result = try await parser.parse("Call tom p2")
        #expect(result?.tokens.map(\.value) == [.due(Self.due("2026-12-11")), .priority(2)])
    }

    /// What an injected route can throw besides ``AppError``: the transport's and the
    /// decoder's own errors, and a refusal of the request.
    @Test("Raw network errors, a decoder's error and a refusal keep the device's reading too")
    func rawFailures() async throws {
        let errors: [any Error & Sendable] = [
            URLError(.notConnectedToInternet), URLError(.timedOut), URLError(.cannotDecodeContentData),
            DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Invalid test response")),
            OpenTodoRefusal(statusCode: 400, code: .invalidInput),
        ]
        for error in errors {
            let result = try await parser(failing: error).parse("Call tom p2")
            #expect(
                result?.tokens.map(\.value) == [.due(Self.due("2026-12-11")), .priority(2)], "\(type(of: error))")
        }
    }

    @Test("A line the device reads nothing in has no answer when the server fails")
    func nothingReadAndNoServer() async throws {
        #expect(try await parser(failing: AppError.offline).parse("Call ordinary text") == nil)
    }

    @Test("On this device only: the preview is the answer and the server is not asked")
    func onDevice() async throws {
        let asked = Counter()
        let parser = parser(mode: .onDevice, asked: asked)
        let preview = await parser.preview("Call tom p2")
        #expect(try await parser.refined("Call tom p2", preview: preview) == preview)
        #expect(asked.count.withLock { $0 } == 0)
    }

    /// The request cancels the parse as it reaches the server, so the test needs no wait that
    /// could end before the request starts or after the timeout. A parser that leaves the
    /// request running gets its answer after 2 s, before the default timeout.
    @Test("Cancelling the parse cancels the request")
    func cancellation() async throws {
        let parse = Mutex<Task<QuickAddParseResult?, any Error>?>(nil)
        let ends = Mutex<[RequestEnd]>([])
        let now: @Sendable () -> Date = { Self.now }
        let server = ServerQuickAddParser(calendar: Self.berlin, now: now) { _, _, _ in
            parse.withLock { $0 }?.cancel()
            try? await Task.sleep(for: .seconds(2))
            ends.withLock { $0.append(Task.isCancelled ? .cancelled : .answered) }
            try Task.checkCancellation()
            return nil
        }
        let parser = LocalFirstQuickAddParser(local: Self.local, server: server) { .automatic }
        // Started under the lock, so the request finds the task even if it gets there first.
        let task = parse.withLock { parse in
            let task = Task { try await parser.parse("Call tom p2") }
            parse = task
            return task
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(ends.withLock { $0 } == [.cancelled], "the server was asked, and the request is stopped")
    }
}
