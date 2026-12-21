import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

@Suite("Occurrence identity at calendar boundaries")
struct LiveOccurrenceBoundaryTests {
    private static let transitions = [
        CalendarDay(year: 2026, month: 3, day: 29),
        CalendarDay(year: 2026, month: 10, day: 25),
    ]

    @Test("A retry after midnight keeps its original date and zone", arguments: StoreKind.allCases, transitions)
    func interruptedCompletion(kind: StoreKind, day: CalendarDay) async throws {
        let berlin = try #require(TimeZone(identifier: "Europe/Berlin"))
        let next = day.adding(days: 7)
        let due = Due.zoned(day, hour: 0, minute: 30, timeZone: berlin)
        let at = try #require(due.zonedInstant)
        // The occurrence still falls on the previous date on a West Coast device.
        var west = Calendar(identifier: .gregorian)
        west.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        #expect(west.component(.day, from: at) == day.day - 1)
        let h = try await Harness(kind)
        h.clock.advance(by: at.timeIntervalSince(h.clock.now))
        let series = TaskItem(id: "weekly", title: "Check meter", due: due, createdAt: Fixtures.referenceDate)
        h.server.seedSeries(series, next: [next, next.adding(days: 7)])
        let repository = LiveRepository(
            store: h.store, client: h.client, clock: h.clock.clock, calendar: west,
            options: .init(autoSync: false), dayChanges: .never)
        await repository.refresh()
        let shown = try #require(try await h.task(series.id))
        let command = Command.complete(shown, at: at)
        h.server.update { $0.network = .offline }
        await #expect(throws: AppError.offline) { try await repository.perform(command) }
        #expect(try await h.task(series.id)?.due == due)
        #expect(try await h.outbox().isEmpty)

        h.clock.advance(by: 26 * 3600)
        h.server.update {
            $0.network = .up
            $0.dropOccurrenceResponses = 1
        }
        let id = try await repository.perform(command)
        #expect(id == command.id)
        let requests = h.server.requests.filter { $0.hasSuffix("/complete") }
        #expect(requests.count >= 2)
        #expect(requests.allSatisfy { $0.hasSuffix("/weekly/occurrences/\(day)/complete") })
        #expect(try await h.task(series.id)?.due == .zoned(next, hour: 0, minute: 30, timeZone: berlin))
        let recordID = TaskID("occ-weekly-\(day)")
        #expect(try await h.task(recordID)?.isCompleted == true)
        try await repository.undo(id)
        #expect(try await h.task(series.id)?.due == due)
        #expect(try await h.task(recordID)?.isDeleted == true)
    }
}
