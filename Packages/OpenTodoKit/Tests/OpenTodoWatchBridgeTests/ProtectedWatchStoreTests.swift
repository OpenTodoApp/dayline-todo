import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoWatchBridge

// Issue #81: an encrypted account's tasks on the Watch: whose they are, how long they may be
// shown, what clears them, and that nothing of them is ever saved there.

private func content(
    _ key: String = fixtureAccountKey, session: String = "s1", validFor: TimeInterval = 60
) -> ProtectedWatchReply.Content {
    ProtectedWatchReply.Content(
        sessionID: session, validFor: validFor,
        snapshot: TodaySnapshot(generatedAt: Times.now, buckets: Tasks.buckets, accountKey: key))
}

@Suite("Encrypted account on the Watch: tasks in memory (issue #81)")
@MainActor
struct ProtectedWatchStoreTests {
    let clock = TestClock()
    let instants = TestInstants()

    /// A store that follows the encrypted account, with the app in front.
    func makeStore() -> ProtectedWatchStore {
        let store = ProtectedWatchStore(calendar: Times.calendar, now: clock.closure, instant: instants.closure)
        store.follow(protectedSnapshot())
        store.setInFront(true)
        return store
    }

    /// A store with the account's tasks, asked for just now.
    func makeOpenStore() throws -> ProtectedWatchStore {
        let store = makeStore()
        let request = try #require(store.takeRequest(isPhoneReachable: true))
        store.receive(ProtectedWatchReply(request, content: content()), to: request)
        #expect(store.state == .open)
        return store
    }

    func shown(_ store: ProtectedWatchStore) -> WatchTodayContent {
        store.content(over: WatchTodayStore.inMemory(snapshot: protectedSnapshot(), calendar: Times.calendar).content())
    }

    func showsNothing(_ store: ProtectedWatchStore) -> Bool {
        shown(store).allRows.isEmpty && store.lists() == nil && store.day == nil
    }

    func complete(_ task: TaskItem = Tasks.today, _ id: CommandID = "c1") -> WatchCommand {
        .complete(task.id, id: id, issuedAt: Times.now, accountKey: fixtureAccountKey)
    }

    // MARK: Asking

    @Test("Asks only for an encrypted account, in front, one question at a time")
    func asking() throws {
        let store = ProtectedWatchStore(calendar: Times.calendar, now: clock.closure, instant: instants.closure)
        #expect(store.state == .inactive)
        store.setInFront(true)
        store.follow(.withheld(at: Times.now, accountKey: fixtureAccountKey))
        #expect(!store.isActive, "Withheld for another reason, or by an older iPhone app")
        #expect(store.takeRequest(isPhoneReachable: true) == nil)

        store.setInFront(false)
        store.follow(protectedSnapshot())
        #expect(store.state == .asking)
        #expect(store.takeRequest(isPhoneReachable: true) == nil)
        store.setInFront(true)
        let request = try #require(store.takeRequest(isPhoneReachable: true))
        #expect(request.accountKey == fixtureAccountKey)
        #expect(request.sessionID == nil)
        #expect(request.command == nil)
        #expect(store.takeRequest(isPhoneReachable: true) == nil)
    }

    @Test("The answer shows Today, and is renewed before its time is up")
    func answered() throws {
        let store = try makeOpenStore()
        let content = shown(store)
        #expect(!content.isPhoneWithheld)
        #expect(content.row(for: Tasks.today.id)?.item.title == Tasks.today.title)
        #expect(store.day == Times.today)
        instants.advance(by: 29)
        #expect(store.takeRequest(isPhoneReachable: true) == nil)
        instants.advance(by: 1)
        #expect(store.takeRequest(isPhoneReachable: true)?.sessionID == "s1")
    }

    // MARK: Whose

    @Test("Only the answer to an open question about this account is shown")
    func identity() throws {
        let store = makeStore()
        let request = try #require(store.takeRequest(isPhoneReachable: true))
        let other = ProtectedWatchRequest(id: "other", accountKey: fixtureAccountKey)
        store.receive(ProtectedWatchReply(other, content: content()), to: other)
        #expect(store.state == .asking, "Never asked")
        store.receive(ProtectedWatchReply(other, content: content()), to: request)
        #expect(store.state == .unavailable(.noAnswer), "The answer to something else")
        store.receive(ProtectedWatchReply(request, content: content()), to: request)
        #expect(showsNothing(store), "Not a second time")

        store.askNow()
        let next = try #require(store.takeRequest(isPhoneReachable: true))
        store.receive(ProtectedWatchReply(next, content: content("other")), to: next)
        #expect(showsNothing(store), "Tasks of another account")
    }

    // MARK: How long

    @Test("At most a minute from the question, whatever the iPhone says and the time of day is")
    func expiry() throws {
        let store = makeStore()
        let request = try #require(store.takeRequest(isPhoneReachable: true))
        instants.advance(by: 15)
        store.receive(ProtectedWatchReply(request, content: content(validFor: 3_600)), to: request)
        // Setting the Watch's clock back does not help.
        clock.advance(by: -7_200)
        instants.advance(by: 44)
        #expect(!store.expire())
        #expect(!showsNothing(store))
        instants.advance(by: 1)
        #expect(store.expire())
        #expect(store.state == .asking)
        #expect(showsNothing(store))
    }

    @Test("An answer that comes after its time is not shown", arguments: [60.0, 0, -5])
    func lateAnswer(_ validFor: TimeInterval) throws {
        let store = makeStore()
        let request = try #require(store.takeRequest(isPhoneReachable: true))
        instants.advance(by: validFor == 60 ? 60 : 1)
        store.receive(ProtectedWatchReply(request, content: content(validFor: validFor)), to: request)
        #expect(showsNothing(store))
    }

    // MARK: Cleared

    enum Clearing: CaseIterable {
        case lockNotice, otherAccount, signedOut, ordinaryAgain, outOfReach, background
    }

    @Test("Cleared at once, and an answer on its way is not taken any more", arguments: Clearing.allCases)
    func cleared(_ reason: Clearing) throws {
        let store = try makeOpenStore()
        instants.advance(by: 30)
        let renewal = try #require(store.takeRequest(isPhoneReachable: true))
        switch reason {
        case .lockNotice:
            store.receive(ProtectedWatchNotice(accountKey: fixtureAccountKey, event: .ended))
            #expect(store.state == .unavailable(.locked))
        case .otherAccount:
            store.follow(protectedSnapshot("other"))
            #expect(store.state == .asking)
        case .signedOut:
            store.follow(.signedOut(at: Times.now))
            #expect(store.state == .inactive)
        case .ordinaryAgain:
            store.follow(TodaySnapshot(generatedAt: Times.now, buckets: Tasks.buckets, accountKey: fixtureAccountKey))
            #expect(store.state == .inactive)
        case .outOfReach:
            #expect(store.takeRequest(isPhoneReachable: false) == nil)
            #expect(store.state == .unavailable(.phoneNotReachable))
        case .background:
            store.leaveScreen()
            #expect(store.state == .asking)
        }
        #expect(showsNothing(store))
        store.receive(ProtectedWatchReply(renewal, content: content()), to: renewal)
        #expect(showsNothing(store))
    }

    @Test("A notice about another account changes nothing")
    func foreignNotice() throws {
        let store = try makeOpenStore()
        store.receive(ProtectedWatchNotice(accountKey: "other", event: .ended))
        #expect(store.state == .open)
    }

    @Test("The iPhone says locked, or that the period ended: the tasks go; unlocked, it asks again")
    func refusals() throws {
        let store = try makeOpenStore()
        instants.advance(by: 30)
        let first = try #require(store.takeRequest(isPhoneReachable: true))
        store.receive(ProtectedWatchReply(first, refusal: .ended), to: first)
        #expect(showsNothing(store))
        #expect(store.state == .asking)
        let second = try #require(store.takeRequest(isPhoneReachable: true), "At once")
        #expect(second.sessionID == nil)
        store.receive(ProtectedWatchReply(second, refusal: .locked), to: second)
        #expect(store.state == .unavailable(.locked))
        #expect(store.takeRequest(isPhoneReachable: true) == nil)
        store.receive(ProtectedWatchNotice(accountKey: fixtureAccountKey, event: .available))
        #expect(store.takeRequest(isPhoneReachable: true) != nil)
    }

    @Test("With the wrist down nothing is asked, and the tasks still expire")
    func notInFront() throws {
        let store = try makeOpenStore()
        store.setInFront(false)
        instants.advance(by: 45)
        #expect(store.takeRequest(isPhoneReachable: true) == nil)
        #expect(store.takeRequest(for: complete(), isPhoneReachable: true) == nil)
        #expect(store.nextWake() == .seconds(15))
        instants.advance(by: 15)
        #expect(store.expire())
        #expect(store.nextWake() == nil)
    }

    // MARK: Changes

    @Test("A change shows as waiting until the iPhone stored it")
    func change() throws {
        let store = try makeOpenStore()
        let request = try #require(store.takeRequest(for: complete(), isPhoneReachable: true))
        #expect(request.sessionID == "s1")
        #expect(request.command == complete())
        #expect(store.isChanging)
        #expect(shown(store).row(for: Tasks.today.id)?.isCompleted == true)
        #expect(shown(store).row(for: Tasks.today.id)?.change == .notSynced)
        let reply = ProtectedWatchReply(request, content: content(), outcome: .stored)
        #expect(store.receive(reply, to: request) == .stored)
        #expect(!store.isChanging)
        #expect(shown(store).row(for: Tasks.today.id)?.change == nil, "As the iPhone says")
    }

    @Test("Without an answer the change did not happen")
    func unansweredChange() throws {
        let store = try makeOpenStore()
        let request = try #require(store.takeRequest(for: complete(), isPhoneReachable: true))
        #expect(store.receive(nil, to: request) == .notStored)
        #expect(shown(store).row(for: Tasks.today.id)?.isCompleted == false)
        #expect(store.state == .open, "The tasks stay until their time is up")
    }

    @Test("No change for another account, out of reach, or without the tasks")
    func impossibleChanges() throws {
        let store = makeStore()
        #expect(store.takeRequest(for: complete(), isPhoneReachable: true) == nil)
        let open = try makeOpenStore()
        #expect(open.takeRequest(for: complete(), isPhoneReachable: false) == nil)
        let foreign = WatchCommand.complete(Tasks.today.id, id: "c1", issuedAt: Times.now, accountKey: "other")
        #expect(open.takeRequest(for: foreign, isPhoneReachable: true) == nil)
    }

    // MARK: Projects

    /// An answer with a project whose one task is open, or was completed on the Watch.
    private func projectContent(isCompleted: Bool = false) -> ProtectedWatchReply.Content {
        var content = content()
        let item = TodaySnapshot.Item(
            Tasks.task("glaze", due: nil, completedAt: isCompleted ? Times.now : nil), isOverdue: false)
        content.snapshot.setLists(
            WatchLists(
                tasks: [item],
                lists: [
                    WatchLists.List(
                        id: .project("pottery"), name: "Pottery", groups: [WatchLists.Group(taskIDs: [item.id])],
                        openCount: isCompleted ? 0 : 1)
                ]))
        return content
    }

    @Test("A project shows with the tasks, goes with them, and does not come back with a late answer")
    func project() throws {
        let store = makeStore()
        let request = try #require(store.takeRequest(isPhoneReachable: true))
        store.receive(ProtectedWatchReply(request, content: projectContent()), to: request)
        #expect(store.lists()?.list(.project("pottery"))?.name == "Pottery")
        instants.advance(by: 30)
        let renewal = try #require(store.takeRequest(isPhoneReachable: true))
        store.receive(ProtectedWatchNotice(accountKey: fixtureAccountKey, event: .ended))
        #expect(store.lists() == nil)
        store.receive(ProtectedWatchReply(renewal, content: projectContent()), to: renewal)
        #expect(store.lists() == nil)
        #expect(store.state == .unavailable(.locked))
    }

    @Test("Reopened from a project: open while on its way, and completed again when it was not stored")
    func reopening() throws {
        let store = makeStore()
        let request = try #require(store.takeRequest(isPhoneReachable: true))
        store.receive(ProtectedWatchReply(request, content: projectContent(isCompleted: true)), to: request)
        let id = Tasks.task("glaze", due: nil).id
        func row() -> WatchListsContent.Row? { store.lists()?.list(.project("pottery"))?.row(for: id) }
        #expect(row()?.isCompleted == true)

        let undo = WatchCommand.uncomplete(id, id: "c2", issuedAt: Times.now, accountKey: fixtureAccountKey)
        let lost = try #require(store.takeRequest(for: undo, isPhoneReachable: true))
        #expect(lost.sessionID == "s1")
        #expect(row()?.isCompleted == false)
        #expect(row()?.change == .notSynced)
        #expect(store.receive(nil, to: lost) == .notStored)
        #expect(row()?.isCompleted == true)

        let again = try #require(store.takeRequest(for: undo, isPhoneReachable: true))
        let reply = ProtectedWatchReply(again, content: projectContent(), outcome: .stored)
        #expect(store.receive(reply, to: again) == .stored)
        #expect(row()?.isCompleted == false)
        #expect(row()?.change == nil)
    }

    // MARK: Dictation

    private func command(_ capture: ProtectedWatchStore.Capture) throws -> WatchCommand {
        guard case let .send(command) = capture else {
            Issue.record("Refused")
            throw TestFailure.diskFull
        }
        return command
    }

    @Test("The same words again are the same task; edited words, or a new sheet, are another")
    func captureIdentity() throws {
        let store = try makeOpenStore()
        let account = WatchPhoneAccount.account(fixtureAccountKey)
        let first = try command(store.capture(WatchDictation(line: "Buy stamps"), startedFor: account))
        #expect(first.accountKey == fixtureAccountKey)
        let again = try command(store.capture(WatchDictation(line: "Buy stamps"), startedFor: account))
        #expect(again.id == first.id)
        #expect(again.taskID == first.taskID)
        let edited = try command(store.capture(WatchDictation(line: "Buy two stamps"), startedFor: account))
        #expect(edited.taskID != first.taskID)
        store.endCapture()
        let next = try command(store.capture(WatchDictation(line: "Buy two stamps"), startedFor: account))
        #expect(next.taskID != edited.taskID)
    }

    @Test("Words for an encrypted account go into no other one")
    func captureForAnotherAccount() throws {
        let store = try makeOpenStore()
        let words = WatchDictation(line: "Buy stamps")
        let account = WatchPhoneAccount.account(fixtureAccountKey)
        store.follow(protectedSnapshot("other"))
        #expect(store.capture(words, startedFor: account) == .refused(.notSent))
        store.follow(TodaySnapshot(generatedAt: Times.now, buckets: Tasks.buckets, accountKey: "other"))
        #expect(store.capture(words, startedFor: account) == .refused(.notSent))
        store.follow(protectedSnapshot())
        #expect(store.capture(WatchDictation(line: " "), startedFor: account) == .refused(.blank))
        let long = WatchDictation(line: String(repeating: "a", count: WatchSchema.maximumTitleBytes + 1))
        #expect(store.capture(long, startedFor: account) == .refused(.tooLong))
    }

    @Test("A stored dictation is listed while the tasks are shown")
    func storedDictation() throws {
        let store = try makeOpenStore()
        let account = WatchPhoneAccount.account(fixtureAccountKey)
        let created = try command(store.capture(WatchDictation(line: "Buy stamps"), startedFor: account))
        let request = try #require(store.takeRequest(for: created, isPhoneReachable: true))
        store.receive(ProtectedWatchReply(request, content: content(), outcome: .stored), to: request)
        #expect(shown(store).addedToInbox.map(\.item.title) == ["Buy stamps"])
        #expect(shown(store).addedToInbox.map(\.change) == [.sentToPhone])
        store.leaveScreen()
        #expect(showsNothing(store))
    }
}

@Suite("Encrypted account on the Watch: nothing saved (issue #81)")
@MainActor
struct ProtectedWatchQueueTests {
    let clock = TestClock()
    let outbox = InMemoryWatchBridgeStorage()
    let snapshots = InMemoryWatchBridgeStorage()

    func makeStore() -> WatchTodayStore {
        WatchTodayStore(
            outbox: WatchCommandOutbox(storage: outbox, now: clock.closure), snapshotStorage: snapshots,
            calendar: Times.calendar, now: clock.closure)
    }

    /// What is on disk, as text.
    var saved: String {
        [outbox.data, snapshots.data].compactMap { $0 }.map { String(decoding: $0, as: UTF8.self) }.joined()
    }

    var ordinary: TodaySnapshot {
        TodaySnapshot(generatedAt: Times.now, buckets: Tasks.buckets, accountKey: fixtureAccountKey)
    }

    @Test("The stored Today goes; no change and no words are queued")
    func nothingQueued() {
        let store = makeStore()
        store.receive(.snapshot(ordinary))
        #expect(saved.contains(Tasks.today.title))
        clock.advance(by: 60)
        store.receive(.snapshot(protectedSnapshot(at: clock.now)))
        #expect(store.isProtected)
        #expect(!saved.contains(Tasks.today.title))

        #expect(!store.complete(Tasks.today.id))
        #expect(!store.uncomplete(Tasks.today.id))
        let words = WatchDictation(line: "Buy stamps")
        #expect(store.capture(words, startedFor: store.phoneAccount) == .notSent)
        #expect(store.queue.changes.isEmpty)
        #expect(!saved.contains("Buy stamps"))
        #expect(store.delivery(isPhoneReachable: true, force: true) == nil)
    }

    @Test("A restarted Watch app still knows that the account is encrypted, and nothing else of it")
    func restart() {
        makeStore().receive(.snapshot(protectedSnapshot()))
        let store = makeStore()
        #expect(store.isProtected)
        #expect(store.content().allRows.isEmpty)
        #expect(store.capture(WatchDictation(line: "Buy stamps"), startedFor: store.phoneAccount) == .notSent)
    }

    @Test("Changes from before leave one by one over the live channel, never the queued one")
    func backlog() throws {
        let store = makeStore()
        store.receive(.snapshot(ordinary))
        #expect(store.complete(Tasks.today.id))
        #expect(store.capture(WatchDictation(line: "Buy stamps"), startedFor: store.phoneAccount) == nil)
        #expect(store.protectedBacklog == nil)
        clock.advance(by: 60)
        store.receive(.snapshot(protectedSnapshot(at: clock.now)))
        #expect(store.delivery(isPhoneReachable: true, force: true) == nil)

        let first = try #require(store.protectedBacklog)
        #expect(first.kind == .complete)
        store.settleProtected(first.id, .notStored)
        #expect(store.protectedBacklog?.id == first.id)
        store.settleProtected(first.id, .stored)
        let second = try #require(store.protectedBacklog)
        #expect(second.kind == .createFromDictation)
        store.settleProtected(second.id, .stored)
        #expect(store.protectedBacklog == nil)
        #expect(store.queue.changes.isEmpty)
        #expect(!saved.contains("Buy stamps"))
    }

    @Test("What the iPhone had taken in before leaves the Watch")
    func takenIn() throws {
        let store = makeStore()
        store.receive(.snapshot(ordinary))
        #expect(store.capture(WatchDictation(line: "Buy stamps"), startedFor: store.phoneAccount) == nil)
        let id = try #require(store.queue.changes.first?.id)
        store.receive(.ack(.received(id)))
        clock.advance(by: 60)
        store.receive(.snapshot(protectedSnapshot(at: clock.now)))
        #expect(store.queue.changes.isEmpty)
        #expect(!saved.contains("Buy stamps"))
    }
}

@Suite("Encrypted account: live messages (issue #81)")
struct ProtectedWatchMessageTests {
    private let request = ProtectedWatchRequest(
        id: "q1", accountKey: "a", sessionID: "s1",
        command: .complete("t1", id: "c1", issuedAt: Times.now, accountKey: "a"))

    private func roundTrip(_ message: ProtectedWatchMessage) throws -> ProtectedWatchMessage? {
        let envelope = try WatchEnvelope.protected(message)
        // Neither app's stored state can come from one: they are no WatchInbound.
        #expect(envelope.decode() == .malformed)
        return WatchEnvelope(dictionary: envelope.dictionary)?.protectedMessage
    }

    @Test("Each kind arrives as sent, and only through its own door")
    func wire() throws {
        let messages: [ProtectedWatchMessage] = [
            .request(request), .request(ProtectedWatchRequest(id: "q2", accountKey: "a")),
            .reply(ProtectedWatchReply(request, content: content("a"), outcome: .stored)),
            .reply(ProtectedWatchReply(request, refusal: .locked)),
            .notice(ProtectedWatchNotice(accountKey: "a", event: .ended)),
        ]
        for message in messages { #expect(try roundTrip(message) == message) }
        #expect(commandsEnvelope(.complete("t1")).protectedMessage == nil)
        #expect(try WatchEnvelope.snapshot(protectedSnapshot()).protectedMessage == nil)
    }

    @Test("Refused with a change in it: the change is not stored")
    func refusalOutcome() {
        #expect(ProtectedWatchReply(request, refusal: .locked).outcome == .notStored)
        #expect(ProtectedWatchReply(ProtectedWatchRequest(id: "q", accountKey: "a"), refusal: .locked).outcome == nil)
    }

    @Test("Words of a newer iPhone app never read as success")
    func unknownValues() throws {
        let json = #"{"requestID":"q1","accountKey":"a","refusal":"later","outcome":"maybe"}"#
        let reply = try WatchMessageCoder.decode(ProtectedWatchReply.self, from: Data(json.utf8))
        #expect(reply.refusal == .unavailable)
        #expect(reply.outcome == .notStored)
        let empty = try WatchMessageCoder.decode(
            ProtectedWatchReply.self, from: Data(#"{"requestID":"q1","accountKey":"a"}"#.utf8))
        #expect(empty.refusal == .unavailable)
    }

    @Test("A large Today is cut to what one message carries, and keeps the outcome")
    func size() throws {
        let items = (0..<400).map {
            TodaySnapshot.Item(
                id: TaskID("t\($0)"), title: String(repeating: "Long title ", count: 40),
                due: .allDay(Times.today), isOverdue: false)
        }
        let snapshot = TodaySnapshot(generatedAt: Times.now, items: items, accountKey: "a")
        let reply = ProtectedWatchReply(
            request, content: .init(sessionID: "s1", validFor: 60, snapshot: snapshot), outcome: .stored)
        let envelope = try WatchEnvelope.protected(.reply(reply))
        #expect(envelope.body.count <= WatchSchema.maximumSnapshotBodyBytes)
        guard case let .reply(received)? = envelope.protectedMessage else {
            Issue.record("Not a reply")
            return
        }
        #expect(received.outcome == .stored)
        #expect(received.content?.snapshot.items.isEmpty == false)
    }

    @Test("The marker is only on a withheld snapshot that names an account")
    func marker() throws {
        let marked = protectedSnapshot("a")
        #expect(try WatchEnvelope.snapshot(marked).decode() == .snapshot(marked))
        var plain = TodaySnapshot(generatedAt: Times.now, buckets: Tasks.buckets, accountKey: "a")
        plain.setProtected(true)
        #expect(!plain.isProtected)
        let withheld = TodaySnapshot.withheld(at: Times.now, accountKey: "a")
        let body = try #require(
            try JSONSerialization.jsonObject(with: WatchMessageCoder.encode(withheld)) as? [String: Any])
        #expect(body["protected"] == nil)
        #expect(!withheld.hasSameContent(as: marked))
    }
}
