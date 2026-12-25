import Foundation
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import OpenTodoWatchBridge
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// Issue #149 on the hook of issues #123 and #154: the iPhone's Watch link follows
/// `AccountSession.onRepositoryChange` the way `AppAccounts.repositoryDidChange()` wires it
/// (the open account's random ID as its key, its ledger in the account's data folder;
/// signed out on `nil`). A real session signs out and switches accounts, and a Watch store
/// receives what the link publishes: the Watch never shows or sends the old account's
/// Today or changes to the next one.
@MainActor
@Suite("The Watch follows the account (issues #149, #154)")
struct WatchFollowsAccountTests {
    /// The iPhone's side of WatchConnectivity: records snapshots and acks.
    final class RecordingTransport: WatchTransport {
        private let sent = Mutex<[WatchEnvelope]>([])

        var isReachable: Bool { true }
        func updateLatest(_ envelope: WatchEnvelope) -> WatchHandoff {
            sent.withLock { $0.append(envelope) }
            return .accepted
        }
        func transfer(_ envelope: WatchEnvelope) { sent.withLock { $0.append(envelope) } }
        func sendNow(_ envelope: WatchEnvelope) {}

        var snapshots: [TodaySnapshot] {
            sent.withLock { $0 }.compactMap { envelope in
                if case let .snapshot(snapshot) = envelope.decode() { return snapshot }
                return nil
            }
        }

        var acks: [Ack] {
            sent.withLock { $0 }.compactMap { envelope in
                if case let .ack(ack) = envelope.decode() { return ack }
                return nil
            }
        }

        /// Which account each snapshot was for, repeats folded.
        var accounts: [WatchPhoneAccount] {
            snapshots.map(\.phoneAccount).reduce(into: []) { result, account in
                if result.last != account { result.append(account) }
            }
        }
    }

    /// The commands each account's repository was asked to perform, by account key.
    final class Performed: Sendable {
        private let state = Mutex<[String: [CommandID]]>([:])

        func record(_ id: CommandID, for key: String) { state.withLock { $0[key, default: []].append(id) } }
        func ids(for key: String) -> [CommandID] { state.withLock { $0[key] ?? [] } }
        var all: [CommandID] { state.withLock { $0.values.flatMap { $0 } } }
    }

    /// The session wired to a Watch link as `AppAccounts.repositoryDidChange()` does.
    @MainActor
    final class Wiring {
        let transport = RecordingTransport()
        let performed = Performed()
        let link: PhoneWatchAccountLink
        let session: AccountSession

        init(_ session: AccountSession) {
            self.session = session
            link = PhoneWatchAccountLink(transport: transport, timing: .immediate)
            session.onRepositoryChange = { [weak self] _ in self?.follow() }
            follow()
        }

        private func follow() {
            guard let repository = session.repository, let account = session.account,
                let ledger = session.dataFolder?.watchCommandLedger
            else {
                link.signOut()
                return
            }
            let key = account.id.rawValue
            let performed = performed
            let port = PhoneWatchBridge.Port(
                perform: { command, _ in
                    performed.record(command.id, for: key)
                    return try await repository.perform(command)
                },
                progress: { _, _ in nil })
            link.open(
                PhoneWatchAccountLink.Account(key: key, storage: FileWatchBridgeStorage(fileURL: ledger), port: port),
                feeds: PhoneWatchAccountLink.Feeds(
                    today: repository.todayAhead(days: TodayAhead.sharedDays), completedToday: repository.completedToday(),
                    statusChanges: AsyncStream { _ in }))
        }

        /// Hands the iPhone's latest snapshot to the Watch (application context).
        func deliverLatest(to watch: WatchTodayStore) {
            if let latest = transport.snapshots.last { _ = watch.receive(.snapshot(latest)) }
        }

        /// The Watch sends what it has queued.
        func watchSends(_ watch: WatchTodayStore) async throws {
            guard let delivery = watch.delivery(isPhoneReachable: true, force: true) else { return }
            await link.receive(try WatchEnvelope.commands(delivery.commands))
        }
    }

    @Test("Account switch: nil, then the new account; the old account's Watch task is never performed, it waits")
    func accountSwitch() async throws {
        let setup = try await AccountSwitchTests.setUp(unsent: 0)
        defer { setup.cleanUp() }
        let wiring = Wiring(setup.session)
        let oldKey = setup.old.id.rawValue
        #expect(await eventually { wiring.transport.snapshots.last?.accountKey == oldKey })
        // The key is the random local ID, never the server or the user.
        #expect(!oldKey.contains(liveHost) && !oldKey.contains("user-1"))

        // The Watch shows the old account's Today and makes a change for it, which waits on
        // the Watch (not sent yet).
        let watch = WatchTodayStore.inMemory()
        wiring.deliverLatest(to: watch)
        #expect(watch.phoneAccount == .account(oldKey))
        #expect(watch.addFromDictation("Made for the first account"))

        try await AccountSwitchTests.renew(setup, as: "user-2")
        #expect(await eventually { setup.session.gate.accountSwitchRequest != nil })
        setup.session.gate.confirmAccountSwitch()
        #expect(await eventually { setup.opened.repositories.count == 2 })
        let newKey = try #require(setup.session.account?.id.rawValue)
        #expect(newKey != oldKey)
        #expect(await eventually { wiring.transport.snapshots.last?.accountKey == newKey })
        #expect(wiring.transport.accounts == [.account(oldKey), .signedOut, .account(newKey)])

        // The Watch was away during the switch: its change reaches the new account first,
        // and is neither performed nor acked there.
        try await wiring.watchSends(watch)
        #expect(wiring.performed.all.isEmpty)
        #expect(wiring.transport.acks.isEmpty)

        // Then the new account's Today arrives: the old account's dictated task stays on the
        // Watch for no account, offered to the new one only if the user agrees (audit G-12),
        // and new changes are for the new account.
        wiring.deliverLatest(to: watch)
        #expect(watch.phoneAccount == .account(newKey))
        #expect(watch.queue.unassigned.map(\.command.dictatedTitle) == ["Made for the first account"])
        #expect(watch.discarded == nil)
        #expect(watch.content().assignmentOffer?.accountKey == newKey)
        #expect(watch.addFromDictation("Made for the second account"))
        try await wiring.watchSends(watch)
        #expect(await eventually { wiring.performed.ids(for: newKey).count == 1 })
        #expect(wiring.performed.ids(for: oldKey).isEmpty)
        #expect(await eventually { !wiring.transport.acks.isEmpty })
    }

    @Test("Sign-out: the Watch is told, keeps its dictated task, takes no new one; the folder stays deleted")
    func signOut() async throws {
        let setup = try await AccountSwitchTests.setUp(unsent: 0)
        defer { setup.cleanUp() }
        let wiring = Wiring(setup.session)
        let key = setup.old.id.rawValue
        #expect(await eventually { wiring.transport.snapshots.last?.accountKey == key })
        let watch = WatchTodayStore.inMemory()
        wiring.deliverLatest(to: watch)
        #expect(watch.addFromDictation("Made before the sign-out"))

        setup.session.gate.requestSignOut(unsentChangeCount: 0)
        setup.session.gate.confirmSignOut()
        #expect(wiring.link.bridge == nil)
        #expect(wiring.transport.snapshots.last?.isSignedOut == true)
        #expect(await eventually { !FileManager.default.fileExists(atPath: setup.folder.url.path) })

        // A change the Watch sends before it hears of the sign-out goes nowhere.
        try await wiring.watchSends(watch)
        #expect(wiring.performed.all.isEmpty)
        #expect(wiring.transport.acks.isEmpty)
        #expect(await staysTrue { !FileManager.default.fileExists(atPath: setup.folder.url.path) })

        // The Watch hears of it: Today is gone, the dictated task stays on the Watch for no
        // account (audit G-12), and it takes no new change.
        wiring.deliverLatest(to: watch)
        #expect(watch.phoneAccount == .signedOut)
        #expect(watch.content().isPhoneSignedOut)
        #expect(watch.content().isTodayEmpty)
        #expect(watch.queue.unassigned.map(\.command.dictatedTitle) == ["Made before the sign-out"])
        #expect(watch.queue.changes.count == 1)
        #expect(watch.discarded == nil)
        #expect(watch.content().assignmentOffer == nil)
        #expect(!watch.addFromDictation("Made while signed out"))
    }
}
