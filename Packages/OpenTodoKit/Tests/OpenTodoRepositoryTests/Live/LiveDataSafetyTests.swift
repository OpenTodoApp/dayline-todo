import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// Issue #77: no client write produces an op that the documented server rules treat
/// differently from the official clients. Each rule is checked against the fake server
/// (upstream docs/sync.md v1.15.0), including that a refused write produces no op at all.
@Suite("LiveRepository: data safety before live writes")
struct LiveDataSafetyTests {
    private static let day = CalendarDay(year: 2026, month: 3, day: 11)

    /// A harness whose store holds what the server holds after one pull.
    private func pulled(
        _ kind: StoreKind, _ tasks: [TaskItem], extra: (FakeServer) -> Void = { _ in }
    ) async throws -> Harness {
        let h = try await Harness(kind)
        for task in tasks { h.server.seed(task) }
        extra(h.server)
        await h.repository.refresh()
        #expect(try await h.repository.statusSnapshot().lastError == nil)
        return h
    }

    private func task(_ id: TaskID, _ title: String = "Task", due: Due? = nil) -> TaskItem {
        TaskItem(id: id, title: title, due: due, createdAt: Fixtures.referenceDate)
    }

    /// `perform` throws `unsupported(id, reason)`, and nothing reaches the outbox or the
    /// server.
    private func expectRefused(
        _ command: Command, _ reason: UnsupportedWrite, in h: Harness,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let sentBefore = h.server.sentOps.count
        await #expect(throws: CommandError.unsupported(command.taskID, reason), sourceLocation: sourceLocation) {
            try await h.repository.perform(command)
        }
        #expect(try await h.outbox().isEmpty, "no op is produced", sourceLocation: sourceLocation)
        await h.repository.flush()
        #expect(h.server.sentOps.count == sentBefore, "nothing is sent", sourceLocation: sourceLocation)
    }

    /// The fields of the ops `command` enqueued, by entity.
    private func fields(of command: Command, in h: Harness) async throws -> [String: [String]] {
        let ops = try await h.store.pendingOps(.command(command.id), limit: nil)
        return Dictionary(grouping: ops, by: { $0.entity.description }).mapValues { $0.map(\.field) }
    }

    // MARK: - Recurring tasks

    @Test(
        "A series is never completed by a field write; one that ended reopens like a task", arguments: StoreKind.allCases)
    func recurringCompletion(kind: StoreKind) async throws {
        var ended = task("ended", "Ended series", due: .allDay(Self.day))
        ended.completedAt = Fixtures.referenceDate
        let h = try await pulled(kind, [task("series", "Water plants"), ended]) { server in
            server.write("series", "recurrence", .string("every day"), ts: 2)
            server.write("ended", "recurrence", .string("every day for 3 times"), ts: 2)
        }
        let series = try #require(try await h.task("series"))
        #expect(series.isRecurring)
        // Issue #221: an open series is completed through the server, which needs its
        // occurrence, the due date; this one has none.
        #expect(!series.canChangeCompletion)
        #expect(series.canChangeDue)
        try await expectRefused(.complete(series, at: h.clock.now), .recurringCompletion, in: h)
        #expect(throws: CommandError.unsupported("series", .recurringCompletion)) {
            try Command.complete(series, at: h.clock.now).apply(to: series, at: h.clock.now)
        }
        #expect(h.server.task("series")?["completed_at"] == .null)
        #expect(try await h.task("series")?.isCompleted == false)

        // "Reopening a series that ended keeps its rule, so its next completion continues
        // the schedule" (docs/recurrence.md): a plain reopen.
        let stopped = try #require(try await h.task("ended"))
        #expect(stopped.canChangeCompletion)
        let reopen = try #require(Command.uncomplete(stopped))
        try await h.repository.perform(reopen)
        #expect(try await fields(of: reopen, in: h) == ["task:ended": ["completed_at", "completed_by"]])
        #expect(try await h.task("ended")?.serverFacts.recurrence == "every day for 3 times")
    }

    @Test("A rule cleared on the server makes the task plain again", arguments: StoreKind.allCases)
    func recurrenceCleared(kind: StoreKind) async throws {
        let h = try await pulled(kind, [task("series", due: .allDay(Self.day))]) { server in
            server.write("series", "recurrence", .string("every day"), ts: 2)
        }
        #expect(try await h.task("series")?.serverFacts.recurrence == "every day")
        h.server.write("series", "recurrence", .null, ts: 3)
        await h.repository.refresh()
        let plain = try #require(try await h.task("series"))
        #expect(!plain.isRecurring)
        let complete = Command.complete(plain, at: h.clock.now)
        try await h.repository.perform(complete)
        #expect(try await fields(of: complete, in: h) == ["task:series": ["completed_at", "completed_by"]])
    }

    @Test("A series with open occurrence records keeps its title, priority, labels and place", arguments: StoreKind.allCases)
    func seriesWithOpenRecords(kind: StoreKind) async throws {
        let h = try await pulled(
            kind, [task("series", "Study", due: .allDay(Self.day)), task("record", "Study", due: .allDay(Self.day))]
        ) { server in
            server.write("series", "recurrence", .string("every monday"), ts: 2)
            server.write("record", "series_id", .string("series"), ts: 2)
            server.write("record", "occurrence_date", .string("2026-03-09"), ts: 2)
        }
        let series = try #require(try await h.task("series"))
        var renamed = series
        renamed.title = "Study maths"
        try await expectRefused(
            try #require(Command.update(series, to: renamed)), .recurringSeriesWithOpenOccurrences, in: h)
        var urgent = series
        urgent.priority = 1
        try await expectRefused(
            try #require(Command.update(series, to: urgent)), .recurringSeriesWithOpenOccurrences, in: h)
        try await expectRefused(
            try #require(Command.move(series, toProject: "school")), .recurringSeriesWithOpenOccurrences, in: h)

        // "Notes, dates and done or skipped records never change this way": a note edit is
        // a plain write on the series.
        var noted = series
        noted.notes = "Chapter 3"
        let note = try #require(Command.update(series, to: noted))
        try await h.repository.perform(note)
        #expect(try await fields(of: note, in: h) == ["task:series": ["description"]])

        // Once the record is done, the change concerns the series alone.
        h.server.write("record", "completed_at", .number(1_773_223_200_000), ts: 3)
        await h.repository.flush()
        await h.repository.refresh()
        let current = try #require(try await h.task("series"))
        var renamedNow = current
        renamedNow.title = "Study maths"
        let rename = try #require(Command.update(current, to: renamedNow))
        try await h.repository.perform(rename)
        #expect(try await fields(of: rename, in: h) == ["task:series": ["title"]])
    }

    @Test("Occurrence records: done and reopened are plain writes, skipped ones too; the rest is refused", arguments: StoreKind.allCases)
    func occurrenceRecords(kind: StoreKind) async throws {
        var skipped = task("skipped", "Run")
        skipped.completedAt = Fixtures.referenceDate
        let h = try await pulled(
            kind,
            [
                task("series", "Run", due: .allDay(Self.day)),
                task("record", "Run", due: .allDay(Self.day.adding(days: 1))),
                task("legacy", "Run", due: .allDay(Self.day)), skipped,
            ]
        ) { server in
            server.write("series", "recurrence", .string("every day"), ts: 2)
            for record in ["record", "legacy", "skipped"] {
                server.write(TaskID(record), "series_id", .string("series"), ts: 2)
            }
            server.write("record", "occurrence_date", .string("2026-03-10"), ts: 2)
            server.write("skipped", "occurrence_date", .string("2026-03-09"), ts: 2)
            server.write("skipped", "skipped", .bool(true), ts: 2)
        }
        let record = try #require(try await h.task("record"))
        #expect(record.isOccurrence)
        #expect(record.serverFacts.occurrenceDate == CalendarDay(year: 2026, month: 3, day: 10))
        #expect(!record.canDelete)

        // "The record is open (moved or edited), done (`completed_at`) or skipped".
        let complete = Command.complete(record, at: h.clock.now)
        try await h.repository.perform(complete)
        #expect(try await fields(of: complete, in: h) == ["task:record": ["completed_at", "completed_by"]])
        // "Reopen an occurrence record and it becomes an open occurrence of its date
        // again; the series is not moved back."
        let done = try #require(try await h.task("record"))
        let reopen = try #require(Command.uncomplete(done))
        try await h.repository.perform(reopen)
        #expect(try await fields(of: reopen, in: h) == ["task:record": ["completed_at", "completed_by"]])
        await h.repository.flush()
        #expect(h.server.sentOps.allSatisfy { $0.entityId == "record" })

        let open = try #require(try await h.task("record"))
        try await expectRefused(.delete(open), .occurrenceDelete, in: h)
        var movedRecord = open
        movedRecord.due = .allDay(Self.day.adding(days: 2))
        let move = try #require(Command.update(open, to: movedRecord))
        try await h.repository.perform(move)
        #expect(try await fields(of: move, in: h) == ["task:record": ["due"]])
        await h.repository.flush()

        let legacy = try #require(try await h.task("legacy"))
        var movedLegacy = legacy
        movedLegacy.due = .allDay(Self.day.adding(days: 2))
        try await expectRefused(
            try #require(Command.update(legacy, to: movedLegacy)), .occurrenceWithoutDateDueChange, in: h)

        let skippedRecord = try #require(try await h.task("skipped"))
        #expect(skippedRecord.serverFacts.isSkipped)
        // Issue #221: "A record without `completed_at` is open, whatever `skipped` holds"
        // (web/src/lib/recurring.ts, `recordState`), so reopening a skipped one is plain.
        let reopenSkipped = try #require(Command.uncomplete(skippedRecord))
        try await h.repository.perform(reopenSkipped)
        #expect(try await fields(of: reopenSkipped, in: h) == ["task:skipped": ["completed_at", "completed_by"]])
    }

    // MARK: - Notes

    @Test("A note document is read-only: no description op is ever written", arguments: StoreKind.allCases)
    func noteDocument(kind: StoreKind) async throws {
        var withDocument = task("doc", "Trip")
        withDocument.notes = "- passport"
        var plainNote = task("plain", "Shopping")
        plainNote.notes = "milk"
        let h = try await pulled(kind, [withDocument, plainNote]) { server in
            server.write("doc", "notes_doc", .string("ydoc:v1:AQID"), ts: 2)
        }
        let doc = try #require(try await h.task("doc"))
        #expect(doc.serverFacts.hasNoteDocument)
        #expect(!doc.canEditNotes)
        #expect(doc.notes == "- passport")

        var edited = doc
        edited.notes = "- passport\n- tickets"
        try await expectRefused(try #require(Command.update(doc, to: edited)), .noteDocument, in: h)
        // Other fields of the same task are still plain writes.
        var renamed = doc
        renamed.title = "Trip to Rome"
        let rename = try #require(Command.update(doc, to: renamed))
        try await h.repository.perform(rename)
        #expect(try await fields(of: rename, in: h) == ["task:doc": ["title"]])
        await h.repository.flush()
        #expect(h.server.task("doc")?["notes_doc"] == .string("ydoc:v1:AQID"))
        #expect(h.server.register("task", "doc", "description")?.ts == 1)

        // A note that is not a document stays a plain-text register ("A plain-text write
        // of `description` … is valid", docs/sync.md rule 3).
        let plain = try #require(try await h.task("plain"))
        #expect(plain.canEditNotes)
        var more = plain
        more.notes = "milk, eggs"
        let update = try #require(Command.update(plain, to: more))
        try await h.repository.perform(update)
        #expect(try await fields(of: update, in: h) == ["task:plain": ["description"]])
    }

    // MARK: - Encrypted values

    @Test("Encrypted values are shown as encrypted and never written back", arguments: StoreKind.allCases)
    func encryptedValues(kind: StoreKind) async throws {
        var secret = task("secret", "enc:v1:AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8")
        secret.notes = "enc:v1:ICEiIyQlJicoKSorLC0uLzAxMjM0NTY3ODk6Ozw9Pj8"
        let h = try await pulled(kind, [secret])
        let stored = try #require(try await h.task("secret"))
        #expect(stored.isTitleEncrypted)
        #expect(stored.areNotesEncrypted)
        #expect(!stored.canEditTitle)
        #expect(!stored.canEditNotes)

        var renamed = stored
        renamed.title = "Plain text"
        try await expectRefused(try #require(Command.update(stored, to: renamed)), .encryptedValue, in: h)
        var noted = stored
        noted.notes = "Plain note"
        try await expectRefused(try #require(Command.update(stored, to: noted)), .encryptedValue, in: h)

        // Non-content fields stay plaintext on encrypted accounts and remain editable.
        var urgent = stored
        urgent.priority = 1
        let priority = try #require(Command.update(stored, to: urgent))
        try await h.repository.perform(priority)
        #expect(try await fields(of: priority, in: h) == ["task:secret": ["priority"]])
        await h.repository.flush()
        #expect(h.server.register("task", "secret", "title")?.ts == 1)
        #expect(h.server.register("task", "secret", "description")?.ts == 1)
    }

    @Test("Restoring a deleted task writes only deleted_at: null", arguments: StoreKind.allCases)
    func restoreWritesOnlyTombstone(kind: StoreKind) async throws {
        var secret = task("secret", "enc:v1:AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8")
        secret.notes = "Projection"
        let h = try await pulled(kind, [secret]) { server in
            server.write("secret", "notes_doc", .string("ydoc:v1:AQID"), ts: 2)
        }
        let delete = Command.delete(try #require(try await h.task("secret")))
        try await h.repository.perform(delete)
        await h.repository.flush()
        #expect(h.server.task("secret")?["deleted_at"] == .number(1_773_223_200_000))

        let undo = try await h.repository.undo(delete.id)
        let ops = try await h.store.pendingOps(.command(undo), limit: nil)
        #expect(ops.map(\.field) == ["deleted_at"])
        #expect(ops.first.flatMap { jsonValue($0.value) } == .null)
        await h.repository.flush()
        #expect(h.server.task("secret")?["deleted_at"] == .null)
        for field in ["title", "description", "notes_doc"] {
            #expect(h.server.register("task", "secret", field)?.device == "other-device")
        }
        #expect(try await h.task("secret")?.serverFacts.hasNoteDocument == true)
    }

    // MARK: - Reminders

    /// A reminder written by another device of the same account.
    private func reminder(
        _ server: FakeServer, _ id: String, task: String, kind: JSONValue?, offset: JSONValue?,
        fireAt: JSONValue = .number(1_773_300_000_000), deleted: Bool = false
    ) {
        server.write("reminder", id, "task_id", .string(task), ts: 1)
        if let kind { server.write("reminder", id, "kind", kind, ts: 1) }
        if let offset { server.write("reminder", id, "offset_minutes", offset, ts: 1) }
        server.write("reminder", id, "fire_at", fireAt, ts: 1)
        server.write("reminder", id, "delivered_at", .number(1_773_300_000_000), ts: 1)
        server.write("reminder", id, "dismissed_at", .null, ts: 1)
        server.write("reminder", id, "deleted_at", deleted ? .number(1_773_200_000_000) : .null, ts: 1)
    }

    @Test("A due change moves relative reminders in the same batch; others stay", arguments: StoreKind.allCases)
    func relativeReminders(kind: StoreKind) async throws {
        let due = Due.floating(CalendarDay(year: 2026, month: 3, day: 12), hour: 9, minute: 30)
        let h = try await pulled(kind, [task("t", "Call", due: due), task("other", "Other", due: due)]) { server in
            // 15 minutes before: fires 09:15 Berlin = 08:15Z.
            reminder(server, "relative", task: "t", kind: .string("relative"), offset: .number(-15),
                     fireAt: .number(1_773_303_300_000))
            reminder(server, "absolute", task: "t", kind: .string("absolute"), offset: nil)
            reminder(server, "deleted", task: "t", kind: .string("relative"), offset: .number(-30), deleted: true)
            reminder(server, "deadline", task: "t", kind: .string("deadline"), offset: .number(0))
            reminder(server, "elsewhere", task: "other", kind: .string("relative"), offset: .number(-15))
            reminder(server, "legacy-absolute", task: "t", kind: nil, offset: nil)
        }
        let stored = try #require(try await h.task("t"))
        #expect(stored.canChangeDue)

        // Date only: "a date-only due counting as 09:00 in the computing device's time
        // zone": 13 March 09:00 Berlin (CET) = 08:00Z, minus 15 minutes.
        var allDay = stored
        allDay.due = .allDay(CalendarDay(year: 2026, month: 3, day: 13))
        let change = try #require(Command.update(stored, to: allDay))
        try await h.repository.perform(change)
        let ops = try await h.store.pendingOps(.command(change.id), limit: nil)
        #expect(ops.map { "\($0.entity.description).\($0.field)" } == [
            "task:t.due", "reminder:relative.fire_at", "reminder:relative.delivered_at",
            "reminder:relative.dismissed_at",
        ])
        // "in the same batch, with the same timestamp and device as the `due` op".
        #expect(Set(ops.map(\.ts)).count == 1)
        #expect(Set(ops.map(\.device)).count == 1)
        let byField = Dictionary(uniqueKeysWithValues: ops.map { ("\($0.entity.id).\($0.field)", $0.value) })
        #expect(byField["relative.fire_at"].flatMap(jsonValue) == .number(1_773_387_900_000))
        #expect(byField["relative.delivered_at"].flatMap(jsonValue) == .null)
        #expect(byField["relative.dismissed_at"].flatMap(jsonValue) == .null)

        await h.repository.flush()
        #expect(h.server.entity("reminder", "relative")?["fire_at"] == .number(1_773_387_900_000))
        #expect(h.server.entity("reminder", "relative")?["delivered_at"] == .null)
        for untouched in ["absolute", "deleted", "deadline", "elsewhere", "legacy-absolute"] {
            #expect(h.server.register("reminder", untouched, "fire_at")?.ts == 1)
        }
        let dueTS = try #require(h.server.register("task", "t", "due"))
        let fireTS = try #require(h.server.register("reminder", "relative", "fire_at"))
        #expect(dueTS.ts == fireTS.ts && dueTS.device == fireTS.device)

        // Zoned: "a zoned due counting as its own instant": 14 March 10:00 New York (EDT)
        // = 14:00Z, minus 15 minutes.
        let current = try #require(try await h.task("t"))
        var zoned = current
        zoned.due = .zoned(
            CalendarDay(year: 2026, month: 3, day: 14), hour: 10,
            timeZone: try #require(TimeZone(identifier: "America/New_York")))
        let zonedChange = try #require(Command.update(current, to: zoned))
        try await h.repository.perform(zonedChange)
        await h.repository.flush()
        #expect(h.server.entity("reminder", "relative")?["fire_at"] == .number(1_773_495_900_000))

        // "with no due date `fire_at` is null".
        let zonedNow = try #require(try await h.task("t"))
        var noDue = zonedNow
        noDue.due = nil
        let clear = try #require(Command.update(zonedNow, to: noDue))
        try await h.repository.perform(clear)
        await h.repository.flush()
        #expect(h.server.entity("reminder", "relative")?["fire_at"] == .null)

        // Undo puts the due back and the firing time with it, again in one batch.
        let undo = try await h.repository.undo(clear.id)
        #expect(try await fields(of: Command.update(id: undo, taskID: "t", changes: TaskChanges()), in: h) == [
            "task:t": ["due"], "reminder:relative": ["fire_at", "delivered_at", "dismissed_at"],
        ])
        await h.repository.flush()
        #expect(h.server.entity("reminder", "relative")?["fire_at"] == .number(1_773_495_900_000))
    }

    @Test("An unchanged firing time keeps delivered_at and dismissed_at", arguments: StoreKind.allCases)
    func unchangedFiring(kind: StoreKind) async throws {
        // A move from 09:30 floating to 09:30 Berlin-zoned keeps the instant.
        let due = Due.floating(CalendarDay(year: 2026, month: 3, day: 12), hour: 9, minute: 30)
        let h = try await pulled(kind, [task("t", due: due)]) { server in
            reminder(server, "r", task: "t", kind: .string("relative"), offset: .number(0),
                     fireAt: .number(1_773_304_200_000))
        }
        let stored = try #require(try await h.task("t"))
        var zoned = stored
        zoned.due = .zoned(
            CalendarDay(year: 2026, month: 3, day: 12), hour: 9, minute: 30, timeZone: Fixtures.referenceCalendar.timeZone)
        let change = try #require(Command.update(stored, to: zoned))
        try await h.repository.perform(change)
        #expect(try await fields(of: change, in: h) == ["task:t": ["due"], "reminder:r": ["fire_at"]])
    }

    @Test("A reminder whose firing time is unclear refuses the due change", arguments: StoreKind.allCases)
    func unclearReminder(kind: StoreKind) async throws {
        let due = Due.allDay(Self.day)
        let h = try await pulled(
            kind, [task("unknown-kind", due: due), task("no-offset", due: due), task("no-kind", due: due), task("zoned", due: due)]
        ) { server in
            reminder(server, "a", task: "unknown-kind", kind: .string("sunrise"), offset: .number(-10))
            reminder(server, "b", task: "no-offset", kind: .string("relative"), offset: nil)
            reminder(server, "c", task: "no-kind", kind: nil, offset: .number(-10))
            reminder(server, "d", task: "zoned", kind: .string("relative"), offset: .number(-10))
        }
        for id in ["unknown-kind", "no-offset", "no-kind"] {
            let stored = try #require(try await h.task(TaskID(id)))
            var moved = stored
            moved.due = .allDay(Self.day.adding(days: 1))
            try await expectRefused(try #require(Command.update(stored, to: moved)), .reminderNotRecomputable, in: h)
        }
        // A zone this device does not know: the instant cannot be resolved.
        let zoned = try #require(try await h.task("zoned"))
        var elsewhere = zoned
        elsewhere.due = Due(date: Self.day, time: WallTime(hour: 9), timeZoneIdentifier: "Nowhere/Unknown")
        try await expectRefused(try #require(Command.update(zoned, to: elsewhere)), .reminderNotRecomputable, in: h)
        #expect(h.server.task("zoned")?["due"] == .object(["date": .string("2026-03-11")]))
    }

    @Test("Both offset limits remain schedulable in the same edit", arguments: StoreKind.allCases)
    func offsetLimits(kind: StoreKind) async throws {
        let h = try await pulled(kind, [task("t")]) { server in
            reminder(server, "a", task: "t", kind: .string("relative"), offset: .number(525_600))
            reminder(server, "b", task: "t", kind: .string("deadline"), offset: .number(-525_600))
        }
        let stored = try #require(try await h.task("t"))
        var moved = stored
        moved.due = .allDay(Self.day)
        moved.deadline = Self.day
        try await h.repository.perform(try #require(Command.update(stored, to: moved)))
        let rows = try await h.store.remindersSnapshot(of: "t")
        let anchor = try #require(Self.day.deadlineReminderAnchor(in: Fixtures.referenceCalendar))
        #expect(rows.first { $0.id == "a" }?.fireAt == anchor.addingTimeInterval(365 * 86_400))
        #expect(rows.first { $0.id == "b" }?.fireAt == anchor.addingTimeInterval(-365 * 86_400))
    }

    @Test(
        "An invalid reminder offset cannot move a task or its deadline",
        arguments: StoreKind.allCases, [525_601.0, 0.5, 1e15, 1e20])
    func invalidOffset(kind: StoreKind, minutes: Double) async throws {
        let h = try await pulled(kind, [task("due"), task("limit")]) { server in
            reminder(server, "a", task: "due", kind: .string("relative"), offset: .number(minutes))
            reminder(server, "b", task: "limit", kind: .string("deadline"), offset: .number(-minutes))
        }
        let due = try #require(try await h.task("due"))
        var moved = due
        moved.due = .allDay(Self.day)
        try await expectRefused(try #require(Command.update(due, to: moved)), .reminderNotRecomputable, in: h)
        let limit = try #require(try await h.task("limit"))
        try await expectRefused(try #require(Command.setDeadline(limit, to: Self.day)), .deadlineReminder, in: h)
        #expect(try await h.task("due") == due)
        #expect(try await h.task("limit") == limit)
    }

    @Test("Clearing the date needs no arithmetic on an out-of-range offset", arguments: StoreKind.allCases)
    func clearInvalidOffset(_ kind: StoreKind) async throws {
        let h = try await pulled(kind, [task("t", due: .allDay(Self.day))]) { server in
            reminder(
                server, "r", task: "t", kind: .string("relative"), offset: .number(525_601),
                fireAt: .number(1_773_400_000_000))
        }
        let stored = try #require(try await h.task("t"))
        var edited = stored
        edited.due = nil
        try await h.repository.perform(try #require(Command.update(stored, to: edited)))
        let row = try #require(try await h.store.remindersSnapshot(of: "t").first)
        #expect(row.fireAt == nil)
        #expect(try await h.task("t")?.due == nil)
    }

    @Test("An out-of-range firing time can be replaced without losing the reminder", arguments: StoreKind.allCases)
    func invalidFiringTime(_ kind: StoreKind) async throws {
        let h = try await pulled(kind, [task("t")]) { server in
            reminder(server, "r", task: "t", kind: .string("relative"), offset: .number(0), fireAt: .number(1e20))
        }
        let task = try #require(try await h.task("t"))
        var moved = task
        let due = Due.floating(Self.day, hour: 10)
        moved.due = due
        let command = try #require(Command.update(task, to: moved))
        _ = try await h.repository.perform(command)
        await h.repository.flush()
        let rows = try await h.store.remindersSnapshot(of: "t")
        #expect(rows.map(\.id) == ["r"])
        #expect(rows.first?.fireAt == due.reminderAnchor(in: Fixtures.referenceCalendar))
        #expect(h.server.entity("reminder", "r")?["delivered_at"] == .null)
    }

    // MARK: - Token scope

    @Test("A token that may not sync is insufficientScope, not unauthorized", arguments: ["insufficient_scope", "token_restricted"])
    func tokenScope(code: String) async throws {
        let h = try await Harness()
        try await h.create("Kept")
        h.server.update { $0.refuseRequests = (403, code) }
        await h.repository.flush()
        let status = try await h.repository.statusSnapshot()
        #expect(status.lastError == .insufficientScope)
        #expect(status.failedChangeCount == 1)
        #expect(try await h.outbox().allSatisfy { $0.status == .failed(.insufficientScope) })
        #expect(AppError.insufficientScope.requiresSignIn)
        #expect(!AppError.insufficientScope.isTransient)
    }
}
