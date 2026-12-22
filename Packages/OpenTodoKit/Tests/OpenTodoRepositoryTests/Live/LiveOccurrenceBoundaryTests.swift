import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoRepository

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

    /// An occurrence on a day the clocks change in Berlin, and when its reminder of 30
    /// minutes before fires.
    struct ClockChange: Sendable, CustomTestStringConvertible {
        var testDescription: String
        var day: CalendarDay
        /// 02:30 in Berlin, the hour that is left out or comes twice; otherwise all day.
        var isTimed: Bool
        var fireAt: Double
    }

    private static let clockChanges = [
        // 02:30 does not exist: the first instant after the gap, 01:00 UTC.
        ClockChange(
            testDescription: "spring forward, 02:30", day: transitions[0], isTimed: true, fireAt: 1_774_744_200_000),
        // 02:30 comes twice: the first one, in summer time, 00:30 UTC.
        ClockChange(testDescription: "fall back, 02:30", day: transitions[1], isTimed: true, fireAt: 1_792_886_400_000),
        // All day counts as 09:00: 07:00 UTC in summer time, 08:00 UTC in winter time.
        ClockChange(
            testDescription: "spring forward, all day", day: transitions[0], isTimed: false, fireAt: 1_774_765_800_000),
        ClockChange(
            testDescription: "fall back, all day", day: transitions[1], isTimed: false, fireAt: 1_792_913_400_000),
    ]

    @Test(
        "A repair onto a day the clocks change, and an undo back to it, keep the time and set the reminder",
        arguments: StoreKind.allCases, clockChanges)
    func repairAndUndo(kind: StoreKind, change: ClockChange) async throws {
        let berlin = try #require(TimeZone(identifier: "Europe/Berlin"))
        func due(_ day: CalendarDay) -> Due {
            change.isTimed ? .zoned(day, hour: 2, minute: 30, timeZone: berlin) : .allDay(day)
        }
        let previous = change.day.adding(days: -7)
        let next = change.day.adding(days: 7)
        // The device is in Berlin (``Fixtures/referenceCalendar``).
        let h = try await Harness(kind)
        h.server.seedSeries(
            TaskItem(id: "weekly", title: "Check meter", due: due(previous), createdAt: Fixtures.referenceDate),
            next: [change.day, next])
        h.server.write("reminder", "rem", "task_id", .string("weekly"), ts: 1)
        h.server.write("reminder", "rem", "kind", .string("relative"), ts: 1)
        h.server.write("reminder", "rem", "offset_minutes", .number(-30), ts: 1)
        h.server.write("reminder", "rem", "fire_at", .number(1_773_215_400_000), ts: 1)
        await h.repository.refresh()
        // Another device completed the previous occurrence and did not move the series.
        let record = TaskID.occurrenceRecord(of: "weekly", on: previous)
        h.server.seed(
            TaskItem(
                id: record, title: "Check meter", due: due(previous), completedAt: Fixtures.referenceDate,
                createdAt: Fixtures.referenceDate),
            ts: 5)
        h.server.write(record, "series_id", .string("weekly"), ts: 5)
        h.server.write(record, "occurrence_date", .string(previous.description), ts: 5)

        await h.repository.refresh()

        let repaired = try #require(try await h.task("weekly"))
        #expect(repaired.due == due(change.day))
        await h.repository.flush()
        #expect(h.server.entity("reminder", "rem")?["fire_at"] == .number(change.fireAt))

        let id = try await h.repository.perform(.complete(repaired, at: h.clock.now))
        #expect(try await h.task("weekly")?.due == due(next))
        // The server moves the reminder with the series.
        h.server.write(
            "reminder", "rem", "fire_at", .number(change.fireAt + 7 * 86_400_000), ts: 1_773_223_200_000 + 60_000,
            device: "server:boot")
        await h.repository.refresh()
        h.clock.advance(by: 120)
        try await h.repository.undo(id)

        #expect(try await h.task("weekly")?.due == due(change.day))
        await h.repository.flush()
        #expect(h.server.entity("reminder", "rem")?["fire_at"] == .number(change.fireAt))
    }

    /// How the earlier piece of a split series takes the date its later piece stands on.
    enum EarlierPiece: String, CaseIterable, CustomTestStringConvertible, Sendable {
        /// Completed on its last date, which writes no record.
        case ended
        /// Still open, with a record of that later date alone.
        case recorded

        var testDescription: String { rawValue }
    }

    /// A clock change at 02:30 and what the earlier piece did a week before it.
    struct SplitChange: Sendable, CustomTestStringConvertible {
        var change: ClockChange
        var earlier: EarlierPiece

        var testDescription: String { "\(change.testDescription), earlier piece \(earlier.rawValue)" }
    }

    private static let splitChanges = clockChanges.filter(\.isTimed).flatMap { change in
        EarlierPiece.allCases.map { SplitChange(change: change, earlier: $0) }
    }

    @Test(
        "A piece of a split series moves off its earlier piece's date onto a clock change; Retry and Undo keep to it",
        arguments: StoreKind.allCases, splitChanges)
    func splitSeries(kind: StoreKind, split: SplitChange) async throws {
        let berlin = try #require(TimeZone(identifier: "Europe/Berlin"))
        func due(_ day: CalendarDay) -> Due { .zoned(day, hour: 2, minute: 30, timeZone: berlin) }
        let day = split.change.day
        let previous = day.adding(days: -7)
        let next = day.adding(days: 7)
        let rootDue = split.earlier == .ended ? previous : previous.adding(days: -7)
        let h = try await Harness(kind)
        h.server.seedSeries(
            TaskItem(id: "root", title: "Check meter", due: due(rootDue), createdAt: Fixtures.referenceDate),
            rule: "every week until \(previous)", next: split.earlier == .ended ? [] : [previous])
        // Split on the day the clocks change, then moved a week earlier on another device.
        h.server.seedSeries(
            TaskItem(id: "piece", title: "Check meter", due: due(previous), createdAt: Fixtures.referenceDate),
            next: [day, next])
        h.server.write(
            "piece", "split_from", .object(["series": .string("root"), "date": .string(day.description)]), ts: 1)
        h.server.write("reminder", "rem", "task_id", .string("piece"), ts: 1)
        h.server.write("reminder", "rem", "kind", .string("relative"), ts: 1)
        h.server.write("reminder", "rem", "offset_minutes", .number(-30), ts: 1)
        h.server.write("reminder", "rem", "fire_at", .number(1_773_215_400_000), ts: 1)
        await h.repository.refresh()
        #expect(try await h.task("piece")?.due == due(previous), "nothing has taken the date yet")

        // A third device completes the earlier piece's occurrence of that date.
        switch split.earlier {
        case .ended:
            h.server.write("root", "completed_at", .number(1_773_223_200_000), ts: 5)
        case .recorded:
            let record = TaskID.occurrenceRecord(of: "root", on: previous)
            h.server.seed(
                TaskItem(
                    id: record, title: "Check meter", due: due(previous), completedAt: Fixtures.referenceDate,
                    createdAt: Fixtures.referenceDate),
                ts: 5)
            h.server.write(record, "series_id", .string("root"), ts: 5)
            h.server.write(record, "occurrence_date", .string(previous.description), ts: 5)
        }
        await h.repository.refresh()

        let repaired = try #require(try await h.task("piece"))
        #expect(repaired.due == due(day))
        await h.repository.flush()
        #expect(h.server.entity("reminder", "rem")?["fire_at"] == .number(split.change.fireAt))

        // The server completes the occurrence, its answer is lost, and the connection with it.
        h.server.update {
            $0.dropOccurrenceResponses = 1
            $0.offlineAfterLostOccurrence = true
        }
        let command = Command.complete(repaired, at: h.clock.now)
        await #expect(throws: AppError.self) { try await h.repository.perform(command) }
        let sent = h.server.requests.filter { $0.hasPrefix("POST ") && $0.contains("/occurrences/") }
        #expect(!sent.isEmpty)
        #expect(sent.allSatisfy { $0.hasSuffix("/piece/occurrences/\(day)/complete") })
        h.server.update { $0.network = .up }

        let id = try await h.repository.perform(command)

        #expect(
            h.server.requests.filter { $0.hasPrefix("POST ") && $0.contains("/occurrences/") } == sent,
            "the first request was applied, so Retry has nothing to send")
        #expect(try await h.task("piece")?.due == due(next))
        let record = TaskID("occ-piece-\(day)")
        #expect(try await h.task(record)?.isCompleted == true)

        try await h.repository.undo(id)
        await h.repository.flush()

        #expect(try await h.task("piece")?.due == due(day), "not back on the earlier piece's date")
        #expect(try await h.task(record)?.isDeleted == true)
        #expect(
            h.server.task("piece")?["due"]
                == .object([
                    "date": .string(day.description), "time": .string("02:30"), "tz": .string("Europe/Berlin"),
                ]))
        let root = try #require(try await h.task("root"))
        #expect(root.due == due(rootDue), "the earlier piece stays")
        #expect(root.isCompleted == (split.earlier == .ended))
        #expect(h.server.state.withLock { $0.occurrenceReads.count } == 1, "only the piece needed a date, once")
    }

    /// A device whose date is not the server's (11 March, UTC) at `now`.
    struct DeviceDay: Sendable, CustomTestStringConvertible {
        var zone: String
        var now: Date
        var day: CalendarDay

        var testDescription: String { zone }
    }

    private static let deviceDays = [
        // 12:00 UTC: 01:00 on the next day.
        DeviceDay(
            zone: "Pacific/Auckland", now: Date(timeIntervalSince1970: 1_773_230_400),
            day: CalendarDay(year: 2026, month: 3, day: 12)),
        // 05:00 UTC: 22:00 on the day before.
        DeviceDay(
            zone: "America/Los_Angeles", now: Date(timeIntervalSince1970: 1_773_205_200),
            day: CalendarDay(year: 2026, month: 3, day: 10)),
    ]

    @Test(
        "A rule that repeats after completion counts from the server's date; the occurrence keeps the device's",
        arguments: StoreKind.allCases, deviceDays)
    func repeatsAfterCompletion(kind: StoreKind, device: DeviceDay) async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: device.zone))
        #expect(CalendarDay(device.now, in: calendar) == device.day)
        let h = try await Harness(kind)
        h.clock.advance(by: device.now.timeIntervalSince(h.clock.now))
        h.server.seedSeries(
            TaskItem(id: "filter", title: "Clean filter", due: .allDay(device.day), createdAt: Fixtures.referenceDate),
            rule: "every 3 days after completion", next: [])
        let repository = LiveRepository(
            store: h.store, client: h.client, clock: h.clock.clock, calendar: calendar,
            options: .init(autoSync: false), dayChanges: .never)
        await repository.refresh()
        let shown = try #require(try await h.task("filter"))
        let next = CalendarDay(year: 2026, month: 3, day: 14)

        let id = try await repository.perform(.complete(shown, at: h.clock.now))

        #expect(try await h.task("filter")?.due == .allDay(next), "three days after the server's 11 March")
        let record = TaskID("occ-filter-\(device.day)")
        #expect(try await h.task(record)?.serverFacts.occurrenceDate == device.day)
        #expect(try await h.task(record)?.completedAt == device.now)
        let undoID = try await repository.undo(id)
        #expect(try await h.task("filter")?.due == .allDay(device.day))
        await repository.flush()
        #expect(h.server.task("filter")?["due"] == .object(["date": .string(device.day.description)]))
        // Redo names the same occurrence, and the server plans the same date.
        try await repository.undo(undoID)
        #expect(try await h.task("filter")?.due == .allDay(next))
        let sent = h.server.requests.filter { $0.contains("/occurrences/") }
        #expect(sent.count == 2)
        #expect(sent.allSatisfy { $0.hasSuffix("/filter/occurrences/\(device.day)/complete") })
    }
}
