import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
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
        "No free date listed: nothing is written, and the next pull does not ask again", arguments: StoreKind.allCases)
    func noFreeDate(kind: StoreKind) async throws {
        let h = try await seriesOnServer(kind, next: [])
        seedRecord(in: h)

        await h.repository.refresh()
        h.server.write("series", "title", .string("Water the plants!"), ts: 1_773_223_300_000)
        await h.repository.refresh()

        #expect(reads(h).count == 1)
        #expect(try await h.task("series")?.due?.date == Self.today)
        #expect(try await h.outbox().isEmpty)
    }

    @Test("The dates of the piece that continues a split series are not taken", arguments: StoreKind.allCases)
    func continuingPiece(kind: StoreKind) async throws {
        let h = try await seriesOnServer(kind, rule: "every week until 2026-03-11", next: [])
        h.server.update { $0.continuingPieces["series"] = ("piece", [Self.today.adding(days: 7)]) }
        seedRecord(in: h)

        await h.repository.refresh()

        #expect(reads(h).count == 1)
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
}
