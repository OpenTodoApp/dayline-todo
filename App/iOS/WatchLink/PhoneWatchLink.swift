#if os(iOS)
import Foundation
import Observation
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import OpenTodoWatchBridge
import Synchronization
import WatchConnectivity

/// The iPhone's side of the Watch bridge for the app's lifetime: one `WCSession`
/// (``PhoneWatchConnectivity``) and a ``PhoneWatchAccountLink``, which runs one
/// ``PhoneWatchBridge`` per open account and tells the Watch when the app is signed out.
///
/// The app starts it from `OpenTodoApp.init()` with the account's repository and again
/// whenever that changes (`AppAccounts`, WP-24), and signs it out while no account is open
/// (issue #149): the Watch then drops the previous account's Today and the changes it kept,
/// and a change made on the Watch for one account never reaches another. The ledger of
/// Watch commands taken in belongs to the account too: it lives in the account's data
/// folder and is deleted with it at sign-out (issue #123).
///
/// Several accounts (issue #60): ``accountsChanged(enrolled:selected:)`` comes before
/// ``start(repository:ledger:accountKey:)`` and ``stop()``, and before a new privacy policy is
/// applied. The Watch then keeps the unsent changes of every account still signed in while
/// another one is open, and drops only those of an account that was signed out or removed.
///
/// It also feeds Settings › Apple Watch: ``status`` (connection, when Today was last sent)
/// and ``sendTodayNow()``.
///
/// Privacy (issue #81): ``applyPrivacy(_:)`` takes the account session's
/// ``IntegrationPrivacy``. While it withholds the open account's lists (locked, unknown, or
/// encrypted without an export grant), the account's bridge is closed and the Watch gets
/// the withheld snapshot (``PhoneWatchAccountLink/withhold(accountKey:)``): no tasks, and no
/// change of the Watch is taken in, though the Watch keeps them for the account. The bridge
/// opens again when the policy allows. ``IntegrationPrivacy/legacy`` (the default) keeps the
/// 1.0 behavior.
///
/// Next to Today go the Inbox, the next seven days and the favorite projects
/// (``PhoneWatchLists``, issue #97), in the same snapshot and so under the same rules.
///
/// The logic (dedupe, acks, snapshots, accounts) is in `OpenTodoWatchBridge` and tested
/// there; this type only wires it to WatchConnectivity and the app's Repository.
@Observable
@MainActor
final class PhoneWatchLink {
    static let shared = PhoneWatchLink()

    /// What Settings › Apple Watch shows; refreshed on every session change and after
    /// every snapshot sent.
    private(set) var status = PhoneWatchStatus()

    @ObservationIgnored private var connectivity: PhoneWatchConnectivity?
    @ObservationIgnored private var accounts: PhoneWatchAccountLink?
    @ObservationIgnored private var repositoryIdentity: ObjectIdentifier?
    /// What the Watch may get (issue #81); the 1.0 behavior until the account session
    /// connects a policy (`AppIntegrationPrivacy`).
    @ObservationIgnored private(set) var privacy = IntegrationPrivacy.legacy
    /// The last ``start(repository:ledger:accountKey:)``, started again when ``privacy``
    /// changes what it allows; `nil` after ``stop()``.
    @ObservationIgnored private var started: (repository: any Repository, ledger: URL, accountKey: String)?
    /// Whether the account of ``started`` is withheld now.
    @ObservationIgnored private var isWithheld = false

    /// The accounts signed in on this iPhone and the one the app shows (issue #60): opaque keys,
    /// the `accountKey` of ``start(repository:ledger:accountKey:)``. Call it at launch and with
    /// every change of the list or the selection, **before** `AppIntegrationPrivacy.apply`,
    /// ``start(repository:ledger:accountKey:)`` and ``stop()``, also when neither of these
    /// follows (the selected account's database still opens, or a closed account was removed).
    ///
    /// When the account served now is not `selected` any more, its bridge closes here, before
    /// this returns, and its repository is let go: a policy applied next, which is the
    /// selected account's, can no longer publish the previous one's Today. The Watch gets an
    /// empty Today of the selected account, or "Signed out on iPhone" without one. See
    /// ``PhoneWatchAccountLink/accountsChanged(enrolled:selected:)``.
    ///
    /// - Parameters:
    ///   - enrolled: every stored account, without those whose sign-out or removal has begun.
    ///     Do not call this while the account list cannot be read: an empty list means that
    ///     every account is gone.
    ///   - selected: the account the app shows, open or still opening; `nil` when none is.
    func accountsChanged(enrolled: [String], selected: String?) {
        if let key = started?.accountKey, key != selected || !enrolled.contains(key) { forgetRepository() }
        guard let accounts = prepare() else { return }
        accounts.accountsChanged(enrolled: enrolled, selected: selected)
        refreshStatus()
    }

    private func forgetRepository() {
        started = nil
        isWithheld = false
        repositoryIdentity = nil
    }

    /// Activates the session (once) and runs the bridge on `repository`, the account whose
    /// opaque key on the wire is `accountKey`, with its ledger of Watch commands in the file
    /// `ledger` (``AccountDataFolder/watchCommandLedger``). Starting again with the same
    /// repository does nothing; another repository (after a sign-in) replaces the old one.
    ///
    /// Call it as early as possible: Watch messages are only delivered once the session is
    /// active. From the app's `init()` it also takes in commands while the app was launched
    /// in the background.
    func start(repository: any Repository, ledger: URL, accountKey: String) {
        guard let accounts = prepare() else { return }
        started = (repository, ledger, accountKey)
        // Issue #81: nothing of the account reaches the Watch while the policy withholds it.
        guard privacy.showsLists(for: accountKey) else {
            repositoryIdentity = nil
            isWithheld = true
            accounts.withhold(accountKey: accountKey)
            connectivity?.activate()
            refreshStatus()
            return
        }
        let identity = ObjectIdentifier(repository as AnyObject)
        guard identity != repositoryIdentity || isWithheld else { return }
        repositoryIdentity = identity
        isWithheld = false
        accounts.open(
            PhoneWatchAccountLink.Account(
                key: accountKey, storage: FileWatchBridgeStorage(fileURL: ledger), port: .repository(repository)),
            // Issue #334: without the tasks assigned to others while the lists leave them out.
            feeds: PhoneWatchAccountLink.Feeds(
                today: OthersTasksFilter.todayAhead(of: repository),
                completedToday: OthersTasksFilter.completedToday(of: repository),
                statusChanges: Self.ticks(of: repository.status()),
                lists: PhoneWatchLists.source(of: repository, accountKey: accountKey)))
        connectivity?.activate()
        refreshStatus()
    }

    /// No repository is open: the account's bridge stops, and the Watch is told. What it is
    /// told follows from ``accountsChanged(enrolled:selected:)``, which comes first:
    /// - an account is selected and still signed in (a switch, a database that reopens): an
    ///   empty Today of that account, until ``start(repository:ledger:accountKey:)``;
    /// - none is: "Signed out on iPhone", and no new changes until an account is open again.
    ///
    /// The Watch drops the changes it kept for accounts that are not signed in any more, and
    /// for every account when ``accountsChanged(enrolled:selected:)`` was never called.
    func stop() {
        guard let accounts = prepare() else { return }
        forgetRepository()
        accounts.accountClosed()
        connectivity?.activate()
        refreshStatus()
    }

    /// The account session's privacy policy for the Watch (issue #81). A change of whether
    /// the open account's Today may reach the Watch closes or opens its bridge at once.
    func applyPrivacy(_ privacy: IntegrationPrivacy) {
        let previous = self.privacy
        self.privacy = privacy
        guard let started,
            previous.showsLists(for: started.accountKey) != privacy.showsLists(for: started.accountKey)
        else { return }
        start(repository: started.repository, ledger: started.ledger, accountKey: started.accountKey)
    }

    /// Settings › Send Today Now: publishes the open account's Today again, even if it did
    /// not change. `true` only when WatchConnectivity took it (audit G-9): not when no Watch
    /// app is there to send to, the session failed, or Today is not ready yet. Then it goes
    /// out later by itself (activation, the Watch app installed, the next change).
    @discardableResult
    func sendTodayNow() async -> Bool {
        let handoff = await accounts?.republish()
        await updateStatus()
        return handoff == .accepted
    }

    /// Reads the session's state and when Today was last sent, for ``status``.
    func refreshStatus() {
        Task { await updateStatus() }
    }

    private func updateStatus() async {
        guard let connectivity, let accounts else { return }
        var status = connectivity.sessionStatus()
        switch accounts.state {
        // Withheld (issue #81): an account is still signed in, only its Today stays here.
        case .open, .withheld: status.isSignedIn = true
        case .idle, .signedOut: break
        }
        status.todaySentAt = await accounts.todaySentAt()
        if status != self.status { self.status = status }
    }

    /// The session and the account link, made once; `nil` where WatchConnectivity is not
    /// supported (iPad).
    private func prepare() -> PhoneWatchAccountLink? {
        if let accounts { return accounts }
        guard WCSession.isSupported() else { return nil }
        let connectivity = PhoneWatchConnectivity()
        // In Caches: never restored from a backup, where the count would run behind.
        let sequence = (try? FileWatchBridgeStorage.caches(named: "watch-snapshot-sequence.json"))
            .map { WatchSnapshotSequence(storage: $0) }
        let accounts = PhoneWatchAccountLink(transport: connectivity, sequence: sequence ?? WatchSnapshotSequence())
        connectivity.route(to: accounts) {
            Task { @MainActor in PhoneWatchLink.shared.refreshStatus() }
        }
        self.connectivity = connectivity
        self.accounts = accounts
        return accounts
    }

    /// A tick for every status update (pending count, last sync, errors): each one may
    /// mean that a Watch command reached the server. Every acknowledgement, refusal,
    /// failure and retry changes the outbox counts or the last sync time, so none is
    /// missed.
    private nonisolated static func ticks(of statuses: AsyncStream<RepositoryStatus>) -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let task = Task {
            for await _ in statuses { continuation.yield() }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }
}

extension PhoneWatchBridge.Port {
    /// The bridge's view of the app's Repository.
    ///
    /// "Synced" needs to know whether the server confirmed one command: the Repository's
    /// per-command sync state (issue #75). With `LiveRepository` it is `confirmed` only
    /// once the server acknowledged every op of the command, so the Watch moves from
    /// "Sent to iPhone" to "Synced" only then; `FixtureRepository` derives it from its
    /// scripted mode.
    ///
    /// A task completed on the Watch completes its open subtasks too, as on the iPhone
    /// (``CompletionCascade``, issue #148); the Watch's command keeps its ID, so its acks
    /// and sync state are the task's own completion.
    ///
    /// A completion whose row did not say whether its task repeats is checked against the task as
    /// stored (issue #10), so it never completes an occurrence the Watch did not show.
    ///
    /// The snapshot carries the account's day start (issue #113), so the Watch's day turns
    /// when the iPhone's Today list does: `LiveRepository.dayStartMinutes`. Other
    /// repositories (the fixtures) have none, and the Watch's day turns at midnight.
    static func repository(_ repository: any Repository) -> Self {
        let live = repository as? LiveRepository
        return Self(
            perform: { try await CompletionCascade.perform($0, on: repository, fromWatch: true) },
            commandSyncState: { try await repository.commandSyncStateSnapshot($0) },
            isRepeating: { try await repository.currentTask($0)?.isRecurring ?? false },
            dayStartMinutes: { live?.dayStartMinutes }
        )
    }
}

/// `WCSession` as the bridge's ``WatchTransport``, and its delegate. Callbacks arrive on a
/// background queue; dictionaries are decoded right there and only `Sendable` envelopes
/// go on to the account link on the main actor.
final class PhoneWatchConnectivity: NSObject, WCSessionDelegate, WatchTransport, @unchecked Sendable {
    // @unchecked: `WCSession` is thread-safe; the only mutable state is behind a Mutex.
    private let session: WCSession
    private let target = Mutex<(link: PhoneWatchAccountLink?, onChange: (@Sendable () -> Void)?)>((nil, nil))
    private let isActivating = Mutex(false)

    init(session: WCSession = .default) {
        self.session = session
    }

    /// Routes Watch messages to `link`, and reports every change of the session's state and
    /// every snapshot sent through `onChange` (for Settings).
    func route(to link: PhoneWatchAccountLink, onChange: @escaping @Sendable () -> Void) {
        target.withLock { $0 = (link, onChange) }
    }

    func activate() {
        let first = isActivating.withLock { started in
            defer { started = true }
            return !started
        }
        guard first else { return }
        session.delegate = self
        session.activate()
    }

    /// The session's part of Settings › Apple Watch.
    func sessionStatus() -> PhoneWatchStatus {
        let activated = session.activationState == .activated
        return PhoneWatchStatus(
            isActivated: activated,
            isPaired: activated && session.isPaired,
            isWatchAppInstalled: activated && session.isWatchAppInstalled,
            isReachable: activated && session.isReachable)
    }

    // MARK: WatchTransport

    var isReachable: Bool {
        session.activationState == .activated && session.isReachable
    }

    /// Paired, with the Watch app installed: otherwise there is no one to send to.
    private var hasWatchApp: Bool {
        session.activationState == .activated && session.isPaired && session.isWatchAppInstalled
    }

    /// Says what became of the snapshot (issue #405): the bridge counts it as sent, and
    /// Settings shows "Last sent", only when WatchConnectivity took it. Skipped or refused,
    /// the bridge sends the same content again at the next Today change, and this adapter
    /// asks for it when the session activates or the Watch's state changes.
    func updateLatest(_ envelope: WatchEnvelope) -> WatchHandoff {
        guard hasWatchApp else { return .skipped }
        do {
            try session.updateApplicationContext(envelope.dictionary)
        } catch {
            changed()
            return .failed
        }
        changed()
        return .accepted
    }

    func transfer(_ envelope: WatchEnvelope) {
        guard hasWatchApp else { return }
        session.transferUserInfo(envelope.dictionary)
    }

    func sendNow(_ envelope: WatchEnvelope) {
        guard isReachable else { return }
        session.sendMessage(envelope.dictionary, replyHandler: nil, errorHandler: nil)
    }

    // MARK: WCSessionDelegate

    func session(
        _ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: (any Error)?
    ) {
        changed()
        guard activationState == .activated else { return }
        republish()
    }

    func sessionDidBecomeInactive(_ session: WCSession) {
        changed()
    }

    func sessionDidDeactivate(_ session: WCSession) {
        // The user switched to another Watch: activate again for the new one.
        session.activate()
    }

    func sessionWatchStateDidChange(_ session: WCSession) {
        // Paired, unpaired, Watch app installed or removed.
        changed()
        republish()
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        changed()
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        forward(WatchEnvelope(dictionary: userInfo))
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        forward(WatchEnvelope(dictionary: message))
    }

    /// WatchConnectivity wakes the app in the background for a message and lets it be
    /// suspended once the delegate call returned. The commands are stored (and acked) only
    /// after that, so an expiring activity, begun before the call returns, keeps the app
    /// running until they are. (`UIApplication`'s background tasks need the main actor.)
    private func forward(_ envelope: WatchEnvelope?) {
        guard let envelope, let link = target.withLock({ $0.link }) else { return }
        let handled = DispatchSemaphore(value: 0)
        ProcessInfo.processInfo.performExpiringActivity(withReason: "Watch message") { isExpired in
            // Called again when the system takes the time back: lets the first call return.
            if isExpired { handled.signal() } else { handled.wait() }
        }
        Task { @MainActor in
            await link.receive(envelope)
            handled.signal()
        }
    }

    private func republish() {
        guard let link = target.withLock({ $0.link }) else { return }
        Task { @MainActor in await link.republish() }
    }

    private func changed() {
        target.withLock { $0.onChange }?()
    }
}
#endif
