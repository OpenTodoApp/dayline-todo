import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoWatchBridge

// Issue #81: while the iPhone app withholds the open account's content (locked, unknown, or
// encrypted without an export grant), the Watch gets the account's key and nothing else. It
// keeps the changes it holds for the account; the iPhone takes none in until it opens the
// account's bridge again.

private func silentFeeds() -> PhoneWatchAccountLink.Feeds {
    PhoneWatchAccountLink.Feeds(today: AsyncStream { _ in }, completedToday: nil, statusChanges: AsyncStream { _ in })
}

@Suite("Watch link: withheld content (issue #81)")
@MainActor
struct WatchWithheldLinkTests {
    let transport = FakeTransport()
    let port = FakePort()

    func makeLink() -> PhoneWatchAccountLink {
        PhoneWatchAccountLink(transport: transport, calendar: Times.calendar, timing: .immediate, now: { Times.now })
    }

    func account() -> PhoneWatchAccountLink.Account {
        PhoneWatchAccountLink.Account(key: fixtureAccountKey, storage: InMemoryWatchBridgeStorage(), port: port.port)
    }

    @Test("Withholding closes the bridge and sends the account's key without tasks")
    func withhold() async throws {
        let link = makeLink()
        link.open(account(), feeds: silentFeeds())
        let bridge = try #require(link.bridge)
        await bridge.todayChanged(Tasks.buckets)
        let open = try #require(transport.snapshots.last)
        #expect(!open.items.isEmpty)

        link.withhold(accountKey: fixtureAccountKey)
        #expect(link.state == .withheld(accountKey: fixtureAccountKey, since: Times.now))
        #expect(link.bridge == nil)
        #expect(bridge.isClosed)
        let withheld = try #require(transport.snapshots.last)
        #expect(withheld.isWithheld)
        #expect(withheld.items.isEmpty)
        #expect(withheld.totalCount == 0)
        #expect(withheld.ahead == nil)
        #expect(withheld.appliedCommandIDs.isEmpty)
        #expect(withheld.phoneAccount == .account(fixtureAccountKey))
        #expect(withheld.supersedes(open, now: Times.now), "Numbered after the account's last Today")
        #expect(await link.todaySentAt() == nil)

        // A Today update of the closed bridge arriving late sends nothing.
        transport.clear()
        await bridge.todayChanged(Tasks.buckets)
        #expect(transport.snapshots.isEmpty)
    }

    @Test("While withheld, the Watch's changes are not taken in and the Watch is told again")
    func commandsWhileWithheld() async throws {
        let link = makeLink()
        link.open(account(), feeds: silentFeeds())
        link.withhold(accountKey: fixtureAccountKey)
        transport.clear()

        await link.receive(commandsEnvelope(.complete(Tasks.today.id, id: "w1")))
        #expect(port.performedIDs.isEmpty)
        #expect(transport.acks().isEmpty)
        #expect(transport.snapshots.map(\.isWithheld) == [true])

        transport.clear()
        await link.receive(try .snapshotRequest(WatchSnapshotRequest(requestedAt: Times.now)))
        #expect(transport.snapshots.map(\.isWithheld) == [true])

        // The same account again sends nothing; Send Today Now sends the withheld state.
        transport.clear()
        link.withhold(accountKey: fixtureAccountKey)
        #expect(transport.drain().isEmpty)
        await link.republish()
        #expect(transport.snapshots.map(\.isWithheld) == [true])

        // Opened again: Today goes out and the change the Watch kept is performed.
        link.open(account(), feeds: silentFeeds())
        await link.bridge?.todayChanged(Tasks.buckets)
        #expect(transport.snapshots.last?.isWithheld == false)
        #expect(transport.snapshots.last?.items.isEmpty == false)
        await link.receive(commandsEnvelope(.complete(Tasks.today.id, id: "w1")))
        #expect(port.performedIDs == ["w1"])
    }

    @Test("A sign-out while withheld sends the signed-out state")
    func signOutWhileWithheld() {
        let link = makeLink()
        link.withhold(accountKey: fixtureAccountKey)
        link.signOut()
        #expect(link.state == .signedOut(since: Times.now))
        #expect(transport.snapshots.map(\.phoneAccount) == [.account(fixtureAccountKey), .signedOut])
    }
}

@Suite("Watch: a withheld snapshot (issue #81)")
@MainActor
struct WatchWithheldSnapshotTests {
    let clock = TestClock()

    @Test("The Watch shows no Today, keeps its changes for the account and asks for nothing")
    func watchKeepsChanges() throws {
        let store = WatchTodayStore(
            outbox: WatchCommandOutbox(storage: InMemoryWatchBridgeStorage(), now: clock.closure),
            snapshotStorage: InMemoryWatchBridgeStorage(), calendar: Times.calendar, now: clock.closure)
        let today = TodaySnapshot(generatedAt: Times.now, buckets: Tasks.buckets, accountKey: fixtureAccountKey)
        #expect(store.receive(.snapshot(today)))
        #expect(store.complete(Tasks.today.id))
        clock.advance(by: 60)

        #expect(store.receive(.snapshot(.withheld(at: clock.now, accountKey: fixtureAccountKey))))
        let content = store.content()
        #expect(content.isPhoneWithheld)
        #expect(!content.isPhoneSignedOut)
        #expect(!content.isWaitingForPhone)
        #expect(content.isTodayEmpty)
        #expect(content.hiddenCount == 0)
        #expect(content.discarded == nil, "Nothing was dropped: the account did not change")
        #expect(store.phoneAccount == .account(fixtureAccountKey))
        #expect(store.acceptsChanges)
        let delivery = try #require(store.delivery(isPhoneReachable: true, force: true))
        #expect(delivery.commands.map(\.accountKey) == [fixtureAccountKey])

        // A withheld snapshot is never old, and the Watch does not wake the iPhone for one.
        clock.advance(by: 3 * 86_400)
        #expect(store.takeSnapshotRequest(isPhoneReachable: true) == nil)
    }

    @Test("On the wire: withheld only when true, with the account's key; signed out wins")
    func wire() throws {
        let snapshot = TodaySnapshot.withheld(at: Times.now, accountKey: "a")
        let body = try #require(
            try JSONSerialization.jsonObject(with: WatchMessageCoder.encode(snapshot)) as? [String: Any])
        #expect(body["withheld"] as? Bool == true)
        #expect(body["accountKey"] as? String == "a")
        #expect(body["signedOut"] == nil)
        #expect(try WatchEnvelope.snapshot(snapshot).decode() == .snapshot(snapshot))

        let plain = TodaySnapshot(generatedAt: Times.now, items: [], accountKey: "a")
        #expect(plain.withheld == nil)
        #expect(!plain.hasSameContent(as: snapshot))
        #expect(!snapshot.isPlaceholder)

        let both = TodaySnapshot(generatedAt: Times.now, items: [], signedOut: true, withheld: true)
        #expect(both.isSignedOut)
        #expect(!both.isWithheld)
    }

    @Test("Never stale, and the complication asks to open the iPhone")
    func freshnessAndComplication() {
        let snapshot = TodaySnapshot.withheld(at: Times.at(-3 * 86_400), accountKey: "a")
        #expect(snapshot.freshness(now: Times.now, calendar: Times.calendar) == .current)
        let complication = WatchComplicationSnapshot(
            snapshot: snapshot, queue: WatchCommandQueue(), now: Times.now, calendar: Times.calendar)
        #expect(complication.status == .waitingForPhone)
        #expect(complication.days.isEmpty)
        #expect(complication.display(at: Times.now, calendar: Times.calendar) == .openPhone)
    }
}
