import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoWatchBridge

// Issue #60: several accounts are signed in on the iPhone and one is open. The Watch's unsent
// changes wait for their own account while another one is open or none is, across restarts of
// both apps. They are never shown or sent for another account, and an account that is signed
// out or removed takes its changes with it, as before.

private let accountA = "account-a"
private let accountB = "account-b"

private func snapshot(_ account: String?, enrolled: [String]?, at date: Date = Times.now) -> TodaySnapshot {
    var snapshot = TodaySnapshot(generatedAt: date, buckets: Tasks.buckets, accountKey: account)
    snapshot.setEnrolledAccounts(enrolled)
    return snapshot
}

/// A Watch and an iPhone with several accounts. Both can be started again on what they keep.
@MainActor
private final class SeveralAccounts {
    let clock = TestClock()
    let transport = FakeTransport()
    let ports = [accountA: FakePort(), accountB: FakePort()]
    private let ledgers = [accountA: InMemoryWatchBridgeStorage(), accountB: InMemoryWatchBridgeStorage()]
    private let sequence = InMemoryWatchBridgeStorage()
    private let outbox = InMemoryWatchBridgeStorage()
    private let snapshots = InMemoryWatchBridgeStorage()
    private(set) var link: PhoneWatchAccountLink
    private(set) var watch: WatchTodayStore

    init() {
        link = Self.makeLink(transport, sequence, clock)
        watch = Self.makeWatch(outbox, snapshots, clock)
    }

    private static func makeLink(
        _ transport: FakeTransport, _ sequence: InMemoryWatchBridgeStorage, _ clock: TestClock
    ) -> PhoneWatchAccountLink {
        PhoneWatchAccountLink(
            transport: transport, calendar: Times.calendar, timing: .immediate,
            sequence: WatchSnapshotSequence(storage: sequence), now: clock.closure)
    }

    private static func makeWatch(
        _ outbox: InMemoryWatchBridgeStorage, _ snapshots: InMemoryWatchBridgeStorage, _ clock: TestClock
    ) -> WatchTodayStore {
        WatchTodayStore(
            outbox: WatchCommandOutbox(storage: outbox, now: clock.closure), snapshotStorage: snapshots,
            calendar: Times.calendar, now: clock.closure)
    }

    func relaunchPhone() { link = Self.makeLink(transport, sequence, clock) }
    func relaunchWatch() { watch = Self.makeWatch(outbox, snapshots, clock) }

    /// What the app does when `key` is selected: the accounts first, the old repository
    /// closes, the new one opens.
    func select(_ key: String, enrolled: [String] = [accountA, accountB]) async {
        clock.advance(by: 1)
        link.accountsChanged(enrolled: enrolled, selected: key)
        link.accountClosed()
        await open(key)
    }

    func open(_ key: String) async {
        clock.advance(by: 1)
        link.open(
            PhoneWatchAccountLink.Account(key: key, storage: ledgers[key]!, port: ports[key]!.port),
            feeds: PhoneWatchAccountLink.Feeds(
                today: AsyncStream { _ in }, completedToday: nil, statusChanges: AsyncStream { _ in }))
        await link.bridge?.todayChanged(Tasks.buckets)
    }

    /// Everything the iPhone sent reaches the Watch, in order.
    func deliverToWatch() {
        for sent in transport.drain() { watch.receive(sent.envelope.decode()) }
    }

    /// The Watch sends its unsent changes, and gets the answer.
    func watchSends() async throws {
        guard let delivery = watch.delivery(isPhoneReachable: true, force: true) else { return }
        await link.receive(try WatchEnvelope.commands(delivery.commands))
        deliverToWatch()
    }

    func performed(_ key: String) -> [CommandID] { ports[key]!.performedIDs }

    /// The open account's bridge publishes a changed account list from a task of its own.
    func waitForSnapshot() async throws {
        for _ in 0..<2_000 where transport.snapshots.isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        try #require(!transport.snapshots.isEmpty)
    }

    /// A completion and a dictated task of A that never left the Watch.
    func queueForA() async -> [CommandID] {
        await select(accountA)
        deliverToWatch()
        #expect(watch.complete(Tasks.today.id))
        #expect(watch.addFromDictation("Words for A"))
        return watch.queue.changes.map(\.id)
    }
}

@Suite("Watch: unsent changes wait for their account (issue #60)")
@MainActor
struct WatchEnrolledAccountsTests {
    private let devices = SeveralAccounts()

    @Test("A, B and back to A: A's changes wait unseen, without a notice, and go to A only")
    func switchAndBack() async throws {
        let queued = await devices.queueForA()

        await devices.select(accountB)
        #expect(devices.transport.snapshots.allSatisfy { !$0.isSignedOut }, "Nobody signed out")
        #expect(devices.transport.snapshots.first?.isWithheld == true, "Until B's Today is there")
        devices.deliverToWatch()
        #expect(devices.watch.phoneAccount == .account(accountB))
        #expect(devices.watch.queue.changes.map(\.id) == queued)
        #expect(devices.watch.discarded == nil)
        #expect(devices.watch.delivery(isPhoneReachable: true, force: true) == nil)

        // B's Today has a task with the same ID.
        let content = devices.watch.content()
        #expect(content.addedToInbox.isEmpty && content.unassigned.isEmpty)
        #expect(content.assignmentOffer == nil, "Never offered to B")
        #expect(content.row(for: Tasks.today.id)?.isCompleted == false)
        #expect(content.row(for: Tasks.today.id)?.change == nil)

        #expect(devices.watch.complete(Tasks.timed.id))
        try await devices.watchSends()
        #expect(devices.performed(accountB).count == 1)
        #expect(Set(devices.performed(accountB)).isDisjoint(with: queued))
        #expect(devices.performed(accountA).isEmpty)

        await devices.select(accountA)
        devices.deliverToWatch()
        #expect(devices.watch.content().addedToInbox.map(\.item.title) == ["Words for A"])
        try await devices.watchSends()
        #expect(devices.performed(accountA) == queued, "In the order they were made")
        #expect(devices.performed(accountB).count == 1)
        #expect(devices.watch.discarded == nil)
    }

    @Test("Both apps restart while B is open: A's changes still wait")
    func restarts() async throws {
        let queued = await devices.queueForA()
        await devices.select(accountB)
        devices.deliverToWatch()

        devices.relaunchWatch()
        #expect(devices.watch.queue.changes.map(\.id) == queued)
        #expect(devices.watch.discarded == nil)

        devices.relaunchPhone()
        await devices.select(accountB)
        devices.deliverToWatch()
        devices.relaunchWatch()
        #expect(devices.watch.queue.changes.map(\.id) == queued)

        await devices.select(accountA)
        devices.deliverToWatch()
        try await devices.watchSends()
        #expect(devices.performed(accountA) == queued)
        #expect(devices.performed(accountB).isEmpty)
    }

    @Test("The iPhone starts with accounts but none selected: signed out on the Watch, the changes wait")
    func coldLaunchWithoutSelection() async throws {
        let queued = await devices.queueForA()
        devices.relaunchPhone()
        devices.link.accountsChanged(enrolled: [accountA, accountB], selected: nil)
        #expect(devices.transport.drain().isEmpty, "Only noted until the app says what is open")
        devices.link.accountClosed()
        let sent = try #require(devices.transport.snapshots.last)
        #expect(sent.isSignedOut)
        #expect(sent.accountKey == nil && sent.items.isEmpty)
        #expect(sent.enrolledAccountKeys == [accountA, accountB])

        devices.deliverToWatch()
        devices.relaunchWatch()
        let content = devices.watch.content()
        #expect(content.isPhoneSignedOut)
        #expect(content.allRows.isEmpty, "A's words are not shown")
        #expect(content.discarded == nil)
        #expect(devices.watch.queue.changes.map(\.id) == queued)
        #expect(devices.watch.delivery(isPhoneReachable: true, force: true) == nil)

        await devices.select(accountA)
        devices.deliverToWatch()
        try await devices.watchSends()
        #expect(devices.performed(accountA) == queued)
    }

    @Test("A cold launch with no account left clears everything, with the notice")
    func coldLaunchSignedOut() async throws {
        _ = await devices.queueForA()
        devices.relaunchPhone()
        devices.link.accountsChanged(enrolled: [], selected: nil)
        devices.link.accountClosed()
        #expect(devices.transport.snapshots.last?.enrolledAccountKeys == [])
        devices.deliverToWatch()
        #expect(devices.watch.queue.changes.map(\.command.accountKey) == [nil], "The dictated words only (audit G-12)")
        #expect(devices.watch.discarded?.count == 1, "The completion")
    }

    @Test("The open account signs out: its changes go, those of the other account stay")
    func signOutOfOpenAccount() async throws {
        _ = await devices.queueForA()
        await devices.select(accountB)
        devices.deliverToWatch()
        #expect(devices.watch.complete(Tasks.timed.id))

        devices.link.accountsChanged(enrolled: [accountA], selected: nil)
        #expect(devices.link.state == .signedOut(since: devices.clock.now))
        #expect(devices.link.bridge == nil)
        devices.link.accountClosed()
        #expect(devices.transport.snapshots.count == 1, "Said once")
        devices.deliverToWatch()
        #expect(devices.watch.queue.changes.map(\.command.accountKey) == [accountA, accountA])
        #expect(devices.watch.discarded?.count == 1, "B's completion")
    }

    @Test("An account that is not open is removed: the Watch hears of it at once")
    func removalOfClosedAccount() async throws {
        _ = await devices.queueForA()
        await devices.select(accountB)
        devices.deliverToWatch()

        devices.link.accountsChanged(enrolled: [accountB], selected: accountB)
        #expect(devices.link.state == .open(accountKey: accountB))
        try await devices.waitForSnapshot()
        #expect(devices.transport.snapshots.last?.enrolledAccountKeys == [accountB])
        devices.deliverToWatch()
        #expect(devices.watch.phoneAccount == .account(accountB))
        #expect(devices.watch.queue.changes.allSatisfy { $0.command.accountKey == nil })
        #expect(devices.watch.discarded?.count == 1)
        #expect(devices.watch.delivery(isPhoneReachable: true, force: true) == nil, "Nothing goes to B unasked")
    }

    @Test("A's queued message reaches the iPhone late, on B: not performed, not acked, still waiting")
    func lateMessage() async throws {
        let queued = await devices.queueForA()
        let late = try #require(devices.watch.delivery(isPhoneReachable: false, force: true))
        await devices.select(accountB)
        devices.deliverToWatch()
        await devices.link.receive(try WatchEnvelope.commands(late.commands))
        #expect(devices.transport.acks().isEmpty)
        #expect(devices.performed(accountA).isEmpty && devices.performed(accountB).isEmpty)
        devices.deliverToWatch()
        #expect(devices.watch.queue.changes.map(\.id) == queued)
        // A late ack of A does not count while B is open either.
        #expect(!devices.watch.receive(.ack(.synced(queued[0]))))
    }

    @Test("Withheld (issue #81): changes of both accounts wait, and nothing of an account goes out")
    func withheld() async throws {
        let queued = await devices.queueForA()
        // B is encrypted: selected, but its content stays on the iPhone.
        devices.link.accountsChanged(enrolled: [accountA, accountB], selected: accountB)
        devices.link.accountClosed()
        devices.link.withhold(accountKey: accountB)
        #expect(devices.link.state == .withheld(accountKey: accountB, since: devices.clock.now))
        #expect(devices.transport.snapshots.count == 1)
        for sent in devices.transport.snapshots {
            #expect(sent.items.isEmpty && sent.ahead == nil && sent.appliedCommandIDs.isEmpty && sent.totalCount == 0)
        }
        devices.deliverToWatch()
        devices.relaunchWatch()
        #expect(devices.watch.content().isPhoneWithheld)
        #expect(devices.watch.content().allRows.isEmpty)
        #expect(devices.watch.addFromDictation("Words for B"))
        #expect(devices.watch.content().addedToInbox.map(\.item.title) == ["Words for B"])
        try await devices.watchSends()
        #expect(devices.performed(accountB).isEmpty)

        // Back to A, withheld at first: still nothing is taken in.
        devices.link.accountsChanged(enrolled: [accountA, accountB], selected: accountA)
        devices.deliverToWatch()
        try await devices.watchSends()
        #expect(devices.performed(accountA).isEmpty)
        await devices.open(accountA)
        devices.deliverToWatch()
        try await devices.watchSends()
        #expect(devices.performed(accountA) == queued)
        #expect(devices.watch.queue.changes.last?.command.accountKey == accountB, "B's still waits")
        #expect(devices.watch.discarded == nil)
    }

    @Test("The same account's repository closes and opens again: the Watch keeps its changes")
    func reopened() async throws {
        let queued = await devices.queueForA()
        devices.link.accountsChanged(enrolled: [accountA, accountB], selected: accountA)
        devices.link.accountClosed()
        #expect(devices.link.state == .withheld(accountKey: accountA, since: devices.clock.now))
        devices.deliverToWatch()
        #expect(devices.watch.queue.changes.map(\.id) == queued)
        #expect(devices.watch.discarded == nil)
    }

    @Test("An app that never names its accounts signs the Watch out as before")
    func notWired() async throws {
        await devices.open(accountA)
        devices.link.accountClosed()
        let sent = try #require(devices.transport.snapshots.last)
        #expect(sent.isSignedOut)
        #expect(sent.enrolledAccountKeys == nil)
    }
}

@Suite("Watch queue: waiting changes")
struct WatchWaitingChangesTests {
    @Test("Only what still has something to do waits; a finished change leaves without a notice")
    func finalChangesLeave() {
        var queue = WatchCommandQueue()
        for id: CommandID in ["saved", "sent", "failed", "synced", "rejected"] {
            queue.enqueue(.complete(Tasks.today.id, id: id, issuedAt: Times.now, accountKey: accountA), now: Times.now)
        }
        queue.apply(.received("sent"), now: Times.now)
        queue.apply(.failed("failed", .offline), now: Times.now)
        queue.apply(.synced("synced"), now: Times.now)
        queue.apply(.rejected("rejected", reason: "invalid"), now: Times.now)
        let before = queue
        queue.discardChanges(notFor: .account(accountB), enrolled: [accountA, accountB], now: Times.at(5))
        #expect(queue.changes == before.changes.filter { !$0.isFinal })
        #expect(queue.changes.map(\.id) == ["saved", "sent", "failed"])
        #expect(queue.discarded == nil)
        #expect(queue.visible(to: .account(accountB)).changes.isEmpty)
        #expect(queue.visible(to: .signedOut).changes.isEmpty)
        #expect(queue.visible(to: .unknown).changes.isEmpty)
        #expect(queue.visible(to: .account(accountA)) == queue)
    }

    @Test("A waiting change does not take the turn of the open account's next one")
    func nextInLine() {
        var queue = WatchCommandQueue()
        queue.enqueue(.complete("a", id: "a1", issuedAt: Times.now, accountKey: accountA), now: Times.now)
        queue.enqueue(.complete("b", id: "b1", issuedAt: Times.now, accountKey: accountB), now: Times.now)
        queue.enqueue(.complete("c", id: "b2", issuedAt: Times.now, accountKey: accountB), now: Times.now)
        let policy = WatchResendPolicy(maximumBatchSize: 1)
        let first = queue.delivery(now: Times.now, isPhoneReachable: true, policy: policy, forAccount: accountB)
        #expect(first?.commands.map(\.id) == ["b1"])
        queue.apply(.received("b1"), now: Times.at(5), policy: policy)
        #expect(queue.changes.map(\.nextAttemptAt).first == Times.now, "A's is untouched")
        #expect(queue.changes.last?.nextAttemptAt == Times.at(5))
    }

    @Test("The complications do not count a waiting completion for another account's task")
    func complications() {
        var queue = WatchCommandQueue()
        queue.enqueue(.complete(Tasks.today.id, id: "a1", issuedAt: Times.now, accountKey: accountA), now: Times.now)
        func inputs(_ account: String) -> WatchComplicationSnapshot.Inputs {
            WatchComplicationSnapshot.Inputs(
                snapshot: snapshot(account, enrolled: [accountA, accountB]), queue: queue, now: Times.now,
                calendar: Times.calendar)
        }
        #expect(inputs(accountB).completions.isEmpty)
        #expect(inputs(accountA).completions == [Tasks.today.id: true])
    }
}

@Suite("Watch messages: the accounts signed in (issue #60)")
@MainActor
struct WatchEnrolledAccountsWireTests {
    private func store(_ queue: InMemoryWatchBridgeStorage) -> WatchTodayStore {
        WatchTodayStore(
            outbox: WatchCommandOutbox(storage: queue, now: { Times.now }),
            snapshotStorage: InMemoryWatchBridgeStorage(), calendar: Times.calendar, now: { Times.now })
    }

    private func object(_ snapshot: TodaySnapshot) throws -> [String: Any] {
        try #require(
            try JSONSerialization.jsonObject(with: WatchMessageCoder.encode(snapshot)) as? [String: Any])
    }

    @Test("Optional on the wire; an empty list is not a missing one; the open account is always in it")
    func wire() throws {
        #expect(try object(snapshot(accountA, enrolled: nil))["enrolledAccountKeys"] == nil)
        var signedOut = TodaySnapshot.signedOut(at: Times.now)
        #expect(try object(signedOut)["enrolledAccountKeys"] == nil)
        signedOut.setEnrolledAccounts([])
        #expect(try object(signedOut)["enrolledAccountKeys"] as? [String] == [])
        #expect(!signedOut.hasSameContent(as: .signedOut(at: Times.now)))

        let several = snapshot(accountB, enrolled: ["c", "", accountA, "c", String(repeating: "x", count: 200)])
        #expect(several.enrolledAccountKeys == [accountA, accountB, "c"])
        #expect(try WatchEnvelope.snapshot(several).decode() == .snapshot(several))
    }

    @Test("Missing or unreadable (an older iPhone app): Today is taken, and nothing waits")
    func failsClosed() throws {
        for value in [nil, "account-a", 3, [1, 2]] as [Any?] {
            let watch = store(InMemoryWatchBridgeStorage())
            watch.receive(.snapshot(snapshot(accountA, enrolled: [accountA, accountB])))
            #expect(watch.complete(Tasks.today.id))
            var body = try object(snapshot(accountB, enrolled: nil, at: Times.at(60)))
            body["enrolledAccountKeys"] = value
            let envelope = WatchEnvelope(kind: .snapshot, body: try JSONSerialization.data(withJSONObject: body))
            #expect(watch.receive(envelope.decode()))
            #expect(watch.phoneAccount == .account(accountB))
            #expect(watch.queue.changes.isEmpty)
            #expect(watch.discarded?.count == 1)
        }
    }
}
