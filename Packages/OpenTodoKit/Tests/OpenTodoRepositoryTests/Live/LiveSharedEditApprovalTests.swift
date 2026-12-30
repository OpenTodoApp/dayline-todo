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

/// Issue #81: task fields, subtasks and comments in a shared project of an encrypted account.
/// Each change is asked about once, with exactly what is sent; only its own ops are recorded.
/// Anything declined, changed or not wholly in the shared project writes nothing. Repeat rules
/// and the dates of a series are in LiveSharedRepeatApprovalTests.swift, deletions and the Trash in
/// LiveSharedDeletionApprovalTests.swift, the order and section of a task in
/// LiveSharedPlacementApprovalTests.swift, the project's sections in LiveSharedSectionApprovalTests.swift,
/// the project itself in LiveSharedProjectApprovalTests.swift.
@Suite("LiveRepository: approved edits, subtasks and comments in shared projects")
struct LiveSharedEditApprovalTests {
    private static let me: UserID = "u-me"
    private static let server = URL(string: "https://opentodo.example.com")!
    static let account = SharedIntentAccount(accountID: "home", server: server, user: me.rawValue)
    static let day = CalendarDay(year: 2026, month: 3, day: 13)

    /// Answers with `answer` and keeps every request.
    actor Confirmer: SharedDisclosureConfirming {
        private(set) var requests: [SharedDisclosureRequest] = []
        private let answer: @Sendable (SharedDisclosureRequest) async -> Bool

        init(_ answer: @escaping @Sendable (SharedDisclosureRequest) async -> Bool = { _ in true }) {
            self.answer = answer
        }

        func confirm(_ request: SharedDisclosureRequest) async -> Bool {
            requests.append(request)
            return await answer(request)
        }
    }

    // MARK: - Setup

    /// Personal (garden): `own`. Shared (renovation, owned by Alex): `theirs` with the label
    /// `home` and a duration of 30 minutes, two comments (`mine` by the user, `alexs` by Alex) and a live subtask `prime`,
    /// `gone` in the Trash, and `weekly`, a series with a deadline, a start date and a relative reminder of the user.
    /// `loft` is another shared project.
    func session(
        _ confirmer: Confirmer, role: String = "editor", kind: StoreKind = .inMemory, defaults: Bool = false
    ) async throws -> (Harness, LiveRepository) {
        let h = try await Harness(kind, userID: Self.me)
        let server = h.server
        if defaults {
            server.write("user_prefs", "me", "reminder_default_timed", .string("0"), ts: 1)
            server.write("user_prefs", "me", "reminder_default_dated", .string("-15"), ts: 1)
        }
        server.update { $0.memberships = Self.memberships(role: role) }
        for (index, project) in ["garden", "loft", "renovation"].enumerated() {
            server.write("project", project, "name", .string(project.capitalized), ts: 1)
            server.write("project", project, "position", .number(Double(index + 1)), ts: 1)
        }
        for label in ["home", "urgent"] {
            server.write("label", label, "name", .string(label.capitalized), ts: 1)
        }
        let created = Fixtures.referenceDate
        for task in [
            TaskItem(id: "own", title: "Dentist", projectID: "garden", createdAt: created),
            TaskItem(
                id: "theirs", title: "Paint", estimateMinutes: 30, labelIDs: ["home"], projectID: "renovation",
                createdAt: created),
            TaskItem(id: "prime", title: "Prime", projectID: "renovation", parentID: "theirs", createdAt: created),
            TaskItem(id: "gone", title: "Sand", deletedAt: created, projectID: "renovation", createdAt: created),
            TaskItem(id: "elsewhere", title: "Beams", projectID: "loft", createdAt: created),
            TaskItem(
                id: "weekly", title: "Air",
                due: .floating(CalendarDay(year: 2026, month: 3, day: 12), hour: 9, minute: 30),
                deadline: CalendarDay(year: 2026, month: 3, day: 14),
                start: .date(CalendarDay(year: 2026, month: 3, day: 10)), projectID: "renovation", createdAt: created),
        ] {
            server.seed(task)
        }
        server.write("weekly", "recurrence", .string("every week"), ts: 1)
        for (field, value) in [
            ("task_id", JSONValue.string("weekly")), ("kind", .string("relative")), ("offset_minutes", .number(-15)),
        ] {
            server.write("reminder", "air", field, value, ts: 1)
        }
        for (comment, author) in [("mine", "u-me"), ("alexs", "u-alex")] {
            let fields: [(String, JSONValue)] = [
                ("task_id", .string("theirs")), ("author_id", .string(author)), ("body", .string("Note by \(author)")),
                ("parent_id", .null), ("mentions", .array([])), ("created_at", .number(1_773_200_000_000)),
                ("edited_at", .null), ("deleted_at", .null),
            ]
            for (field, value) in fields { server.write("comment", comment, field, value, ts: 1) }
        }
        await h.repository.refresh()
        try #require(try await h.repository.statusSnapshot().lastError == nil)
        try await h.store.write { tx in
            try tx.setSyncMetadata(Data(Self.me.rawValue.utf8), for: AccountIdentity.key)
            try tx.setSyncMetadata(Data([1]), for: AccountBoundDatabase.encryptionMarker)
        }
        let repository = LiveRepository(
            store: h.store, transport: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }), dayChanges: .never, userID: Self.me,
            disclosureGate: SharedDisclosureGate(
                accountID: Self.account.accountID, server: Self.server, user: Self.me.rawValue, presenter: confirmer))
        return (h, repository)
    }

    private static func memberships(role: String) -> [JSONValue] {
        ["renovation", "loft"].map { project in
            .object([
                "projectId": .string(project), "role": .string(role), "ownerId": .string("u-alex"),
                "members": .array([
                    .object(["userId": .string("u-alex"), "name": .string("Alex"), "role": .string("owner")]),
                    .object(["userId": .string("u-me"), "name": .string("Robin"), "role": .string(role)]),
                ]),
            ])
        }
    }

    private func theirs(_ h: Harness) async throws -> TaskItem { try #require(try await h.task("theirs")) }

    private func comment(_ h: Harness, _ id: CommentID) async throws -> TaskComment {
        try #require(try await h.store.commentsSnapshot(of: "theirs").first { $0.id == id })
    }

    func intents(_ h: Harness) async throws -> [SharedIntent] {
        try await h.store.read { tx in try SharedIntentLedger.intents(for: Self.account, in: tx) }
    }

    /// Marks every op of `command` as handed to the network.
    func attempt(_ h: Harness, _ command: CommandID) async throws {
        try await h.store.write { tx in
            try tx.incrementAttempts(ofOps: tx.pendingOps(.command(command), limit: nil).map(\.id))
        }
    }

    /// The whole outbox as the encrypted transport sends it, with fresh memberships.
    @discardableResult
    func sent(_ h: Harness, role: String = "editor") async throws -> [SyncOp] {
        let now = h.clock.now
        let observation = MembershipObservation(
            user: Self.me.rawValue,
            memberships: ["renovation", "loft"].map {
                SyncResponse.Membership(projectId: $0, role: role, ownerId: "u-alex")
            }, observedAt: now)
        return try await h.store.read { tx in
            let pending = try tx.pendingOps(.all, limit: nil)
            let device = try tx.syncCheckpoint().deviceID
            let ops = pending.compactMap { OutboxBatchPlanner.wireOp($0, deviceID: device) }
            let resolution = try EncryptedScopeResolver.resolve(
                ops, owner: Self.me.rawValue, evidence: StoreScopeEvidence(tx, pending: pending))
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

    /// Everything a refused change must leave alone.
    struct Stored: Equatable, Sendable {
        var ops: [PendingOp]
        var intents: [SharedIntent]
        var tasks: [TaskItem?]
        var comments: [TaskComment]
    }

    func stored(_ h: Harness) async throws -> Stored {
        try await h.store.read { tx in
            Stored(
                ops: try tx.pendingOps(.all, limit: nil),
                intents: try SharedIntentLedger.intents(for: Self.account, in: tx),
                tasks: try ["own", "theirs", "prime", "gone", "new", "weekly"].map { try tx.task(TaskID($0)) },
                comments: try tx.comments(ofTask: "theirs"))
        }
    }

    // MARK: - Fields

    enum Edit: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case labels, noLabels, deadline, start, someday, evening, morning, sector, location, assignMe, assignAlex
        case duration, noDuration

        var testDescription: String { rawValue }

        /// The fields the edit writes.
        var fields: Set<String> {
            switch self {
            case .labels, .noLabels: ["labels"]
            case .deadline: ["deadline"]
            case .start, .someday: ["start"]
            case .evening, .morning: ["evening", "day_part"]
            case .sector: ["sector"]
            case .location: ["location"]
            case .assignMe, .assignAlex: ["assignee_id"]
            case .duration, .noDuration: ["estimate_minutes"]
            }
        }

        var names: SharedDisclosureRequest.Names {
            switch self {
            case .labels: .init(labels: ["Home", "Urgent"])
            case .assignMe: .init(assignee: "Robin")
            case .assignAlex: .init(assignee: "Alex")
            default: .init()
            }
        }

        func command(_ task: TaskItem) -> Command? {
            switch self {
            case .labels: update(task, TaskChanges(labelIDs: .init(old: task.labelIDs, new: ["home", "urgent"])))
            case .noLabels: update(task, TaskChanges(labelIDs: .init(old: task.labelIDs, new: [])))
            case .deadline: Command.setDeadline(task, to: LiveSharedEditApprovalTests.day)
            case .start: Command.setStart(task, to: .date(LiveSharedEditApprovalTests.day))
            case .someday: Command.setStart(task, to: .someday)
            case .evening: Command.setEvening(task, to: true)
            case .morning: Command.setPartOfDay(task, to: .morning)
            case .sector:
                update(
                    task,
                    TaskChanges(
                        sector: .init(old: task.sector, new: .week(containing: LiveSharedEditApprovalTests.day))))
            case .location: Command.setLocation(task, to: TaskLocation(name: "Shop", address: "Main Street 1"))
            case .assignMe: Command.assign(task, to: LiveSharedEditApprovalTests.me)
            case .assignAlex: Command.assign(task, to: "u-alex")
            case .duration: Command.setEstimate(task, to: 90)
            case .noDuration: Command.setEstimate(task, to: nil)
            }
        }

        private func update(_ task: TaskItem, _ changes: TaskChanges) -> Command {
            .update(id: .generate(), taskID: task.id, changes: changes)
        }
    }

    @Test(
        "A field of a shared task is asked about once, recorded alone and sent; its undo asks again",
        arguments: Edit.allCases)
    func approvedField(_ edit: Edit) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let before = try await theirs(h)
        let command = try #require(edit.command(before))
        try await repository.perform(command)

        let request = try #require(await confirmer.requests.first)
        #expect(request.operation == .editTaskText(notes: nil))
        #expect(request.commandID == command.id && request.taskID == "theirs" && request.title == "Paint")
        #expect(request.destinationProjectID == "renovation" && request.ownerID == "u-alex")
        #expect(Set(request.contentRevision.map(\.field)) == edit.fields)
        #expect(request.contentRevision.allSatisfy { $0.entity == .task && $0.previous != nil })
        #expect(request.names == edit.names)
        let ops = try await h.outbox()
        #expect(Set(ops.map(\.field)) == edit.fields)
        #expect(ops.allSatisfy { $0.entity == .task("theirs") })
        let recorded = try await intents(h)
        #expect(Set(recorded.map(\.opID)) == Set(ops.map(\.id.rawValue)))
        #expect(recorded.allSatisfy { $0.origin == .shared && $0.projectID == "renovation" })
        #expect(try await sent(h).count == ops.count)

        try await attempt(h, command.id)
        let undo = try await repository.undo(command.id)
        let requests = await confirmer.requests
        #expect(requests.count == 2 && requests.last?.commandID == undo)
        var after = try await theirs(h)
        after.syncState = before.syncState
        #expect(after == before)
        try await sent(h)
    }

    @Test("Undo of an unsent field edit drops it locally, with its approval", arguments: Edit.allCases)
    func unsentField(_ edit: Edit) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let command = try #require(edit.command(try await theirs(h)))
        try await repository.perform(command)
        try await repository.undo(command.id)
        #expect(await confirmer.requests.count == 1)
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
    }

    @Test("Declining a field edit writes nothing", arguments: Edit.allCases)
    func declinedField(_ edit: Edit) async throws {
        let (h, repository) = try await session(Confirmer { _ in false })
        let before = try await stored(h)
        let command = try #require(edit.command(try await theirs(h)))
        await #expect(throws: SharedDisclosureError.declined) { try await repository.perform(command) }
        #expect(try await stored(h) == before)
    }

    enum Unnamed: String, CaseIterable, Sendable { case label, assignee, staleLabels }

    @Test("A value nobody could name to the user is refused before asking", arguments: Unnamed.allCases)
    func unnamedValue(_ unnamed: Unnamed) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let before = try await stored(h)
        let changes =
            switch unnamed {
            case .label: TaskChanges(labelIDs: .init(old: ["home"], new: ["home", "unknown"]))
            case .assignee: TaskChanges(assignee: .init(old: nil, new: "u-stranger"))
            case .staleLabels: TaskChanges(labelIDs: .init(old: [], new: ["urgent"]))
            }
        await #expect(throws: SharedDisclosureError.changed) {
            try await repository.perform(.update(id: .generate(), taskID: "theirs", changes: changes))
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await stored(h) == before)
    }

    enum Meanwhile: String, CaseIterable, Sendable {
        case labelRenamed, labelsChanged, memberRenamed, ownerChanged, projectPrivate, account
    }

    @Test("What changes while the user is asked refuses the edit", arguments: Meanwhile.allCases)
    func changedWhileAsked(_ meanwhile: Meanwhile) async throws {
        let box = StoreBox()
        let confirmer = Confirmer { _ in
            guard let store = box.store else { return false }
            try? await store.write { tx in try Self.change(meanwhile, in: tx) }
            return true
        }
        let (h, repository) = try await session(confirmer)
        box.store = h.store
        let changes = TaskChanges(
            labelIDs: .init(old: ["home"], new: ["home", "urgent"]), assignee: .init(old: nil, new: "u-alex"))
        await #expect(throws: SharedDisclosureError.changed) {
            try await repository.perform(.update(id: .generate(), taskID: "theirs", changes: changes))
        }
        #expect(await confirmer.requests.count == 1)
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
        #expect(try await h.task("theirs")?.assigneeID == nil)
    }

    private static func change(_ meanwhile: Meanwhile, in tx: any LocalStoreTransaction) throws {
        var memberships = try TeamDirectory.read(tx)
        let index = try #require(memberships.firstIndex { $0.projectID == "renovation" })
        switch meanwhile {
        case .labelRenamed:
            var label = try #require(try tx.label("urgent"))
            label.name = "Later"
            try tx.upsertLabel(label)
        case .labelsChanged:
            var task = try #require(try tx.task("theirs"))
            task.labelIDs = []
            try tx.upsertTask(task)
        case .memberRenamed:
            let member = try #require(memberships[index].members.firstIndex { $0.id == "u-alex" })
            memberships[index].members[member].name = "Sam"
        case .ownerChanged: memberships[index].ownerID = "u-sam"
        case .projectPrivate: memberships.remove(at: index)
        case .account: try tx.setSyncMetadata(Data("u-other".utf8), for: AccountIdentity.key)
        }
        try tx.setSyncMetadata(JSONCoding.encode(memberships), for: "memberships")
    }

    @Test("A viewer is not asked about a task edit they may not make")
    func viewerEdit() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer, role: "viewer")
        let command = try #require(Edit.deadline.command(try await theirs(h)))
        await #expect(throws: CommandError.unsupported("theirs", .readOnlyProject)) {
            try await repository.perform(command)
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await h.outbox().isEmpty)
    }

    @Test("A new shared task is asked about with its plan, labels, location and assignee")
    func plannedCreation() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let task = TaskItem(
            id: "new", title: "Primer", deadline: Self.day, start: .someday, estimateMinutes: 45,
            labelIDs: ["urgent"], location: TaskLocation(name: "Shop"), projectID: "renovation",
            assigneeID: "u-alex", createdAt: h.clock.now)
        let id = try await repository.perform(.create(id: .generate(), task: task))
        let request = try #require(await confirmer.requests.first)
        #expect(request.operation == .createSharedTask(notes: nil))
        #expect(request.names == .init(labels: ["Urgent"], assignee: "Alex"))
        let fields = Set(request.contentRevision.map(\.field))
        #expect(fields.isSuperset(of: ["deadline", "start", "labels", "location", "assignee_id"]))
        #expect(
            request.contentRevision.first { $0.field == "estimate_minutes" }
                == FieldWrite(.task, "new", "estimate_minutes", .json(Data("45".utf8)), previous: nil))
        #expect(Set(try await h.outbox().map(\.field)) == fields)
        #expect(try await sent(h).first { $0.field == "estimate_minutes" }?.value == .number(45))

        // Taken back after sending, and brought back only after asking again.
        try await attempt(h, id)
        let undo = try await repository.undo(id)
        #expect(await confirmer.requests.count == 1)
        #expect(try await h.task("new")?.isDeleted == true)
        try await repository.undo(undo)
        #expect(await confirmer.requests.count == 2)
        #expect(try await h.task("new")?.isDeleted == false)
        #expect(try await h.task("new")?.estimateMinutes == 45)
        try await sent(h)
    }

    // MARK: - Durations

    @Test(
        "The shortest, the longest and no duration are asked about and sent as they are",
        arguments: [1, 10_080, nil] as [Int?])
    func durationLimits(minutes: Int?) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let command = try #require(Command.setEstimate(try await theirs(h), to: minutes))
        try await repository.perform(command)
        let json = Data((minutes.map { "\($0)" } ?? "null").utf8)
        let wire: JSONValue = minutes.map { .number(Double($0)) } ?? .null
        #expect(
            await confirmer.requests.map(\.contentRevision) == [
                [FieldWrite(.task, "theirs", "estimate_minutes", .json(json), previous: .json(Data("30".utf8)))]
            ])
        #expect(try await sent(h).map(\.value) == [wire])
        #expect(try await theirs(h).estimateMinutes == minutes)
    }

    @Test("A duration the server would refuse is refused before asking", arguments: [-1, 0, 10_081])
    func invalidDuration(minutes: Int) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let before = try await stored(h)
        let command = try #require(Command.setEstimate(try await theirs(h), to: minutes))
        await #expect(throws: CommandError.unsupported("theirs", .invalidEstimate)) {
            try await repository.perform(command)
        }
        let task = TaskItem(
            id: "new", title: "Primer", estimateMinutes: minutes, projectID: "renovation", createdAt: h.clock.now)
        await #expect(throws: CommandError.unsupported("new", .invalidEstimate)) {
            try await repository.perform(.create(id: .generate(), task: task))
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await stored(h) == before)
    }

    @Test(
        "Default reminders stay personal when scheduling an encrypted account's tasks",
        arguments: [false, true], [false, true])
    func personalDefault(shared: Bool, creating: Bool) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer, defaults: true)
        let due = Due.floating(Self.day, hour: 14)
        let id: TaskID = creating ? "new" : (shared ? "theirs" : "own")
        let command: Command
        if creating {
            let task = TaskItem(
                id: id, title: "Primer", due: due,
                projectID: shared ? "renovation" : "garden", createdAt: h.clock.now)
            command = .create(id: .generate(), task: task)
        } else {
            let before = try #require(try await h.task(id))
            var edited = before
            edited.due = due
            command = try #require(Command.update(before, to: edited))
        }
        try await repository.perform(command)
        let reminders = try await h.store.remindersSnapshot(of: id)
        try #require(reminders.count == 1)
        #expect(reminders.first?.offsetMinutes == 0)
        #expect(await confirmer.requests.count == (shared ? 1 : 0))
        let wire = try await sent(h)
        #expect(wire.contains { $0.entity == "reminder" && $0.field == "task_id" })
        let taskOps = try await h.outbox().filter { $0.entity == .task(id) }
        #expect(Set(try await intents(h).map(\.opID)) == Set(shared ? taskOps.map(\.id.rawValue) : []))

        if creating && shared {
            try await attempt(h, command.id)
            let undo = try await repository.undo(command.id)
            try await repository.undo(undo)
            #expect(try await h.store.remindersSnapshot(of: id) == reminders)
            #expect(await confirmer.requests.count == 2)
            _ = try await sent(h)
        } else if !creating {
            try await attempt(h, command.id)
            try await repository.undo(command.id)
            #expect(try await h.store.remindersSnapshot(of: id).isEmpty)
            _ = try await sent(h)
        }
    }

    @Test("Redo refuses a changed personal reminder even when its ID still matches")
    func changedDefaultBlocksRedo() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer, defaults: true)
        let task = TaskItem(
            id: "new", title: "Primer", due: .floating(Self.day, hour: 14),
            projectID: "renovation", createdAt: h.clock.now)
        let command = Command.create(id: .generate(), task: task)
        try await repository.perform(command)
        try await attempt(h, command.id)
        let undo = try await repository.undo(command.id)
        try await h.store.write { tx in
            var reminder = try #require(try tx.reminders(ofTask: task.id).first)
            reminder.offsetMinutes = -30
            try tx.upsertReminder(reminder)
        }
        let before = try await stored(h)
        await #expect(throws: SharedDisclosureError.changed) { try await repository.undo(undo) }
        #expect(await confirmer.requests.count == 1)
        #expect(try await stored(h) == before)
    }

    @Test("An encrypted shared task can switch between timed and all-day defaults")
    func switchDefault() async throws {
        let (h, repository) = try await session(Confirmer(), defaults: true)
        let before = try await theirs(h)
        var edited = before
        edited.due = .allDay(Self.day)
        let first = try #require(Command.update(before, to: edited))
        try await repository.perform(first)
        let dated = try await theirs(h)
        edited = dated
        edited.due = .floating(Self.day, hour: 14)
        try await repository.perform(try #require(Command.update(dated, to: edited)))
        #expect(try await h.store.remindersSnapshot(of: before.id).map(\.offsetMinutes) == [0])
        _ = try await sent(h)
    }

    @Test("A new time and duration are one question, and taking them back is another")
    func timeAndDuration() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let before = try await theirs(h)
        var edited = before
        edited.due = .floating(Self.day, hour: 14)
        edited.estimateMinutes = 90
        let command = try #require(Command.update(before, to: edited))
        try await repository.perform(command)
        #expect(
            await confirmer.requests.map { Set($0.contentRevision.map(\.field)) } == [["due", "estimate_minutes"]])
        #expect(try await intents(h).count == 2)
        #expect(try await sent(h).first { $0.field == "estimate_minutes" }?.value == .number(90))

        try await attempt(h, command.id)
        try await repository.undo(command.id)
        #expect(await confirmer.requests.count == 2)
        let after = try await theirs(h)
        #expect(after.due == nil && after.estimateMinutes == 30)
        #expect(try await sent(h).last { $0.field == "estimate_minutes" }?.value == .number(30))
    }

    @Test("A duration doesn't carry a change along that has no approval of its own")
    func durationWithOrder() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let before = try await stored(h)
        let task = try await theirs(h)
        let changes = TaskChanges(
            position: .init(old: task.position, new: 5), estimateMinutes: .init(old: 30, new: 90))
        await #expect(throws: CommandError.unsupported("theirs", .readOnlyProject)) {
            try await repository.perform(.update(id: .generate(), taskID: "theirs", changes: changes))
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await stored(h) == before)
    }

    @Test("A duration changed elsewhere refuses the edit, before or while the user is asked", arguments: [true, false])
    func staleDuration(whileAsked: Bool) async throws {
        let box = StoreBox()
        let confirmer = Confirmer { _ in
            guard let store = box.store else { return false }
            try? await store.write { tx in
                var task = try #require(try tx.task("theirs"))
                task.estimateMinutes = 60
                try tx.upsertTask(task)
            }
            return true
        }
        let (h, repository) = try await session(confirmer)
        box.store = h.store
        let old = whileAsked ? 30 : 15
        await #expect(throws: SharedDisclosureError.changed) {
            try await repository.perform(
                .update(
                    id: .generate(), taskID: "theirs",
                    changes: TaskChanges(estimateMinutes: .init(old: old, new: 90))))
        }
        #expect(await confirmer.requests.count == (whileAsked ? 1 : 0))
        #expect(try await theirs(h).estimateMinutes == (whileAsked ? 60 : 30))
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
    }

    // MARK: - Subtasks

    private func subtask(_ h: Harness, project: ProjectID? = "renovation", parent: TaskID) -> TaskItem {
        TaskItem(id: "new", title: "Sand", notes: "120", projectID: project, parentID: parent, createdAt: h.clock.now)
    }

    @Test("A subtask of a shared task is asked about under its parent, and undone and redone", arguments: [1, 2])
    func approvedSubtask(depth: Int) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let parent: TaskID = depth == 1 ? "theirs" : "prime"
        let id = try await repository.perform(.create(id: .generate(), task: subtask(h, parent: parent)))
        let request = try #require(await confirmer.requests.first)
        #expect(request.operation == .createSharedTask(notes: "120"))
        #expect(request.names.parent == (depth == 1 ? "Paint" : "Prime"))
        #expect(
            request.contentRevision.contains {
                $0.field == "parent_id" && $0.value == .json(JSONCoding.encode(parent.rawValue))
            })
        let ops = try await h.outbox()
        #expect(ops.allSatisfy { $0.entity == .task("new") })
        #expect(Set(try await intents(h).map(\.opID)) == Set(ops.map(\.id.rawValue)))
        #expect(try await h.task("new")?.parentID == parent)
        try await sent(h)

        try await attempt(h, id)
        let undo = try await repository.undo(id)
        #expect(await confirmer.requests.count == 1)
        #expect(try await h.task("new")?.isDeleted == true)
        try await sent(h)

        try await repository.undo(undo)
        let requests = await confirmer.requests
        #expect(requests.count == 2 && requests.last?.names.parent == request.names.parent)
        #expect(try await h.task("new")?.isDeleted == false)
        try await sent(h)
    }

    @Test("A subtask that is not wholly in the shared project is refused without asking")
    func misplacedSubtask() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let before = try await stored(h)
        for task in [
            // The parent alone leads into the shared project.
            subtask(h, project: nil, parent: "theirs"), subtask(h, project: "garden", parent: "theirs"),
            // Personal, in another shared project, in the Trash, unknown.
            subtask(h, parent: "own"), subtask(h, parent: "elsewhere"), subtask(h, parent: "gone"),
            subtask(h, parent: "ghost"),
        ] {
            await #expect(throws: CommandError.unsupported("new", .readOnlyProject)) {
                try await repository.perform(.create(id: .generate(), task: task))
            }
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await stored(h) == before)
    }

    @Test(
        "A parent that leaves the shared project while the user is asked refuses the subtask",
        arguments: [true, false])
    func parentChangedWhileAsked(deleted: Bool) async throws {
        let box = StoreBox()
        let confirmer = Confirmer { _ in
            guard let store = box.store else { return false }
            try? await store.write { tx in
                var parent = try #require(try tx.task("theirs"))
                if deleted { parent.deletedAt = Fixtures.referenceDate } else { parent.projectID = "garden" }
                try tx.upsertTask(parent)
            }
            return true
        }
        let (h, repository) = try await session(confirmer)
        box.store = h.store
        await #expect(throws: SharedDisclosureError.changed) {
            try await repository.perform(.create(id: .generate(), task: subtask(h, parent: "theirs")))
        }
        #expect(await confirmer.requests.count == 1)
        #expect(try await h.task("new") == nil)
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
    }

    @Test("A deleted subtask does not come back under a deleted parent")
    func redoWithoutParent() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let id = try await repository.perform(.create(id: .generate(), task: subtask(h, parent: "theirs")))
        try await attempt(h, id)
        let undo = try await repository.undo(id)
        try await h.store.write { tx in
            var parent = try #require(try tx.task("theirs"))
            parent.deletedAt = Fixtures.referenceDate
            try tx.upsertTask(parent)
        }
        let before = try await stored(h)
        await #expect(throws: SharedDisclosureError.changed) { try await repository.undo(undo) }
        #expect(await confirmer.requests.count == 1)
        #expect(try await stored(h) == before)
    }

    // MARK: - Comments

    private func addComment(
        _ h: Harness, _ text: String = "Blue?", by author: String = "u-me"
    ) async throws -> Command {
        try #require(
            Command.addComment(
                to: try await theirs(h), text: text, authorID: author, at: h.clock.now, commentID: "new"))
    }

    @Test("The encrypted transport supports the metadata required for shared comments")
    func newCommentFields() throws {
        for (field, value) in [
            ("author_id", JSONValue.string("u-me")), ("mentions", .array([])), ("edited_at", .null),
        ] {
            let op = SyncOp(id: "op", entity: "comment", entityId: "c", field: field, value: value, ts: 1, device: "")
            _ = try EncryptedExchange.outboundText(op, destination: .shared)
        }
    }

    @Test(
        "A new comment is asked about with its text and recorded alone, for viewers too",
        arguments: ["editor", "viewer"])
    func approvedComment(role: String) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer, role: role)
        let command = try await addComment(h, "  Blue?\n")
        try await repository.perform(command)
        let request = try #require(await confirmer.requests.first)
        #expect(request.operation == .addComment(body: "Blue?"))
        #expect(request.taskID == "theirs" && request.title == "Paint" && request.destinationName == "Renovation")
        #expect(request.names == .init())
        #expect(request.contentRevision.allSatisfy { $0.entity == .comment && $0.id == "new" && $0.previous == nil })
        let ops = try await h.outbox()
        #expect(ops.count == 8 && ops.allSatisfy { $0.entity == .comment("new") })
        #expect(Set(try await intents(h).map(\.opID)) == Set(ops.map(\.id.rawValue)))
        let wire = try await sent(h, role: role)
        #expect(wire.first { $0.field == "body" }?.value == .string("Blue?"))

        // Taking a sent comment back asks again; so does bringing it back.
        try await attempt(h, command.id)
        let undo = try await repository.undo(command.id)
        #expect(await confirmer.requests.last?.operation == .deleteComment(body: "Blue?"))
        #expect(try await comment(h, "new").isDeleted)
        try await sent(h, role: role)
        try await attempt(h, undo)
        try await repository.undo(undo)
        #expect(await confirmer.requests.count == 3)
        #expect(try await !comment(h, "new").isDeleted)
        try await sent(h, role: role)
    }

    @Test("Undo of an unsent comment drops it locally")
    func unsentComment() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let command = try await addComment(h)
        try await repository.perform(command)
        try await repository.undo(command.id)
        #expect(await confirmer.requests.count == 1)
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
        #expect(try await comment(h, "new").isDeleted)
    }

    @Test("A declined comment writes nothing")
    func declinedComment() async throws {
        let (h, repository) = try await session(Confirmer { _ in false })
        let before = try await stored(h)
        let command = try await addComment(h)
        await #expect(throws: SharedDisclosureError.declined) { try await repository.perform(command) }
        #expect(try await stored(h) == before)
    }

    @Test("Only the user's own plain comments are covered")
    func foreignComments() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let before = try await stored(h)
        var guest = TaskComment(taskID: "theirs", authorID: "u-me", body: "Hi", createdAt: h.clock.now)
        guest.guestName = "Kim"
        let reply = TaskComment(
            taskID: "theirs", authorID: "u-me", parentID: "alexs", body: "Yes", createdAt: h.clock.now)
        let untrimmed = TaskComment(taskID: "theirs", authorID: "u-me", body: " Hi ", createdAt: h.clock.now)
        for command in [
            try await addComment(h, by: "u-alex"), .addComment(id: .generate(), comment: guest),
            .addComment(id: .generate(), comment: reply), .addComment(id: .generate(), comment: untrimmed),
            .deleteComment(try await comment(h, "alexs")),
        ] {
            await #expect(throws: CommandError.unsupported("theirs", .readOnlyProject)) {
                try await repository.perform(command)
            }
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await stored(h) == before)
    }

    @Test(
        "Deleting one's own comment asks with its text, and restoring it asks again",
        arguments: ["editor", "viewer"])
    func deletedComment(role: String) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer, role: role)
        let id = try await repository.perform(.deleteComment(try await comment(h, "mine")))
        let request = try #require(await confirmer.requests.first)
        #expect(request.operation == .deleteComment(body: "Note by u-me"))
        #expect(request.contentRevision.map(\.field) == ["deleted_at"])
        let deletion = try #require(try await h.outbox().first)
        #expect(deletion.entity == .comment("mine") && deletion.field == "deleted_at")
        #expect(try await intents(h).map(\.opID) == [deletion.id.rawValue])
        #expect(try await sent(h, role: role).count == 1)

        try await attempt(h, id)
        try await repository.undo(id)
        let requests = await confirmer.requests
        #expect(requests.count == 2 && requests.last?.operation == .restoreComment(body: "Note by u-me"))
        #expect(requests.last?.contentRevision.map(\.field) == ["deleted_at"])
        #expect(try await !comment(h, "mine").isDeleted)
        #expect(try await sent(h, role: role).last?.value == .null)
    }

    @Test("Undo of an unsent comment deletion cancels it without asking")
    func unsentCommentDeletion() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let id = try await repository.perform(.deleteComment(try await comment(h, "mine")))
        try await repository.undo(id)
        #expect(await confirmer.requests.count == 1)
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
        #expect(try await !comment(h, "mine").isDeleted)
    }

    @Test("A comment edited elsewhere while its deletion is asked about is not deleted")
    func editedWhileAsked() async throws {
        let box = StoreBox()
        let confirmer = Confirmer { _ in
            guard let store = box.store else { return false }
            try? await store.write { tx in
                var comment = try #require(try tx.comment("mine"))
                comment.body = "Changed elsewhere"
                try tx.upsertComment(comment)
            }
            return true
        }
        let (h, repository) = try await session(confirmer)
        box.store = h.store
        let mine = try await comment(h, "mine")
        await #expect(throws: SharedDisclosureError.changed) { try await repository.perform(.deleteComment(mine)) }
        #expect(try await !comment(h, "mine").isDeleted)
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
    }

    @Test("A mention is named from the project's members, and an unknown one is refused")
    func mentions() async throws {
        let (h, _) = try await session(Confirmer())
        let task = try await theirs(h)
        let new = TaskComment(id: "new", taskID: "theirs", authorID: "u-me", body: "Alex?", createdAt: h.clock.now)
        let cases: [(ids: [String], names: [String]?)] = [
            (["u-alex"], ["Alex"]), ([], []), (["u-stranger"], nil), (["u-alex", "group:g"], nil),
        ]
        for (ids, names) in cases {
            let change = SharedTextApproval.Change(
                command: .addComment(id: .generate(), comment: new), previous: task, updated: task,
                updatedComment: new,
                ops: [LocalOp(entity: .comment("new"), field: "mentions", value: JSONCoding.encode(ids))])
            let named = try await h.store.read { tx -> [String]? in
                let membership = try #require(try TeamDirectory.read(tx).first { $0.projectID == "renovation" })
                return try SharedTextApproval.names(of: change, in: membership, user: "u-me", tx: tx)?.mentions
            }
            #expect(named == names)
        }
    }
}

/// Hands the store to a confirmer made before it.
final class StoreBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: (any LocalStore)?
    var store: (any LocalStore)? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
#endif
