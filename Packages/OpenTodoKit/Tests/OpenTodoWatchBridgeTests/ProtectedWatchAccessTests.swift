import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoWatchBridge

// Issue #81: what the iPhone answers a Watch that asks for an encrypted account's tasks. They go
// into the reply and nowhere else, only while the account is unlocked, whatever happens meanwhile.

private func request(
    _ id: String = "q1", account: String = fixtureAccountKey, session: String? = nil, _ command: WatchCommand? = nil
) -> ProtectedWatchRequest {
    ProtectedWatchRequest(id: id, accountKey: account, sessionID: session, command: command)
}

private func complete(_ task: TaskItem, _ id: CommandID = "c1") -> WatchCommand {
    .complete(task.id, id: id, issuedAt: Times.now, accountKey: fixtureAccountKey)
}

@Suite("Encrypted account on the iPhone: answers to the Watch (issue #81)")
@MainActor
struct ProtectedWatchAccessTests {
    let transport = FakeTransport()
    let account = FakeEncryptedAccount()

    func makeAccess() -> ProtectedWatchAccess {
        ProtectedWatchAccess(
            accountKey: fixtureAccountKey, port: account.port, transport: transport, calendar: Times.calendar,
            readLimit: .seconds(2), now: { Times.now })
    }

    func answer(_ access: ProtectedWatchAccess, _ request: ProtectedWatchRequest) async throws -> ProtectedWatchReply {
        var replies: [ProtectedWatchReply] = []
        await access.answer(request) { replies.append($0) }
        #expect(replies.count == 1, "Answered exactly once")
        return try #require(replies.first)
    }

    /// The unlocked period the Watch asks in.
    func openSession(_ access: ProtectedWatchAccess) async throws -> String {
        try #require(try await answer(access, request("open")).content?.sessionID)
    }

    var notices: [ProtectedWatchNotice.Event] {
        transport.drain().compactMap { sent in
            guard case let .notice(notice)? = sent.envelope.protectedMessage else { return nil }
            #expect(sent.channel == .now, "Never through a channel the system keeps")
            #expect(notice.accountKey == fixtureAccountKey)
            return notice.event
        }
    }

    @Test("Unlocked: Today and the lists, in the reply and nowhere else")
    func content() async throws {
        let access = makeAccess()
        let reply = try await answer(access, request())
        #expect(reply.requestID == "q1")
        #expect(reply.accountKey == fixtureAccountKey)
        #expect(reply.refusal == nil)
        #expect(reply.outcome == nil)
        let content = try #require(reply.content)
        #expect(content.sessionID == access.session)
        #expect(content.validFor == ProtectedWatchAccess.lifetime)
        #expect(content.snapshot.accountKey == fixtureAccountKey)
        #expect(content.snapshot.items.map(\.id).contains(Tasks.today.id))
        #expect(content.snapshot.lists?.lists.contains { $0.id == .inbox && $0.openCount == 1 } == true)
        #expect(content.snapshot.ahead == nil)
        #expect(content.snapshot.coveredThrough == nil)
        #expect(content.snapshot.appliedCommandIDs.isEmpty)
        #expect(transport.drain().isEmpty)
    }

    @Test("Locked, or still being checked: no task", arguments: [ProtectedWatchAccess.Status.locked, .checking])
    func locked(_ status: ProtectedWatchAccess.Status) async throws {
        account.status = status
        let access = makeAccess()
        let reply = try await answer(access, request(session: "old", complete(Tasks.today)))
        #expect(reply.content == nil)
        #expect(reply.refusal == (status == .checking ? .checking : .locked))
        #expect(reply.outcome == .notStored)
        #expect(access.session == nil)
        #expect(account.performed.isEmpty)
        #expect(account.checks == 1)
    }

    @Test("Another account is never read or changed")
    func otherAccount() async throws {
        let access = makeAccess()
        let session = try await openSession(access)
        let asked = try await answer(access, request(account: "other", session: session))
        #expect(asked.refusal == .otherAccount)
        // The right account around a change for another one.
        let foreign = WatchCommand.complete(Tasks.today.id, id: "c1", issuedAt: Times.now, accountKey: "other")
        let changed = try await answer(access, request(session: session, foreign))
        #expect(changed.content == nil)
        #expect(changed.outcome == .notStored)
        #expect(account.performed.isEmpty)
    }

    @Test("Locked while Today is read: the tasks stay on the iPhone")
    func locksWhileReading() async throws {
        account.onRead { $0.status = .locked }
        let reply = try await answer(makeAccess(), request())
        #expect(reply.content == nil)
        #expect(reply.refusal == .locked)
    }

    @Test("Locked between the look at the task and the write: nothing is written")
    func locksBeforeTheWrite() async throws {
        let access = makeAccess()
        let session = try await openSession(access)
        account.onRead { $0.status = .locked }
        let reply = try await answer(access, request(session: session, complete(Tasks.today)))
        #expect(reply.outcome == .notStored)
        #expect(reply.content == nil)
        #expect(account.performed.isEmpty)
    }

    @Test("Locking ends the unlocked period; the Watch hears it, and what it showed changes nothing")
    func sessions() async throws {
        let access = makeAccess()
        // The Watch has nothing yet.
        account.status = .locked
        access.statusChanged()
        #expect(notices.isEmpty)
        account.status = .unlocked
        access.statusChanged()
        #expect(notices == [.available])

        let first = try await openSession(access)
        account.status = .locked
        access.statusChanged()
        access.statusChanged()
        #expect(notices == [.ended])
        account.status = .unlocked
        access.statusChanged()
        let reply = try await answer(access, request(session: first, complete(Tasks.today)))
        #expect(reply.refusal == .ended)
        #expect(reply.outcome == .notStored)
        #expect(account.performed.isEmpty)
        #expect(try await openSession(access) != first)
    }

    @Test("Closed: told once, then nothing more")
    func close() async throws {
        let access = makeAccess()
        let session = try await openSession(access)
        access.close()
        access.close()
        #expect(notices == [.ended])
        let reply = try await answer(access, request(session: session, complete(Tasks.today)))
        #expect(reply.refusal == .otherAccount)
        #expect(account.performed.isEmpty)
        access.statusChanged()
        #expect(notices.isEmpty)
    }

    @Test("Out of reach, no notice is left with the system")
    func noticeOutOfReach() async throws {
        let access = makeAccess()
        _ = try await openSession(access)
        transport.setReachable(false)
        access.close()
        #expect(transport.drain().isEmpty)
    }

    @Test("Complete and Mark as not done, once each, with the tasks as they are afterwards")
    func changes() async throws {
        let access = makeAccess()
        let session = try await openSession(access)
        for _ in 0..<2 {
            // The second time as after a lost answer.
            let reply = try await answer(access, request(session: session, complete(Tasks.today)))
            #expect(reply.outcome == .stored)
            let item = reply.content?.snapshot.items.first { $0.id == Tasks.today.id }
            #expect(item?.isCompleted == true)
        }
        #expect(account.performed.map(\.id) == ["c1"])
        let undo = WatchCommand.uncomplete(
            Tasks.today.id, id: "c2", issuedAt: Times.now, accountKey: fixtureAccountKey)
        let reply = try await answer(access, request(session: session, undo))
        #expect(reply.outcome == .stored)
        #expect(reply.content?.snapshot.items.first { $0.id == Tasks.today.id }?.isCompleted == false)
        #expect(account.performed.map(\.id) == ["c1", "c2"])
    }

    @Test("A task completed from a list is not open there in the answer")
    func completedFromAList() async throws {
        let access = makeAccess()
        let session = try await openSession(access)
        let reply = try await answer(access, request(session: session, complete(Tasks.inbox)))
        #expect(reply.outcome == .stored)
        #expect(reply.content?.snapshot.lists?.lists.first { $0.id == .inbox }?.openCount == 0)
    }

    @Test("Repeating, shared and missing tasks are refused, not changed")
    func refusedTasks() async throws {
        let repeating = TaskItem(
            id: "repeating", title: "Repeating", due: .allDay(Times.today), createdAt: Times.now,
            serverFacts: TaskServerFacts(recurrence: "FREQ=DAILY"))
        let occurrence = TaskItem(
            id: "occurrence", title: "Occurrence", due: .allDay(Times.today), createdAt: Times.now,
            serverFacts: TaskServerFacts(seriesID: "repeating"))
        let account = FakeEncryptedAccount(tasks: [repeating, occurrence, Tasks.today])
        account.share(Tasks.today.id)
        let access = ProtectedWatchAccess(
            accountKey: fixtureAccountKey, port: account.port, transport: transport, calendar: Times.calendar,
            readLimit: .seconds(2), now: { Times.now })
        let session = try await openSession(access)
        for task in [repeating, occurrence, Tasks.today, Tasks.timed] {
            let reply = try await answer(access, request(session: session, complete(task)))
            #expect(reply.outcome == .refused, "\(task.id)")
            #expect(reply.content != nil, "The tasks stay on the Watch")
        }
        #expect(account.performed.isEmpty)
    }

    @Test("A dictated task is created once, with its date")
    func dictation() async throws {
        let access = makeAccess()
        let session = try await openSession(access)
        let due = Due.allDay(Times.today.adding(days: 1))
        let command = WatchCommand.createFromDictation(
            title: "Call the plumber tomorrow", taskID: "new", id: "c1", issuedAt: Times.now,
            accountKey: fixtureAccountKey, recognised: .init(title: "Call the plumber", due: due))
        for _ in 0..<2 {
            #expect(try await answer(access, request(session: session, command)).outcome == .stored)
        }
        #expect(account.performed.count == 1)
        guard case let .create(id, task)? = account.performed.first else {
            Issue.record("No task was created")
            return
        }
        #expect(id == "c1")
        #expect(task.id == "new")
        #expect(task.title == "Call the plumber")
        #expect(task.due == due)
    }

    @Test("A write that fails is not called stored, and can be tried again")
    func failedWrite() async throws {
        let access = makeAccess()
        let session = try await openSession(access)
        account.fail(with: TestFailure.diskFull)
        #expect(try await answer(access, request(session: session, complete(Tasks.today))).outcome == .notStored)
        account.fail(with: nil)
        #expect(try await answer(access, request(session: session, complete(Tasks.today))).outcome == .stored)
    }

    @Test("Questions are answered one after the other")
    func order() async throws {
        let access = makeAccess()
        let session = try await openSession(access)
        let log = AnswerLog()
        let account = self.account
        let first = Task {
            await access.answer(request("a", session: session, complete(Tasks.today))) {
                log.entries.append("\($0.requestID) after \(account.performed.count)")
            }
        }
        let second = Task {
            await access.answer(request("b", session: session, complete(Tasks.timed, "c2"))) {
                log.entries.append("\($0.requestID) after \(account.performed.count)")
            }
        }
        await first.value
        await second.value
        #expect(log.entries.map { $0.suffix(1) } == ["1", "2"], "The second change waited for the first answer")
    }
}

@MainActor
private final class AnswerLog {
    var entries: [String] = []
}

@Suite("Watch link: an encrypted account (issue #81)")
@MainActor
struct ProtectedWatchLinkTests {
    let transport = FakeTransport()
    let account = FakeEncryptedAccount()

    func makeLink() -> PhoneWatchAccountLink {
        PhoneWatchAccountLink(transport: transport, calendar: Times.calendar, timing: .immediate, now: { Times.now })
    }

    func ask(
        _ link: PhoneWatchAccountLink, _ request: ProtectedWatchRequest
    ) async throws -> [ProtectedWatchReply] {
        var replies: [ProtectedWatchReply] = []
        await link.answer(try .protected(.request(request))) { envelope in
            if case let .reply(reply)? = envelope.protectedMessage { replies.append(reply) }
        }
        return replies
    }

    @Test("The application context says only that the Watch may ask; the tasks are in the reply")
    func withholdProtected() async throws {
        let link = makeLink()
        link.withhold(accountKey: fixtureAccountKey, protected: account.port)
        let snapshot = try #require(transport.snapshots.last)
        #expect(snapshot.isWithheld)
        #expect(snapshot.isProtected)
        #expect(snapshot.items.isEmpty)
        #expect(snapshot.totalCount == 0)
        #expect(snapshot.lists == nil)

        transport.clear()
        let reply = try #require(try await ask(link, request()).first)
        #expect(reply.content?.snapshot.items.isEmpty == false)
        #expect(transport.drain().isEmpty)
    }

    @Test("Ordinary changes of the account are still not taken in, and Today is not sent")
    func queuedChanges() async throws {
        let link = makeLink()
        link.withhold(accountKey: fixtureAccountKey, protected: account.port)
        transport.clear()
        await link.receive(commandsEnvelope(.complete(Tasks.today.id, id: "w1")))
        #expect(account.performed.isEmpty)
        #expect(transport.acks().isEmpty)
        #expect(transport.snapshots.map(\.isProtected) == [true])
    }

    @Test("Withheld for another reason: no marker, no answer with tasks")
    func withholdOtherwise() async throws {
        let link = makeLink()
        link.withhold(accountKey: fixtureAccountKey)
        #expect(transport.snapshots.map(\.isProtected) == [false])
        #expect(try await ask(link, request()).map(\.refusal) == [.checking])
    }

    @Test("Another account, or a sign-out, ends what the Watch got")
    func accountChange() async throws {
        let link = makeLink()
        link.withhold(accountKey: fixtureAccountKey, protected: account.port)
        let session = try #require(try await ask(link, request()).first?.content?.sessionID)
        transport.clear()
        link.withhold(accountKey: "other", protected: FakeEncryptedAccount(tasks: []).port)
        let sent = transport.drain()
        #expect(
            sent.compactMap { $0.envelope.protectedMessage } == [
                .notice(ProtectedWatchNotice(accountKey: fixtureAccountKey, event: .ended))
            ])

        let late = try await ask(link, request(session: session, complete(Tasks.today)))
        #expect(late.map(\.refusal) == [.otherAccount])
        #expect(late.map(\.outcome) == [.notStored])
        #expect(transport.snapshots.map(\.accountKey) == ["other"], "The Watch did not know")
        #expect(account.performed.isEmpty)

        link.signOut()
        #expect(link.protectedAccess == nil)
        #expect(try await ask(link, request(account: "other")).map(\.refusal) == [.otherAccount])
    }

    @Test("Before the app opened an account, the Watch is asked to wait")
    func starting() async throws {
        let link = makeLink()
        #expect(try await ask(link, request()).map(\.refusal) == [.checking])
    }

    @Test("A message that is no question gets no answer")
    func otherMessages() async throws {
        let link = makeLink()
        link.withhold(accountKey: fixtureAccountKey, protected: account.port)
        var answers = 0
        await link.answer(commandsEnvelope(.complete(Tasks.today.id))) { _ in answers += 1 }
        await link.answer(try .snapshotRequest(WatchSnapshotRequest(requestedAt: Times.now))) { _ in answers += 1 }
        #expect(answers == 0)
    }
}
