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

/// Issues #81 and #10: completing, skipping, undoing and repairing a repeating task of an
/// encrypted account. The occurrence request has no content and goes only through the open
/// session, the record the server wrote without text gets it as a sealed change, and nothing
/// the account cannot send is ever queued.
@Suite("LiveRepository: repeating tasks of an encrypted account")
struct LiveEncryptedOccurrenceTests {
    private static let me: UserID = "u-me"
    private static let today = CalendarDay(year: 2026, month: 3, day: 11)
    private static let nextWeek = today.adding(days: 7)
    private static let inTwoWeeks = today.adding(days: 14)
    private static let title = "Refill the prescription"
    private static let note = "Ask the pharmacist about the dose"
    /// A clock after everything the fake server stamps in these tests.
    private static let later: Int64 = 1_773_223_200_000 + 60_000
    private static let record = TaskID.occurrenceRecord(of: "series", on: today)

    /// Seals and opens the exchanges of one account with the parts the app's session uses, and
    /// can be locked. Every other request must come through ``whileOpen(minimumServer:_:)``.
    actor Session: MembershipAwareTransport, OccurrenceSession {
        struct Locked: Error {}

        nonisolated let intentAccount: SharedIntentAccount
        /// Another one after every lock and unlock, as in the app.
        private(set) var sessionID = UUID()
        private let client: OpenTodoClient
        private let outbox: EncryptedOutbox
        private let cipher: EncryptedExchange
        private let now: @Sendable () -> Date
        private var isLocked = false
        private var locksDuringRequest = false

        init(
            client: OpenTodoClient, database: AccountBoundDatabase, content: EncryptedContent, user: UserID,
            now: @escaping @Sendable () -> Date
        ) {
            self.client = client
            self.now = now
            outbox = database.outbox
            cipher = EncryptedExchange(cipher: content)
            intentAccount = SharedIntentAccount(
                accountID: database.outbox.accountID, server: database.outbox.server, user: user.rawValue)
        }

        func lock() {
            isLocked = true
            sessionID = UUID()
        }

        func unlock() {
            isLocked = false
            sessionID = UUID()
        }

        /// The session is locked after the server got the next request and before its answer.
        func lockDuringNextRequest() { locksDuringRequest = true }

        func exchange(_ request: SyncRequest) async throws -> SyncResponse {
            try await exchange(request, observation: nil, session: sessionID)
        }

        func exchange(_ request: SyncRequest, observation: MembershipObservation?, session: UUID) async throws
            -> SyncResponse
        {
            guard !isLocked else { throw Locked() }
            let authorization = try await outbox.authorizeShared(
                request, user: intentAccount.user, observation: observation, now: now())
            guard authorization.isAuthorized else {
                if authorization.refused == [.membershipsStale] { throw SyncPreflightError.refreshMemberships }
                throw EncryptedExchange.Failure.unresolvedScope
            }
            let sealed = try cipher.sending(request, scope: authorization.exchangeScope(for:))
            return try cipher.receiving(try await client.sync(sealed))
        }

        func whileOpen<Answer: Sendable>(
            minimumServer: ServerVersion?, _ request: @Sendable (OpenTodoClient) async throws -> Answer
        ) async throws -> Answer {
            guard !isLocked else { throw Locked() }
            if let minimumServer {
                let reported = try await client.health().version
                guard let version = reported.flatMap({ ServerVersion(parsing: $0) }), version >= minimumServer else {
                    throw AppError.contract(serverVersion: reported, minimumVersion: minimumServer.description)
                }
            }
            let answer = try await request(client)
            if locksDuringRequest {
                locksDuringRequest = false
                lock()
            }
            guard !isLocked else { throw Locked() }
            return answer
        }
    }

    /// An open encrypted account on a server that holds only ciphertext of it.
    private struct Account {
        let h: Harness
        let repository: LiveRepository
        let session: Session
        let content: EncryptedContent

        var server: FakeServer { h.server }

        /// Every occurrence action that reached the server or was tried without a connection.
        var actions: [String] {
            server.requests.filter { $0.hasPrefix("POST ") && $0.contains("/occurrences/") }
        }

        /// How often a repair read the dates of a series.
        var dateReads: Int { server.state.withLock { $0.occurrenceReads.count } }

        /// The values sent for one field of a task, in order.
        func sent(_ field: String, of id: TaskID) -> [JSONValue] {
            server.sentOps.filter { $0.entityId == id.rawValue && $0.field == field }.map(\.value)
        }

        private func op(_ id: TaskID, _ field: String) -> SyncOp {
            SyncOp(
                id: "op", entity: "task", entityId: id.rawValue, field: field, value: .null, ts: 1,
                device: "other-device")
        }

        /// `text` as another device of the account writes it.
        func sealed(_ text: String, _ field: String, of id: TaskID) throws -> String {
            try content.seal(text, for: op(id, field), format: .v1)
        }

        /// The server's value of a task's field, opened with the account's key for that task.
        func opened(_ field: String, of id: TaskID) throws -> String {
            guard case let .string(envelope)? = server.task(id)?[field] else { return "" }
            return try content.open(envelope, for: op(id, field))
        }
    }

    /// An account whose server holds the personal series "series", due today, with a sealed
    /// title and note and a number as a custom field; pulled once.
    private func open(
        _ kind: StoreKind, next: [CalendarDay] = [nextWeek, inTwoWeeks], serverVersion: String = "1.25.1",
        seeding: (Account) throws -> Void = { _ in }
    ) async throws -> Account {
        let h = try await Harness(kind, userID: Self.me)
        h.server.update {
            $0.healthVersion = serverVersion
            $0.memberships = []
            $0.encryptsContent = true
        }
        // As the first verified exchange of the account's session leaves the store.
        try await h.store.write { tx in
            try tx.setSyncMetadata(Data(Self.me.rawValue.utf8), for: AccountIdentity.key)
            try tx.setSyncMetadata(Data([1]), for: AccountIdentity.encryptionMarker)
        }
        let content = try EncryptedContent(key: SymmetricKey(size: .bits256))
        var made: Session?
        let repository = try LiveRepository.accountBound(
            store: h.store, accountID: "home", client: h.client, userID: Self.me,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }), clock: h.clock.clock
        ) { database in
            let clock = h.clock
            let session = Session(
                client: h.client, database: database, content: content, user: Self.me, now: { clock.now })
            made = session
            return session
        }
        let account = Account(h: h, repository: repository, session: try #require(made), content: content)
        h.server.seedSeries(
            TaskItem(
                id: "series", title: try account.sealed(Self.title, "title", of: "series"),
                notes: try account.sealed(Self.note, "description", of: "series"), due: .allDay(Self.today),
                createdAt: Fixtures.referenceDate),
            next: next)
        h.server.write("series", "fields.size", .number(3), ts: 1)
        try seeding(account)
        await repository.refresh()
        try #require(try await repository.statusSnapshot().lastError == nil)
        return account
    }

    /// The record of `series` for `day`, done, as a server writes it: without text.
    private func seedRecord(
        _ id: TaskID? = nil, of series: TaskID = "series", on day: CalendarDay = today, project: ProjectID? = nil,
        in server: FakeServer, ts: Int64 = 5
    ) -> TaskID {
        let id = id ?? .occurrenceRecord(of: series, on: day)
        let done = JSONValue.number(Double(ts))
        let fields: [(String, JSONValue)] = [
            ("project_id", project.map { .string($0.rawValue) } ?? .null), ("created_at", done),
            ("due", .object(["date": .string(day.description)])), ("completed_at", done),
            ("series_id", .string(series.rawValue)), ("occurrence_date", .string(day.description)),
            ("skipped", .bool(false)),
        ]
        for (field, value) in fields {
            server.write(id, field, value, ts: ts, device: "server:boot")
        }
        return id
    }

    private func series(_ account: Account) async throws -> TaskItem {
        try #require(try await account.h.task("series"))
    }

    /// Sends what waits and expects that all of it went out, sealed.
    private func expectSent(_ account: Account) async throws {
        await account.repository.flush()
        #expect(try await account.repository.statusSnapshot().lastError == nil)
        #expect(try await account.h.outbox().isEmpty)
        expectNoText(account)
    }

    /// Nothing the client sent, in an exchange or an action, holds the account's text.
    private func expectNoText(_ account: Account) {
        let actions = account.server.state.withLock { $0.occurrenceBodies }
        for body in account.server.syncCalls.map(\.rawBody) + actions {
            #expect(!body.contains(Self.title))
            #expect(!body.contains(Self.note))
        }
    }

    // MARK: - Complete and skip

    @Test(
        "A completion names only the date and time, and the record gets its text sealed", arguments: StoreKind.allCases)
    func complete(kind: StoreKind) async throws {
        let account = try await open(kind)
        let now = account.h.clock.now

        try await account.repository.perform(.complete(try await series(account), at: now))

        #expect(account.actions == ["POST /api/v1/tasks/series/occurrences/2026-03-11/complete"])
        let bodies = account.server.state.withLock { $0.occurrenceBodies }
        #expect(bodies == ["{\"completed_at\":\(Int64(now.timeIntervalSince1970 * 1_000))}"])
        #expect(try await series(account).due == .allDay(Self.nextWeek))
        let record = try #require(try await account.h.task(Self.record))
        #expect(record.completedAt == now)
        #expect(record.title == Self.title, "readable before it is uploaded")
        #expect(record.notes == Self.note)
        // Until then the server's record has no text at all.
        #expect(account.server.task(Self.record)?["title"] == nil)

        try await expectSent(account)
        #expect(try account.opened("title", of: Self.record) == Self.title)
        #expect(try account.opened("description", of: Self.record) == Self.note)
        // A ciphertext belongs to one task: the series' own is never reused.
        #expect(account.server.task(Self.record)?["title"] != account.server.task("series")?["title"])

        // The other pulls leave the record alone.
        account.server.write("series", "priority", .number(2), ts: Self.later)
        await account.repository.refresh()
        try await expectSent(account)
        #expect(account.sent("title", of: Self.record).count == 1)
    }

    @Test("A skip moves the series on and queues nothing", arguments: StoreKind.allCases)
    func skip(kind: StoreKind) async throws {
        let account = try await open(kind)
        let shown = try await series(account)
        let action = try #require(OccurrenceAction.skip(shown, at: account.h.clock.now))

        try await account.repository.actOnOccurrence(action)

        #expect(account.actions == ["POST /api/v1/tasks/series/occurrences/2026-03-11/skip"])
        #expect(try await series(account).due == .allDay(Self.nextWeek))
        #expect(try await account.h.task(Self.record) == nil)
        #expect(try await account.h.outbox().isEmpty)

        try await account.repository.undo(action.id)
        #expect(try await series(account).due == .allDay(Self.today))
        try await expectSent(account)
        #expect(account.server.task("series")?["due"] == .object(["date": .string("2026-03-11")]))
    }

    @Test("The record of a skipped habit gets its text and stays skipped", arguments: StoreKind.allCases)
    func skippedHabit(kind: StoreKind) async throws {
        let account = try await open(kind) { $0.server.update { $0.habits = ["series"] } }
        let shown = try await series(account)
        let action = try #require(OccurrenceAction.skip(shown, at: account.h.clock.now))

        try await account.repository.actOnOccurrence(action)

        let record = try #require(try await account.h.task(Self.record))
        #expect(record.isSkippedOccurrence)
        #expect(record.title == Self.title)
        try await expectSent(account)
        #expect(account.server.task(Self.record)?["skipped"] == .bool(true))
        #expect(try account.opened("title", of: Self.record) == Self.title)

        try await account.repository.undo(action.id)
        #expect(try await account.h.task(Self.record)?.isDeleted == true)
        #expect(try await series(account).due == .allDay(Self.today))
        try await expectSent(account)
    }

    @Test("The last occurrence ends the series, and undo opens it again", arguments: StoreKind.allCases)
    func endOfSeries(kind: StoreKind) async throws {
        let account = try await open(kind, next: [])

        let id = try await account.repository.perform(.complete(try await series(account), at: account.h.clock.now))

        #expect(try await series(account).isCompleted)
        #expect(try await account.h.outbox().isEmpty)
        try await account.repository.undo(id)
        #expect(try await series(account).isCompleted == false)
        try await expectSent(account)
        #expect(account.server.task("series")?["completed_at"] == .null)
        #expect(account.server.task("series")?["recurrence"] == .string("every week"))
    }

    // MARK: - Undo and redo

    /// The encrypted transport may not write `skipped`. The undo is complete without it.
    @Test("Undo trashes the record and restores the series, and redo revives the record", arguments: StoreKind.allCases)
    func undoAndRedo(kind: StoreKind) async throws {
        let account = try await open(kind)
        let id = try await account.repository.perform(.complete(try await series(account), at: account.h.clock.now))
        try await expectSent(account)

        let undo = try await account.repository.undo(id)

        #expect(try await series(account).due == .allDay(Self.today))
        let undone = try #require(try await account.h.task(Self.record))
        #expect(undone.isDeleted)
        #expect(!undone.isCompleted)
        try await expectSent(account)
        #expect(account.server.task("series")?["due"] == .object(["date": .string("2026-03-11")]))
        #expect(account.server.task(Self.record)?["completed_at"] == .null)
        #expect(account.server.task(Self.record)?["deleted_at"] != .null)

        let redo = try await account.repository.undo(undo)

        #expect(account.actions.count == 2)
        #expect(try await series(account).due == .allDay(Self.nextWeek))
        let again = try #require(try await account.h.task(Self.record))
        #expect(again.isCompleted)
        #expect(!again.isDeleted)
        #expect(again.title == Self.title)
        try await expectSent(account)
        #expect(account.sent("title", of: Self.record).count == 1, "its text is still there")

        try await account.repository.undo(redo)
        #expect(try await account.h.task(Self.record)?.isDeleted == true)
        try await expectSent(account)
    }

    @Test("Undo sends the relative reminder together with the original date", arguments: StoreKind.allCases)
    func undoWithReminder(kind: StoreKind) async throws {
        let account = try await open(kind) {
            $0.server.write("reminder", "rem", "task_id", .string("series"), ts: 1)
            $0.server.write("reminder", "rem", "kind", .string("relative"), ts: 1)
            $0.server.write("reminder", "rem", "offset_minutes", .number(-30), ts: 1)
            $0.server.write("reminder", "rem", "fire_at", .number(1_773_215_400_000), ts: 1)
        }
        let id = try await account.repository.perform(.complete(try await series(account), at: account.h.clock.now))
        try await expectSent(account)

        try await account.repository.undo(id)
        #expect(try await series(account).due == .allDay(Self.today))
        let queued = try await account.h.outbox()
        let due = try #require(queued.first { $0.entity == .task("series") && $0.field == "due" })
        let reminder = try #require(queued.first { $0.entity == .reminder("rem") && $0.field == "fire_at" })
        #expect(reminder.commandID == due.commandID && due.commandID != nil)
        try await expectSent(account)
    }

    // MARK: - Answers that never came

    @Test(
        "Retry after a lost answer finds what the server did and sends nothing", arguments: StoreKind.allCases,
        OccurrenceAction.Kind.allCases)
    func lostAnswer(kind: StoreKind, action actionKind: OccurrenceAction.Kind) async throws {
        let account = try await open(kind)
        account.server.update {
            $0.dropOccurrenceResponses = 1
            $0.offlineAfterLostOccurrence = true
        }
        let action = OccurrenceAction(
            kind: actionKind, seriesID: "series", date: Self.today, at: account.h.clock.now)
        await #expect(throws: AppError.self) { try await account.repository.actOnOccurrence(action) }
        let sent = account.actions.count
        account.server.update { $0.network = .up }

        try await account.repository.actOnOccurrence(action)

        #expect(account.actions.count == sent)
        #expect(try await series(account).due == .allDay(Self.nextWeek))
        #expect(try await account.h.task(Self.record)?.title == (actionKind == .complete ? Self.title : nil))
        try await expectSent(account)
        try await account.repository.undo(action.id)
        #expect(try await series(account).due == .allDay(Self.today))
        try await expectSent(account)
    }

    @Test("A locked session sends nothing, and Retry completes the occurrence once", arguments: StoreKind.allCases)
    func locked(kind: StoreKind) async throws {
        let account = try await open(kind)
        let command = Command.complete(try await series(account), at: account.h.clock.now)
        await account.session.lock()

        // A missing connection, not a refusal: the action can be repeated.
        await #expect(throws: AppError.offline) { try await account.repository.perform(command) }
        #expect(account.actions.isEmpty)
        #expect(try await series(account).due == .allDay(Self.today))
        #expect(try await account.h.outbox().isEmpty)
        // Still locked: Retry does not get through either.
        await #expect(throws: AppError.self) { try await account.repository.perform(command) }
        #expect(account.actions.isEmpty)

        await account.session.unlock()
        try await account.repository.perform(command)
        #expect(account.actions.count == 1)
        #expect(try await series(account).due == .allDay(Self.nextWeek))
        try await expectSent(account)
    }

    @Test(
        "An answer that arrives after a lock is not used, and Retry does not repeat it", arguments: StoreKind.allCases)
    func lockedMeanwhile(kind: StoreKind) async throws {
        let account = try await open(kind)
        let command = Command.complete(try await series(account), at: account.h.clock.now)
        await account.session.lockDuringNextRequest()

        await #expect(throws: AppError.offline) { try await account.repository.perform(command) }
        #expect(account.actions.count == 1)
        #expect(try await series(account).due == .allDay(Self.today), "nothing was pulled")

        await account.session.unlock()
        try await account.repository.perform(command)
        #expect(account.actions.count == 1)
        #expect(try await series(account).due == .allDay(Self.nextWeek))
        #expect(try await account.h.task(Self.record)?.title == Self.title)
        try await expectSent(account)
    }

    @Test("A completion from the Watch waits for the unlock instead of being refused", arguments: StoreKind.allCases)
    func watch(kind: StoreKind) async throws {
        let account = try await open(kind)
        let command = Command.complete(try await series(account), at: account.h.clock.now)
        await account.session.lock()
        await #expect(throws: AppError.offline) { try await account.repository.performFromWatch(command) }
        #expect(account.actions.isEmpty)

        await account.session.unlock()
        #expect(try await account.repository.performFromWatch(command))
        #expect(try await account.repository.performFromWatch(command) == false, "delivered again")
        #expect(account.actions.count == 1)
        #expect(try await account.h.task(Self.record)?.title == Self.title)
        try await expectSent(account)
    }

    // MARK: - Repair

    @Test("A series on a recorded date moves on after a pull and is completed there", arguments: StoreKind.allCases)
    func repair(kind: StoreKind) async throws {
        let account = try await open(kind)
        _ = seedRecord(in: account.server)

        await account.repository.refresh()

        #expect(account.dateReads == 1)
        #expect(try await series(account).due == .allDay(Self.nextWeek))
        #expect(try await account.h.task(Self.record)?.title == Self.title, "the other device's record got its text")
        try await expectSent(account)
        #expect(account.server.task("series")?["due"] == .object(["date": .string("2026-03-18")]))

        try await account.repository.perform(.complete(try await series(account), at: account.h.clock.now))
        #expect(account.actions == ["POST /api/v1/tasks/series/occurrences/2026-03-18/complete"])
        try await expectSent(account)
    }

    // MARK: - What stays refused

    /// With somebody to ask it is acted on: LiveSharedOccurrenceApprovalTests.swift.
    @Test(
        "A series in a shared project is neither acted on without asking, repaired nor copied",
        arguments: StoreKind.allCases)
    func shared(kind: StoreKind) async throws {
        let weekly = TaskID("weekly")
        let account = try await open(kind) { account in
            let server = account.server
            server.update {
                $0.memberships = [
                    .object([
                        "projectId": .string("loft"), "role": .string("owner"), "ownerId": .string(Self.me.rawValue),
                        "members": .array([]),
                    ])
                ]
            }
            server.write("project", "loft", "name", .string("Loft"), ts: 1)
            server.write("project", "loft", "position", .number(1), ts: 1)
            server.seedSeries(
                TaskItem(
                    id: weekly, title: "Air the rooms", due: .allDay(Self.today), projectID: "loft",
                    createdAt: Fixtures.referenceDate),
                next: [Self.nextWeek])
        }
        let shown = try #require(try await account.h.task(weekly))
        let skip = try #require(OccurrenceAction.skip(shown, at: account.h.clock.now))

        await #expect(throws: CommandError.unsupported(weekly, .recurringCompletion)) {
            try await account.repository.perform(.complete(shown, at: account.h.clock.now))
        }
        await #expect(throws: CommandError.unsupported(weekly, .recurringCompletion)) {
            try await account.repository.actOnOccurrence(skip)
        }
        #expect(account.actions.isEmpty)

        // A member completed it meanwhile.
        let record = seedRecord(of: weekly, project: "loft", in: account.server)
        await account.repository.refresh()
        #expect(account.dateReads == 0)
        #expect(try await account.h.task(weekly)?.due == .allDay(Self.today))
        #expect(try await account.h.task(record)?.title == "")
        #expect(try await account.h.outbox().isEmpty)
        // The personal series is still free to go.
        try await account.repository.perform(.complete(try await series(account), at: account.h.clock.now))
        try await expectSent(account)
    }

    /// The server is only known to leave title and notes out. Any other ciphertext on the
    /// record would stop the account's sync.
    @Test("A series with other encrypted content is refused before any request", arguments: StoreKind.allCases)
    func otherContent(kind: StoreKind) async throws {
        for (field, text) in [("location", #"{"name":"Pharmacy"}"#), ("fields.color", "blue")] {
            let account = try await open(kind) {
                let value = try $0.sealed(text, field, of: "series")
                $0.server.write("series", field, .string(value), ts: 2)
            }
            let shown = try await series(account)
            let skip = try #require(OccurrenceAction.skip(shown, at: account.h.clock.now))
            await #expect(throws: CommandError.unsupported("series", .recurringCompletion)) {
                try await account.repository.perform(.complete(shown, at: account.h.clock.now))
            }
            await #expect(throws: CommandError.unsupported("series", .recurringCompletion)) {
                try await account.repository.actOnOccurrence(skip)
            }
            #expect(account.actions.isEmpty)
            #expect(try await account.h.outbox().isEmpty)
        }
    }

    @Test("A server that may copy ciphertext into the record gets no action", arguments: ["1.24.9", "dev"])
    func olderServer(version: String) async throws {
        let account = try await open(.inMemory, serverVersion: version)
        let command = Command.complete(try await series(account), at: account.h.clock.now)
        await #expect(throws: AppError.contract(serverVersion: version, minimumVersion: "1.25.1")) {
            try await account.repository.perform(command)
        }
        #expect(account.actions.isEmpty)
        #expect(try await account.h.outbox().isEmpty)
    }

    // MARK: - Text of the records

    @Test("Only live records without a title, under their derived ID, get text", arguments: StoreKind.allCases)
    func whichRecords(kind: StoreKind) async throws {
        let account = try await open(kind)
        let server = account.server
        let past = (1...4).map { Self.today.adding(days: -7 * $0) }
        let untitled = seedRecord(on: past[0], in: server)
        let named = seedRecord(on: past[1], in: server)
        server.write(named, "title", .string(try account.sealed("Refill for two", "title", of: named)), ts: 5)
        let deleted = seedRecord(on: past[2], in: server)
        server.write(deleted, "deleted_at", .number(6), ts: 6)
        let copy = seedRecord("copy", on: past[3], in: server)

        await account.repository.refresh()

        #expect(try await account.h.task(untitled)?.title == Self.title)
        #expect(try await account.h.task(named)?.title == "Refill for two")
        #expect(try await account.h.task(copy)?.title == "")
        let queued = try await account.h.outbox()
        #expect(Set(queued.map(\.entity.id)) == [untitled.rawValue])
        try await expectSent(account)
        #expect(try account.opened("title", of: untitled) == Self.title)
        #expect(server.task(deleted)?["title"] == nil)
    }

    @Test("A note that would not fit once sealed is left out", arguments: StoreKind.allCases)
    func largeNote(kind: StoreKind) async throws {
        let account = try await open(kind) {
            // Written over REST: plaintext, and small enough only as such.
            $0.server.write("series", "description", .string(String(repeating: "a", count: 60_000)), ts: 2)
        }

        try await account.repository.perform(.complete(try await series(account), at: account.h.clock.now))

        try await expectSent(account)
        #expect(try account.opened("title", of: Self.record) == Self.title)
        #expect(account.sent("description", of: Self.record).isEmpty)
    }

    @Test("Text the server refuses is not queued again after the next pull", arguments: StoreKind.allCases)
    func refusedText(kind: StoreKind) async throws {
        let account = try await open(kind)
        account.server.update {
            $0.refuse = { $0.entityId == Self.record.rawValue && $0.field == "title" ? "invalid" : nil }
        }
        try await account.repository.perform(.complete(try await series(account), at: account.h.clock.now))
        await account.repository.flush()
        #expect(account.sent("title", of: Self.record).count == 1)

        account.server.write("series", "priority", .number(2), ts: Self.later)
        await account.repository.refresh()
        await account.repository.flush()
        #expect(account.sent("title", of: Self.record).count == 1)
        expectNoText(account)
    }

    /// The marker alone is not enough: this repository would send the copy as it is.
    @Test("A repository without the account's session never copies text", arguments: StoreKind.allCases)
    func ordinaryTransport(kind: StoreKind) async throws {
        let h = try await Harness(kind, userID: Self.me)
        h.server.update { $0.memberships = [] }
        try await h.store.write { tx in
            try tx.setSyncMetadata(Data(Self.me.rawValue.utf8), for: AccountIdentity.key)
            try tx.setSyncMetadata(Data([1]), for: AccountIdentity.encryptionMarker)
        }
        h.server.seedSeries(
            TaskItem(id: "series", title: "Plain", due: .allDay(Self.nextWeek), createdAt: Fixtures.referenceDate),
            next: [Self.inTwoWeeks])
        let record = seedRecord(in: h.server)
        await h.repository.refresh()
        #expect(try await h.task(record)?.title == "")
        #expect(try await h.outbox().isEmpty)
    }
}
#endif
