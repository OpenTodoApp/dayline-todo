#if canImport(CryptoKit)
import CryptoKit
import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync
import Testing

@testable import OpenTodoRepository

/// Issue #81: one queued op the encrypted transport cannot send holds back every later
/// change. Every write that would queue one is refused whole (``EncryptedWriteGuard``), and
/// what the transport does send is still written.
@Suite("LiveRepository: writes an encrypted account cannot send")
struct LiveEncryptedWriteGuardTests {
    private static let me: UserID = "u-me"
    private static let server = URL(string: "https://opentodo.example.com")!
    private static let account = SharedIntentAccount(accountID: "home", server: server, user: me.rawValue)
    private static let day = CalendarDay(year: 2026, month: 3, day: 13)
    /// Two shared projects: a member's (renovation) and the user's own (loft).
    private static let owners = ["renovation": ("editor", "u-alex"), "loft": ("owner", "u-me")]

    /// Confirms every request and keeps it.
    actor Asked: SharedDisclosureConfirming {
        private(set) var requests: [SharedDisclosureRequest] = []

        func confirm(_ request: SharedDisclosureRequest) async -> Bool {
            requests.append(request)
            return true
        }
    }

    // MARK: - Setup

    /// Personal (garden): `own` with a location reminder and a comment, `timed` with a
    /// relative and a deadline reminder, `series` that repeats, `binned` in the Trash.
    /// Shared: `theirs` and `call` (with a relative reminder) in renovation, `gone` in the
    /// Trash of it, `weekly` that repeats.
    private func session(_ kind: StoreKind = .inMemory, encrypted: Bool = true) async throws -> (
        Harness, LiveRepository, Asked
    ) {
        let h = try await Harness(kind, userID: Self.me)
        let server = h.server
        server.update {
            $0.memberships = Self.owners.sorted { $0.key < $1.key }.map { project, role in
                .object([
                    "projectId": .string(project), "role": .string(role.0), "ownerId": .string(role.1),
                    "members": .array([]),
                ])
            }
        }
        for (index, project) in ["garden", "loft", "renovation"].enumerated() {
            server.write("project", project, "name", .string(project.capitalized), ts: 1)
            server.write("project", project, "position", .number(Double(index + 1)), ts: 1)
        }
        for (section, project) in [("beds", "garden"), ("walls", "renovation")] {
            server.write("section", section, "name", .string(section.capitalized), ts: 1)
            server.write("section", section, "project_id", .string(project), ts: 1)
            server.write("section", section, "position", .number(1), ts: 1)
        }
        server.write("label", "home", "name", .string("Home"), ts: 1)
        let created = Fixtures.referenceDate
        let due = Due.floating(CalendarDay(year: 2026, month: 3, day: 12), hour: 9, minute: 30)
        server.seed(TaskItem(id: "own", title: "Dentist", projectID: "garden", createdAt: created))
        server.seed(
            TaskItem(
                id: "timed", title: "Call", due: due, deadline: CalendarDay(year: 2026, month: 3, day: 20),
                projectID: "garden", createdAt: created))
        server.seed(TaskItem(id: "series", title: "Water", due: due, projectID: "garden", createdAt: created))
        server.write("series", "recurrence", .string("every week"), ts: 1)
        server.seed(TaskItem(id: "binned", title: "Old", deletedAt: created, projectID: "garden", createdAt: created))
        server.seed(
            TaskItem(
                id: "theirs", title: "Paint", labelIDs: ["home"], projectID: "renovation", sectionID: "walls",
                createdAt: created))
        server.seed(TaskItem(id: "call", title: "Quote", due: due, projectID: "renovation", createdAt: created))
        server.seed(TaskItem(id: "weekly", title: "Air", due: due, projectID: "renovation", createdAt: created))
        server.write("weekly", "recurrence", .string("every week"), ts: 1)
        server.seed(
            TaskItem(id: "gone", title: "Sand", deletedAt: created, projectID: "renovation", createdAt: created))
        reminder(server, "arrive", on: "own", kind: "arrive", ["radius_m": .number(150)])
        reminder(server, "relative", on: "timed", kind: "relative", ["offset_minutes": .number(-15)])
        reminder(server, "deadline", on: "timed", kind: "deadline", ["offset_minutes": .number(0)])
        reminder(server, "shared", on: "call", kind: "relative", ["offset_minutes": .number(-15)])
        for task in ["own", "theirs"] {
            let fields: [(String, JSONValue)] = [
                ("task_id", .string(task)), ("author_id", .string(Self.me.rawValue)), ("body", .string("Note")),
                ("parent_id", .null), ("mentions", .array([])), ("created_at", .number(1_773_200_000_000)),
                ("edited_at", .null), ("deleted_at", .null),
            ]
            for (field, value) in fields { server.write("comment", "c-\(task)", field, value, ts: 1) }
        }
        await h.repository.refresh()
        try #require(try await h.repository.statusSnapshot().lastError == nil)
        try #require(try await h.outbox().isEmpty)
        if encrypted { try await encrypt(h) }
        let asked = Asked()
        let repository = LiveRepository(
            store: h.store, transport: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }), dayChanges: .never, userID: Self.me,
            disclosureGate: SharedDisclosureGate(
                accountID: Self.account.accountID, server: Self.server, user: Self.me.rawValue, presenter: asked))
        return (h, repository, asked)
    }

    private func reminder(
        _ server: FakeServer, _ id: String, on task: String, kind: String, _ fields: [String: JSONValue]
    ) {
        server.write("reminder", id, "task_id", .string(task), ts: 1)
        server.write("reminder", id, "kind", .string(kind), ts: 1)
        for (field, value) in fields.sorted(by: { $0.key < $1.key }) {
            server.write("reminder", id, field, value, ts: 1)
        }
    }

    /// Marks the account as the first verified encrypted exchange does.
    private func encrypt(_ h: Harness) async throws {
        try await h.store.write { tx in
            try tx.setSyncMetadata(Data(Self.me.rawValue.utf8), for: AccountIdentity.key)
            try tx.setSyncMetadata(Data([1]), for: AccountBoundDatabase.encryptionMarker)
        }
    }

    private func update(_ id: TaskID, _ changes: TaskChanges) -> Command {
        .update(id: .generate(), taskID: id, changes: changes)
    }

    /// Marks every queued op as handed to the network.
    private func attempt(_ h: Harness) async throws {
        try await h.store.write { tx in
            try tx.incrementAttempts(ofOps: tx.pendingOps(.all, limit: nil).map(\.id))
        }
    }

    // MARK: - What a refusal must leave alone, and what must still go out

    /// Everything a write could change.
    private struct Stored: Equatable, Sendable {
        var ops: [PendingOp]
        var intents: [SharedIntent]
        var registers: [FieldRegister]
        var tasks: [TaskItem?]
        var reminders: [Reminder]
        var comments: [TaskComment]
        var projects: [Project]
        var sections: [ProjectSection]
        var labels: [TaskLabel]
    }

    private func stored(_ h: Harness) async throws -> Stored {
        let ids: [TaskID] = ["own", "timed", "series", "binned", "theirs", "call", "weekly", "gone", "new"]
        return try await h.store.read { tx in
            Stored(
                ops: try tx.pendingOps(.all, limit: nil),
                intents: try SharedIntentLedger.intents(for: Self.account, in: tx),
                registers: try tx.fieldRegisters(),
                tasks: try ids.map { try tx.task($0) },
                reminders: try ids.flatMap { try tx.reminders(ofTask: $0) },
                comments: try ids.flatMap { try tx.comments(ofTask: $0) },
                projects: try tx.liveProjects(), sections: try tx.allSections(), labels: try tx.allLabels())
        }
    }

    /// The whole outbox as the encrypted transport sends it: placed, authorized and sealed
    /// by the parts that do so in a session. Throws, or records an issue, when it would be
    /// held back.
    @discardableResult
    private func sent(_ h: Harness) async throws -> [SyncOp] {
        let now = h.clock.now
        let observation = MembershipObservation(
            user: Self.me.rawValue,
            memberships: Self.owners.map { project, role in
                SyncResponse.Membership(projectId: project, role: role.0, ownerId: role.1)
            }, observedAt: now)
        return try await h.store.read { tx in
            let pending = try tx.pendingOps(.all, limit: nil)
            let device = try tx.syncCheckpoint().deviceID
            let ops = pending.compactMap { OutboxBatchPlanner.wireOp($0, deviceID: device) }
            #expect(ops.count == pending.count)
            let resolution = try EncryptedScopeResolver.resolve(
                ops, owner: Self.me.rawValue, evidence: StoreScopeEvidence(tx, pending: pending))
            #expect(resolution.blocked.isEmpty)
            let authorization = try SharedIntentLedger.authorize(
                ops, resolution: resolution, pending: pending, account: Self.account, observation: observation,
                now: now, in: tx)
            #expect(authorization.isAuthorized)
            let exchange = EncryptedExchange(cipher: try EncryptedContent(key: SymmetricKey(size: .bits256)))
            return try exchange.sending(
                SyncRequest(device: device, cursor: 0, ops: ops),
                scope: { authorization.exchangeScope(for: $0) }
            ).ops
        }
    }

    /// The queue is open after a refusal: an ordinary edit is still written and sent sealed.
    private func expectSafeTitle(_ h: Harness, _ repository: LiveRepository) async throws {
        let title = try #require(try await h.task("own")).title
        let edit = update("own", TaskChanges(title: .init(old: title, new: "Dentist at nine")))
        try await repository.perform(edit)
        #expect(try await h.task("own")?.title == "Dentist at nine")
        let ops = try await sent(h)
        let sealed = try #require(ops.first { $0.entityId == "own" && $0.field == "title" })
        guard case let .string(value) = sealed.value else {
            Issue.record("Expected a sealed title")
            return
        }
        #expect(value.hasPrefix("enc:v1:"))
    }

    // MARK: - Task commands

    /// Commands checked on both ordinary and encrypted accounts.
    enum Blocked: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case addReminder, changeReminder, dismissReminder, removeReminder
        case dueWithReminder, deadlineWithReminder
        case createRepeating, startRepeating, changeRepeat
        case addComment, reservedTitle
        case sharedForeignSection, sharedNewParent, sharedMixed, sharedRepeat
        case intoSharedParent

        var personal: Bool {
            switch self {
            case .addReminder, .changeReminder, .dismissReminder, .removeReminder, .dueWithReminder,
                .deadlineWithReminder, .createRepeating, .startRepeating, .changeRepeat, .addComment: true
            default: false
            }
        }

        var testDescription: String { rawValue }
    }

    private func make(_ blocked: Blocked, _ h: Harness) async throws -> (Command, UnsupportedWrite) {
        let now = h.clock.now
        let own = try #require(try await h.task("own"))
        let timed = try #require(try await h.task("timed"))
        let theirs = try #require(try await h.task("theirs"))
        let arrive = try #require(try await h.store.remindersSnapshot(of: "own").first)
        switch blocked {
        case .addReminder:
            return (.addLocationReminder(to: own, kind: .leave, at: now), .encryptedValue)
        case .changeReminder:
            return (try #require(Command.changeLocationReminder(arrive, radiusMeters: 500)), .encryptedValue)
        case .dismissReminder:
            return (try #require(Command.dismissReminder(arrive, at: now)), .encryptedValue)
        case .removeReminder:
            return (.removeReminder(arrive), .encryptedValue)
        case .dueWithReminder:
            return (
                update("timed", TaskChanges(due: .init(old: timed.due, new: .allDay(Self.day)))),
                .reminderNotRecomputable
            )
        case .deadlineWithReminder:
            return (try #require(Command.setDeadline(timed, to: Self.day)), .deadlineReminder)
        case .createRepeating:
            var task = TaskItem(id: "new", title: "Bins", due: .allDay(Self.day), createdAt: now)
            task.serverFacts.recurrence = "every week"
            return (.create(id: .generate(), task: task), .encryptedValue)
        case .startRepeating:
            let rule = try RepeatRule(parsing: "every week")
            return (try #require(Command.setRepeat(own, to: rule, today: Self.day)), .encryptedValue)
        case .changeRepeat:
            let series = try #require(try await h.task("series"))
            let rule = try RepeatRule(parsing: "every month")
            return (try #require(Command.setRepeat(series, to: rule, today: Self.day)), .encryptedValue)
        case .addComment:
            let add = Command.addComment(to: own, text: "Ask first", authorID: Self.me.rawValue, at: now)
            return (try #require(add), .encryptedValue)
        case .reservedTitle:
            // Not an encrypted value, but the transport refuses the prefix.
            return (update("own", TaskChanges(title: .init(old: own.title, new: "enc: cables"))), .encryptedValue)
        case .sharedForeignSection:
            // Order and section alone ask (LiveSharedPlacementApprovalTests.swift). This section
            // belongs to another project.
            let move = Command.move(theirs, to: TaskPlacement(projectID: "renovation", sectionID: "beds"))
            return (try #require(move), .readOnlyProject)
        case .sharedNewParent:
            let move = Command.move(theirs, to: TaskPlacement(projectID: "renovation", parentID: "call"))
            return (try #require(move), .readOnlyProject)
        case .sharedMixed:
            let changes = TaskChanges(
                title: .init(old: theirs.title, new: "Paint door"), position: .init(old: theirs.position, new: 5))
            return (update("theirs", changes), .readOnlyProject)
        case .sharedRepeat:
            // A rule alone asks (LiveSharedRepeatApprovalTests.swift), and so does the order; not both.
            let weekly = try #require(try await h.task("weekly"))
            let changes = TaskChanges(
                position: .init(old: weekly.position, new: 5),
                recurrence: .init(old: "every week", new: "every month"))
            return (update("weekly", changes), .readOnlyProject)
        case .intoSharedParent:
            // The parent alone leads into the shared project.
            let move = Command.move(own, to: TaskPlacement(projectID: own.projectID, parentID: "theirs"))
            return (try #require(move), .readOnlyProject)
        }
    }

    @Test(
        "A command that cannot be sent is refused whole, and the next title edit goes out",
        arguments: Blocked.allCases.filter { !$0.personal }, StoreKind.allCases)
    func refusedCommand(_ blocked: Blocked, kind: StoreKind) async throws {
        let (h, repository, asked) = try await session(kind)
        let (command, reason) = try await make(blocked, h)
        let before = try await stored(h)

        for _ in 0..<2 {
            await #expect(throws: CommandError.unsupported(command.taskID, reason)) {
                try await repository.perform(command)
            }
        }
        #expect(try await stored(h) == before)
        #expect(try await h.outbox().isEmpty)
        #expect(await asked.requests.isEmpty)
        await #expect(throws: CommandError.unknownCommand(command.id)) { try await repository.undo(command.id) }
        try await expectSafeTitle(h, repository)
    }

    @Test("An ordinary account still queues every one of these commands", arguments: Blocked.allCases)
    func ordinaryCommand(_ blocked: Blocked) async throws {
        let (h, repository, asked) = try await session(encrypted: false)
        let (command, _) = try await make(blocked, h)
        try await repository.perform(command)
        #expect(try await !h.store.pendingOps(.command(command.id), limit: nil).isEmpty)
        #expect(await asked.requests.isEmpty)
    }

    @Test(
        "A personal change and the title after it both pass encrypted sending",
        arguments: Blocked.allCases.filter(\.personal), StoreKind.allCases)
    func personalCommand(_ item: Blocked, kind: StoreKind) async throws {
        let (h, repository, asked) = try await session(kind)
        let (command, _) = try await make(item, h)
        try await repository.perform(command)
        let ops = try await sent(h)
        #expect(!ops.isEmpty)
        #expect(await asked.requests.isEmpty)
        if item == .addComment {
            let body = try #require(ops.first { $0.field == "body" })
            guard case .string(let value) = body.value else {
                Issue.record("Missing body")
                return
            }
            #expect(value.hasPrefix("enc:v1:"))
        }
        if item == .dueWithReminder || item == .deadlineWithReminder {
            #expect(ops.contains { $0.entity == "reminder" && $0.field == "fire_at" })
            #expect(ops.contains { $0.entity == "task" })
        }
        try await expectSafeTitle(h, repository)
    }

    @Test("A shared date and its personal reminder travel together with approval only for the task")
    func sharedDueWithReminder() async throws {
        let (h, repository, asked) = try await session()
        let call = try #require(try await h.task("call"))
        let command = update("call", TaskChanges(due: .init(old: call.due, new: .allDay(Self.day))))
        try await repository.perform(command)
        #expect(await asked.requests.count == 1)
        let ops = try await sent(h)
        #expect(ops.contains { $0.entity == "reminder" && $0.field == "fire_at" })
        #expect(ops.contains { $0.entity == "task" && $0.field == "due" })
        #expect(try await stored(h).intents.allSatisfy { $0.entity.kind == "task" && $0.entity.id == "call" })
    }

    // MARK: - Structure, day order, preferences, appends and Trash

    enum BlockedStructure: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case dayOrder, renameProject, archiveProject, deleteProject, subproject
        case createSection, renameSection, deleteSection, deleteLabel

        var testDescription: String { rawValue }

        var intent: StructureIntent {
            switch self {
            case .dayOrder: .placeInDayOrder("timed", .before("own"), shown: ["own", "timed"])
            case .renameProject: .editProject("loft", name: "Attic", color: nil)
            case .archiveProject: .archiveProject("loft")
            case .deleteProject: .deleteProject("loft")
            case .subproject: .createProject("new", name: "Roof", color: "#ef4444", parentID: "loft", workspaceID: nil)
            case .createSection: .createSection("new", projectID: "renovation", name: "Floor")
            case .renameSection: .renameSection("walls", name: "Ceiling")
            case .deleteSection: .deleteSection("walls")
            // Personal itself, but a shared task carries it.
            case .deleteLabel: .deleteLabel("home")
            }
        }

        /// Sent once the user confirms it (LiveSharedSectionApprovalTests.swift and
        /// LiveSharedProjectApprovalTests.swift).
        var asks: Bool {
            switch self {
            case .renameProject, .archiveProject, .createSection, .renameSection, .deleteSection: true
            default: false
            }
        }

        /// The role allows a sub-project of loft. It would lie in two projects.
        var refusal: StructureError { self == .subproject ? .unsupported : .notAllowed }
    }

    @Test(
        "A structure change that cannot be sent is refused whole",
        arguments: BlockedStructure.allCases.filter { $0 != .dayOrder && !$0.asks }, StoreKind.allCases)
    func refusedStructure(_ blocked: BlockedStructure, kind: StoreKind) async throws {
        let (h, repository, asked) = try await session(kind)
        let before = try await stored(h)
        await #expect(throws: blocked.refusal) {
            try await repository.perform(StructureCommand(blocked.intent))
        }
        #expect(await asked.requests.isEmpty)
        #expect(try await stored(h) == before)
        try await expectSafeTitle(h, repository)
    }

    @Test(
        "A change of a shared project or its sections is only queued with the approval it asks for",
        arguments: BlockedStructure.allCases.filter(\.asks), StoreKind.allCases)
    func confirmedStructure(_ change: BlockedStructure, kind: StoreKind) async throws {
        let (h, repository, asked) = try await session(kind)
        let id = try await repository.perform(StructureCommand(change.intent))
        #expect(await asked.requests.map(\.commandID) == [id])
        let after = try await stored(h)
        #expect(!after.ops.isEmpty && after.ops.allSatisfy { $0.commandID == id })
        #expect(Set(after.intents.map(\.opID)) == Set(after.ops.map(\.id.rawValue)))
        try await expectSafeTitle(h, repository)

        // The same change without a session that can ask is still refused whole.
        let (other, _, _) = try await session(kind)
        let plain = LiveRepository(
            store: other.store, transport: other.client, clock: other.clock.clock,
            calendar: Fixtures.referenceCalendar,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }), dayChanges: .never, userID: Self.me)
        let before = try await stored(other)
        await #expect(throws: StructureError.notAllowed) {
            try await plain.perform(StructureCommand(change.intent))
        }
        #expect(try await stored(other) == before)
    }

    @Test("An ordinary account still queues every one of these changes", arguments: BlockedStructure.allCases)
    func ordinaryStructure(_ blocked: BlockedStructure) async throws {
        let (h, repository, _) = try await session(encrypted: false)
        try await repository.perform(StructureCommand(blocked.intent))
        #expect(try await !h.outbox().isEmpty)
    }

    @Test("Unsent preferences coalesce across the upgrade and keep the latest values", arguments: StoreKind.allCases)
    func preferences(kind: StoreKind) async throws {
        let (h, repository, _) = try await session(kind, encrypted: false)
        try await repository.setKeepsOpenSubtasks(true)
        try await repository.setShowsOthersTasks(true)
        let queued = try await stored(h)
        try #require(queued.ops.count == 2)

        try await encrypt(h)
        try await repository.setKeepsOpenSubtasks(false)
        try await repository.setShowsOthersTasks(false)
        let latest = try await sent(h)
        #expect(latest.count == 2)
        #expect(latest.contains { $0.field == "complete_subtasks" && $0.value == .string("") })
        #expect(latest.contains { $0.field == "today_assignees" && $0.value == .string("mine") })
        try await repository.perform(StructureCommand(BlockedStructure.dayOrder.intent))
        #expect(try await sent(h).contains { $0.field == "today_manual_order" })
    }

    @Test("A note append is refused in a shared project only, where a restore from the Trash asks")
    func appendAndRestore() async throws {
        let (h, repository, asked) = try await session()
        let before = try await stored(h)
        await #expect(throws: NoteAppendError.notAllowed) {
            try await repository.appendToNote("theirs", text: "Two coats", appendID: UUID().uuidString.lowercased())
        }
        #expect(try await stored(h) == before)

        try await repository.appendToNote("own", text: "Bring the card", appendID: UUID().uuidString.lowercased())
        try await repository.restore(.task("binned"))
        #expect(try await h.task("binned")?.isDeleted == false)
        #expect(try await sent(h).count == 2)
        #expect(await asked.requests.isEmpty)

        try await repository.restore(.task("gone"))
        #expect(try await h.task("gone")?.isDeleted == false)
        #expect(await asked.requests.map(\.taskID) == ["gone"])
        #expect(try await stored(h).intents.map(\.entity.id) == ["gone"])
        #expect(try await sent(h).count == 3)

        let (ordinary, plain, _) = try await session(encrypted: false)
        try await plain.appendToNote("theirs", text: "Two coats", appendID: UUID().uuidString.lowercased())
        try await plain.restore(.task("gone"))
        #expect(try await ordinary.outbox().count == 2)
    }

    // MARK: - Moves across sharing scopes

    /// ``LiveSharedProjectMoveTests`` has the move in an unlocked session.
    @Test("Without an unlocked session, a move between two shared projects is refused before anyone is asked")
    func betweenSharedProjects() async throws {
        let (h, repository, asked) = try await session()
        let theirs = try #require(try await h.task("theirs"))
        let move = try #require(Command.move(theirs, toProject: "loft"))
        let before = try await stored(h)
        await #expect(throws: StructureError.cannotMoveTask) { try await repository.perform(move) }
        #expect(await asked.requests.isEmpty)
        #expect(try await stored(h) == before)
        #expect(await repository.replacement(of: "theirs") == nil)
    }

    @Test("Repeating and plain tasks can both move out of a shared project")
    func outOfSharedProject() async throws {
        let (h, repository, asked) = try await session()
        let weekly = try #require(try await h.task("weekly"))
        let move = try #require(Command.move(weekly, toProject: "garden"))
        try await repository.perform(move)
        #expect(try await h.task("weekly")?.isDeleted == true)
        #expect(try await sent(h).contains { $0.field == "recurrence" && $0.value == .string("every week") })

        let theirs = try #require(try await h.task("theirs"))
        try await repository.perform(try #require(Command.move(theirs, toProject: "garden")))
        #expect(try await h.task("theirs")?.isDeleted == true)
        #expect(await asked.requests.isEmpty)
        try await sent(h)
    }

    // MARK: - Undo

    @Test("Undo of a sent stop uploads the original rule", arguments: StoreKind.allCases)
    func undoStoppedRepeat(kind: StoreKind) async throws {
        let (h, repository, _) = try await session(kind)
        let series = try #require(try await h.task("series"))
        let stop = try await repository.perform(
            try #require(Command.setRepeat(series, to: nil, today: Self.day)))
        #expect(try await sent(h).map(\.field) == ["recurrence"])
        try await attempt(h)
        try await repository.undo(stop)
        #expect(try await h.task("series")?.serverFacts.recurrence == "every week")
        #expect(try await sent(h).contains { $0.field == "recurrence" && $0.value == .string("every week") })
        try await expectSafeTitle(h, repository)
    }

    @Test("Undo of an unsent stop of a series still drops it", arguments: StoreKind.allCases)
    func undoUnsentStop(kind: StoreKind) async throws {
        let (h, repository, _) = try await session(kind)
        let series = try #require(try await h.task("series"))
        let stop = try await repository.perform(
            try #require(Command.setRepeat(series, to: nil, today: Self.day)))
        try await repository.undo(stop)
        #expect(try await h.outbox().isEmpty)
        #expect(try await h.task("series")?.serverFacts.recurrence == "every week")
    }

    // MARK: - What stays possible

    @Test("Every personal edit and its undo are written and can be sent", arguments: StoreKind.allCases)
    func personalEdits(kind: StoreKind) async throws {
        let (h, repository, asked) = try await session(kind)
        let now = h.clock.now
        let own = try #require(try await h.task("own"))
        let comment = try #require(try await h.store.commentsSnapshot(of: "own").first)
        let planned = TaskItem(
            id: "planned", title: "Prune", notes: "Roses", due: .allDay(Self.day), deadline: Self.day,
            labelIDs: ["home"], projectID: "garden", createdAt: now)
        var commands: [Command] = []
        for task in [
            TaskItem(id: "inbox", title: "Milk", createdAt: now), planned,
            TaskItem(id: "child", title: "Card", parentID: "own", createdAt: now),
        ] {
            commands.append(.create(id: .generate(), task: task))
        }
        commands.append(update("own", TaskChanges(title: .init(old: own.title, new: "Doctor"))))
        commands.append(update("own", TaskChanges(notes: .init(old: own.notes, new: "Bring the card"))))
        // A location reminder does not follow the date.
        commands.append(update("own", TaskChanges(due: .init(old: own.due, new: .allDay(Self.day)))))
        commands.append(update("own", TaskChanges(priority: .init(old: own.priority, new: 1))))
        commands.append(update("own", TaskChanges(labelIDs: .init(old: own.labelIDs, new: ["home"]))))
        commands.append(update("own", TaskChanges(position: .init(old: own.position, new: 5))))
        commands.append(update("own", TaskChanges(start: .init(old: own.start, new: .someday))))
        let week = TimeSector.week(containing: Self.day)
        commands.append(update("own", TaskChanges(sector: .init(old: own.sector, new: week))))
        commands.append(try #require(Command.setDeadline(own, to: Self.day)))
        commands.append(try #require(Command.setEvening(own, to: true)))
        commands.append(try #require(Command.setPartOfDay(own, to: .morning)))
        commands.append(try #require(Command.setLocation(own, to: TaskLocation(name: "Practice"))))
        commands.append(try #require(Command.move(own, toProject: nil)))
        let section = TaskPlacement(projectID: "garden", sectionID: "beds")
        commands.append(try #require(Command.move(own, to: section)))
        commands.append(.complete(own, at: now))
        commands.append(.deleteComment(comment))
        commands.append(.delete(own))
        for command in commands {
            try await repository.perform(command)
            try await sent(h)
            try await attempt(h)
            try await repository.undo(command.id)
            try await sent(h)
            try await attempt(h)
        }
        #expect(await asked.requests.isEmpty)
    }

    @Test("Every personal project, section and label change and its undo can be sent", arguments: StoreKind.allCases)
    func personalStructure(kind: StoreKind) async throws {
        let (h, repository, _) = try await session(kind)
        let intents: [StructureIntent] = [
            .createProject("shed", name: "Shed", color: "#ef4444", parentID: "garden", workspaceID: nil),
            .editProject("garden", name: "Allotment", color: "#3b82f6"),
            .createSection("pots", projectID: "garden", name: "Pots"),
            .renameSection("beds", name: "Raised beds"),
            .deleteSection("beds"),
            .createLabel("errand", name: "Errand", color: nil, workspaceID: nil),
            .editLabel("home", name: "House", color: nil),
            .archiveProject("garden"),
            .deleteProject("garden"),
        ]
        for intent in intents {
            let id = try await repository.perform(StructureCommand(intent))
            try await sent(h)
            try await attempt(h)
            try await repository.undo(id)
            try await sent(h)
            try await attempt(h)
        }
    }

    /// The planning fields, labels, location, assignee, subtasks and comments are in
    /// ``LiveSharedEditApprovalTests``.
    @Test("A confirmed shared edit, completion and creation and their undo can still be sent")
    func confirmedSharedEdits() async throws {
        let (h, repository, asked) = try await session()
        let theirs = try #require(try await h.task("theirs"))
        let changes = TaskChanges(
            title: .init(old: theirs.title, new: "Paint door"), due: .init(old: nil, new: .allDay(Self.day)))
        let commands: [Command] = [
            update("theirs", changes),
            .complete(theirs, at: h.clock.now),
            .create(
                id: .generate(),
                task: TaskItem(id: "new", title: "Primer", projectID: "renovation", createdAt: h.clock.now)),
        ]
        for command in commands {
            try await repository.perform(command)
            try await sent(h)
            try await attempt(h)
            try await repository.undo(command.id)
            try await sent(h)
            try await attempt(h)
        }
        #expect(await !asked.requests.isEmpty)
    }

    @Test("A note too large to send is still written: it has its own review")
    func oversizedNote() async throws {
        let (h, repository, _) = try await session()
        let huge = String(repeating: "abcde", count: 11_000)
        try await repository.perform(update("own", TaskChanges(notes: .init(old: nil, new: huge))))
        #expect(try await h.outbox().map(\.field) == ["description"])
        #expect(try await h.task("own")?.notes == huge)
    }

    // MARK: - Writes without a screen

    @Test("The Watch cannot change a shared task, and the refusal is final", arguments: StoreKind.allCases)
    func watch(kind: StoreKind) async throws {
        let (h, repository, asked) = try await session(kind)
        let theirs = try #require(try await h.task("theirs"))
        let own = try #require(try await h.task("own"))
        let before = try await stored(h)
        let command = Command.complete(theirs, at: h.clock.now)
        for _ in 0..<2 {
            await #expect(throws: WatchCommandRefusal.self) { try await repository.performFromWatch(command) }
        }
        #expect(try await stored(h) == before)
        #expect(await asked.requests.isEmpty)

        #expect(try await repository.performFromWatch(.complete(own, at: h.clock.now)))
        #expect(try await h.task("own")?.isCompleted == true)
        try await sent(h)
    }

    @Test("A stored date is repaired together with its reminder", arguments: [true, false])
    func dateRepair(encrypted: Bool) async throws {
        let (h, repository, _) = try await session(encrypted: encrypted)
        // Today, 16 December 2026, as a device set to the Buddhist calendar stored it.
        let wrong = Due.allDay(CalendarDay(year: 2569, month: 12, day: 16))
        h.server.write("timed", "due", .object(["date": .string("2569-12-16")]), ts: 50)
        await h.repository.refresh()
        try #require(try await h.task("timed")?.due == wrong)
        let report = try #require(try await repository.repairStoredDatesOnce())
        #expect(report.repaired.map(\.taskID) == ["timed"])
        #expect(try await h.outbox().contains { $0.entity == .reminder("relative") })
        if encrypted { try await sent(h) }
    }
}
#endif
