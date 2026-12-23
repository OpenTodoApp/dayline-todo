#if canImport(CryptoKit)
import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync
import Testing

@testable import OpenTodoRepository

/// Issue #81: the repeat rule of a task in a shared project of an encrypted account, and the
/// dates of such a series. The user confirms the exact rule and every date that is sent. A
/// change of other tasks, or of anything the sheet can't show, is refused before asking.
extension LiveSharedEditApprovalTests {
    private static let due = Due.floating(CalendarDay(year: 2026, month: 3, day: 12), hour: 9, minute: 30)
    private static let nextDue = Due.floating(CalendarDay(year: 2026, month: 3, day: 17), hour: 9, minute: 30)

    /// What the user does to `theirs`, which has no date, or to the series `weekly`.
    enum SeriesEdit: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case start, change, stop, move, retime, undate, park

        var testDescription: String { rawValue }

        var taskID: TaskID { self == .start ? "theirs" : "weekly" }

        /// Every field of the task the edit writes, also the ones the app adds to it.
        var fields: Set<String> {
            switch self {
            case .start, .undate: ["due", "recurrence"]
            case .change, .stop: ["recurrence"]
            case .move: ["due", "deadline", "start"]
            case .retime: ["due"]
            case .park: ["due", "recurrence", "start"]
            }
        }

        /// The rule that stays while the dates move.
        var keptRule: String? { self == .move || self == .retime ? "every week" : nil }

        func command(_ task: TaskItem) throws -> Command {
            var edited = task
            let day = LiveSharedEditApprovalTests.day
            let command: Command?
            switch self {
            case .start: command = Command.setRepeat(task, to: try RepeatRule(parsing: "every monday"), today: day)
            case .change: command = Command.setRepeat(task, to: try RepeatRule(parsing: "every month"), today: day)
            case .stop: command = Command.setRepeat(task, to: nil, today: day)
            case .move:
                edited.due = LiveSharedEditApprovalTests.nextDue
                command = Command.update(task, to: edited)
            case .retime:
                edited.due = .floating(LiveSharedEditApprovalTests.due.date, hour: 18)
                command = Command.update(task, to: edited)
            case .undate:
                edited.due = nil
                command = Command.update(task, to: edited)
            case .park: command = Command.setStart(task, to: .someday)
            }
            return try #require(command)
        }

        /// `task` as the edit leaves it.
        func applied(to task: TaskItem) -> TaskItem {
            var task = task
            switch self {
            case .start:
                task.due = .allDay(CalendarDay(year: 2026, month: 3, day: 16))
                task.serverFacts.recurrence = "every monday"
            case .change: task.serverFacts.recurrence = "every month"
            case .stop: task.serverFacts.recurrence = nil
            case .move:
                task.due = LiveSharedEditApprovalTests.nextDue
                task.deadline = CalendarDay(year: 2026, month: 3, day: 19)
                task.start = .date(CalendarDay(year: 2026, month: 3, day: 15))
            case .retime: task.due = .floating(LiveSharedEditApprovalTests.due.date, hour: 18)
            case .undate, .park:
                task.due = nil
                task.serverFacts.recurrence = nil
                if self == .park { task.start = .someday }
            }
            return task
        }
    }

    private func task(_ h: Harness, _ id: TaskID) async throws -> TaskItem {
        var task = try #require(try await h.task(id))
        task.syncState = .synced
        return task
    }

    /// The wire value of `field` in `task`.
    private func value(_ field: String, of task: TaskItem) throws -> FieldValue {
        if field == "recurrence" { return .json(JSONCoding.encode(task.serverFacts.recurrence)) }
        return .json(try #require(TaskField(rawValue: field)).value(of: task))
    }

    /// Writes the rule of `weekly` as another device does, as raw JSON.
    private static func setRule(_ json: String, in tx: any LocalStoreTransaction) throws {
        let value = Data(json.utf8)
        let ts = try tx.fieldRegister(.task("weekly"), field: "recurrence")?.ts ?? 0
        try tx.recordFieldRegister(
            FieldRegister(
                entity: .task("weekly"), field: "recurrence", value: value, ts: ts + 1, device: "other-device"))
        var task = try #require(try tx.task("weekly"))
        task.serverFacts = TaskServerFacts(values: [.recurrence: value])
        try tx.upsertTask(task)
    }

    /// The record of the occurrence of `weekly` on `date`, as another member wrote it.
    @discardableResult
    private static func addRecord(
        on date: CalendarDay, completed: Bool = false, in tx: any LocalStoreTransaction
    ) throws -> TaskID {
        let id = TaskID.occurrenceRecord(of: "weekly", on: date)
        try tx.upsertTask(
            TaskItem(
                id: id, title: "Air", due: .floating(date, hour: 9, minute: 30),
                completedAt: completed ? Fixtures.referenceDate : nil, projectID: "renovation",
                createdAt: Fixtures.referenceDate,
                serverFacts: TaskServerFacts(seriesID: "weekly", occurrenceDate: date)))
        for (field, value) in [("series_id", "weekly"), ("occurrence_date", date.description)] {
            try tx.recordFieldRegister(
                FieldRegister(
                    entity: .task(id), field: field, value: JSONCoding.encode(value), ts: 2, device: "other-device"))
        }
        return id
    }

    // MARK: - Approved

    @Test(
        "A rule or date of a shared series is asked about exactly as it is sent; its undo asks again",
        arguments: SeriesEdit.allCases)
    func approvedSeries(_ edit: SeriesEdit) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let before = try await task(h, edit.taskID)
        let expected = edit.applied(to: before)
        let command = try edit.command(before)
        try await repository.perform(command)

        #expect(try await task(h, edit.taskID) == expected)
        let request = try #require(await confirmer.requests.first)
        #expect(request.operation == .editTaskText(notes: nil))
        #expect(request.commandID == command.id && request.taskID == edit.taskID)
        #expect(request.keptRule == edit.keptRule)
        #expect(request.contentRevision.count == edit.fields.count)
        #expect(Set(request.contentRevision.map(\.field)) == edit.fields)
        for write in request.contentRevision {
            let (new, old) = (try value(write.field, of: expected), try value(write.field, of: before))
            #expect(write.value == new && write.previous == old, "\(write.field)")
        }
        // The user's reminder of the series moves along. It is neither shown nor recorded.
        let ops = try await h.outbox()
        let shared = ops.filter { $0.entity == .task(edit.taskID) }
        #expect(shared.map { FieldValue.json($0.value) } == request.contentRevision.map(\.value))
        #expect(ops.allSatisfy { $0.entity == .task(edit.taskID) || $0.entity == .reminder("air") })
        #expect(ops.contains { $0.entity == .reminder("air") } == (edit.fields.contains("due") && edit != .start))
        #expect(Set(try await intents(h).map(\.opID)) == Set(shared.map(\.id.rawValue)))
        #expect(try await sent(h).count == ops.count)

        try await attempt(h, command.id)
        let undo = try await repository.undo(command.id)
        let requests = await confirmer.requests
        #expect(requests.count == 2 && requests.last?.commandID == undo)
        #expect(Set(requests.last?.contentRevision.map(\.field) ?? []) == edit.fields)
        for write in requests.last?.contentRevision ?? [] {
            let (new, old) = (try value(write.field, of: before), try value(write.field, of: expected))
            #expect(write.value == new && write.previous == old, "\(write.field)")
        }
        #expect(requests.last?.keptRule == edit.keptRule)
        #expect(try await task(h, edit.taskID) == before)
        try await sent(h)
    }

    @Test("Undo of an unsent change of a series drops it locally, with its approval", arguments: SeriesEdit.allCases)
    func unsentSeries(_ edit: SeriesEdit) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let before = try await task(h, edit.taskID)
        let command = try edit.command(before)
        try await repository.perform(command)
        try await repository.undo(command.id)
        #expect(await confirmer.requests.count == 1)
        #expect(try await task(h, edit.taskID) == before)
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
    }

    @Test("A new repeating task is asked about with its rule, and comes back only with it", arguments: [false, true])
    func repeatingCreation(acknowledged: Bool) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let rule = "every 2 weeks"
        let new = TaskItem(
            id: "new", title: "Air", due: .floating(Self.day, hour: 8), projectID: "renovation",
            createdAt: h.clock.now, serverFacts: TaskServerFacts(recurrence: rule))
        let id = try await repository.perform(.create(id: .generate(), task: new))
        var request = try #require(await confirmer.requests.first)
        #expect(request.operation == .createSharedTask(notes: nil) && request.keptRule == nil)
        let write = FieldWrite(.task, "new", "recurrence", .json(Data(#""every 2 weeks""#.utf8)), previous: nil)
        #expect(request.contentRevision.filter { $0.field == "recurrence" } == [write])
        #expect(Set(try await intents(h).map(\.opID)) == Set(try await h.outbox().map(\.id.rawValue)))
        #expect(try await sent(h).first { $0.field == "recurrence" }?.value == .string(rule))

        if acknowledged {
            try await h.store.write { tx in
                try tx.acknowledgeOps(tx.pendingOps(.command(id), limit: nil).map(\.id))
            }
        } else {
            try await attempt(h, id)
        }
        let undo = try await repository.undo(id)
        #expect(await confirmer.requests.count == 1, "The deletion discloses nothing")
        #expect(try await task(h, "new").isDeleted)

        try await repository.undo(undo)
        #expect(await confirmer.requests.count == 2)
        request = try #require(await confirmer.requests.last)
        #expect(request.operation == .createSharedTask(notes: nil))
        // The server has the rule of a confirmed task, so only the deletion is taken back.
        #expect((request.contentRevision.map(\.field) == ["deleted_at"]) == acknowledged)
        #expect(request.keptRule == (acknowledged ? rule : nil))
        #expect(
            request.contentRevision.first { $0.field == "recurrence" }?.value == (acknowledged ? nil : write.value))
        let restored = try await task(h, "new")
        #expect(!restored.isDeleted && restored.serverFacts.recurrence == rule)
        try await sent(h)
    }

    @Test("A rule this client doesn't know is confirmed and given back as it is stored")
    func unknownRule() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        try await h.store.write { try Self.setRule(#""every full moon""#, in: $0) }
        let id = try await repository.perform(try SeriesEdit.stop.command(try await task(h, "weekly")))
        let stored = FieldValue.json(Data(#""every full moon""#.utf8))
        #expect(await confirmer.requests.last?.contentRevision.map(\.previous) == [stored])

        try await attempt(h, id)
        try await repository.undo(id)
        #expect(await confirmer.requests.last?.contentRevision.map(\.value) == [stored])
        #expect(try await sent(h).last?.value == .string("every full moon"))
        #expect(try await task(h, "weekly").serverFacts.recurrence == "every full moon")
    }

    // MARK: - Declined and changed

    @Test("Declining a change of a series writes nothing", arguments: SeriesEdit.allCases)
    func declinedSeries(_ edit: SeriesEdit) async throws {
        let confirmer = Confirmer { _ in false }
        let (h, repository) = try await session(confirmer)
        let before = try await stored(h)
        let command = try edit.command(try await task(h, edit.taskID))
        await #expect(throws: SharedDisclosureError.declined) { try await repository.perform(command) }
        #expect(await confirmer.requests.count == 1)
        #expect(try await stored(h) == before)
    }

    @Test("An answer covers one change of a series, never the next one")
    func oneAnswer() async throws {
        let monthly = FieldValue.json(Data(#""every month""#.utf8))
        let confirmer = Confirmer { request in request.contentRevision.contains { $0.value == monthly } }
        let (h, repository) = try await session(confirmer)
        try await repository.perform(try SeriesEdit.change.command(try await task(h, "weekly")))
        let before = try await stored(h)
        for edit in [SeriesEdit.stop, .move] {
            let command = try edit.command(try await task(h, "weekly"))
            await #expect(throws: SharedDisclosureError.declined) { try await repository.perform(command) }
        }
        #expect(await confirmer.requests.count == 3)
        #expect(try await stored(h) == before)
    }

    enum Elsewhere: String, Sendable, CustomTestStringConvertible {
        case rule, date, deadline, completed

        var testDescription: String { rawValue }
    }

    @Test(
        "A series that changes while the user is asked is left alone",
        arguments: [
            (Elsewhere.rule, SeriesEdit.change), (.rule, .move), (.rule, .retime), (.date, .move), (.deadline, .move),
            (.completed, .change), (.completed, .move),
        ])
    func seriesChangedWhileAsked(_ elsewhere: Elsewhere, _ edit: SeriesEdit) async throws {
        let box = StoreBox()
        let confirmer = Confirmer { _ in
            guard let store = box.store else { return false }
            try? await store.write { tx in
                if elsewhere == .rule { return try Self.setRule(#""every day""#, in: tx) }
                var task = try #require(try tx.task("weekly"))
                switch elsewhere {
                case .date: task.due = .allDay(Self.day)
                case .deadline: task.deadline = CalendarDay(year: 2026, month: 3, day: 21)
                default: task.completedAt = Fixtures.referenceDate
                }
                try tx.upsertTask(task)
            }
            return true
        }
        let (h, repository) = try await session(confirmer)
        box.store = h.store
        let command = try edit.command(try await task(h, "weekly"))
        await #expect(throws: SharedDisclosureError.changed) { try await repository.perform(command) }
        #expect(await confirmer.requests.count == 1)
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
        let left = try await task(h, "weekly")
        #expect(left.serverFacts.recurrence == (elsewhere == .rule ? "every day" : "every week"))
        #expect(left.due == (elsewhere == .date ? .allDay(Self.day) : Self.due))
    }

    @Test("A change that starts from another rule than the stored one is refused before asking")
    func staleRule() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let before = try await stored(h)
        let changes = TaskChanges(recurrence: .init(old: "every day", new: "every month"))
        await #expect(throws: SharedDisclosureError.changed) {
            try await repository.perform(.update(id: .generate(), taskID: "weekly", changes: changes))
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await stored(h) == before)
    }

    // MARK: - Undo later

    /// Changes the rule to "every month" and has the server confirm it.
    private func confirmedChange(_ h: Harness, _ repository: LiveRepository) async throws -> CommandID {
        let id = try await repository.perform(try SeriesEdit.change.command(try await task(h, "weekly")))
        try await h.store.write { tx in
            try tx.acknowledgeOps(tx.pendingOps(.command(id), limit: nil).map(\.id))
        }
        return id
    }

    @Test("Undo doesn't replace a rule somebody else has set since")
    func undoAfterForeignRule() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let id = try await confirmedChange(h, repository)
        try await h.store.write { try Self.setRule(#""every day""#, in: $0) }
        let before = try await stored(h)
        for _ in 0..<2 {
            await #expect(throws: SharedDisclosureError.changed) { try await repository.undo(id) }
        }
        #expect(await confirmer.requests.count == 1)
        #expect(try await stored(h) == before)
    }

    /// The rule is no ``TaskField``, so a change of it alone must not read as taken back
    /// already once its outcome has left the store's log.
    @Test(
        "A rule change is undone after its outcome aged out, but not once it was discarded",
        arguments: [false, true])
    func agedOutRule(discarded: Bool) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let id: CommandID
        if discarded {
            let before = try #require(try await h.task("weekly"))
            id = try await repository.perform(try SeriesEdit.change.command(before))
            try await h.store.write { [id] tx in
                try tx.removePendingOps(tx.pendingOps(.command(id), limit: nil).map(\.id))
                try tx.cancelIfEmpty([id])
                try tx.upsertTask(before)
            }
        } else {
            id = try await confirmedChange(h, repository)
        }
        try await h.store.write { tx in
            try tx.cancelIfEmpty(Set((0..<1_000).map { _ in CommandID.generate() }))
        }
        try #require(try await h.store.commandRecord(id) == CommandRecord())

        if discarded {
            await #expect(throws: CommandError.alreadyUndone(id)) { try await repository.undo(id) }
            #expect(try await h.outbox().isEmpty)
        } else {
            try await repository.undo(id)
            #expect(try await sent(h).map(\.value) == [.string("every week")])
        }
        #expect(await confirmer.requests.count == (discarded ? 1 : 2))
        #expect(try await task(h, "weekly").serverFacts.recurrence == "every week")
    }

    // MARK: - Refused

    @Test(
        "A new time that also goes to an open occurrence is refused, before or after asking",
        arguments: [false, true])
    func openOccurrence(whileAsked: Bool) async throws {
        let next = CalendarDay(year: 2026, month: 3, day: 19)
        let box = StoreBox()
        let confirmer = Confirmer { _ in
            guard let store = box.store else { return false }
            try? await store.write { tx in _ = try Self.addRecord(on: next, in: tx) }
            return true
        }
        let (h, repository) = try await session(confirmer)
        if whileAsked {
            box.store = h.store
        } else {
            try await h.store.write { tx in _ = try Self.addRecord(on: next, in: tx) }
        }
        let command = try SeriesEdit.retime.command(try await task(h, "weekly"))
        await #expect(throws: CommandError.unsupported("weekly", .recurringSeriesWithOpenOccurrences)) {
            try await repository.perform(command)
        }
        #expect(await confirmer.requests.count == (whileAsked ? 1 : 0))
        #expect(try await task(h, "weekly").due == Self.due)
        if !whileAsked {
            let record = try await task(h, .occurrenceRecord(of: "weekly", on: next))
            #expect(record.due == .floating(next, hour: 9, minute: 30))
        }
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
    }

    @Test("A new rule or day leaves open occurrences alone", arguments: [SeriesEdit.change, .stop, .move])
    func untouchedOccurrence(_ edit: SeriesEdit) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let record = try await h.store.write { tx in
            try Self.addRecord(on: CalendarDay(year: 2026, month: 3, day: 19), in: tx)
        }
        try await repository.perform(try edit.command(try await task(h, "weekly")))
        #expect(await confirmer.requests.count == 1)
        #expect(try await h.outbox().allSatisfy { $0.entity != .task(record) })
        try await sent(h)
    }

    @Test("A date that already has an occurrence is refused before asking")
    func takenDate() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        try await h.store.write { tx in _ = try Self.addRecord(on: Self.nextDue.date, completed: true, in: tx) }
        let before = try await stored(h)
        let command = try SeriesEdit.move.command(try await task(h, "weekly"))
        await #expect(throws: CommandError.unsupported("weekly", .seriesDateTaken)) {
            try await repository.perform(command)
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await stored(h) == before)
    }

    @Test("An occurrence and a completed series keep their date and rule")
    func otherTasks() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let record = try await h.store.write { tx in
            var series = try #require(try tx.task("weekly"))
            series.completedAt = Fixtures.referenceDate
            try tx.upsertTask(series)
            return try Self.addRecord(on: CalendarDay(year: 2026, month: 3, day: 19), in: tx)
        }
        let before = try await stored(h)
        for id in ["weekly", record] {
            let shown = try await task(h, id)
            for edit in [SeriesEdit.change, .move] {
                let command = try edit.command(shown)
                await #expect(throws: CommandError.unsupported(id, .readOnlyProject)) {
                    try await repository.perform(command)
                }
            }
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await stored(h) == before)
    }

    @Test(
        "A stored rule that can't be shown keeps the series as it is",
        arguments: ["true", #""enc:v1:abc""#, #""  ""#, "\"every \(String(repeating: "x", count: 200))\""])
    func unreadableRule(json: String) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        try await h.store.write { try Self.setRule(json, in: $0) }
        let before = try await stored(h)
        for edit in [SeriesEdit.change, .move] {
            let command = try edit.command(try await task(h, "weekly"))
            await #expect(throws: CommandError.unsupported("weekly", .readOnlyProject)) {
                try await repository.perform(command)
            }
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await stored(h) == before)
    }

    @Test(
        "A new repeating task without a date, or with a rule that can't be shown, is refused before asking",
        arguments: [
            (nil, "every week"), (.allDay(year: 2026, month: 3, day: 13), "enc:v1:abc"),
            (.allDay(year: 2026, month: 3, day: 13), " "),
        ] as [(Due?, String)])
    func unsupportedRepeatingCreation(due: Due?, rule: String) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let before = try await stored(h)
        let new = TaskItem(
            id: "new", title: "Air", due: due, projectID: "renovation", createdAt: h.clock.now,
            serverFacts: TaskServerFacts(recurrence: rule))
        await #expect(throws: CommandError.unsupported("new", .readOnlyProject)) {
            try await repository.perform(.create(id: .generate(), task: new))
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await stored(h) == before)
    }

    @Test("A viewer is not asked about a rule or date they may not change", arguments: SeriesEdit.allCases)
    func viewerSeries(_ edit: SeriesEdit) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer, role: "viewer")
        let command = try edit.command(try await task(h, edit.taskID))
        await #expect(throws: CommandError.unsupported(edit.taskID, .readOnlyProject)) {
            try await repository.perform(command)
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await h.outbox().isEmpty)
    }

    /// One occurrence of a shared series has its own approval (LiveSharedOccurrenceApprovalTests).
    @Test("No approval of a change covers completing or reopening a series")
    func seriesCompletion() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let open = try await task(h, "weekly")
        let complete = Command.complete(open, at: h.clock.now)
        #expect(!SharedTextApproval.isSupported(complete, previous: open, user: Self.account.user))

        var done = open
        done.completedAt = Fixtures.referenceDate
        try await h.store.write { [done] tx in try tx.upsertTask(done) }
        let reopen = try #require(Command.uncomplete(done))
        await #expect(throws: CommandError.unsupported("weekly", .readOnlyProject)) {
            try await repository.perform(reopen)
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await h.outbox().isEmpty)
    }
}
#endif
