#if canImport(CryptoKit)
import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync
import Testing

@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// Issue #81: a time picked in Plan Today for a task in a shared project of an encrypted account. The
/// command carries what the user was shown (``ScheduleReview``). The time, and what one clears, is asked
/// about once. Anything else in such a command, and a fact that changed, is refused. A server restore is
/// in LiveRestoreTodayPlanTests.swift.
extension LiveSharedEditApprovalTests {
    private static let planned = CalendarDay(year: 2026, month: 3, day: 11)
    private static let plannedDue = Due.floating(planned, hour: 14)

    private static func write(
        _ field: TaskField, of id: TaskID = "theirs", in tx: any LocalStoreTransaction,
        _ change: (inout TaskItem) -> Void
    ) throws {
        var task = try #require(try tx.task(id))
        change(&task)
        let ts = try tx.fieldRegister(.task(id), field: field.rawValue)?.ts ?? 0
        try tx.recordFieldRegister(
            FieldRegister(
                entity: .task(id), field: field.rawValue, value: field.value(of: task), ts: ts + 1,
                device: "other-device"))
        try tx.upsertTask(task)
    }

    /// Why Today lists the task, and so what a time clears.
    enum Listed: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case today, overdue, started, someday, sector, evening, morning

        var testDescription: String { rawValue }

        /// Every field a time writes then.
        var fields: Set<String> {
            switch self {
            case .today, .overdue, .started, .morning: ["due"]
            case .someday: ["due", "start"]
            case .sector: ["due", "sector"]
            case .evening: ["due", "evening", "day_part"]
            }
        }

        func apply(to id: TaskID, in tx: any LocalStoreTransaction) throws {
            typealias Tests = LiveSharedEditApprovalTests
            let day = Tests.planned
            switch self {
            case .today, .morning: try Tests.write(.due, of: id, in: tx) { $0.due = .allDay(day) }
            case .overdue, .evening:
                try Tests.write(.due, of: id, in: tx) { $0.due = .allDay(day.adding(days: -1)) }
            case .started: try Tests.write(.start, of: id, in: tx) { $0.start = .date(day) }
            case .someday, .sector: try Tests.write(.deadline, of: id, in: tx) { $0.deadline = day }
            }
            switch self {
            case .today, .overdue, .started: break
            case .someday: try Tests.write(.start, of: id, in: tx) { $0.start = .someday }
            case .sector: try Tests.write(.sector, of: id, in: tx) { $0.sector = .week(containing: day) }
            case .evening: try Tests.write(.evening, of: id, in: tx) { $0.evening = true }
            case .morning: try Tests.write(.dayPart, of: id, in: tx) { $0.dayPart = .morning }
            }
        }
    }

    private func row(_ h: Harness, _ id: TaskID = "theirs") async throws -> TaskItem {
        var task = try #require(try await h.task(id))
        task.syncState = .synced
        return task
    }

    /// Makes Today list `id`, and picks 14:00 for it as ``TodayPlanModel`` does.
    private func plan(_ h: Harness, _ id: TaskID = "theirs", _ listed: Listed = .today) async throws -> Command {
        try await h.store.write { tx in try listed.apply(to: id, in: tx) }
        let task = try #require(try await h.task(id))
        let planner = TodayPlanner(now: h.clock.now, calendar: Fixtures.referenceCalendar)
        guard case .suggested = planner.eligibility(of: task) else {
            throw CommandError.taskNotFound(id)
        }
        let start = try #require(Self.planned.instant(at: WallTime(hour: 14), in: Fixtures.referenceCalendar))
        let command = try #require(planner.command(for: task, at: start))
        return try #require(command.reviewingSchedule(of: task, shown: ShownTask(id)))
    }

    /// Agrees, after `change` was made to the store while the question is shown.
    private func agreeing(
        _ box: StoreBox, after change: @escaping @Sendable (any LocalStoreTransaction) throws -> Void
    ) -> Confirmer {
        Confirmer { _ in
            do { try await box.store?.write { tx in try change(tx) } } catch { Issue.record(error) }
            return true
        }
    }

    // MARK: - Approved

    @Test(
        "A time from Plan Today is asked about once before anything is written, and sent; its undo asks again",
        arguments: Listed.allCases, StoreKind.allCases)
    func approvedPlannedTime(_ listed: Listed, _ kind: StoreKind) async throws {
        let box = StoreBox()
        // Only while nothing is queued yet.
        let confirmer = Confirmer { _ in (try? await box.store?.pendingOps(.all, limit: nil).isEmpty) == true }
        let (h, repository) = try await session(confirmer, kind: kind)
        let command = try await plan(h, "theirs", listed)
        let before = try await row(h)
        box.store = h.store
        try await repository.perform(command)

        let request = try #require(await confirmer.requests.first)
        #expect(request.operation == .editTaskText(notes: nil))
        #expect(request.commandID == command.id && request.taskID == "theirs" && request.title == "Paint")
        #expect(request.destinationProjectID == "renovation" && request.ownerID == "u-alex")
        #expect(Set(request.contentRevision.map(\.field)) == listed.fields)
        #expect(request.contentRevision.allSatisfy { $0.entity == .task && $0.previous != nil })
        let ops = try await h.outbox()
        #expect(ops.count == listed.fields.count && Set(ops.map(\.field)) == listed.fields)
        #expect(ops.allSatisfy { $0.entity == .task("theirs") && $0.commandID == command.id })
        let recorded = try await intents(h)
        #expect(Set(recorded.map(\.opID)) == Set(ops.map(\.id.rawValue)))
        #expect(recorded.allSatisfy { $0.origin == .shared && $0.projectID == "renovation" })
        #expect(try await sent(h).count == ops.count)
        let after = try await row(h)
        #expect(after.due == Self.plannedDue && after.start != .someday && after.sector == nil && !after.evening)
        #expect(after.dayPart == before.dayPart && after.deadline == before.deadline)

        // The same tap again writes nothing more.
        try await repository.perform(command)
        #expect(await confirmer.requests.count == 1)
        #expect(try await h.outbox() == ops)

        box.store = nil
        try await attempt(h, command.id)
        await #expect(throws: SharedDisclosureError.declined) { try await repository.undo(command.id) }
        #expect(try await row(h).due == Self.plannedDue)
        let requests = await confirmer.requests
        #expect(requests.count == 2 && Set(requests[1].contentRevision.map(\.field)) == listed.fields)
    }

    @Test("A confirmed undo of a time from Plan Today puts back all it cleared", arguments: Listed.allCases)
    func undonePlannedTime(_ listed: Listed) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let command = try await plan(h, "theirs", listed)
        let before = try await row(h)
        try await repository.perform(command)
        try await attempt(h, command.id)

        let undo = try await repository.undo(command.id)
        #expect(await confirmer.requests.map(\.commandID) == [command.id, undo])
        #expect(try await row(h) == before)
        try await sent(h)

        // Unsent, it is dropped with its approval, and nobody is asked.
        let (other, unsent) = try await session(confirmer)
        let again = try await plan(other, "theirs", listed)
        try await unsent.perform(again)
        try await unsent.undo(again.id)
        #expect(await confirmer.requests.count == 3)
        #expect(try await row(other) == before)
        #expect(try await other.outbox().isEmpty)
        #expect(try await intents(other).isEmpty)
    }

    @Test("The user's own reminder moves along with the time, and is neither shown nor recorded")
    func plannedTimeWithReminder() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let command = try await plan(h)
        try await remind(h)
        try await repository.perform(command)

        #expect(await confirmer.requests.map { $0.contentRevision.map(\.field) } == [["due"]])
        let ops = try await h.outbox()
        #expect(ops.contains { $0.entity == .reminder("ring") && $0.field == "fire_at" })
        let shared = ops.filter { $0.entity == .task("theirs") }
        #expect(shared.map(\.field) == ["due"])
        #expect(try await intents(h).map(\.opID) == shared.map(\.id.rawValue))
        #expect(try await sent(h).count == ops.count)
    }

    /// The user's reminder of `theirs`, a quarter of an hour before, as another device synced it.
    @discardableResult
    private func remind(_ h: Harness) async throws -> Reminder {
        try await h.store.write { tx in
            let fields: [(String, JSONValue)] = [
                ("task_id", .string("theirs")), ("kind", .string("relative")), ("offset_minutes", .number(-15)),
                ("fire_at", .null), ("created_at", .number(1_773_200_000_000)),
            ]
            for (field, value) in fields {
                try tx.recordFieldRegister(
                    FieldRegister(
                        entity: .reminder("ring"), field: field, value: JSONCoding.encode(value), ts: 1,
                        device: "other-device"))
            }
            let reminder = try #require(try WriteSafety.currentReminder("ring", in: tx))
            try tx.upsertReminder(reminder)
            return reminder
        }
    }

    @Test("Two taps at once are one question and one change")
    func plannedTwice() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let command = try await plan(h)
        async let first = repository.perform(command)
        async let second = repository.perform(command)
        #expect(try await [first, second] == [command.id, command.id])
        #expect(await confirmer.requests.count == 1)
        #expect(try await h.outbox().map(\.field) == ["due"])
    }

    @Test("A time for a task that isn't shared is set without a question")
    func plannedPersonalTime() async throws {
        let confirmer = Confirmer { _ in false }
        let (h, repository) = try await session(confirmer)
        try await repository.perform(try await plan(h, "own"))
        #expect(await confirmer.requests.isEmpty)
        #expect(try await row(h, "own").due == Self.plannedDue)
        #expect(try await h.outbox().map(\.field) == ["due"])
        #expect(try await intents(h).isEmpty)
    }

    // MARK: - Refused

    @Test("Declining a time from Plan Today writes nothing, and the next try asks again")
    func declinedPlannedTime() async throws {
        let box = StoreBox()
        let confirmer = Confirmer { _ in box.store != nil }
        let (h, repository) = try await session(confirmer)
        let command = try await plan(h)
        let before = try await stored(h)
        for _ in 0..<2 {
            await #expect(throws: SharedDisclosureError.declined) { try await repository.perform(command) }
            #expect(try await stored(h) == before)
        }
        box.store = h.store
        try await repository.perform(command)
        #expect(await confirmer.requests.count == 3)
        #expect(try await h.outbox().map(\.field) == ["due"])
    }

    /// What a command from Plan Today never holds.
    enum Unplanned: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case title, notes, priority, labels, order, deadline, start, someday, evening, dayPart, sector
        case location, assignee, duration, rule
        /// Another due date than one with a time.
        case allDay, noDate
        /// A review of another task's row, of no row, or of a reminder in a notification.
        case otherRow, noRow, reminder

        var testDescription: String { rawValue }

        func command(_ planned: Command, for task: TaskItem, _ reminder: Reminder) throws -> Command {
            guard case .update(let id, let taskID, var changes) = planned else {
                throw CommandError.unknownCommand(planned.id)
            }
            let later = LiveSharedEditApprovalTests.day
            switch self {
            case .title: changes.title = .init(old: task.title, new: "Paint twice")
            case .notes: changes.notes = .init(old: task.notes, new: "Two coats")
            case .priority: changes.priority = .init(old: task.priority, new: 1)
            case .labels: changes.labelIDs = .init(old: task.labelIDs, new: ["home", "urgent"])
            case .order: changes.position = .init(old: task.position, new: task.position + 5)
            case .deadline: changes.deadline = .init(old: task.deadline, new: later)
            case .start: changes.start = .init(old: task.start, new: .date(later))
            case .someday: changes.start = .init(old: task.start, new: .someday)
            case .evening: changes.setPartOfDay(.evening, current: task)
            case .dayPart: changes.dayPart = .init(old: task.dayPart, new: .morning)
            case .sector: changes.sector = .init(old: task.sector, new: .week(containing: later))
            case .location: changes.location = .init(old: task.location, new: TaskLocation(name: "Shop"))
            case .assignee: changes.assignee = .init(old: task.assigneeID, new: "u-alex")
            case .duration: changes.estimateMinutes = .init(old: task.estimateMinutes, new: 90)
            case .rule: changes.recurrence = .init(old: nil, new: "every week")
            case .allDay: changes.due = .init(old: task.due, new: .allDay(later))
            case .noDate: changes.due = .init(old: task.due, new: nil)
            case .otherRow: changes.scheduleReview = ScheduleReview(task, shown: ShownTask("prime"))
            case .noRow: changes.scheduleReview = ScheduleReview(task)
            case .reminder:
                changes.scheduleReview = ScheduleReview(task, reminder: reminder, shown: ShownTask(task.id))
            }
            return .update(id: id, taskID: taskID, changes: changes)
        }
    }

    @Test(
        "A reviewed change that is more than a time from Plan Today is refused without asking",
        arguments: Unplanned.allCases)
    func unplannedChange(_ unplanned: Unplanned) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let planned = try await plan(h)
        let reminder = try await remind(h)
        let command = try unplanned.command(planned, for: try #require(try await h.task("theirs")), reminder)
        let before = try await stored(h)
        await #expect(throws: CommandError.unsupported("theirs", .readOnlyProject)) {
            try await repository.perform(command)
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await stored(h) == before)

        // The time alone is asked about.
        try await repository.perform(planned)
        #expect(await confirmer.requests.count == 1)
    }

    /// What the time was picked for and somebody else changes.
    enum Fact: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case title, due, priority, deadline, start, evening, dayPart, sector, assignee, project, parent
        case completed, deleted, archived, projectDeleted

        var testDescription: String { rawValue }

        func change(in tx: any LocalStoreTransaction) throws {
            typealias Tests = LiveSharedEditApprovalTests
            switch self {
            case .title: try Tests.write(.title, in: tx) { $0.title = "Changed elsewhere" }
            case .due: try Tests.write(.due, in: tx) { $0.due = .floating(Tests.planned, hour: 9) }
            case .priority: try Tests.write(.priority, in: tx) { $0.priority = 1 }
            case .deadline: try Tests.write(.deadline, in: tx) { $0.deadline = Tests.day }
            case .start: try Tests.write(.start, in: tx) { $0.start = .date(Tests.planned) }
            case .evening: try Tests.write(.evening, in: tx) { $0.evening = true }
            case .dayPart: try Tests.write(.dayPart, in: tx) { $0.dayPart = .morning }
            case .sector: try Tests.write(.sector, in: tx) { $0.sector = .week(containing: Tests.day) }
            case .assignee: try Tests.write(.assigneeID, in: tx) { $0.assigneeID = "u-alex" }
            case .project: try Tests.write(.projectID, in: tx) { $0.projectID = "loft" }
            case .parent: try Tests.write(.parentID, in: tx) { $0.parentID = "weekly" }
            case .completed: try Tests.write(.completedAt, in: tx) { $0.completedAt = Fixtures.referenceDate }
            case .deleted: try Tests.write(.deletedAt, in: tx) { $0.deletedAt = Fixtures.referenceDate }
            case .archived:
                var project = try #require(try tx.project("renovation"))
                project.isArchived = true
                try tx.upsertProject(project)
            case .projectDeleted: try tx.setProjectDeletedAt("renovation", Fixtures.referenceDate)
            }
        }
    }

    @Test(
        "A fact that changed since the time was picked refuses it, before or while the user is asked",
        arguments: Fact.allCases, [false, true])
    func changedFact(_ fact: Fact, whileAsked: Bool) async throws {
        let box = StoreBox()
        let confirmer = agreeing(box) { tx in try fact.change(in: tx) }
        let (h, repository) = try await session(confirmer)
        let command = try await plan(h)
        if whileAsked {
            box.store = h.store
        } else {
            try await h.store.write { tx in try fact.change(in: tx) }
        }
        await #expect(throws: ScheduleReview.Changed.self) { try await repository.perform(command) }
        #expect(await confirmer.requests.count == (whileAsked ? 1 : 0))
        #expect(try await row(h).due != Self.plannedDue)
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
    }

    @Test(
        "An answer counts only for the owner, the members and the account it was given for",
        arguments: [Interference.owner, .unshared, .account])
    func changedAudience(_ interference: Interference) async throws {
        let box = StoreBox()
        let confirmer = agreeing(box) { tx in try interference.apply(to: "theirs", in: tx) }
        let (h, repository) = try await session(confirmer)
        let command = try await plan(h)
        box.store = h.store
        await #expect(throws: SharedDisclosureError.changed) { try await repository.perform(command) }
        #expect(await confirmer.requests.count == 1)
        #expect(try await row(h).due == .allDay(Self.planned))
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
    }

    @Test("Somebody who may only view the project sets no time, also when that starts while they are asked")
    func viewerPlannedTime() async throws {
        let box = StoreBox()
        let confirmer = agreeing(box) { tx in
            var memberships = try TeamDirectory.read(tx)
            for index in memberships.indices { memberships[index].role = .viewer }
            try tx.setSyncMetadata(JSONCoding.encode(memberships), for: "memberships")
        }
        for role in ["viewer", "editor"] {
            let (h, repository) = try await session(confirmer, role: role)
            let command = try await plan(h)
            box.store = h.store
            await #expect(throws: CommandError.unsupported("theirs", .readOnlyProject)) {
                try await repository.perform(command)
            }
            #expect(await confirmer.requests.count == (role == "viewer" ? 0 : 1))
            #expect(try await row(h).due == .allDay(Self.planned))
            #expect(try await h.outbox().isEmpty)
        }
    }
}
#endif
