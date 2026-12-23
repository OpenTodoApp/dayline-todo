#if canImport(CryptoKit)
import CryptoKit
import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync
import Synchronization
import Testing

@testable import OpenTodoRepository

/// Issue #81: completing and skipping one date of a repeating task in a shared project of an
/// encrypted account. Each action, undo, redo and repeated request is asked about by itself,
/// with exactly what it does. Nothing leaves the device when the answer is missing, late or no
/// longer about the stored series, or came from another unlocked session.
@Suite("LiveRepository: approved occurrences in shared projects")
struct LiveSharedOccurrenceApprovalTests {
    typealias Session = LiveEncryptedOccurrenceTests.Session
    typealias Confirmer = LiveSharedEditApprovalTests.Confirmer

    private static let me: UserID = "u-me"
    private static let account = SharedIntentAccount(
        accountID: "home", server: URL(string: "https://opentodo.example.com")!, user: "u-me")
    private static let today = CalendarDay(year: 2026, month: 3, day: 11)
    private static let nextWeek = today.adding(days: 7)
    private static let title = "Air the rooms"
    private static let note = "Open every window"
    private static let record = TaskID.occurrenceRecord(of: "weekly", on: today)
    /// A clock after everything the fake server stamps in these tests.
    private static let later: Int64 = 1_773_223_200_000 + 60_000

    /// The open account, for an answer that changes something first.
    private typealias Opened = Box<Account?>

    /// An unlocked encrypted account that shares "renovation" with Alex, its owner.
    private struct Account: Sendable {
        let h: Harness
        let repository: LiveRepository
        let session: Session

        var server: FakeServer { h.server }

        /// Every occurrence action that reached the server or was tried without a connection.
        var actions: [String] {
            server.requests.filter { $0.hasPrefix("POST ") && $0.contains("/occurrences/") }
        }

        func series() async throws -> TaskItem { try #require(try await h.task("weekly")) }

        func complete() async throws -> Command {
            Command.complete(try await series(), at: h.clock.now)
        }

        func skip() async throws -> OccurrenceAction {
            try #require(OccurrenceAction.skip(try await series(), at: h.clock.now))
        }

        /// The queued ops of shared tasks and the IDs the ledger holds.
        func queued() async throws -> (shared: [PendingOp], recorded: Set<String>) {
            try await h.store.read { tx in
                (
                    try tx.pendingOps(.all, limit: nil).filter { $0.entity.kind == .task },
                    Set(
                        try SharedIntentLedger.intents(for: LiveSharedOccurrenceApprovalTests.account, in: tx)
                            .map(\.opID))
                )
            }
        }

        /// Sends what waits and expects that all of it went out.
        func expectSent() async throws {
            await repository.flush()
            #expect(try await repository.statusSnapshot().lastError == nil)
            #expect(try await h.outbox().isEmpty)
        }

        /// Nothing was sent, written or queued: the series is where it was.
        func expectUntouched() async throws {
            #expect(actions.isEmpty)
            #expect(try await h.outbox().isEmpty)
            #expect(try await series().due == .allDay(LiveSharedOccurrenceApprovalTests.today))
            #expect(try await h.task(LiveSharedOccurrenceApprovalTests.record) == nil)
        }
    }

    private static func memberships(role: String = "editor", owner: String = "u-alex") -> [JSONValue] {
        [
            .object([
                "projectId": .string("renovation"), "role": .string(role), "ownerId": .string(owner),
                "members": .array([
                    .object(["userId": .string("u-alex"), "name": .string("Alex"), "role": .string("owner")]),
                    .object(["userId": .string("u-me"), "name": .string("Robin"), "role": .string(role)]),
                ]),
            ])
        ]
    }

    /// The account with the series "weekly", due today, pulled once.
    private func open(
        _ confirmer: Confirmer, kind: StoreKind = .inMemory, opened: Opened? = nil, role: String = "editor",
        next: [CalendarDay] = [nextWeek, today.adding(days: 14)], serverVersion: String = "1.25.1",
        seeding: (FakeServer) -> Void = { _ in }
    ) async throws -> Account {
        let h = try await Harness(kind, userID: Self.me)
        h.server.update {
            $0.healthVersion = serverVersion
            $0.memberships = Self.memberships(role: role)
            $0.encryptsContent = true
        }
        try await h.store.write { tx in
            try tx.setSyncMetadata(Data(Self.me.rawValue.utf8), for: AccountIdentity.key)
            try tx.setSyncMetadata(Data([1]), for: AccountIdentity.encryptionMarker)
        }
        let content = try EncryptedContent(key: SymmetricKey(size: .bits256))
        let clock = h.clock
        var made: Session?
        let repository = try LiveRepository.accountBound(
            store: h.store, accountID: Self.account.accountID, client: h.client, userID: Self.me,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }), clock: clock.clock,
            confirmDisclosure: confirmer
        ) { database in
            let session = Session(
                client: h.client, database: database, content: content, user: Self.me, now: { clock.now })
            made = session
            return session
        }
        let account = Account(h: h, repository: repository, session: try #require(made))
        opened?.value = account
        h.server.write("project", "renovation", "name", .string("Renovation"), ts: 1)
        h.server.write("project", "renovation", "position", .number(1), ts: 1)
        h.server.seedSeries(
            TaskItem(
                id: "weekly", title: Self.title, notes: Self.note, due: .allDay(Self.today), projectID: "renovation",
                createdAt: Fixtures.referenceDate),
            next: next)
        seeding(h.server)
        await repository.refresh()
        try #require(try await repository.statusSnapshot().lastError == nil)
        return account
    }

    private static func occurrence(_ request: SharedDisclosureRequest?) throws -> SharedDisclosureRequest.Occurrence {
        guard case let .occurrence(asked)? = request?.operation else {
            throw SharedDisclosureError.changed
        }
        return asked
    }

    private static func isUndo(_ request: SharedDisclosureRequest) -> Bool {
        (try? occurrence(request))?.kind == .undo
    }

    // MARK: - Complete and skip

    @Test(
        "A completion is asked about once, and the record gets its text only when the server left it out",
        arguments: StoreKind.allCases, [false, true])
    func complete(kind: StoreKind, serverCopiesText: Bool) async throws {
        let confirmer = Confirmer()
        let account = try await open(confirmer, kind: kind) { $0.update { $0.copiesSharedText = serverCopiesText } }
        let command = try await account.complete()
        let now = account.h.clock.now

        try await account.repository.perform(command)

        let requests = await confirmer.requests
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(request.commandID == command.id && request.taskID == "weekly" && request.title == Self.title)
        #expect(request.destinationProjectID == "renovation" && request.destinationName == "Renovation")
        #expect(request.ownerID == "u-alex" && request.user == "u-me" && request.accountID == "home")
        #expect(request.keptRule == "every week" && request.contentRevision.isEmpty)
        let asked = try Self.occurrence(request)
        #expect(asked.kind == .complete && asked.due == .allDay(Self.today) && asked.at == now)
        #expect(asked.notes == Self.note && !asked.passesOn)

        // The request names the date and the time, nothing else.
        #expect(account.actions == ["POST /api/v1/tasks/weekly/occurrences/2026-03-11/complete"])
        let bodies = account.server.state.withLock { $0.occurrenceBodies }
        #expect(bodies == ["{\"completed_at\":\(Int64(now.timeIntervalSince1970 * 1_000))}"])
        #expect(try await account.series().due == .allDay(Self.nextWeek))
        let record = try #require(try await account.h.task(Self.record))
        #expect(record.completedAt == now && record.title == Self.title && record.notes == Self.note)

        let queued = try await account.queued()
        #expect(queued.shared.map(\.field) == (serverCopiesText ? [] : ["title", "description"]))
        #expect(queued.shared.allSatisfy { $0.entity == .task(Self.record) })
        #expect(queued.recorded == Set(queued.shared.map(\.id.rawValue)))
        try await account.expectSent()
        #expect(account.server.task(Self.record)?["title"] == .string(Self.title), "a shared project is plaintext")
        #expect(await confirmer.requests.count == 1)
    }

    @Test("A skip is asked about as a skip and queues nothing")
    func skip() async throws {
        let confirmer = Confirmer()
        let account = try await open(confirmer)
        try await account.repository.actOnOccurrence(try await account.skip())
        let request = await confirmer.requests.first
        let asked = try Self.occurrence(request)
        #expect(asked.kind == .skip && asked.due == .allDay(Self.today))
        #expect(account.actions == ["POST /api/v1/tasks/weekly/occurrences/2026-03-11/skip"])
        #expect(try await account.series().due == .allDay(Self.nextWeek))
        #expect(try await account.h.task(Self.record) == nil)
        #expect(try await account.h.outbox().isEmpty)
        #expect(await confirmer.requests.count == 1)
    }

    @Test("The record of a skipped habit gets its text and stays skipped")
    func skippedHabit() async throws {
        let confirmer = Confirmer()
        let account = try await open(confirmer) { $0.update { $0.habits = ["weekly"] } }
        try await account.repository.actOnOccurrence(try await account.skip())
        let record = try #require(try await account.h.task(Self.record))
        #expect(record.isSkippedOccurrence && record.title == Self.title)
        try await account.expectSent()
        #expect(account.server.task(Self.record)?["title"] == .string(Self.title))
        #expect(await confirmer.requests.count == 1)
    }

    @Test("The last occurrence ends the series, and undo asks before it opens it again")
    func endOfSeries() async throws {
        let confirmer = Confirmer()
        let account = try await open(confirmer, next: [])
        let id = try await account.repository.perform(try await account.complete())
        #expect(try await account.series().isCompleted)
        #expect(try await account.h.outbox().isEmpty)

        try await account.repository.undo(id)
        let request = try #require(await confirmer.requests.last)
        #expect(try Self.occurrence(request).kind == .undo)
        #expect(request.contentRevision.map(\.field) == ["completed_at", "completed_by"])
        #expect(try await account.series().isCompleted == false)
        try await account.expectSent()
        #expect(account.server.task("weekly")?["completed_at"] == .null)
    }

    // MARK: - Undo and redo

    @Test("Undo and redo ask again, each with exactly what it does")
    func undoAndRedo() async throws {
        let confirmer = Confirmer()
        let account = try await open(confirmer) {
            $0.write("reminder", "rem", "task_id", .string("weekly"), ts: 1)
            $0.write("reminder", "rem", "kind", .string("relative"), ts: 1)
            $0.write("reminder", "rem", "offset_minutes", .number(-30), ts: 1)
            $0.write("reminder", "rem", "fire_at", .number(1_773_215_400_000), ts: 1)
        }
        let id = try await account.repository.perform(try await account.complete())
        try await account.expectSent()

        let undo = try await account.repository.undo(id)
        var requests = await confirmer.requests
        #expect(requests.count == 2)
        let request = try #require(requests.last)
        let asked = try Self.occurrence(request)
        #expect(request.commandID == undo && asked.kind == .undo && asked.due == .allDay(Self.today))
        #expect(request.keptRule == "every week")
        #expect(request.contentRevision.prefix(1).map(\.id) == ["weekly"])
        #expect(request.contentRevision.dropFirst().allSatisfy { $0.id == Self.record.rawValue })
        #expect(
            request.contentRevision.map(\.field) == ["due", "deleted_at", "completed_at", "completed_by", "skipped"])
        let queued = try await account.queued()
        #expect(queued.shared.map { FieldValue.json($0.value) } == request.contentRevision.map(\.value))
        #expect(queued.recorded.isSuperset(of: queued.shared.map(\.id.rawValue)))
        // The user's own reminder moves along, neither shown nor recorded.
        let reminders = try await account.h.outbox().filter { $0.entity == .reminder("rem") }
        #expect(!reminders.isEmpty && queued.recorded.isDisjoint(with: reminders.map(\.id.rawValue)))
        #expect(try await account.series().due == .allDay(Self.today))
        #expect(try await account.h.task(Self.record)?.isDeleted == true)
        try await account.expectSent()
        #expect(account.server.task("weekly")?["due"] == .object(["date": .string("2026-03-11")]))

        try await account.repository.undo(undo)
        requests = await confirmer.requests
        #expect(requests.count == 3)
        let redone = try Self.occurrence(requests.last)
        #expect(redone.kind == .complete)
        #expect(requests.last?.commandID != id, "a new request with its own answer")
        #expect(account.actions.count == 2)
        #expect(try await account.series().due == .allDay(Self.nextWeek))
        #expect(try await account.h.task(Self.record)?.title == Self.title)
        try await account.expectSent()
    }

    @Test("A declined undo writes nothing and stays available")
    func declinedUndo() async throws {
        let declines = Box(true)
        let confirmer = Confirmer { request in !Self.isUndo(request) || !declines.value }
        let account = try await open(confirmer)
        let id = try await account.repository.perform(try await account.complete())
        try await account.expectSent()

        await #expect(throws: SharedDisclosureError.declined) { try await account.repository.undo(id) }
        #expect(try await account.h.outbox().isEmpty)
        #expect(try await account.series().due == .allDay(Self.nextWeek))

        declines.value = false
        try await account.repository.undo(id)
        #expect(try await account.series().due == .allDay(Self.today))
        try await account.expectSent()
    }

    @Test("An undo is refused when the project got another owner while the user was asked")
    func undoWithNewOwner() async throws {
        let opened = Opened(nil)
        let confirmer = Confirmer { request in
            if Self.isUndo(request), let account = opened.value {
                account.server.update { $0.memberships = Self.memberships(owner: "u-sam") }
                await account.repository.refresh()
            }
            return true
        }
        let account = try await open(confirmer, opened: opened)
        let id = try await account.repository.perform(try await account.complete())
        try await account.expectSent()

        await #expect(throws: SharedDisclosureError.changed) { try await account.repository.undo(id) }
        // Still another owner than the one the action was approved for: not even asked.
        await #expect(throws: SharedDisclosureError.changed) { try await account.repository.undo(id) }
        #expect(await confirmer.requests.count == 2)
        #expect(try await account.h.outbox().isEmpty)
        #expect(try await account.series().due == .allDay(Self.nextWeek))
    }

    @Test("A series whose members take turns says so, and undo names who gets it back")
    func rotation() async throws {
        let confirmer = Confirmer()
        let account = try await open(confirmer) { server in
            server.write("weekly", "rotation", .array([.string("u-me"), .string("u-alex")]), ts: 2)
            server.write("weekly", "assignee_id", .string("u-me"), ts: 2)
            server.update { $0.nextAssignees = ["weekly": "u-alex"] }
        }
        let id = try await account.repository.perform(try await account.complete())
        let action = try Self.occurrence(await confirmer.requests.first)
        #expect(action.passesOn)
        #expect(try await account.series().assigneeID == "u-alex")
        try await account.expectSent()

        try await account.repository.undo(id)
        let request = try #require(await confirmer.requests.last)
        #expect(request.names.assignee == "Robin")
        #expect(
            request.contentRevision.filter { $0.id == "weekly" }.map(\.field) == ["due", "assignee_id"])
        #expect(try await account.series().assigneeID == Self.me)
        try await account.expectSent()
    }

    // MARK: - No answer, or a late one

    @Test("Declining sends nothing, and the next tap asks again", arguments: OccurrenceAction.Kind.allCases)
    func declined(kind: OccurrenceAction.Kind) async throws {
        let confirmer = Confirmer { _ in false }
        let account = try await open(confirmer)
        let action = OccurrenceAction(
            kind: kind, seriesID: "weekly", date: Self.today, at: account.h.clock.now)
        for asked in 1...2 {
            await #expect(throws: SharedDisclosureError.declined) {
                try await account.repository.actOnOccurrence(action)
            }
            #expect(await confirmer.requests.count == asked)
        }
        try await account.expectUntouched()
    }

    @Test("An answer covers one date, never the next one")
    func oneAnswer() async throws {
        let confirmer = Confirmer { request in
            (try? Self.occurrence(request))?.due == .allDay(Self.today)
        }
        let account = try await open(confirmer)
        try await account.repository.perform(try await account.complete())
        let next = try await account.complete()
        await #expect(throws: SharedDisclosureError.declined) { try await account.repository.perform(next) }
        #expect(await confirmer.requests.count == 2)
        #expect(account.actions.count == 1)
        #expect(try await account.series().due == .allDay(Self.nextWeek))
    }

    enum Meanwhile: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case title, note, rule, assignee, deadline, date, completed, deleted, owner, viewer, unshared

        var testDescription: String { rawValue }

        var error: (any Error)? {
            switch self {
            case .title, .note, .rule, .assignee, .deadline, .owner: SharedDisclosureError.changed
            case .date, .completed: CommandError.occurrenceMoved("weekly")
            case .deleted: CommandError.taskNotFound("weekly")
            case .viewer: CommandError.unsupported("weekly", .readOnlyProject)
            // Where the task is then depends on what the pull took away.
            case .unshared: nil
            }
        }

        func change(_ server: FakeServer) {
            let later = LiveSharedOccurrenceApprovalTests.later
            func write(_ field: String, _ value: JSONValue) { server.write("weekly", field, value, ts: later) }
            switch self {
            case .title: write("title", .string("Air the attic"))
            case .note: write("description", .string("Close them again"))
            case .rule: write("recurrence", .string("every day"))
            case .assignee: write("assignee_id", .string("u-alex"))
            case .deadline: write("deadline", .string("2026-03-12"))
            case .date: write("due", .object(["date": .string("2026-03-12")]))
            case .completed: write("completed_at", .number(Double(later)))
            case .deleted: write("deleted_at", .number(Double(later)))
            case .owner:
                server.update { $0.memberships = LiveSharedOccurrenceApprovalTests.memberships(owner: "u-sam") }
            case .viewer:
                server.update { $0.memberships = LiveSharedOccurrenceApprovalTests.memberships(role: "viewer") }
            case .unshared: server.update { $0.memberships = [] }
            }
        }
    }

    @Test("What another member changes while the user is asked stops the action", arguments: Meanwhile.allCases)
    func changedWhileAsked(_ meanwhile: Meanwhile) async throws {
        let opened = Opened(nil)
        let confirmer = Confirmer { _ in
            if let server = opened.value?.server { meanwhile.change(server) }
            return true
        }
        let account = try await open(confirmer, opened: opened)
        let action = try await account.skip()
        do {
            try await account.repository.actOnOccurrence(action)
            Issue.record("The answer was about something else")
        } catch let error as SharedDisclosureError {
            if let expected = meanwhile.error { #expect(expected as? SharedDisclosureError == error) }
        } catch let error as CommandError {
            if let expected = meanwhile.error { #expect(expected as? CommandError == error) }
        }
        #expect(await confirmer.requests.count == 1)
        #expect(account.actions.isEmpty)
        #expect(try await account.h.outbox().isEmpty)
    }

    @Test("An answer given before a lock counts for nothing after the unlock")
    func relockedWhileAsked() async throws {
        let opened = Opened(nil)
        let confirmer = Confirmer { _ in
            await opened.value?.session.lock()
            await opened.value?.session.unlock()
            return true
        }
        let account = try await open(confirmer, opened: opened)
        let command = try await account.complete()
        await #expect(throws: SharedDisclosureError.changed) { try await account.repository.perform(command) }
        #expect(await confirmer.requests.count == 1)
        try await account.expectUntouched()
    }

    @Test("Without a connection after the answer nothing is sent, and a retry asks again")
    func offlineAfterAnswer() async throws {
        let opened = Opened(nil)
        let confirmer = Confirmer { _ in
            opened.value?.server.update { $0.network = .offline }
            return true
        }
        let account = try await open(confirmer, opened: opened)
        let command = try await account.complete()
        await #expect(throws: AppError.self) { try await account.repository.perform(command) }
        try await account.expectUntouched()

        opened.value = nil
        account.server.update { $0.network = .up }
        try await account.repository.perform(command)
        #expect(await confirmer.requests.count == 2)
        #expect(account.actions.count == 1)
        #expect(try await account.series().due == .allDay(Self.nextWeek))
    }

    // MARK: - Lost answers

    @Test(
        "Retry of an approved action the server did apply sends nothing and asks nothing",
        arguments: OccurrenceAction.Kind.allCases, [false, true])
    func lostAnswer(kind: OccurrenceAction.Kind, newTap: Bool) async throws {
        let confirmer = Confirmer()
        let account = try await open(confirmer)
        account.server.update {
            $0.dropOccurrenceResponses = 1
            $0.offlineAfterLostOccurrence = true
        }
        let action = OccurrenceAction(kind: kind, seriesID: "weekly", date: Self.today, at: account.h.clock.now)
        await #expect(throws: AppError.self) { try await account.repository.actOnOccurrence(action) }
        let sent = account.actions.count
        account.server.update { $0.network = .up }

        // The same request again, or a new tap after the user gave the first one up.
        let retry = newTap ? action.withID(.generate()) : action
        try await account.repository.actOnOccurrence(retry)

        #expect(account.actions.count == sent)
        #expect(await confirmer.requests.count == 1)
        #expect(try await account.series().due == .allDay(Self.nextWeek))
        #expect(try await account.h.task(Self.record)?.title == (kind == .complete ? Self.title : nil))
        try await account.expectSent()

        try await account.repository.undo(retry.id)
        #expect(await confirmer.requests.count == 2)
        #expect(try await account.series().due == .allDay(Self.today))
        try await account.expectSent()
    }

    @Test("Retry of an approved action that never arrived asks again before it is sent")
    func lostRequest() async throws {
        let confirmer = Confirmer()
        let account = try await open(confirmer)
        account.server.update { $0.loseNextOccurrenceRequest = true }
        let command = try await account.complete()
        await #expect(throws: AppError.self) { try await account.repository.perform(command) }
        account.server.update { $0.network = .up }

        try await account.repository.perform(command)

        #expect(await confirmer.requests.count == 2)
        let bodies = account.server.state.withLock { $0.occurrenceBodies }
        #expect(bodies.count == 1)
        #expect(try await account.series().due == .allDay(Self.nextWeek))
        try await account.expectSent()
    }

    /// The limit of the approval: its session ended before the record arrived.
    @Test("A lock during the request throws the answer away, and the record stays without text")
    func lockedDuringRequest() async throws {
        let opened = Opened(nil)
        let confirmer = Confirmer { request in
            if !Self.isUndo(request) { await opened.value?.session.lockDuringNextRequest() }
            return true
        }
        let account = try await open(confirmer, opened: opened)
        let command = try await account.complete()
        await #expect(throws: AppError.offline) { try await account.repository.perform(command) }
        #expect(account.actions.count == 1)
        #expect(try await account.series().due == .allDay(Self.today), "nothing was pulled")

        await account.session.unlock()
        try await account.repository.perform(command)
        #expect(account.actions.count == 1)
        #expect(await confirmer.requests.count == 1)
        #expect(try await account.series().due == .allDay(Self.nextWeek))
        #expect(try await account.h.task(Self.record)?.title == "")
        #expect(try await account.h.outbox().isEmpty)
    }

    @Test("Text that changed before the record arrived is not what the user approved")
    func changedText() async throws {
        let confirmer = Confirmer()
        let account = try await open(confirmer)
        account.server.update {
            $0.dropOccurrenceResponses = 1
            $0.offlineAfterLostOccurrence = true
        }
        let command = try await account.complete()
        await #expect(throws: AppError.self) { try await account.repository.perform(command) }
        account.server.write("weekly", "title", .string("Air the attic"), ts: Self.later)
        account.server.update { $0.network = .up }

        try await account.repository.perform(command)
        #expect(try await account.h.task(Self.record)?.title == "")
        #expect(try await account.h.outbox().isEmpty)
        #expect(await confirmer.requests.count == 1)
    }

    // MARK: - Refused without asking

    @Test("A viewer is not asked", arguments: OccurrenceAction.Kind.allCases)
    func viewer(kind: OccurrenceAction.Kind) async throws {
        let confirmer = Confirmer()
        let account = try await open(confirmer, role: "viewer")
        let action = OccurrenceAction(kind: kind, seriesID: "weekly", date: Self.today, at: account.h.clock.now)
        await #expect(throws: CommandError.unsupported("weekly", .readOnlyProject)) {
            try await account.repository.actOnOccurrence(action)
        }
        #expect(await confirmer.requests.isEmpty)
        try await account.expectUntouched()
    }

    @Test("Nobody is asked while the session is locked")
    func locked() async throws {
        let confirmer = Confirmer()
        let account = try await open(confirmer)
        await account.session.lock()
        let command = try await account.complete()
        await #expect(throws: AppError.offline) { try await account.repository.perform(command) }
        #expect(await confirmer.requests.isEmpty)
        try await account.expectUntouched()
    }

    @Test("Nobody is asked about an action the server is too old for")
    func olderServer() async throws {
        let confirmer = Confirmer()
        let account = try await open(confirmer, serverVersion: "1.24.9")
        let command = try await account.complete()
        await #expect(throws: AppError.contract(serverVersion: "1.24.9", minimumVersion: "1.25.1")) {
            try await account.repository.perform(command)
        }
        #expect(await confirmer.requests.isEmpty)
        try await account.expectUntouched()
    }

    /// The server would act on the next free date, which the user was not shown. Moving the
    /// series there is a change of the shared project that nobody asked for.
    @Test("A series on a recorded date is neither repaired nor asked about")
    func recordedDate() async throws {
        let confirmer = Confirmer()
        let account = try await open(confirmer) { server in
            let fields: [(String, JSONValue)] = [
                ("project_id", .string("renovation")), ("created_at", .number(5)),
                ("due", .object(["date": .string(Self.today.description)])), ("completed_at", .number(5)),
                ("series_id", .string("weekly")), ("occurrence_date", .string(Self.today.description)),
                ("skipped", .bool(false)),
            ]
            for (field, value) in fields { server.write(Self.record, field, value, ts: 5, device: "server:boot") }
        }
        let command = try await account.complete()
        await #expect(throws: CommandError.unsupported("weekly", .recurringCompletion)) {
            try await account.repository.perform(command)
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(account.actions.isEmpty)
        let reads = account.server.state.withLock { $0.occurrenceReads.count }
        #expect(reads == 0)
        #expect(try await account.h.task(Self.record)?.title == "", "another member's record is left alone")
        #expect(try await account.h.outbox().isEmpty)
    }

    enum Unshowable: String, CaseIterable, Sendable {
        case ciphertext, unreadableRule

        var register: (field: String, value: String) {
            switch self {
            case .ciphertext: ("location", #""enc:v1:c2VhbGVk""#)
            case .unreadableRule: ("recurrence", #"{"freq":"weekly"}"#)
            }
        }
    }

    @Test("A series that can't be shown as it is stored is refused", arguments: Unshowable.allCases)
    func unshowable(_ unshowable: Unshowable) async throws {
        let confirmer = Confirmer()
        let account = try await open(confirmer)
        let action = try await account.skip()
        try await account.h.store.write { tx in
            let (field, value) = unshowable.register
            try tx.recordFieldRegister(
                FieldRegister(
                    entity: .task("weekly"), field: field, value: Data(value.utf8), ts: 2, device: "other-device"))
        }
        await #expect(throws: CommandError.unsupported("weekly", .recurringCompletion)) {
            try await account.repository.actOnOccurrence(action)
        }
        #expect(await confirmer.requests.isEmpty)
        try await account.expectUntouched()
    }

    @Test("The Watch can't ask, so its completion is refused")
    func watch() async throws {
        let confirmer = Confirmer()
        let account = try await open(confirmer)
        let command = try await account.complete()
        await #expect(throws: WatchCommandRefusal.self) {
            try await account.repository.performFromWatch(command)
        }
        #expect(await confirmer.requests.isEmpty)
        try await account.expectUntouched()
    }
}

/// A value the test sets or changes after it made the closure that reads it.
private final class Box<Value: Sendable>: Sendable {
    private let stored: Mutex<Value>

    init(_ value: Value) { stored = Mutex(value) }

    var value: Value {
        get { stored.withLock { $0 } }
        set { stored.withLock { $0 = newValue } }
    }
}
#endif
