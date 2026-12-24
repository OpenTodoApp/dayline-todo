#if canImport(CryptoKit) && canImport(CommonCrypto)
import CryptoKit
import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoWatchBridge
import Synchronization
import Testing
@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// Issue #81: the Watch of an unlocked encrypted account while its server is restored. The Watch
/// changes no shared task of such an account. But an ID can stand for a shared task of somebody else
/// at one moment and for the account's own private one at the next, and the backup can have a task in
/// the Inbox that the device had in the shared project. ``LiveRestoreDelayedActionTests`` covers the
/// ordinary account.
///
/// The encrypted session, the repository and both ends of the live messages are the app's own. The
/// server's answers and all data are synthetic.
@Suite("LiveRepository: an encrypted account's Watch after a server restore")
@MainActor
struct LiveRestoreProtectedWatchTests {
    /// The server with the profile and the key record of the encrypted account.
    typealias Wire = LiveEncryptedProjectMoveTests.Wire

    static let account = "home"
    /// In the shared project `reno`, with the same text whoever owns it.
    static let paint: TaskID = "paint"
    /// In the shared project on the device, and in the Inbox in the backup.
    static let primer: TaskID = "primer"

    // MARK: - The account, its iPhone and its Watch

    final class Transport: WatchTransport {
        private let envelopes = Mutex<[WatchEnvelope]>([])

        var isReachable: Bool { true }
        var sent: [String] { envelopes.withLock { $0.map { String(decoding: $0.body, as: UTF8.self) } } }

        func updateLatest(_ envelope: WatchEnvelope) -> WatchHandoff {
            envelopes.withLock { $0.append(envelope) }
            return .accepted
        }
        func transfer(_ envelope: WatchEnvelope) { envelopes.withLock { $0.append(envelope) } }
        func sendNow(_ envelope: WatchEnvelope) { envelopes.withLock { $0.append(envelope) } }
    }

    @MainActor
    final class Devices {
        let h: Harness
        let wire: Wire
        let repository: LiveRepository
        /// Seals like another device of the account.
        let content: EncryptedContent
        let transport = Transport()
        let phone: PhoneWatchAccountLink
        let watch = ProtectedWatchStore()
        var status = ProtectedWatchAccess.Status.unlocked

        /// Opens the account on the store of `h` and unlocks it. The clock really sleeps: Today is
        /// followed here, and the wait for its next day must not return at once.
        init(_ h: Harness) async throws {
            self.h = h
            wire = Wire(server: h.server, store: h.store)
            let now = h.clock.now
            let owner = AccountID(rawValue: account)
            let address = try ServerAddress(parsing: "opentodo.example.com")
            let client = OpenTodoClient(
                server: try #require(ServerConfiguration(baseURL: address.url)), transport: wire,
                auth: OpenTodoTokenAuth(token: "ot_test_token_not_real"),
                environment: ClientEnvironment(now: { now }, jitter: { 0.5 }, sleep: { _ in }))
            let stored = StoredAccount(
                id: owner,
                account: SignedInAccount(
                    server: address, connectionMode: .tunnelOnly, userID: "u-me", encryptionEnabled: true),
                signedInAt: now)
            let credentials = InMemoryCredentialStore()
            var session: EncryptedSessionTransport?
            repository = try LiveRepository.accountBound(
                store: h.store, accountID: account, client: client, userID: "u-me",
                options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }),
                clock: LiveRepositoryClock(now: { h.clock.now }, sleep: LiveRepositoryClock.system.sleep)
            ) { database in
                let made = try EncryptedSessionTransport(
                    account: stored, client: client, credentials: credentials, database: database)
                session = made
                return made
            }
            // Invented, as the key record of ``Wire``.
            try await #require(session?.unlocking).unlock(
                .recovery("QCAY-FA4E-QWDI-PCEJ-RKFY-ZDMO-R6IJ-DEUT-SSKZ-NF4Y-TGNJ-XHE5-T2PQ-QLMG"))
            let saved = try #require(try credentials.credential(.contentKey, for: owner))
            let key = try JSONDecoder().decode(ContentKey.self, from: #require(Data(base64Encoded: saved.value)))
            content = try EncryptedContent(key: SymmetricKey(data: key.key))
            phone = PhoneWatchAccountLink(transport: transport)
            open()
            var withheld = TodaySnapshot.withheld(at: Date(), accountKey: account)
            withheld.setProtected(true)
            watch.follow(withheld)
            watch.setInFront(true)
        }

        /// As `ProtectedWatchPort.swift` connects the account's repository.
        func open() {
            let repository = repository
            phone.withhold(
                accountKey: account,
                protected: .init(
                    status: { [weak self] in self?.status ?? .locked },
                    today: { OthersTasksFilter.todayAhead(of: repository) },
                    completedToday: { OthersTasksFilter.completedToday(of: repository) },
                    lists: { Self.lists(of: repository) },
                    task: { try await repository.currentTask($0) },
                    allowsChange: { task in
                        let projects = try await repository.currentProjects()
                        return await !repository.currentTeam().sharesTasks(of: task.projectID, in: projects)
                    },
                    perform: { try await CompletionCascade.perform($0, for: $1, on: repository, fromWatch: true) },
                    dayStartMinutes: { repository.dayStartMinutes }))
        }

        /// The Inbox and the project `reno`, as chosen for the Watch.
        private static func lists(of repository: LiveRepository) -> AsyncStream<WatchListSource> {
            AsyncStream { continuation in
                let task = Task {
                    let contents = WatchListsFeed.updates(
                        of: repository, workspace: once(nil), favorites: once(["reno"]))
                    for await content in contents {
                        continuation.yield(
                            WatchListSource(
                                inbox: content.inbox, upcoming: content.upcoming,
                                projects: content.projects.map {
                                    .init(id: $0.project.id, name: $0.project.name, tasks: $0.tasks)
                                }))
                    }
                    continuation.finish()
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }

        private static func once<Value: Sendable>(_ value: Value) -> AsyncStream<Value> {
            AsyncStream { continuation in
                continuation.yield(value)
                continuation.finish()
            }
        }

        /// Sends `request` over the wire and gives the answer to the Watch.
        @discardableResult
        func send(_ request: ProtectedWatchRequest) async throws -> ProtectedWatchReply {
            var replies: [ProtectedWatchReply] = []
            await phone.answer(try .protected(.request(request))) { envelope in
                if case let .reply(reply)? = envelope.protectedMessage { replies.append(reply) }
            }
            #expect(replies.count == 1)
            let reply = try #require(replies.first)
            watch.receive(reply, to: request)
            return reply
        }

        /// What the Watch shows when the user opens its app now.
        func look() async throws -> TodaySnapshot {
            watch.leaveScreen()
            watch.setInFront(true)
            guard let question = watch.takeRequest(isPhoneReachable: true) else { throw NotAsked() }
            return try #require(try await send(question).content).snapshot
        }

        /// Makes a change from the Watch and says what became of it.
        func perform(_ command: WatchCommand) async throws -> ProtectedWatchReply.Outcome? {
            try await send(ask(command)).outcome
        }

        /// Only with the tasks of an unlocked period on screen.
        func ask(_ command: WatchCommand) throws -> ProtectedWatchRequest {
            guard let request = watch.takeRequest(for: command, isPhoneReachable: true) else {
                throw NotAsked()
            }
            return request
        }

        /// Pulls and sends until nothing waits.
        func settle() async throws {
            for _ in 0..<2 {
                await repository.refresh()
                await repository.flush()
            }
            #expect(try await h.outbox().isEmpty)
        }

        /// The fields of `task` that the device ever sent.
        func sentFields(of task: TaskID) -> [String] {
            wire.uploads.flatMap(\.ops).filter { $0.entityId == task.rawValue }.map(\.field)
        }
    }

    /// The Watch had nothing to ask.
    private struct NotAsked: Error {}

    private struct ContentKey: Decodable {
        var key: Data
    }

    /// The account with the shared project `reno`, which `owner` owns.
    private func makeAccount(_ kind: StoreKind, owner: String) async throws -> Devices {
        let h = try await Harness(kind, userID: "u-me")
        // The session measures how old the memberships are with the device's clock.
        h.clock.advance(by: Date().timeIntervalSince(h.clock.now) - 1)
        let now = h.clock.now
        h.server.update {
            $0.healthVersion = "1.25.1"
            $0.serverTime = Int64(now.timeIntervalSince1970 * 1_000)
            $0.memberships = [Self.membership(owner)]
        }
        seedProject(on: h)
        h.server.seed(TaskItem(id: Self.primer, title: "Primer", projectID: "reno", createdAt: Fixtures.referenceDate))
        let devices = try await Devices(h)
        await devices.repository.refresh()
        try #require(try await h.task(Self.paint)?.projectID == "reno")
        try #require(try await h.task(Self.primer)?.projectID == "reno")
        return devices
    }

    private static func membership(_ owner: String) -> JSONValue {
        LiveEncryptedProjectMoveTests.membership("reno", owner: owner, role: owner == "u-me" ? "owner" : "editor")
    }

    /// The project with its task, overdue so that it is in Today whatever the time is.
    private func seedProject(on h: Harness, ts: Int64 = 1) {
        h.server.write("project", "reno", "name", .string("Reno"), ts: ts)
        h.server.write("project", "reno", "position", .number(1), ts: ts)
        h.server.seed(
            TaskItem(
                id: Self.paint, title: "Paint", due: .allDay(CalendarDay(Date(), in: .current).adding(days: -2)),
                projectID: "reno", createdAt: Fixtures.referenceDate), ts: ts)
    }

    /// The server comes back from a backup, and first lists no shared project.
    private func restore(_ devices: Devices, generation: Int) async throws {
        devices.h.server.restoreEmptyBackup(generation: "generation-\(generation)")
        devices.h.server.update { $0.memberships = [] }
        try await devices.settle()
        #expect(try await devices.h.task(Self.paint) == nil)
    }

    /// The server lists the project with the same IDs and text as `owner`'s.
    private func list(as owner: String, on devices: Devices) async throws {
        devices.h.server.update { $0.memberships = [Self.membership(owner)] }
        seedProject(on: devices.h)
        try await devices.settle()
        #expect(try await devices.h.task(Self.paint)?.title == "Paint")
    }

    /// The sharing ends and the server sends the owner everything again, as personal.
    private func endSharing(on devices: Devices) async throws {
        devices.h.server.update { $0.memberships = [] }
        try await devices.settle()
        #expect(try await devices.h.task(Self.paint) == nil)
        devices.h.server.update { state in
            for var op in state.log {
                op.seq = Int64(state.log.count + 1)
                state.log.append(op)
            }
        }
        try await devices.settle()
        #expect(try await devices.h.task(Self.paint)?.projectID == "reno")
    }

    /// The row of `task` on the Watch.
    private func row(_ task: TaskID, in snapshot: TodaySnapshot) throws -> TodaySnapshot.Item {
        try #require((snapshot.items + (snapshot.lists?.tasks ?? [])).first { $0.id == task })
    }

    /// The change that the Watch app makes on `row`.
    private func change(_ row: TodaySnapshot.Item, id: CommandID, to completed: Bool = true) -> WatchCommand {
        let shown = WatchCommand.Shown(row)
        return completed
            ? .complete(row.id, id: id, accountKey: Self.account, shown: shown, namesake: row.namesake)
            : .uncomplete(row.id, id: id, accountKey: Self.account, shown: shown, namesake: row.namesake)
    }

    // MARK: - Tests

    /// How the Watch has the change made on the other owner's row.
    enum Origin: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// Made on what this unlocked period showed.
        case row
        /// It waits on the Watch since before the account was encrypted, with the mark that an
        /// ordinary account's row has.
        case backlog
        var testDescription: String { rawValue }
    }

    @Test(
        "A change made on another owner's task does not reach the account's own one that is back",
        .timeLimit(.minutes(5)), arguments: Origin.allCases, StoreKind.allCases)
    func ownTaskReturns(origin: Origin, kind: StoreKind) async throws {
        let devices = try await makeAccount(kind, owner: "u-me")
        try await restore(devices, generation: 2)
        try await list(as: "u-other", on: devices)
        let foreign = try row(Self.paint, in: try await devices.look())
        var stale = change(foreign, id: "stale")
        if origin == .backlog {
            let marks = try #require(await firstValue(from: devices.repository.namesakes()))
            stale = .complete(
                Self.paint, id: "stale", accountKey: Self.account, shown: WatchCommand.Shown(foreign),
                namesake: try #require(marks[Self.paint]).mark)
        }

        // The project is shared: nothing is changed from here, whoever owns it.
        #expect(try await devices.perform(change(foreign, id: "shared")) == .refused)
        #expect(try await devices.h.task(Self.paint)?.isCompleted == false)

        // The account's own project is back, and nobody else is in it any more.
        try await restore(devices, generation: 3)
        try await list(as: "u-me", on: devices)
        try await endSharing(on: devices)
        let sent = devices.sentFields(of: Self.paint)

        #expect(try await devices.perform(stale) == .refused)
        #expect(try await devices.h.task(Self.paint)?.isCompleted == false)
        try await devices.settle()
        #expect(devices.sentFields(of: Self.paint) == sent)

        // Made on the row that shows the own task, it is stored.
        let own = try row(Self.paint, in: try await devices.look())
        #expect(own.namesake == nil)
        #expect(try await devices.perform(change(own, id: "fresh")) == .stored)
        #expect(try await devices.h.task(Self.paint)?.isCompleted == true)
        try await devices.settle()
        #expect(devices.sentFields(of: Self.paint) == sent + ["completed_at", "completed_by"])
    }

    @Test(
        "A private task that has the ID of one kept aside can be completed and reopened",
        .timeLimit(.minutes(5)), arguments: StoreKind.allCases)
    func privateNamesake(kind: StoreKind) async throws {
        let devices = try await makeAccount(kind, owner: "u-me")
        let server = devices.h.server
        // The backup is from before the task went into the project: it is in the Inbox, sealed. A
        // former member's project with the same IDs is listed at once.
        server.restoreEmptyBackup(generation: "generation-2")
        server.update { $0.memberships = [Self.membership("u-other")] }
        seedProject(on: devices.h)
        let title = try devices.content.seal(
            "Buy primer", for: LiveEncryptedProjectMoveTests.title(of: Self.primer), format: .v1)
        server.seed(TaskItem(id: Self.primer, title: title, createdAt: Fixtures.referenceDate))
        try await devices.settle()
        let stored = try #require(try await devices.h.task(Self.primer))
        #expect(stored.projectID == nil && stored.title == "Buy primer")
        let sent = devices.wire.uploads.count

        // From before the restore: it was made on the task in the project.
        let shown = try row(Self.primer, in: try await devices.look())
        var stale = change(shown, id: "stale")
        stale = .complete(Self.primer, id: stale.id, accountKey: Self.account, shown: stale.shown)
        #expect(try await devices.perform(stale) == .refused)
        #expect(try await devices.h.task(Self.primer)?.isCompleted == false)

        #expect(shown.namesake != nil)
        #expect(try await devices.perform(change(shown, id: "done")) == .stored)
        #expect(try await devices.h.task(Self.primer)?.isCompleted == true)
        let completed = try row(Self.primer, in: try await devices.look())
        #expect(completed.isCompleted && completed.namesake == shown.namesake)
        #expect(try await devices.perform(change(completed, id: "back", to: false)) == .stored)
        #expect(try await devices.h.task(Self.primer)?.isCompleted == false)
        try await devices.settle()

        // Only the completion left the device: no text, and nothing of the shared project.
        let ops = devices.wire.uploads.dropFirst(sent).flatMap(\.ops)
        #expect(!ops.isEmpty)
        #expect(ops.allSatisfy { $0.entityId == Self.primer.rawValue })
        #expect(Set(ops.map(\.field)) == ["completed_at", "completed_by"])
        #expect(server.task(Self.primer)?["title"] == .string(title))
    }

    @Test(
        "Locked, closed or signed out, a marked change is not taken in, and no mark leaves the reply",
        .timeLimit(.minutes(5)))
    func lockedAccount() async throws {
        let devices = try await makeAccount(.sqlite, owner: "u-me")
        let server = devices.h.server
        server.restoreEmptyBackup(generation: "generation-2")
        server.update { $0.memberships = [Self.membership("u-other")] }
        seedProject(on: devices.h)
        let title = try devices.content.seal(
            "Buy primer", for: LiveEncryptedProjectMoveTests.title(of: Self.primer), format: .v1)
        server.seed(TaskItem(id: Self.primer, title: title, createdAt: Fixtures.referenceDate))
        try await devices.settle()
        let shown = try row(Self.primer, in: try await devices.look())
        let mark = try #require(shown.namesake)
        let uploads = devices.wire.uploads.count

        let requests = try ["locked", "later", "out"].map { try devices.ask(change(shown, id: $0)) }
        devices.status = .locked
        devices.phone.protectedAccess?.statusChanged()
        let locked = try await devices.send(requests[0])
        #expect(locked.refusal == .locked && locked.outcome == .notStored && locked.content == nil)

        // Unlocked again: the change was made on what the earlier period showed.
        devices.status = .unlocked
        devices.phone.protectedAccess?.statusChanged()
        let later = try await devices.send(requests[1])
        #expect(later.refusal == .ended && later.outcome == .notStored && later.content == nil)

        devices.phone.signOut()
        let out = try await devices.send(requests[2])
        #expect(out.refusal == .otherAccount && out.outcome == .notStored && out.content == nil)

        #expect(try await devices.h.task(Self.primer)?.isCompleted == false)
        await devices.repository.flush()
        #expect(devices.wire.uploads.count == uploads)
        for body in devices.transport.sent {
            #expect(!body.contains(mark) && !body.contains("rimer") && !body.contains("Paint"))
        }
    }
}
#endif
