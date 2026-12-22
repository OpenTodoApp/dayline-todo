import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Synchronization
import Testing
@testable import OpenTodoRepository

/// Issue #223, item 5 (owner decision 2026-12-10: repair like the web app, with the server's
/// dates): a series that stands on a date with a record moves to the first free date the
/// server lists (`GET /api/v1/tasks/{id}/occurrences`), after a pull and before Complete or
/// Skip; not for a rule that repeats after completion, a viewer, or a series with unsent
/// changes (docs/server-contract.md, "Repeating tasks: complete, skip, reopen and reschedule
/// (D9)").
@Suite("LiveRepository: repairing a series that stands on a recorded date")
struct LiveSeriesRepairTests {
    private static let today = CalendarDay(year: 2026, month: 3, day: 11)
    private static let berlin = TimeZone(identifier: "Europe/Berlin")!

    /// A harness whose server holds the series "series", due today at 09:00 in Berlin with a
    /// deadline two days later, a start date a day earlier and a relative reminder, whose
    /// next dates are the two weeks after; pulled once when `pull` is set.
    private func seriesOnServer(
        _ kind: StoreKind, rule: String = "every week", project: ProjectID? = nil,
        next: [CalendarDay] = [today.adding(days: 7), today.adding(days: 14)], pull: Bool = true
    ) async throws -> Harness {
        let h = try await Harness(kind)
        h.server.seedSeries(
            TaskItem(
                id: "series", title: "Water the plants", due: .zoned(Self.today, hour: 9, timeZone: Self.berlin),
                deadline: Self.today.adding(days: 2), start: .date(Self.today.adding(days: -1)), projectID: project,
                createdAt: Fixtures.referenceDate),
            rule: rule, next: next)
        h.server.write("reminder", "rem", "task_id", .string("series"), ts: 1)
        h.server.write("reminder", "rem", "kind", .string("relative"), ts: 1)
        h.server.write("reminder", "rem", "offset_minutes", .number(-30), ts: 1)
        h.server.write("reminder", "rem", "fire_at", .number(1_773_215_400_000), ts: 1)
        if pull { await h.repository.refresh() }
        return h
    }

    /// A record of the series, done on another device, as that device wrote it.
    private func seedRecord(in h: Harness, ts: Int64 = 5, on day: CalendarDay = today) {
        let id = TaskID.occurrenceRecord(of: "series", on: day)
        h.server.seed(
            TaskItem(
                id: id, title: "Water the plants", due: .zoned(day, hour: 9, timeZone: Self.berlin),
                completedAt: Fixtures.referenceDate, createdAt: Fixtures.referenceDate),
            ts: ts)
        h.server.write(id, "series_id", .string("series"), ts: ts)
        h.server.write(id, "occurrence_date", .string(day.description), ts: ts)
    }

    @Test("The next yearly occurrence across February 29 fits in one request", arguments: StoreKind.allCases)
    func leapYear(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let day = CalendarDay(year: 2027, month: 3, day: 11)
        let next = CalendarDay(year: 2028, month: 3, day: 11)
        h.server.seedSeries(
            TaskItem(
                id: "series", title: "Annual check", due: .allDay(day),
                createdAt: Fixtures.referenceDate),
            rule: "every year", next: [next])
        seedRecord(in: h, on: day)
        await h.repository.refresh()
        #expect(reads(h) == [["from": "2027-03-12", "to": "2028-03-11"]])
        #expect(try await h.task("series")?.due == .allDay(next))
    }

    private func reads(_ h: Harness) -> [[String: String]] {
        h.server.state.withLock { $0.occurrenceReads }
    }

    /// The first `count` ranges a repair of the series due ``today`` reads, back to back.
    private func ranges(_ count: Int) -> [[String: String]] {
        (0..<count).map { index in
            let from = Self.today.adding(days: 366 * index + 1)
            return ["from": from.description, "to": from.adding(days: 365).description]
        }
    }

    private func fields(_ ops: [PendingOp]) -> Set<String> {
        Set(ops.map { "\($0.entity.id).\($0.field)" })
    }

    @Test(
        "After a pull, the series moves to the first free date the server lists, with its other dates and reminders",
        arguments: StoreKind.allCases)
    func repairAfterPull(kind: StoreKind) async throws {
        let h = try await seriesOnServer(kind)
        seedRecord(in: h)

        await h.repository.refresh()

        #expect(reads(h) == [["from": "2026-03-12", "to": "2027-03-12"]])
        let series = try #require(try await h.task("series"))
        #expect(series.due == .zoned(Self.today.adding(days: 7), hour: 9, timeZone: Self.berlin), "time and zone kept")
        #expect(series.deadline == Self.today.adding(days: 9))
        #expect(series.start == .date(Self.today.adding(days: 6)))
        let ops = try await h.outbox()
        #expect(
            fields(ops) == [
                "series.due", "series.deadline", "series.start", "rem.fire_at", "rem.delivered_at",
                "rem.dismissed_at",
            ])
        #expect(Set(ops.map(\.ts)).count == 1, "one batch")
        #expect(await h.repository.log.isEmpty, "no undo entry")

        await h.repository.flush()
        #expect(
            h.server.task("series")?["due"]
                == .object(["date": .string("2026-03-18"), "time": .string("09:00"), "tz": .string("Europe/Berlin")]))
        #expect(h.server.task("series")?["deadline"] == .string("2026-03-20"))
        #expect(h.server.task("series")?["start"] == .string("2026-03-17"))
        let anchor = try #require(
            Due.zoned(Self.today.adding(days: 7), hour: 9, timeZone: Self.berlin)
                .reminderAnchor(in: Fixtures.referenceCalendar))
        let fireAt = Double(Int64((anchor.timeIntervalSince1970 * 1000).rounded()) - 30 * 60_000)
        #expect(h.server.entity("reminder", "rem")?["fire_at"] == .number(fireAt))
        // Nothing more to repair: a later pull reads nothing.
        h.server.write("series", "title", .string("Water the plants!"), ts: 1_773_223_300_000)
        await h.repository.refresh()
        #expect(reads(h).count == 1)
    }

    @Test("A rule that repeats after completion is not repaired", arguments: StoreKind.allCases)
    func afterCompletion(kind: StoreKind) async throws {
        let h = try await seriesOnServer(kind, rule: "every 3 days after completion")
        seedRecord(in: h)

        await h.repository.refresh()

        #expect(reads(h).isEmpty)
        #expect(try await h.task("series")?.due == .zoned(Self.today, hour: 9, timeZone: Self.berlin))
        #expect(try await h.outbox().isEmpty)
    }

    @Test("A viewer's series is not repaired; an editor's is", arguments: StoreKind.allCases, ["viewer", "editor"])
    func viewer(kind: StoreKind, role: String) async throws {
        let h = try await seriesOnServer(kind, project: "shared", pull: false)
        h.server.update { $0.memberships = [.object(["projectId": .string("shared"), "role": .string(role)])] }
        await h.repository.refresh()
        seedRecord(in: h)

        await h.repository.refresh()

        let due = try await h.task("series")?.due?.date
        if role == "viewer" {
            #expect(reads(h).isEmpty)
            #expect(due == Self.today)
            #expect(try await h.outbox().isEmpty)
        } else {
            #expect(reads(h).count == 1)
            #expect(due == Self.today.adding(days: 7))
        }
    }

    /// The series pulled, then edited here (a note, not sent yet), then today's record
    /// pulled while the server holds the edit back (`rate_limited`), so the edit stays unsent.
    private func standingWithUnsentChange(_ kind: StoreKind) async throws -> Harness {
        let h = try await seriesOnServer(kind)
        let series = try #require(try await h.task("series"))
        var noted = series
        noted.notes = "Only the ferns"
        try await h.repository.perform(try #require(Command.update(series, to: noted)))
        seedRecord(in: h)
        h.server.update { $0.refuse = { op in op.entityId == "series" ? "rate_limited" : nil } }
        await h.repository.refresh()
        h.server.update { $0.refuse = { _ in nil } }
        return h
    }

    @Test("A series with unsent changes is not repaired after a pull", arguments: StoreKind.allCases)
    func unsentChanges(kind: StoreKind) async throws {
        let h = try await standingWithUnsentChange(kind)

        #expect(try await h.store.task(.occurrenceRecord(of: "series", on: Self.today)) != nil, "the record was pulled")
        #expect(reads(h).isEmpty)
        #expect(try await h.task("series")?.due?.date == Self.today)
        #expect(fields(try await h.outbox()) == ["series.description"])
    }

    @Test(
        "No free date within four ranges: nothing is written, and the next pull does not ask again",
        arguments: StoreKind.allCases, [[], [4 * 366 + 1]] as [[Int]])
    func noFreeDate(kind: StoreKind, daysAhead: [Int]) async throws {
        let h = try await seriesOnServer(kind, next: daysAhead.map { Self.today.adding(days: $0) })
        seedRecord(in: h)

        await h.repository.refresh()
        #expect(reads(h) == ranges(4))
        h.server.write("series", "title", .string("Water the plants!"), ts: 1_773_223_300_000)
        await h.repository.refresh()

        #expect(reads(h).count == 4)
        #expect(try await h.task("series")?.due?.date == Self.today)
        #expect(try await h.outbox().isEmpty)
    }

    @Test(
        "The dates of the piece that continues a split series are not taken, and end the search",
        arguments: StoreKind.allCases, [7, 400])
    func continuingPiece(kind: StoreKind, daysAhead: Int) async throws {
        let h = try await seriesOnServer(kind, rule: "every week until 2026-03-11", next: [])
        h.server.update { $0.continuingPieces["series"] = ("piece", [Self.today.adding(days: daysAhead)]) }
        seedRecord(in: h)

        await h.repository.refresh()

        #expect(reads(h) == ranges(daysAhead > 366 ? 2 : 1))
        #expect(try await h.task("series")?.due?.date == Self.today, "the series would repeat next to its later piece")
        #expect(try await h.outbox().isEmpty)
    }

    @Test(
        "Complete and Skip repair the series first and name the date it moved to",
        arguments: StoreKind.allCases, [OccurrenceAction.Kind.complete, .skip])
    func repairBeforeAction(kind: StoreKind, action actionKind: OccurrenceAction.Kind) async throws {
        let h = try await standingWithUnsentChange(kind)
        let series = try #require(try await h.task("series"))
        #expect(series.due?.date == Self.today)
        let complete = Command.complete(series, at: h.clock.now)
        let skip = try #require(OccurrenceAction.skip(series, at: h.clock.now))

        switch actionKind {
        case .complete: try await h.repository.perform(complete)
        case .skip: try await h.repository.actOnOccurrence(skip)
        }

        let actions = h.server.requests.filter { $0.contains("/occurrences/") }
        #expect(actions == ["POST /api/v1/tasks/series/occurrences/2026-03-18/" + actionKind.rawValue])
        #expect(reads(h).count == 1)
        #expect(h.server.task("series")?["description"] == .string("Only the ferns"), "the edit was sent first")
        let moved = try #require(try await h.task("series"))
        #expect(moved.due?.date == Self.today.adding(days: 14))
        #expect(try await h.outbox().isEmpty)
        if actionKind == .complete {
            // Undo goes back to the repaired date, not to the recorded one.
            try await h.repository.undo(complete.id)
            #expect(try await h.task("series")?.due?.date == Self.today.adding(days: 7))
            #expect(try await h.task("occ-series-2026-03-18")?.isDeleted == true)
        }
    }

    // MARK: - A free date past the first range (issue #10)

    private static let inTwoYears = CalendarDay(year: 2028, month: 3, day: 11)
    private static let inFourYears = CalendarDay(year: 2030, month: 3, day: 11)

    private func everyTwoYears(_ kind: StoreKind) async throws -> Harness {
        try await seriesOnServer(kind, rule: "every 2 years", next: [Self.inTwoYears, Self.inFourYears])
    }

    @Test("A series every two years moves to its next date, which a second range lists", arguments: StoreKind.allCases)
    func secondRange(kind: StoreKind) async throws {
        let h = try await everyTwoYears(kind)
        seedRecord(in: h)

        await h.repository.refresh()

        #expect(
            reads(h) == [
                ["from": "2026-03-12", "to": "2027-03-12"], ["from": "2027-03-13", "to": "2028-03-12"],
            ])
        let series = try #require(try await h.task("series"))
        #expect(series.due == .zoned(Self.inTwoYears, hour: 9, timeZone: Self.berlin), "time and zone kept")
        #expect(series.deadline == Self.inTwoYears.adding(days: 2))
        #expect(series.start == .date(Self.inTwoYears.adding(days: -1)))
        let ops = try await h.outbox()
        #expect(Set(ops.map(\.ts)).count == 1, "one batch")

        await h.repository.flush()
        #expect(
            h.server.task("series")?["due"]
                == .object(["date": .string("2028-03-11"), "time": .string("09:00"), "tz": .string("Europe/Berlin")]))
        h.server.write("series", "title", .string("Water the plants!"), ts: 1_773_223_300_000)
        await h.repository.refresh()
        #expect(reads(h).count == 2)
    }

    @Test("The last range still finds the date after a second recorded one", arguments: StoreKind.allCases)
    func recordedNextDate(kind: StoreKind) async throws {
        let h = try await everyTwoYears(kind)
        seedRecord(in: h)
        seedRecord(in: h, on: Self.inTwoYears)

        await h.repository.refresh()

        #expect(reads(h) == ranges(4))
        #expect(try await h.task("series")?.due?.date == Self.inFourYears)
    }

    @Test(
        "A failed second read writes nothing and is not taken for the end of the series", arguments: StoreKind.allCases)
    func laterReadFails(kind: StoreKind) async throws {
        let h = try await everyTwoYears(kind)
        seedRecord(in: h)
        let network = InterceptedReads(server: h.server)
        let repository = h.repository(transport: network)
        network.beforeEachRead { number in if number == 2 { throw URLError(.notConnectedToInternet) } }

        await repository.refresh()

        let series = try #require(try await h.task("series"))
        #expect(series.due?.date == Self.today)
        #expect(await repository.seriesRepairs.unrepairable.isEmpty)
        let command = Command.complete(series, at: h.clock.now)
        network.beforeEachRead { number in if number == 2 { throw URLError(.notConnectedToInternet) } }
        await #expect(throws: AppError.offline) { try await repository.perform(command) }
        #expect(reads(h) == ranges(1) + ranges(1))
        #expect(!h.server.requests.contains { $0.contains("/occurrences/") }, "the recorded date is not completed")
        #expect(try await h.outbox().isEmpty)

        network.beforeEachRead { _ in }
        try await repository.perform(command)

        #expect(
            h.server.requests.filter { $0.contains("/occurrences/") }
                == ["POST /api/v1/tasks/series/occurrences/2028-03-11/complete"])
        #expect(try await h.task("series")?.due?.date == Self.inFourYears)
    }

    @Test("An edit during a read ends the search and stays", arguments: StoreKind.allCases, [1, 2])
    func editedDuringRead(kind: StoreKind, read: Int) async throws {
        let h = try await everyTwoYears(kind)
        let series = try #require(try await h.task("series"))
        var noted = series
        noted.notes = "Only the ferns"
        let edit = try #require(Command.update(series, to: noted))
        seedRecord(in: h)
        let network = InterceptedReads(server: h.server)
        network.beforeEachRead { [editor = h.repository] number in
            if number == read { try await editor.perform(edit) }
        }

        await h.repository(transport: network).refresh()

        #expect(reads(h) == ranges(read), "no range is read after the edit")
        #expect(try await h.task("series")?.due?.date == Self.today)
        #expect(fields(try await h.outbox()) == ["series.description"])
    }

    @Test("A series that another device moved between two reads keeps that date", arguments: StoreKind.allCases)
    func movedOnServer(kind: StoreKind) async throws {
        let h = try await everyTwoYears(kind)
        seedRecord(in: h)
        let network = InterceptedReads(server: h.server)
        let repository = h.repository(transport: network)
        network.beforeEachRead { [server = h.server] number in
            guard number == 2 else { return }
            server.write("series", "due", .object(["date": .string("2027-06-01")]), ts: 1_773_223_300_000)
        }

        await repository.refresh()

        #expect(reads(h) == ranges(2))
        #expect(try await h.task("series")?.due?.date == Self.today)
        #expect(try await h.outbox().isEmpty)
        await repository.refresh()
        #expect(try await h.task("series")?.due == .allDay(CalendarDay(year: 2027, month: 6, day: 1)))
        #expect(reads(h).count == 2)
        #expect(try await h.outbox().isEmpty)
    }

    @Test("A repair cancelled during a read reads no further range and writes nothing", arguments: [1, 2])
    func cancelledDuringRead(read: Int) async throws {
        let h = try await everyTwoYears(.inMemory)
        seedRecord(in: h)
        let network = InterceptedReads(server: h.server)
        let repository = h.repository(transport: network)
        network.beforeEachRead { _ in throw URLError(.notConnectedToInternet) }
        await repository.refresh()
        let hold = Hold()
        await hold.arm()
        // The answer still arrives: the repair itself has to notice the cancellation.
        network.beforeEachRead { number in if number == read { try? await hold.pass() } }

        let repair = Task { try await repository.repairSeries("series", beforeAction: true) }
        try await hold.reached()
        repair.cancel()
        await hold.release()

        await #expect(throws: CancellationError.self) { try await repair.value }
        #expect(reads(h) == ranges(read))
        #expect(try await h.task("series")?.due?.date == Self.today)
        #expect(try await h.outbox().isEmpty)
        #expect(await repository.seriesRepairs.unrepairable.isEmpty)
    }
}

/// The fake server, with a step before each read of a series' dates.
private final class InterceptedReads: HTTPTransport {
    private struct State {
        var reads = 0
        var step: @Sendable (Int) async throws -> Void = { _ in }
    }

    private let server: FakeServer
    private let state = Mutex(State())

    init(server: FakeServer) {
        self.server = server
    }

    /// Runs `step` before each following read, with the read's number from 1.
    func beforeEachRead(_ step: @escaping @Sendable (Int) async throws -> Void) {
        state.withLock { $0 = State(step: step) }
    }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        if request.method == .get, request.url.path.hasSuffix("/occurrences") {
            let (number, step) = state.withLock { state in
                state.reads += 1
                return (state.reads, state.step)
            }
            try await step(number)
        }
        return try await server.send(request)
    }
}
