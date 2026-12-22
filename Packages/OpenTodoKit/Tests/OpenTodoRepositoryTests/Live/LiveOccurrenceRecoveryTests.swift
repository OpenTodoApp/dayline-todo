import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoRepository

/// Issue #10: what becomes of an occurrence action whose request got no answer, and of an
/// undo after another device went on. A repeat never applies an action twice, never acts on
/// another date, and an action that was applied is recognised (docs/recurrence-1.1.md).
@Suite("LiveRepository: occurrence actions without an answer")
struct LiveOccurrenceRecoveryTests {
    private static let today = CalendarDay(year: 2026, month: 3, day: 11)
    private static let nextWeek = today.adding(days: 7)
    private static let inTwoWeeks = today.adding(days: 14)
    /// A clock after everything the fake server stamps in these tests: a later change made on
    /// another device.
    private static let later: Int64 = 1_773_223_200_000 + 60_000

    /// A harness with the pulled series "series", due on `due`, and the series as shown.
    private func pulled(
        _ kind: StoreKind, due: CalendarDay = today, rule: String = "every week",
        next: [CalendarDay] = [nextWeek, inTwoWeeks]
    ) async throws -> (Harness, TaskItem) {
        let h = try await Harness(kind)
        h.server.seedSeries(
            TaskItem(id: "series", title: "Check meter", due: .allDay(due), createdAt: Fixtures.referenceDate),
            rule: rule, next: next)
        await h.repository.refresh()
        return (h, try #require(try await h.task("series")))
    }

    private func action(_ kind: OccurrenceAction.Kind, on date: CalendarDay = today, in h: Harness) -> OccurrenceAction {
        OccurrenceAction(kind: kind, seriesID: "series", date: date, at: h.clock.now)
    }

    /// Every occurrence request the client tried to send, also one that did not arrive.
    private func requests(_ h: Harness) -> [String] {
        h.server.requests.filter { $0.hasPrefix("POST ") && $0.contains("/occurrences/") }
    }

    private func recordID(_ date: CalendarDay = today) -> TaskID { TaskID("occ-series-\(date)") }

    private func due(_ date: CalendarDay) -> JSONValue { .object(["date": .string(date.description)]) }

    /// The server applies the next occurrence request, its answer is lost, and the
    /// connection with it.
    private func loseNextAnswer(_ h: Harness) {
        h.server.update {
            $0.dropOccurrenceResponses = 1
            $0.offlineAfterLostOccurrence = true
        }
    }

    private func reconnect(_ h: Harness) {
        h.server.update { $0.network = .up }
    }

    /// Another device takes back what the server did for today's occurrence, as the web
    /// app's Undo writes it.
    private func undoOnAnotherDevice(_ kind: OccurrenceAction.Kind, in h: Harness) {
        h.server.write("series", "due", due(Self.today), ts: Self.later)
        guard kind == .complete else { return }
        h.server.write(recordID(), "deleted_at", .number(Double(Self.later)), ts: Self.later)
        h.server.write(recordID(), "completed_at", .null, ts: Self.later)
        h.server.write(recordID(), "skipped", .bool(true), ts: Self.later)
    }

    // MARK: - The last occurrence

    @Test("The repeat of a completion that ended the series is recognised", arguments: StoreKind.allCases)
    func endOfSeries(kind: StoreKind) async throws {
        let (h, series) = try await pulled(kind, rule: "every week until 2026-03-11", next: [])
        h.server.update { $0.dropOccurrenceResponses = 1 }

        let id = try await h.repository.perform(.complete(series, at: h.clock.now))

        // The client's own repeat was refused with `not_recurring`: the series has ended.
        #expect(requests(h).count == 2)
        let ended = try #require(try await h.task("series"))
        #expect(ended.completedAt == h.clock.now)
        #expect(ended.due == .allDay(Self.today))
        try await h.repository.undo(id)
        #expect(try await h.task("series")?.isCompleted == false)
        await h.repository.flush()
        #expect(h.server.task("series")?["completed_at"] == .null)
    }

    @Test(
        "Retry finds the series ended by the first request and sends nothing, also for a piece of a split series",
        arguments: StoreKind.allCases, [false, true])
    func retryAtTheEnd(kind: StoreKind, isSplit: Bool) async throws {
        let (h, series) = try await pulled(kind, rule: "every week until 2026-03-11", next: [])
        if isSplit {
            // The piece that continues the series after its last date.
            h.server.seedSeries(
                TaskItem(
                    id: "piece", title: "Check meter", due: .allDay(Self.nextWeek), createdAt: Fixtures.referenceDate),
                next: [Self.inTwoWeeks])
            h.server.write(
                "piece", "split_from",
                .object(["series": .string("series"), "date": .string(Self.nextWeek.description)]), ts: 1)
            await h.repository.refresh()
        }
        loseNextAnswer(h)
        let command = Command.complete(series, at: h.clock.now)
        await #expect(throws: AppError.self) { try await h.repository.perform(command) }
        #expect(try await h.task("series")?.isCompleted == false)
        let sent = requests(h).count
        reconnect(h)
        await h.repository.refresh()
        #expect(try await h.task("series")?.isCompleted == true)

        try await h.repository.perform(command)

        #expect(requests(h).count == sent, "the first request was applied, so Retry has nothing to send")
        try await h.repository.undo(command.id)
        #expect(try await h.task("series")?.isCompleted == false)
        if isSplit { #expect(try await h.task("piece")?.due == .allDay(Self.nextWeek), "the later piece stays") }
    }

    // MARK: - Retry

    @Test(
        "Retry looks for the first request's result before it sends", arguments: StoreKind.allCases,
        OccurrenceAction.Kind.allCases)
    func retryLooksFirst(kind: StoreKind, action actionKind: OccurrenceAction.Kind) async throws {
        let (h, _) = try await pulled(kind)
        loseNextAnswer(h)
        let action = action(actionKind, in: h)
        await #expect(throws: AppError.self) { try await h.repository.actOnOccurrence(action) }
        let sent = requests(h).count
        // Nothing was pulled in between: Retry itself has to.
        #expect(try await h.task("series")?.due == .allDay(Self.today))
        reconnect(h)

        try await h.repository.actOnOccurrence(action)

        #expect(requests(h).count == sent)
        #expect(try await h.task("series")?.due == .allDay(Self.nextWeek))
        #expect(try await h.task(recordID())?.isCompleted == (actionKind == .complete ? true : nil))
        try await h.repository.undo(action.id)
        #expect(try await h.task("series")?.due == .allDay(Self.today))
    }

    @Test("Retry sends a request that never arrived, once", arguments: StoreKind.allCases)
    func requestNeverArrived(kind: StoreKind) async throws {
        let (h, _) = try await pulled(kind)
        h.server.update { $0.network = .offline }
        let action = action(.complete, in: h)
        await #expect(throws: AppError.offline) { try await h.repository.actOnOccurrence(action) }
        let sent = requests(h).count
        // Another field changed meanwhile: the occurrence is still the same.
        h.server.write("series", "title", .string("Check the meter"), ts: Self.later)
        reconnect(h)

        try await h.repository.actOnOccurrence(action)

        #expect(requests(h).count == sent + 1)
        #expect(h.server.task("series")?["due"] == due(Self.nextWeek))
        #expect(try await h.task(recordID())?.isCompleted == true)
    }

    @Test(
        "Retry does not apply an action again that another device took back; a new tap does",
        arguments: StoreKind.allCases, OccurrenceAction.Kind.allCases)
    func undoneElsewhere(kind: StoreKind, action actionKind: OccurrenceAction.Kind) async throws {
        let (h, _) = try await pulled(kind)
        loseNextAnswer(h)
        let action = action(actionKind, in: h)
        await #expect(throws: AppError.self) { try await h.repository.actOnOccurrence(action) }
        let sent = requests(h).count
        undoOnAnotherDevice(actionKind, in: h)
        reconnect(h)

        for _ in 1...2 {
            await #expect(throws: CommandError.occurrenceMoved("series")) {
                try await h.repository.actOnOccurrence(action)
            }
        }

        #expect(requests(h).count == sent, "the series stands on the date again, so the server would accept it")
        #expect(h.server.task("series")?["due"] == due(Self.today))
        #expect(try await h.task("series")?.due == .allDay(Self.today))
        h.clock.advance(by: 120)
        try await h.repository.actOnOccurrence(self.action(actionKind, in: h))
        #expect(requests(h).count == sent + 1)
        #expect(try await h.task("series")?.due == .allDay(Self.nextWeek))
    }

    @Test("Retry leaves an occurrence that another device completed meanwhile", arguments: StoreKind.allCases)
    func completedElsewhere(kind: StoreKind) async throws {
        let (h, series) = try await pulled(kind)
        h.server.update { $0.network = .offline }
        let command = Command.complete(series, at: h.clock.now)
        await #expect(throws: AppError.offline) { try await h.repository.perform(command) }
        let sent = requests(h).count
        let record = TaskID.occurrenceRecord(of: "series", on: Self.today)
        h.server.seed(
            TaskItem(
                id: record, title: "Check meter", due: .allDay(Self.today),
                completedAt: h.clock.now.addingTimeInterval(30), createdAt: Fixtures.referenceDate),
            ts: Self.later)
        h.server.write(record, "series_id", .string("series"), ts: Self.later)
        h.server.write(record, "occurrence_date", .string(Self.today.description), ts: Self.later)
        h.server.write("series", "due", due(Self.nextWeek), ts: Self.later)
        reconnect(h)

        await #expect(throws: CommandError.occurrenceMoved("series")) { try await h.repository.perform(command) }

        #expect(requests(h).count == sent)
        #expect(try await h.task("series")?.due == .allDay(Self.nextWeek), "next week's is still open")
        await #expect(throws: CommandError.unknownCommand(command.id)) { try await h.repository.undo(command.id) }
    }

    @Test("A refused repeat stays open until a pull shows what the first request did", arguments: StoreKind.allCases)
    func refusedThenOffline(kind: StoreKind) async throws {
        let (h, _) = try await pulled(kind)
        h.server.update {
            $0.dropOccurrenceResponses = 1
            $0.offlineAfterRefusedOccurrence = true
        }
        let action = action(.complete, in: h)
        await #expect(throws: AppError.offline) { try await h.repository.actOnOccurrence(action) }
        #expect(requests(h).count == 2, "the request and the client's own repeat, which was refused")
        #expect(try await h.task("series")?.due == .allDay(Self.today))
        reconnect(h)

        try await h.repository.actOnOccurrence(action)

        #expect(requests(h).count == 2)
        #expect(try await h.task("series")?.due == .allDay(Self.nextWeek))
        try await h.repository.undo(action.id)
        #expect(try await h.task(recordID())?.isDeleted == true)
    }

    @Test(
        "A new tap on the same occurrence finds the result of the one without an answer",
        arguments: StoreKind.allCases, OccurrenceAction.Kind.allCases)
    func newTap(kind: StoreKind, action actionKind: OccurrenceAction.Kind) async throws {
        let (h, _) = try await pulled(kind)
        loseNextAnswer(h)
        let first = action(actionKind, in: h)
        await #expect(throws: AppError.self) { try await h.repository.actOnOccurrence(first) }
        reconnect(h)
        h.clock.advance(by: 5)
        let second = action(actionKind, in: h)

        try await h.repository.actOnOccurrence(second)

        #expect(requests(h).allSatisfy { $0.contains("/occurrences/2026-03-11/") })
        #expect(h.server.task("series")?["due"] == due(Self.nextWeek))
        #expect(try await h.task(recordID())?.completedAt == (actionKind == .complete ? first.at : nil))
        try await h.repository.undo(second.id)
        #expect(try await h.task("series")?.due == .allDay(Self.today))
        if actionKind == .complete { #expect(try await h.task(recordID())?.isDeleted == true) }
    }

    @Test("A redo without an answer is looked up as well", arguments: StoreKind.allCases)
    func redo(kind: StoreKind) async throws {
        let (h, series) = try await pulled(kind)
        let id = try await h.repository.perform(.complete(series, at: h.clock.now))
        let undoID = try await h.repository.undo(id)
        await h.repository.flush()
        loseNextAnswer(h)
        await #expect(throws: AppError.self) { try await h.repository.undo(undoID) }
        let sent = requests(h).count
        reconnect(h)

        let redoID = try await h.repository.undo(undoID)

        #expect(requests(h).count == sent)
        #expect(try await h.task("series")?.due == .allDay(Self.nextWeek))
        #expect(try await h.task(recordID())?.isCompleted == true)
        try await h.repository.undo(redoID)
        #expect(try await h.task("series")?.due == .allDay(Self.today))
        #expect(try await h.task(recordID())?.isDeleted == true)
    }

    // MARK: - Rules that repeat after completion

    @Test(
        "An early skip that moves the series to an earlier date counts as done after a lost answer",
        arguments: StoreKind.allCases, [false, true])
    func earlySkip(kind: StoreKind, isRetriedByUser: Bool) async throws {
        // Due on the 15th, skipped on the server's 11th: two days from then is the 13th.
        let date = Self.today.adding(days: 4)
        let (h, _) = try await pulled(kind, due: date, rule: "every 2 days after completion", next: [])
        let action = action(.skip, on: date, in: h)
        if isRetriedByUser {
            loseNextAnswer(h)
            await #expect(throws: AppError.self) { try await h.repository.actOnOccurrence(action) }
            reconnect(h)
        } else {
            h.server.update { $0.dropOccurrenceResponses = 1 }
        }

        try await h.repository.actOnOccurrence(action)

        #expect(requests(h).count == 2)
        #expect(requests(h).allSatisfy { $0.hasSuffix("/occurrences/2026-03-15/skip") })
        #expect(try await h.task("series")?.due == .allDay(Self.today.adding(days: 2)))
        try await h.repository.undo(action.id)
        #expect(try await h.task("series")?.due == .allDay(date))
    }

    // MARK: - Undo after another device went on

    @Test("Undo of a skip goes back past an occurrence completed elsewhere since", arguments: StoreKind.allCases)
    func undoSkipAfterCompletionElsewhere(kind: StoreKind) async throws {
        let (h, _) = try await pulled(kind, next: [Self.nextWeek, Self.inTwoWeeks, Self.today.adding(days: 21)])
        let skip = action(.skip, in: h)
        try await h.repository.actOnOccurrence(skip)
        let record = TaskID.occurrenceRecord(of: "series", on: Self.nextWeek)
        h.server.seed(
            TaskItem(
                id: record, title: "Check meter", due: .allDay(Self.nextWeek), completedAt: h.clock.now,
                createdAt: Fixtures.referenceDate),
            ts: Self.later)
        h.server.write(record, "series_id", .string("series"), ts: Self.later)
        h.server.write(record, "occurrence_date", .string(Self.nextWeek.description), ts: Self.later)
        h.server.write("series", "due", due(Self.inTwoWeeks), ts: Self.later)
        await h.repository.refresh()
        h.clock.advance(by: 120)

        try await h.repository.undo(skip.id)

        #expect(try await h.task("series")?.due == .allDay(Self.today))
        #expect(try await h.task(record)?.isCompleted == true, "the other device's completion stays")
        await h.repository.flush()
        #expect(h.server.task("series")?["due"] == due(Self.today))
        // Completing it now steps over the date that is done.
        try await h.repository.actOnOccurrence(action(.complete, in: h))
        #expect(try await h.task("series")?.due == .allDay(Self.inTwoWeeks))
    }

    @Test("Undo of a completion taken back elsewhere writes nothing", arguments: StoreKind.allCases)
    func undoAfterUndoElsewhere(kind: StoreKind) async throws {
        let (h, _) = try await pulled(kind)
        let action = action(.complete, in: h)
        try await h.repository.actOnOccurrence(action)
        undoOnAnotherDevice(.complete, in: h)
        await h.repository.refresh()

        for _ in 1...2 {
            await #expect(throws: CommandError.alreadyUndone(action.id)) { try await h.repository.undo(action.id) }
        }

        #expect(try await h.outbox().isEmpty)
        #expect(try await h.task("series")?.due == .allDay(Self.today))
    }

    @Test("Undo of a skip does not reopen a series that ended elsewhere since", arguments: StoreKind.allCases)
    func undoSkipAfterEndElsewhere(kind: StoreKind) async throws {
        let (h, _) = try await pulled(kind, next: [Self.nextWeek])
        let skip = action(.skip, in: h)
        try await h.repository.actOnOccurrence(skip)
        h.server.write("series", "completed_at", .number(Double(Self.later)), ts: Self.later)
        await h.repository.refresh()

        await #expect(throws: CommandError.occurrenceMoved("series")) { try await h.repository.undo(skip.id) }

        #expect(try await h.outbox().isEmpty)
        #expect(try await h.task("series")?.isCompleted == true)
    }
}
