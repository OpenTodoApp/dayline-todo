#if os(iOS)
import Foundation
import OpenTodoModel
import OpenTodoRepository
import OpenTodoWatchBridge
import Synchronization
import Testing
@testable import OpenTodo

/// Issue #81: what the iPhone app connects for a Watch that asks about an encrypted account: the
/// account's own repository, with the refusals only the app can decide. Invented data in memory;
/// "MARKER" stands for what must only be in the reply.
@Suite("Watch: an encrypted account's repository (issue #81)")
@MainActor
struct ProtectedWatchPortTests {
    /// Keeps what would go to WatchConnectivity.
    private final class Transport: WatchTransport {
        private let envelopes = Mutex<[WatchEnvelope]>([])

        var isReachable: Bool { true }
        var sent: [WatchEnvelope] { envelopes.withLock { $0 } }

        func updateLatest(_ envelope: WatchEnvelope) -> WatchHandoff {
            envelopes.withLock { $0.append(envelope) }
            return .accepted
        }
        func transfer(_ envelope: WatchEnvelope) { envelopes.withLock { $0.append(envelope) } }
        func sendNow(_ envelope: WatchEnvelope) { envelopes.withLock { $0.append(envelope) } }
    }

    @MainActor
    private final class State {
        var status = ProtectedWatchAccess.Status.unlocked
        /// The projects chosen for the Watch.
        var projects: [ProjectID] = []
    }

    private static let account = "account-a"
    private let state = State()
    private let transport = Transport()
    private let link: PhoneWatchAccountLink
    private let repository = FixtureRepository(
        projects: [
            Project(id: "own", name: "MARKER own", position: 1), Project(id: "team", name: "MARKER team", position: 2),
        ],
        tasks: [
            TaskItem(id: "t1", title: "MARKER one", createdAt: Date(), position: 1),
            TaskItem(id: "t2", title: "MARKER own", projectID: "own", createdAt: Date(), position: 2),
            TaskItem(id: "t3", title: "MARKER shared", projectID: "team", createdAt: Date()),
            TaskItem(
                id: "t4", title: "MARKER repeating", due: .allDay(CalendarDay(Date(), in: .current)),
                createdAt: Date(), serverFacts: TaskServerFacts(recurrence: "FREQ=DAILY")),
        ])

    init() async {
        await repository.setTeam(Team(me: "me", memberships: [ProjectMembership(projectID: "team", role: .owner)]))
        link = PhoneWatchAccountLink(transport: transport)
        let state = self.state
        link.withhold(
            accountKey: Self.account,
            protected: ProtectedWatchAccess.Port(
                status: { state.status }, projects: { state.projects }, reading: repository,
                accountKey: Self.account))
    }

    private func ask(_ command: WatchCommand? = nil, session: String? = nil) async throws -> ProtectedWatchReply {
        var replies: [ProtectedWatchReply] = []
        let request = ProtectedWatchRequest(
            id: UUID().uuidString, accountKey: Self.account, sessionID: session, command: command)
        await link.answer(try .protected(.request(request))) { envelope in
            if case let .reply(reply)? = envelope.protectedMessage { replies.append(reply) }
        }
        #expect(replies.count == 1)
        return try #require(replies.first)
    }

    private func complete(_ id: TaskID) -> WatchCommand { .complete(id, accountKey: Self.account) }

    /// Nothing handed to WatchConnectivity on its own carries content.
    private func expectNothingSent() {
        for envelope in transport.sent {
            #expect(!String(decoding: envelope.body, as: UTF8.self).contains("MARKER"))
        }
    }

    @Test("Unlocked: Today and the Inbox come from the account's repository, in the reply only")
    func reads() async throws {
        let content = try #require(try await ask().content)
        #expect(content.snapshot.items.map(\.id) == ["t4"])
        // The dated t4 is on Today. Only t1 is both unplanned and outside a project.
        let inbox = try #require(content.snapshot.lists?.lists.first { $0.id == .inbox })
        #expect(inbox.openCount == 1)
        #expect(inbox.groups.flatMap(\.taskIDs) == ["t1"])
        expectNothingSent()
    }

    @Test("Locked: nothing is read or changed")
    func locked() async throws {
        let session = try #require(try await ask().content?.sessionID)
        state.status = .locked
        let reply = try await ask(complete("t1"), session: session)
        #expect(reply.content == nil)
        #expect(reply.refusal == .locked)
        #expect(reply.outcome == .notStored)
        #expect(await repository.task("t1")?.isCompleted == false)
        expectNothingSent()
    }

    @Test("Own tasks can be completed; a shared project's and repeating ones cannot")
    func changes() async throws {
        let session = try #require(try await ask().content?.sessionID)
        for id: TaskID in ["t1", "t2"] {
            #expect(try await ask(complete(id), session: session).outcome == .stored)
            #expect(await repository.task(id)?.isCompleted == true)
        }
        for id: TaskID in ["t3", "t4"] {
            #expect(try await ask(complete(id), session: session).outcome == .refused)
            #expect(await repository.task(id)?.isCompleted == false)
        }
        expectNothingSent()
    }

    private func names(_ reply: ProtectedWatchReply) throws -> [String] {
        try #require(reply.content?.snapshot.lists).lists.compactMap(\.name)
    }

    @Test("The chosen projects come by name while unlocked, in the reply only")
    func projects() async throws {
        #expect(try names(try await ask()).isEmpty, "None chosen")
        // A project that is gone is skipped.
        state.projects = ["team", "gone", "own"]
        let reply = try await ask()
        #expect(try names(reply) == ["MARKER team", "MARKER own"])
        let own = try #require(reply.content?.snapshot.lists?.lists.first { $0.id == .project("own") })
        #expect(own.groups.flatMap(\.taskIDs) == ["t2"])
        state.status = .locked
        #expect(try await ask().content == nil)
        expectNothingSent()
    }

    @Test("A task completed from a project is reopened there; a shared project's is refused")
    func reopening() async throws {
        state.projects = ["own", "team"]
        let session = try #require(try await ask().content?.sessionID)
        let completed = try await ask(complete("t2"), session: session)
        #expect(completed.outcome == .stored)
        #expect(completed.content?.snapshot.lists?.tasks.first { $0.id == "t2" }?.isCompleted == true)
        let reopened = try await ask(.uncomplete("t2", accountKey: Self.account), session: session)
        #expect(reopened.outcome == .stored)
        #expect(reopened.content?.snapshot.lists?.tasks.first { $0.id == "t2" }?.isCompleted == false)
        #expect(await repository.task("t2")?.isCompleted == false)

        let shared = try await ask(complete("t3"), session: session)
        #expect(shared.outcome == .refused)
        #expect(shared.content?.snapshot.lists?.tasks.first { $0.id == "t3" }?.isCompleted == false)
        expectNothingSent()
    }
}
#endif
