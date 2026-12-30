import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoRepository
import OpenTodoSync
import Testing

@Suite("Dayline creates the account's default reminder with the due date")
struct LiveDefaultReminderTests {
    private let day = CalendarDay(year: 2027, month: 1, day: 21)
    private static let later = JSONCoding.milliseconds(Fixtures.referenceDate) + 60_000
    private let reminderID = ReminderID("85147868-60ac-8496-a3e0-1ef0d46df65d")

    private func configured(_ kind: StoreKind, timed: String = "0", dated: String = "") async throws -> Harness {
        let h = try await Harness(kind, userID: "alice")
        h.server.write("user_prefs", "me", "reminder_default_timed", .string(timed), ts: 1)
        h.server.write("user_prefs", "me", "reminder_default_dated", .string(dated), ts: 1)
        await h.repository.refresh()
        return h
    }

    @Test("At due time works offline and reaches sync with the task", arguments: StoreKind.allCases)
    func timed(_ kind: StoreKind) async throws {
        let h = try await configured(kind)
        let due = Due.floating(day, hour: 12)
        let (id, command) = try await h.create("Tea", id: "tea", due: due)
        let reminders = try await h.store.remindersSnapshot(of: id)
        #expect(reminders.map(\.id) == [reminderID])
        let reminder = try #require(reminders.first)
        #expect(reminder.kind == .relative)
        #expect(reminder.offsetMinutes == 0)
        #expect(reminder.fireAt == due.reminderAnchor(in: Fixtures.referenceCalendar))
        let writes = try await h.outbox().filter { $0.entity == .reminder(reminderID) }
        #expect(writes.count == 8)
        #expect(writes.allSatisfy { $0.commandID == command })
        await h.repository.flush()
        #expect(try await h.outbox().isEmpty)
        #expect(try await h.store.remindersSnapshot(of: id) == reminders)
        #expect(h.server.register("reminder", reminderID.rawValue, "offset_minutes")?.value == .number(0))
    }

    @discardableResult
    private func schedule(_ due: Due?, in h: Harness) async throws -> CommandID {
        let task = try #require(try await h.task("tea"))
        var edited = task
        edited.due = due
        let update = try #require(Command.update(task, to: edited))
        return try await h.repository.perform(update)
    }

    @Test("An offline edit follows the new time, without duplicating a reminder", arguments: StoreKind.allCases)
    func reschedule(_ kind: StoreKind) async throws {
        let h = try await configured(kind, timed: "-15")
        try await h.create("Tea", id: "tea")
        try await schedule(.allDay(day), in: h)
        #expect(try await h.store.remindersSnapshot(of: "tea").isEmpty)
        try await schedule(.floating(day, hour: 10), in: h)
        let due = Due.floating(day, hour: 14)
        try await schedule(due, in: h)
        let rows = try await h.store.remindersSnapshot(of: "tea")
        #expect(rows.map(\.id) == [reminderID])
        let reminder = try #require(rows.first)
        #expect(reminder.offsetMinutes == -15)
        let anchor = try #require(due.reminderAnchor(in: Fixtures.referenceCalendar))
        #expect(reminder.fireAt == anchor.addingTimeInterval(-900))
        await h.repository.flush()
        #expect(try await h.store.remindersSnapshot(of: "tea") == rows)
    }

    @Test("Changing kind adjusts only an untouched default", arguments: StoreKind.allCases)
    func switchKind(_ kind: StoreKind) async throws {
        let h = try await configured(kind, dated: "30")
        let due = Due.allDay(day)
        try await h.create("Tea", id: "tea", due: due)
        let rows = try await h.store.remindersSnapshot(of: "tea")
        let reminder = try #require(rows.first)
        let anchor = try #require(due.reminderAnchor(in: Fixtures.referenceCalendar))
        #expect(reminder.fireAt == anchor.addingTimeInterval(1800))
        try await schedule(.floating(day, hour: 10), in: h)
        #expect(try await h.store.remindersSnapshot(of: "tea").map(\.offsetMinutes) == [0])
        await h.repository.flush()
        h.server.write("reminder", reminderID.rawValue, "offset_minutes", .number(-5), ts: Self.later)
        await h.repository.refresh()
        try await schedule(due, in: h)
        #expect(try await h.store.remindersSnapshot(of: "tea").map(\.offsetMinutes) == [-5])
    }

    @Test("Undo of a synced removal does not create a default", arguments: StoreKind.allCases)
    func undoRemoval(_ kind: StoreKind) async throws {
        let h = try await configured(kind)
        let due = Due.floating(day, hour: 10)
        h.server.seed(TaskItem(id: "tea", title: "Tea", due: due, createdAt: Fixtures.referenceDate))
        await h.repository.refresh()
        let edit = try await schedule(nil, in: h)
        await h.repository.flush()
        _ = try await h.repository.undo(edit)
        await h.repository.flush()
        #expect(try await h.task("tea")?.due == due)
        #expect(try await h.store.remindersSnapshot(of: "tea").isEmpty)
    }

    @Test("Undo of a synced first time removes the default before an all-day edit", arguments: StoreKind.allCases)
    func undoFirstTime(_ kind: StoreKind) async throws {
        let h = try await configured(kind)
        try await h.create("Tea", id: "tea")
        let edit = try await schedule(.floating(day, hour: 10), in: h)
        await h.repository.flush()
        _ = try await h.repository.undo(edit)
        await h.repository.flush()
        try await schedule(.allDay(day), in: h)
        await h.repository.flush()
        #expect(try await h.store.remindersSnapshot(of: "tea").allSatisfy(\.isDeleted))
    }

    @Test("An offline reschedule sees the pending Undo of a synced default", arguments: StoreKind.allCases)
    func pendingUndo(_ kind: StoreKind) async throws {
        let h = try await configured(kind, timed: "-15")
        try await h.create("Tea", id: "tea")
        let edit = try await schedule(.floating(day, hour: 10), in: h)
        await h.repository.flush()
        _ = try await h.repository.undo(edit)
        let due = Due.floating(day, hour: 12)
        try await schedule(due, in: h)
        let active = try await h.store.remindersSnapshot(of: "tea").filter { !$0.isDeleted }
        #expect(active.map(\.id) == [reminderID])
        #expect(active.first?.fireAt == due.reminderAnchor(in: Fixtures.referenceCalendar)?.addingTimeInterval(-900))
        await h.repository.flush()
        #expect(h.server.register("reminder", reminderID.rawValue, "deleted_at")?.value == .null)
        #expect(h.server.register("reminder", reminderID.rawValue, "offset_minutes")?.value == .number(-15))
    }

    @Test("Redo restores the same offset after a preference change", arguments: StoreKind.allCases, [false, true])
    func redo(kind: StoreKind, synced: Bool) async throws {
        let h = try await configured(kind, timed: "-15")
        try await h.create("Tea", id: "tea")
        await h.repository.flush()
        let edit = try await schedule(.floating(day, hour: 10), in: h)
        if synced { await h.repository.flush() }
        let undo = try await h.repository.undo(edit)
        h.server.write("user_prefs", "me", "reminder_default_timed", .string("-60"), ts: Self.later)
        await h.repository.refresh()
        _ = try await h.repository.undo(undo)
        await h.repository.flush()
        let active = try await h.store.remindersSnapshot(of: "tea").filter { !$0.isDeleted }
        #expect(active.map(\.offsetMinutes) == [-15])
    }

    @Test("Undo restores the offset on a switch and respects a later edit", arguments: [false, true])
    func undoSwitch(changed: Bool) async throws {
        let h = try await configured(.inMemory, timed: "-15", dated: "30")
        try await h.create("Tea", id: "tea", due: .allDay(day))
        let edit = try await schedule(.floating(day, hour: 10), in: h)
        await h.repository.flush()
        if changed {
            h.server.write("reminder", reminderID.rawValue, "offset_minutes", .number(-5), ts: Self.later)
        }
        h.server.write("user_prefs", "me", "reminder_default_dated", .string("90"), ts: Self.later)
        await h.repository.refresh()
        _ = try await h.repository.undo(edit)
        await h.repository.flush()
        let rows = try await h.store.remindersSnapshot(of: "tea")
        #expect(rows.map(\.offsetMinutes) == [changed ? -5 : 30])
    }

    @Test("An edit received from the Watch keeps the same undo information")
    func watchUndo() async throws {
        let h = try await configured(.inMemory)
        try await h.create("Tea", id: "tea")
        await h.repository.flush()
        let task = try #require(try await h.task("tea"))
        var edited = task
        edited.due = .floating(day, hour: 10)
        let command = try #require(Command.update(task, to: edited))
        #expect(try await h.repository.performFromWatch(command))
        await h.repository.flush()
        #expect(try await h.store.remindersSnapshot(of: "tea").map(\.id) == [reminderID])
        _ = try await h.repository.undo(command.id)
        await h.repository.flush()
        #expect(h.server.register("reminder", reminderID.rawValue, "offset_minutes")?.value == .null)
        #expect(try await h.store.remindersSnapshot(of: "tea").allSatisfy(\.isDeleted))
    }

    @Test("Undo cancels an unsent default together with its task", arguments: StoreKind.allCases)
    func undo(_ kind: StoreKind) async throws {
        let h = try await configured(kind)
        let (_, create) = try await h.create("Tea", id: "tea", due: .floating(day, hour: 10))
        let undo = try await h.repository.undo(create)
        #expect(try await h.outbox().isEmpty)
        #expect(try await h.store.remindersSnapshot(of: "tea").isEmpty)
        _ = try await h.repository.undo(undo)
        #expect(try await h.store.remindersSnapshot(of: "tea").map(\.id) == [reminderID])
    }

    @Test("A previous relative reminder or deletion takes precedence", arguments: [false, true])
    func previousReminder(deleted: Bool) async throws {
        let h = try await configured(.inMemory)
        try await h.create("Tea", id: "tea")
        await h.repository.flush()
        let id = deleted ? reminderID.rawValue : "chosen"
        h.server.write("reminder", id, "task_id", .string("tea"), ts: 1)
        h.server.write("reminder", id, "kind", .string("relative"), ts: 1)
        h.server.write("reminder", id, "offset_minutes", .number(-30), ts: 1)
        h.server.write("reminder", id, "fire_at", .null, ts: 1)
        h.server.write("reminder", id, "deleted_at", deleted ? .number(1_773_223_100_000) : .null, ts: 1)
        await h.repository.refresh()
        try await schedule(.floating(day, hour: 10), in: h)
        let active = try await h.store.remindersSnapshot(of: "tea").filter { !$0.isDeleted }
        #expect(active.map(\.id.rawValue) == (deleted ? [] : ["chosen"]))
        #expect(try await !h.outbox().contains { $0.entity == .reminder(reminderID) })
    }

    @Test(
        "Scheduling after web Undo restores a default only for an explicitly cleared offset",
        arguments: StoreKind.allCases)
    func afterWebUndo(_ kind: StoreKind) async throws {
        for cleared in [false, true] {
            let h = try await configured(kind, timed: "-15")
            try await h.create("Tea", id: "tea")
            await h.repository.flush()
            let id = reminderID.rawValue
            h.server.write("reminder", id, "task_id", .string("tea"), ts: 1)
            h.server.write("reminder", id, "kind", .string("relative"), ts: 1)
            h.server.write("reminder", id, "deleted_at", .number(1_773_223_100_000), ts: 1)
            if cleared { h.server.write("reminder", id, "offset_minutes", .null, ts: 1) }
            await h.repository.refresh()
            let due = Due.floating(day, hour: 10)
            try await schedule(due, in: h)
            await h.repository.flush()
            let active = try await h.store.remindersSnapshot(of: "tea").filter { !$0.isDeleted }
            #expect(active.map(\.id) == (cleared ? [reminderID] : []))
            if cleared {
                #expect(
                    active.first?.fireAt == due.reminderAnchor(in: Fixtures.referenceCalendar)?.addingTimeInterval(-900)
                )
                #expect(h.server.register("reminder", id, "offset_minutes")?.value == .number(-15))
                #expect(h.server.register("reminder", id, "deleted_at")?.value == .null)
            }
        }
    }

    @Test(
        "Quick Add syncs the deadline separately and uses only the due time for the reminder", arguments: [false, true])
    @MainActor
    func quickAdd(timed: Bool) async throws {
        let h = try await configured(.sqlite, dated: "-30")
        let repository = h.repository
        let projects = ProjectsModel(repository: repository, status: StatusModel(repository: repository))
        let parser = LocalQuickAddParser(calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        let model = QuickAddModel(
            repository: repository, projects: projects, store: InMemoryQuickAddDraftStore(), parsing: parser,
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        model.present(in: .inbox)
        model.title = timed ? "Send report tomorrow at 9 by Jan 21" : "Send report by Jan 21"
        try #require(await model.save())
        let task = try #require(model.lastSaved?.task)
        #expect(task.title == "Send report")
        let reminders = try await h.store.remindersSnapshot(of: task.id)
        await repository.flush()
        #expect(h.server.register("task", task.id.rawValue, "deadline")?.value == .string("2027-01-21"))
        guard timed else {
            #expect(task.due == nil)
            #expect(reminders.isEmpty)
            return
        }
        let due = try #require(task.due)
        #expect(reminders.count == 1)
        let reminder = try #require(reminders.first)
        #expect(reminder.offsetMinutes == 0)
        #expect(reminder.fireAt == due.reminderAnchor(in: Fixtures.referenceCalendar))
        #expect(h.server.register("reminder", reminder.id.rawValue, "task_id")?.value == .string(task.id.rawValue))
    }

    @Test("No defaults for absent or invalid preferences", arguments: ["", "false", "+10", " 5", "525601", "-525601"])
    func invalid(_ raw: String) async throws {
        let h = try await configured(.inMemory, timed: raw)
        try await h.create("Tea", id: "tea", due: .floating(day, hour: 10))
        #expect(try await h.store.remindersSnapshot(of: "tea").isEmpty)
    }
}
