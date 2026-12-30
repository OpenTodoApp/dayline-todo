import Foundation
import OpenTodoCredentials
import OpenTodoModel

/// Keeps the time reminders of the connected accounts in step with committed data, permission,
/// settings and the scheduling window. Account cleanup and notification writes are serialized.
///
/// **Several accounts (issue #60).** Every plan covers the open account (``follow``) and, once
/// ``connect(_:)`` says where to find them, the other connected ones:
///
/// - They share the system's 64 pending notifications, snoozes included: whichever reminder
///   fires first gets a slot, whoever it belongs to.
/// - An account whose data cannot be read right now keeps what is scheduled, and so does an
///   encrypted one that is locked, but only what names nothing of a task (issue #81).
/// - A switch leaves the notifications of the other accounts alone, pending and delivered. Those
///   of an account that is not connected any more are removed.
///
/// **After a server restore (issue #81)** every plan also takes away the delivered notifications
/// about tasks that went out of sight with it (``removeHiddenByRestore(generation:)``).
///
/// **For the server's push** it can say after every plan what is really pending
/// (``reportCoverage(of:to:)``). Off unless asked for.
@MainActor
public final class ReminderCoordinator {
    /// Work in turn with the coordinator's own (``serialized(_:)``). It gets the coordinator, or
    /// `nil` where there is none (tests).
    public typealias Work = @Sendable @MainActor (ReminderCoordinator?) async -> Void

    public let scheduler: ReminderScheduler
    public let settings: ReminderSettingsModel
    public private(set) var source: (any ReminderSource)?
    public private(set) var account: AccountID?

    private var tail: Task<Void, Never>?
    private var replan: Task<Void, Never>?
    private var changes: Task<Void, Never>?
    /// The accounts that are not open; `nil` where only the open one counts.
    private var connected: ConnectedReminderAccounts?
    /// The app said which account is open, or that none is. Before that, at a launch, nothing of
    /// another account changes.
    private var isFollowing = false
    /// The open encrypted account of the last ``follow``: its notifications that name nothing
    /// stay (issue #81).
    private var kept: AccountID?
    /// Where the other accounts' reminders are read, as last answered.
    private var inactive: [AccountID: any ReminderSource] = [:]
    private var inactiveChanges: [AccountID: Task<Void, Never>] = [:]
    /// The other accounts' data that the last plan read, by account.
    private var inactiveRevisions: [AccountID: UInt64] = [:]
    /// The other accounts' reads of the running plan. Cancelled when their databases may close.
    private var inactiveRead: Task<[Reading], Never>?
    /// The last question for ``inactive``. It is not one of the queued operations: opening
    /// another account's database can take long, and nothing of the open account may wait for it.
    private var sourcesTask: Task<Void, Never>?
    private var sourcesAsked = 0
    private var sourcesAnswered = 0
    /// Goes up when the other accounts or their sources changed, so a running plan starts over.
    private var connectionVersion = 0
    private var checkedConnectionVersion = 0
    /// What the last removal left alone.
    private var lastRetention: ReminderRetention?
    private var boundary: Task<Void, Never>?
    private var generation = 0
    private var checkedRevision: UInt64?
    private var lastWanted: [ReminderNotificationRequest]?
    private var lastReconcile: ContinuousClock.Instant?
    private var reconcileSince: ContinuousClock.Instant?
    /// An earlier build may have left pending notifications whose identifiers name no account
    /// (issue #60).
    private var mayHoldEarlier = true
    /// The next replan writes every pending notification again (``textFormatChanged()``).
    private var rewritesText = false
    /// The pending snoozed notifications as last read. The system keeps the 64 pending
    /// notifications that fire first and drops the rest, so each snooze takes the slot of a
    /// reminder (finding D-7): the reminders that fire last wait until a slot frees.
    private var snoozeCount = 0
    /// The snoozes of accounts that are not open. Added and scheduled only by queued
    /// operations, so a switch and a schedule never work on them at the same time.
    private var heldSnoozes = HeldSnoozes()
    /// The accounts whose snoozes may be held, as of the last ``follow``.
    private var snoozeHolders: Set<AccountID> = []
    /// The accounts whose ``ReminderCoverage`` somebody wants to know; none by default.
    private var coverageAccounts: Set<AccountID> = []
    private var coverageReport: (@MainActor @Sendable (ReminderCoverage) -> Void)?
    /// What was reported last, by account.
    private var coverage: [AccountID: ReminderCoverage] = [:]
    /// How many reminders may be pending next to the snoozes.
    private var reminderBudget: Int { max(0, scheduler.limit - snoozeCount) }
    /// An encrypted account is open (issue #81, ``NotificationPrivacy``). Titles, project names
    /// and due dates stay out of its notifications, whatever Show Task Titles says, and only
    /// buttons that need no question stay (``ProtectedReminders``). Another account without
    /// encryption follows Show Task Titles.
    public private(set) var hidesTitles = false
    /// Whether reminders at a time the user chose are Time Sensitive now (issue #44). It names
    /// nothing, so it does not depend on ``hidesTitles``.
    private var allowsTimeSensitive: Bool { settings.preferences.allowsTimeSensitive }

    public init(scheduler: ReminderScheduler, settings: ReminderSettingsModel) {
        self.scheduler = scheduler
        self.settings = settings
        settings.onChange = { [weak self] preferences in self?.settingsChanged(preferences) }
    }

    deinit {
        changes?.cancel()
        boundary?.cancel()
        sourcesTask?.cancel()
        inactiveRead?.cancel()
        for changes in inactiveChanges.values { changes.cancel() }
    }

    /// Schedules the reminders of the other connected accounts too (issue #60). Once, before the
    /// first ``follow``, which also starts it.
    public func connect(_ accounts: ConnectedReminderAccounts) {
        connected = accounts
    }

    /// Calls `report` with what is pending for each of `accounts`: after every plan, and before
    /// notifications of the account are removed outside one. Replaces the earlier call; no account
    /// or no `report` ends it, and nothing is read or called for it then.
    ///
    /// `report` gets each account's reports in order, and none twice in a row. It is called between
    /// two steps of a plan, so it must only take the value and return.
    ///
    /// A sync run that moves the cursor without changing a task or reminder plans nothing by
    /// itself. Ask for a plan after it (``reschedule()``), or the last report stays behind.
    public func reportCoverage(
        of accounts: Set<AccountID>, to report: (@MainActor @Sendable (ReminderCoverage) -> Void)?
    ) {
        coverage = [:]
        coverageAccounts = report == nil ? [] : accounts
        coverageReport = accounts.isEmpty ? nil : report
        // The instant makes a plan that is already running go round once more.
        if !coverageAccounts.isEmpty, isFollowing { requestReplan(reconcileSince: .now) }
    }

    /// An account signed in or out, was locked or unlocked, or can or cannot be read any more,
    /// while the open one stayed the same (``follow`` finds out by itself). What is not connected
    /// any more goes at once; the plan with the others' data follows when it is there.
    public func connectedAccountsChanged() {
        guard connected != nil, isFollowing else { return }
        connectionVersion += 1
        askForSources()
        requestReplan()
    }

    /// Removes the pending and delivered reminders that must not stay before scheduling those of
    /// the new account. Every notification names `account`. Without ``connect(_:)`` only one
    /// account counts, and all others' go; with it, those of the connected accounts stay, and
    /// only `account`'s own are written anew.
    /// - Parameters:
    ///   - holders: The accounts whose pending snoozes are kept when their notifications go,
    ///     and scheduled again when their data can be read (``HeldSnoozes``). What is held of any
    ///     other account is dropped.
    ///   - files: Where they are kept across launches; `nil` changes nothing about that. Until
    ///     the first files they are held in memory only.
    ///   - kept: The encrypted account that is open (issue #81). Its notifications that hold
    ///     nothing of a task stay: without a `source` it is not unlocked yet, and they still
    ///     remind. Its first plan with one brings them in line, snoozes included, which are
    ///     never held for an encrypted account.
    public func follow(
        _ source: (any ReminderSource)?, account: AccountID? = nil, holdingSnoozesOf holders: Set<AccountID> = [],
        heldIn files: HeldSnoozeFiles? = nil, keepingContentFreeOf kept: AccountID? = nil
    ) {
        resetSchedule()
        changes?.cancel()
        changes = nil
        self.source = source
        let opening = source == nil ? nil : account
        self.account = opening
        self.kept = kept
        isFollowing = true
        snoozeHolders = holders
        if let files { heldSnoozes.use(files) }
        // Now, not in the queue: a sign-out deletes the account's folder right after this.
        heldSnoozes.keepOnly(holders)
        // The accounts trade places, and their databases close and open with that.
        sourcesTask?.cancel()
        sourcesAnswered = sourcesAsked
        stopInactive()
        enqueue { coordinator in
            let retention = coordinator.retention(opening: opening, keepingContentFreeOf: kept)
            await coordinator.remove(keeping: retention, holdingSnoozesOf: holders)
        }
        askForSources()
        guard let source else {
            // What stays still follows the settings. A change just before the account locked, or
            // before the app ended, may not have reached it yet.
            if kept != nil || connected != nil { reschedule() }
            return
        }
        let updates = source.reminderChanges()
        changes = Task { [weak self] in
            for await _ in updates {
                guard let self, !Task.isCancelled else { return }
                // With reminders off too: nothing is planned then, but team and location
                // notifications may have to go (``removeHiddenByRestore(generation:)``).
                if source.reminderRevision != self.checkedRevision { self.reschedule() }
            }
        }
        reschedule()
    }

    /// Whose notifications stay now. With reminders off nothing does, whoever it belongs to.
    /// - Parameters:
    ///   - opening: The account whose own are written anew.
    ///   - kept: As for ``follow``.
    private func retention(
        opening: AccountID? = nil, keepingContentFreeOf kept: AccountID?
    ) -> ReminderRetention {
        guard settings.preferences.isEnabled else { return .nothing }
        var retention = ReminderRetention(contentFree: Set([kept].compactMap { $0 }))
        guard let connected else { return retention }
        let known = isFollowing ? connected.known() : nil
        retention.opening = opening
        retention.accounts = known?.accounts
        if let known { retention.contentFree.formUnion(known.locked.intersection(known.accounts)) }
        // What the app knows of the open account counts before the list, which may be older.
        guard source != nil, let account else { return retention }
        retention.accounts?.insert(account)
        if hidesTitles {
            retention.contentFree.insert(account)
        } else {
            retention.contentFree.remove(account)
        }
        return retention
    }

    /// Removes every reminder notification that `retention` does not keep. The snoozes of
    /// `holders` among them are held.
    private func remove(keeping retention: ReminderRetention, holdingSnoozesOf holders: Set<AccountID>) async {
        await holdPendingSnoozes(of: holders, unlessKeptBy: retention)
        let staying = settings.preferences.isEnabled ? retention : .nothing
        for owner in coverageAccounts where !staying.keepsAll(of: owner) { withdrawCoverage(of: owner) }
        await scheduler.removeAll(keeping: staying)
        lastRetention = retention
        lastRetention?.opening = nil
    }

    /// An account that signed out or locked while the open one stayed the same: removes what may
    /// not stay any more, before anything is planned.
    private func removeDisconnected() async {
        guard connected != nil else { return }
        let retention = self.retention(keepingContentFreeOf: kept)
        guard retention.accounts != nil, retention != lastRetention else { return }
        await remove(keeping: retention, holdingSnoozesOf: snoozeHolders)
    }

    /// Holds the pending snoozes of `holders` before their notifications are removed. Each
    /// snooze names its account, so this also finds those of a launch that ended before it
    /// could hold them, or while their account was open.
    private func holdPendingSnoozes(
        of holders: Set<AccountID>, unlessKeptBy retention: ReminderRetention
    ) async {
        let pending = holders.isEmpty ? [] : await scheduler.center.pendingSnoozes()
        guard settings.preferences.isEnabled else {
            heldSnoozes.dropAll()
            return
        }
        // An account that signed out or became restricted meanwhile holds nothing any more.
        let holders = holders.intersection(snoozeHolders)
        heldSnoozes.load(holders)
        let leaving = pending.filter { !retention.keeps($0.reminder) }
        for account in holders { heldSnoozes.hold(leaving, of: account) }
        heldSnoozes.dropExpired(at: scheduler.now())
    }

    // MARK: - The other connected accounts

    /// Asks where the other accounts' reminders can be read, and plans again with the answer. An
    /// earlier question's answer never replaces a later one's.
    private func askForSources() {
        guard connected != nil, isFollowing, settings.preferences.isEnabled else { return }
        sourcesAsked += 1
        let number = sourcesAsked
        sourcesTask = Task { [weak self] in await self?.takeSources(number) }
    }

    private func takeSources(_ number: Int) async {
        guard let connected else { return }
        // Without permission nothing is scheduled, and no other database needs to open.
        await settings.refreshAuthorization()
        guard !Task.isCancelled, let known = connected.known() else { return }
        var sources: [AccountID: any ReminderSource] = [:]
        if settings.schedulesReminders,
            known.accounts.subtracting(known.locked).contains(where: { $0 != account && $0 != kept })
        {
            sources = await connected.sources()
        }
        guard !Task.isCancelled, number > sourcesAnswered else { return }
        sourcesAnswered = number
        guard !sources.isEmpty || !inactive.isEmpty else { return }
        stopInactive()
        inactive = sources
        for (owner, source) in sources {
            let updates = source.reminderChanges()
            inactiveChanges[owner] = Task { [weak self] in
                for await _ in updates {
                    guard let self, !Task.isCancelled else { return }
                    if self.settings.preferences.isEnabled,
                        source.reminderRevision != self.inactiveRevisions[owner]
                    {
                        self.reschedule()
                    }
                }
            }
        }
        connectionVersion += 1
        requestReplan()
    }

    /// Lets go of the other accounts' sources.
    private func stopInactive() {
        inactiveRead?.cancel()
        for changes in inactiveChanges.values { changes.cancel() }
        inactiveChanges = [:]
        inactive = [:]
        inactiveRevisions = [:]
    }

    /// Waits until the last question for sources is answered, or until the caller is cancelled:
    /// a background run whose time is over must not wait for a database.
    private func waitForSources() async {
        while let current = sourcesTask, !Task.isCancelled {
            let (ends, end) = AsyncStream.makeStream(of: Void.self)
            Task {
                await current.value
                end.finish()
            }
            for await _ in ends {}
            if sourcesTask == current { return }
        }
    }

    /// Whether an account's data changed after the last plan read it.
    private var hasNewerInactiveData: Bool {
        inactiveRevisions.contains { owner, revision in
            inactive[owner].map { $0.reminderRevision != revision } ?? false
        }
    }

    /// Keeps titles and project names out of the open account's notifications (issue #81), or
    /// lets Show Task Titles decide again. Hiding them removes its pending and delivered reminder
    /// notifications first, snoozed ones included, so none that names a task stays in
    /// Notification Center; its reminders are then scheduled again without titles. Without
    /// ``connect(_:)`` this removes everybody's. Showing them writes the pending ones again.
    /// - Parameter kept: As for ``follow``.
    public func setHidesTitles(_ hides: Bool, keepingContentFreeOf kept: AccountID? = nil) {
        guard hides != hidesTitles else { return }
        hidesTitles = hides
        self.kept = hides ? kept : nil
        guard hides else {
            textFormatChanged()
            return
        }
        resetSchedule()
        enqueue { coordinator in
            // Snoozes too: the account that is opening may not be the one they belong to.
            await coordinator.remove(
                keeping: coordinator.retention(keepingContentFreeOf: kept),
                holdingSnoozesOf: coordinator.snoozeHolders)
        }
        guard source != nil || connected != nil else { return }
        reschedule()
    }

    /// Foreground entry or a system clock change rechecks permission and the OS queue, and which
    /// other accounts can be read.
    public func appBecameActive() {
        askForSources()
        requestReplan(reconcileSince: .now)
    }

    /// The device's language, region, 12/24-hour setting or time zone changed (issue #416):
    /// the second line of a notification is written when it is scheduled, so every pending
    /// reminder and snoozed notification is written again, with the same identifier and
    /// firing time. The requests themselves are unchanged, which is why the plan's
    /// difference alone would leave them as they are.
    public func textFormatChanged() {
        rewritesText = true
        requestReplan(reconcileSince: .now)
    }

    /// Requests the latest plan. If one is already running, it checks for a newer
    /// committed revision before it finishes.
    @discardableResult
    public func reschedule() -> Task<Void, Never> {
        requestReplan()
    }

    /// The caller can require an OS reconciliation since the start of its refresh.
    /// A reconciliation already performed during that refresh also satisfies it.
    /// - Parameter asksConnected: Also asks which other accounts can be read, and returns once
    ///   their reminders are planned too: a background run ends with the return, and the app may
    ///   be suspended. `false` where the open account must not wait for another one's database,
    ///   as after a notification button; the accounts already found are planned either way.
    public func rescheduleNow(
        reconcileSince: ContinuousClock.Instant? = nil, asksConnected: Bool = true
    ) async {
        guard !Task.isCancelled else { return }
        if asksConnected { askForSources() }
        await requestReplan(reconcileSince: reconcileSince).value
        guard asksConnected, connected != nil else { return }
        await waitForSources()
        guard !Task.isCancelled else { return }
        await replan?.value
    }

    /// Runs `work` on the notification centre in turn with the coordinator's own operations:
    /// after everything asked for so far, a launch's or an account switch's removal included,
    /// and before anything asked for later. `work` gets this coordinator, and must not wait for
    /// it or for anything that may take long.
    public func serialized(_ work: @escaping Work) async {
        await enqueue { coordinator in await work(coordinator) }.value
    }

    /// Keeps `snooze` for its account, which closed while the button was still reading the task
    /// (issue #44). It was never pending, so ``holdPendingSnoozes(of:unlessKeptBy:)`` could not
    /// find it, and the same rules apply: nothing is held with reminders off, of an account that
    /// signed out or became restricted, or of a time that has passed. Whether it is still right is
    /// checked with the account's data when it returns (``SnoozeCheck``): at once if that can be
    /// read although the account is not open. Only in turn (``serialized(_:)``).
    func hold(_ snooze: SnoozedReminderRequest) {
        guard settings.preferences.isEnabled, let owner = snooze.reminder.accountID, snoozeHolders.contains(owner),
            snooze.fireAt > scheduler.now()
        else { return }
        heldSnoozes.load([owner])
        heldSnoozes.hold([snooze], of: owner)
        if connected != nil { requestReplan() }
    }

    /// Waits until every operation asked for so far is done.
    public func waitUntilIdle() async {
        while let current = tail {
            await current.value
            if tail == current { return }
        }
    }

    private func settingsChanged(_ preferences: ReminderPreferences) {
        if preferences.isEnabled {
            askForSources()
            requestReplan(reconcileSince: .now)
        } else {
            resetSchedule()
            sourcesTask?.cancel()
            stopInactive()
            enqueue { coordinator in
                coordinator.heldSnoozes.dropAll()
                for owner in coordinator.coverageAccounts { coordinator.withdrawCoverage(of: owner) }
                await coordinator.scheduler.removeAll()
            }
            // This cut the running plan short, and with it ``removeHiddenByRestore(generation:)``.
            if source != nil { requestReplan() }
        }
    }

    private func resetSchedule() {
        generation += 1
        replan = nil
        boundary?.cancel()
        boundary = nil
        inactiveRead?.cancel()
        checkedRevision = nil
        lastWanted = nil
        lastReconcile = nil
        reconcileSince = nil
        rewritesText = false
        snoozeCount = 0
    }

    @discardableResult
    private func requestReplan(reconcileSince: ContinuousClock.Instant? = nil) -> Task<Void, Never> {
        if let reconcileSince {
            self.reconcileSince = max(self.reconcileSince ?? reconcileSince, reconcileSince)
        }
        if let replan { return replan }
        let current = generation
        let task = enqueue { coordinator in
            guard current == coordinator.generation else { return }
            repeat {
                let revision = coordinator.source?.reminderRevision
                let reconcileSince = coordinator.reconcileSince
                coordinator.reconcileSince = nil
                coordinator.checkedConnectionVersion = coordinator.connectionVersion
                await coordinator.performReschedule(
                    generation: current, revision: revision, reconcileSince: reconcileSince)
                guard current == coordinator.generation else { return }
                // After the plan: what was pending for such a task is gone and cannot follow.
                await coordinator.removeHiddenByRestore(generation: current)
                guard current == coordinator.generation else { return }
                await coordinator.reportPending(generation: current)
                guard current == coordinator.generation else { return }
                coordinator.checkedRevision = revision
                if let pending = coordinator.reconcileSince, let last = coordinator.lastReconcile, last >= pending {
                    coordinator.reconcileSince = nil
                }
            } while coordinator.reconcileSince != nil
                || coordinator.checkedRevision != coordinator.source?.reminderRevision
                || coordinator.checkedConnectionVersion != coordinator.connectionVersion
                || coordinator.hasNewerInactiveData
            coordinator.replan = nil
        }
        replan = task
        return task
    }

    // MARK: - Coverage

    /// Reports for ``coverageAccounts`` what the notification centre holds now. It is read back,
    /// because the system refuses single notifications and drops those over its limit without a
    /// word. What an account's data says is read again too, and never the plan: whatever the plan
    /// left out, for whichever reason, must not be reported as covered.
    private func reportPending(generation current: Int) async {
        guard !coverageAccounts.isEmpty, isFollowing else { return }
        guard settings.schedulesReminders else {
            for owner in coverageAccounts { withdrawCoverage(of: owner, .notPermitted) }
            return
        }
        let retention = self.retention(keepingContentFreeOf: kept)
        let pending = await scheduler.center.pendingReminders().compactMap(\.request)
        for owner in coverageAccounts.sorted(by: { $0.rawValue < $1.rawValue }) {
            // Whose data a plan reads (``readings()``).
            let source =
                owner == account ? source : retention.plans(owner, besides: account) ? inactive[owner] : nil
            let basis = try? await source?.reminderCoverageBasis()
            // The plan starts over then, or another one follows, and reports.
            guard current == generation, checkedConnectionVersion == connectionVersion else { return }
            guard coverageAccounts.contains(owner) else { continue }
            guard let basis else {
                withdrawCoverage(of: owner)
                continue
            }
            tell(ReminderCoverage(owner, basis, pending: pending, now: scheduler.now(), window: scheduler.window))
        }
    }

    /// Nothing pending of `owner` can be relied on. That reminders are off explains it best.
    private func withdrawCoverage(of owner: AccountID, _ state: ReminderCoverage.State = .unavailable) {
        tell(ReminderCoverage(account: owner, state: settings.preferences.isEnabled ? state : .remindersOff))
    }

    private func tell(_ report: ReminderCoverage) {
        guard coverageAccounts.contains(report.account), coverage[report.account] != report else { return }
        coverage[report.account] = report
        coverageReport?(report)
    }

    /// Removes the delivered notifications about tasks that a server restore took out of sight
    /// (issue #81). Their text still names what the account must not show any more, and the system
    /// keeps it until somebody removes it.
    ///
    /// Each account answers for its own tasks, the open one and the others that can be read, so
    /// equal IDs in two accounts stay apart. Whatever has no answer stays: an account that is
    /// locked, closed or cannot be read, and a task that is only missing. So does everything once
    /// the accounts, their sources or their data changed: the plan then runs again and asks again.
    private func removeHiddenByRestore(generation current: Int) async {
        guard source != nil || !inactive.isEmpty else { return }
        let delivered = Dictionary(
            grouping: await scheduler.center.deliveredTaskNotifications(), by: \.accountID)
        for (owner, notifications) in delivered {
            guard current == generation, checkedConnectionVersion == connectionVersion else { return }
            // Of the others only those a plan reads (``readings()``): one that locked meanwhile may
            // still have its source here.
            let isPlanned = retention(keepingContentFreeOf: kept).plans(owner, besides: account)
            guard let answering = owner == account ? source : isPlanned ? inactive[owner] : nil else { continue }
            let revision = answering.reminderRevision
            let hidden = await answering.tasksHiddenByRestore(among: Set(notifications.map(\.taskID)))
            guard current == generation, checkedConnectionVersion == connectionVersion,
                answering.reminderRevision == revision
            else { return }
            let identifiers = notifications.filter { hidden.contains($0.taskID) }.map(\.identifier)
            if !identifiers.isEmpty { await scheduler.center.removeDelivered(identifiers) }
        }
    }

    /// One account's data, as a plan reads it.
    private struct Reading: Sendable {
        /// `nil` only for a source without an account (tests).
        let owner: AccountID?
        let source: any ReminderSource
        /// What ``source`` had before the read.
        let revision: UInt64
        let snapshot: ReminderSnapshot
        let moves: ReminderMovePolicy?
        /// What the notifications of an encrypted account may offer (issue #81); `nil` for any
        /// other account.
        let protection: ProtectedReminders?
        private let known: ProtectedReminders.Snapshot?

        init?(_ source: any ReminderSource, of owner: AccountID?, isProtected: Bool) async {
            revision = source.reminderRevision
            guard let snapshot = try? await source.reminderSnapshot() else { return nil }
            self.owner = owner
            self.source = source
            self.snapshot = snapshot
            moves = await source.reminderMovePolicy()
            if isProtected {
                protection = await source.protectedReminders()
                known = ProtectedReminders.Snapshot(snapshot)
            } else {
                protection = nil
                known = nil
            }
        }

        /// Changes a request as an encrypted account needs it; leaves any other's as it is.
        func protect(_ request: ReminderNotificationRequest) -> ReminderNotificationRequest {
            guard let protection, let known else { return request }
            return protection.request(request, in: known)
        }
    }

    /// The data of the accounts that can be read now, the open one's first.
    private func readings() async -> [Reading] {
        var found: [Reading] = []
        let current = generation
        if let source, let open = await Reading(source, of: account, isProtected: hidesTitles) {
            found.append(open)
        }
        guard current == generation, !inactive.isEmpty else { return found }
        let retention = self.retention(keepingContentFreeOf: kept)
        let others = inactive.filter { retention.plans($0.key, besides: account) }
            .sorted { $0.key.rawValue < $1.key.rawValue }
        let read: Task<[Reading], Never> = Task {
            var read: [Reading] = []
            for (owner, source) in others where !Task.isCancelled {
                // Never protected: an encrypted account has no source while it is not open.
                guard let reading = await Reading(source, of: owner, isProtected: false) else { continue }
                read.append(reading)
            }
            return read
        }
        inactiveRead = read
        for reading in await read.value {
            guard current == generation else { return found }
            if let owner = reading.owner { inactiveRevisions[owner] = reading.revision }
            found.append(reading)
        }
        return found
    }

    private func performReschedule(
        generation current: Int, revision: UInt64?, reconcileSince: ContinuousClock.Instant?
    ) async {
        boundary?.cancel()
        boundary = nil
        inactiveRevisions = [:]
        guard settings.preferences.isEnabled else { return }
        await removeDisconnected()
        guard current == generation else { return }
        heldSnoozes.dropExpired(at: scheduler.now())
        let started = ContinuousClock.now
        await settings.refreshAuthorization()
        guard current == generation else { return }
        guard settings.schedulesReminders else {
            lastWanted = nil
            lastReconcile = nil
            return
        }
        var readings = await self.readings()
        guard !readings.isEmpty else {
            await withdrawDisallowed(generation: current)
            return
        }
        guard current == generation, settings.schedulesReminders else { return }
        let now = scheduler.now()
        var retention = ReminderRetention.nothing
        var candidates = self.candidates(from: readings, at: now)
        var budget = reminderBudget
        var wanted = Array(candidates.prefix(budget))
        let needsReconcile =
            reconcileSince.map { requested in
                lastReconcile.map { $0 < requested } ?? true
            } ?? false
        let snoozes: [SnoozedReminderRequest]
        var rewritesSnoozes = false
        // With other accounts the queue also says what stays of those that cannot be read.
        if connected != nil || wanted != lastWanted || needsReconcile {
            let pending = await scheduler.center.pendingReminderSchedule()
            guard current == generation else { return }
            if connected != nil {
                // As of now, after the reads: an account may have signed out or locked meanwhile.
                retention = self.retention(keepingContentFreeOf: kept)
                readings = readings.filter { $0.owner == account || retention.plans($0.owner, besides: account) }
                let others = retained(pending.reminders, besides: readings, by: retention, at: now)
                candidates = self.candidates(from: readings, and: others, at: now)
            }
            // The first plan that can read the account: its held snoozes come back, unless the
            // reminder was snoozed again meanwhile.
            let pendingSnoozes = Set(pending.snoozes.map(\.identifier))
            let returning = returningSnoozes(to: readings, at: now).filter {
                !pendingSnoozes.contains($0.identifier)
            }
            snoozeCount = pending.snoozes.count + returning.count
            budget = reminderBudget
            wanted = Array(candidates.prefix(budget))
            let plan = await scheduler.apply(wanted, pending: pending.reminders)
            guard current == generation else { return }
            rewritesSnoozes = rewritesText
            if rewritesText {
                rewritesText = false
                // Those the plan just added already have the new text. One whose time has come
                // is left to the system: written again, it would show twice.
                let added = Set(plan.add.map(\.identifier))
                let now = scheduler.now()
                let kept = wanted.filter { !added.contains($0.identifier) && $0.fireAt > now }
                if !kept.isEmpty { await scheduler.center.add(kept) }
            }
            for snooze in returning {
                guard current == generation else { return }
                await scheduler.center.addSnooze(snooze)
            }
            guard current == generation else { return }
            // Only now: a plan that was cut short leaves them held for the next one.
            for reading in readings { heldSnoozes.drop(reading.owner) }
            lastWanted = wanted
            lastReconcile = started
            snoozes = pending.snoozes
        } else if revision != checkedRevision {
            snoozes = await scheduler.center.pendingSnoozes()
            snoozeCount = snoozes.count
        } else {
            snoozes = []
        }
        guard current == generation else { return }
        let stale = await updateSnoozes(
            snoozes, by: readings, and: retention, rewriting: rewritesSnoozes, generation: current)
        guard current == generation else { return }
        if !stale.isEmpty {
            await scheduler.center.removePending(stale)
            guard current == generation else { return }
            snoozeCount = max(0, snoozeCount - stale.count)
        }
        // Snoozes came or went since `wanted` was planned, and that changes how many
        // reminders fit: plan again, with the queue read.
        if min(candidates.count, reminderBudget) != wanted.count {
            let now = ContinuousClock.now
            self.reconcileSince = max(self.reconcileSince ?? now, now)
        }
        let next = readings.compactMap {
            ReminderSelection.nextBoundary(
                $0.snapshot, now: now, window: scheduler.window, limit: budget, scheduled: wanted)
        }.min()
        if let next {
            let delay = max(0, next.timeIntervalSince(scheduler.now()))
            boundary = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                self?.reschedule()
            }
        }
    }

    /// The notifications the read accounts call for and those that stay of the others, nearest
    /// first. The system's limit then cuts them all at once.
    private func candidates(
        from readings: [Reading], and retained: [ReminderNotificationRequest] = [], at now: Date
    ) -> [ReminderNotificationRequest] {
        let wanted = readings.flatMap { reading in
            scheduler.wanted(
                reading.snapshot, at: now, showsTitles: showsTitles(for: reading), account: reading.owner,
                moves: reading.moves, allowsTimeSensitive: allowsTimeSensitive
            ).map(reading.protect)
        }
        return ReminderScheduler.nearestFirst(wanted + retained)
    }

    /// The pending notifications of connected accounts that could not be read, with what the
    /// settings allow now. One whose time has come is left as it is: the system is about to show
    /// it, and written again it would show twice.
    private func retained(
        _ pending: [PendingReminderNotification], besides readings: [Reading], by retention: ReminderRetention,
        at now: Date
    ) -> [ReminderNotificationRequest] {
        let read = Set(readings.map(\.owner))
        return pending.compactMap(\.request).filter { !read.contains($0.accountID) && retention.keeps($0) }
            .map { $0.fireAt > now ? allowed($0, by: retention) : $0 }
    }

    /// The held snoozes of the read accounts, as their data has them now.
    private func returningSnoozes(to readings: [Reading], at now: Date) -> [SnoozedReminderRequest] {
        heldSnoozes.load(snoozeHolders.intersection(readings.compactMap(\.owner)))
        return readings.flatMap { reading in
            heldSnoozes.returning(
                to: reading.owner, in: reading.snapshot, now: now, showsTitles: showsTitles(for: reading),
                allowsTimeSensitive: allowsTimeSensitive, moves: reading.moves
            ).map { $0.with(reading.protect) }
        }
    }

    /// Show Task Titles as the notifications of `reading`'s account apply it now.
    private func showsTitles(for reading: Reading) -> Bool {
        settings.preferences.showsTitles && reading.protection == nil
    }

    /// Takes out of the pending notifications what the settings no longer allow
    /// (``allowed(_:by:)``), without any account's data: an encrypted account that is not unlocked
    /// has no ``source``, but its reminders and snoozes stay (issue #81), and a read can fail.
    /// Turning a setting on writes nothing here, because only the data has the titles and says
    /// which reminders are at a time the user chose. The next plan that can read it does.
    private func withdrawDisallowed(generation current: Int) async {
        guard current == generation,
            hidesTitles || !settings.preferences.showsTitles || !allowsTimeSensitive
        else { return }
        let pending = await scheduler.center.pendingReminderSchedule()
        guard current == generation else { return }
        let retention = self.retention(keepingContentFreeOf: kept)
        // The next plan reads the queue, also when it wants what the last one wanted.
        lastWanted = nil
        // One whose time has come is left to the system, as in the plan.
        let now = scheduler.now()
        let reminders = pending.reminders.compactMap(\.request).filter {
            $0.fireAt > now && allowed($0, by: retention) != $0
        }
        if !reminders.isEmpty { await scheduler.center.add(reminders.map { allowed($0, by: retention) }) }
        for snooze in pending.snoozes {
            guard current == generation else { return }
            let wanted = snooze.with { allowed($0, by: retention) }
            guard wanted != snooze, snooze.fireAt > scheduler.now() else { continue }
            await scheduler.center.addSnooze(wanted)
        }
    }

    /// `request` with only what the settings allow now, as far as that needs no data: without
    /// title and project once titles are off (finding D-2), and without Time Sensitive once that
    /// is off (issue #44). Its identifier, time, account, due date and buttons stay. The due date
    /// of an encrypted account is never in one (issue #81). While such an account is open, only
    /// an account that is known to have no encryption keeps its titles.
    private func allowed(
        _ request: ReminderNotificationRequest, by retention: ReminderRetention
    ) -> ReminderNotificationRequest {
        let showsTitles =
            settings.preferences.showsTitles
            && (!hidesTitles || retention.plans(request.accountID, besides: account))
        let shown = showsTitles ? request : request.hidingTask()
        return allowsTimeSensitive ? shown : shown.withoutTimeSensitive()
    }

    /// Writes the pending `snoozes` again where the data of their account changed what they show,
    /// and returns the identifiers of those that are over (``SnoozeCheck``) or that nobody
    /// connected owns. The plan does neither: a snoozed notification is none of the reminders it
    /// schedules.
    /// - Parameters:
    ///   - retention: Whose stay without data, with what the settings allow.
    ///   - rewriting: Writes all of them again, for a new text format.
    private func updateSnoozes(
        _ snoozes: [SnoozedReminderRequest], by readings: [Reading], and retention: ReminderRetention,
        rewriting: Bool, generation plan: Int
    ) async -> [String] {
        guard !snoozes.isEmpty else { return [] }
        var over: [AccountID?: [String]] = [:]
        for reading in readings {
            let owned = snoozes.filter { $0.reminder.accountID == reading.owner }
            guard !owned.isEmpty else { continue }
            let check = SnoozeCheck(
                reading.snapshot, account: reading.owner, showsTitles: showsTitles(for: reading),
                allowsTimeSensitive: allowsTimeSensitive, moves: reading.moves)
            for snooze in owned {
                let current = await wantedSnooze(snooze, by: check, of: reading.source, retention: retention)
                guard plan == generation else { return [] }
                guard let wanted = current?.with(reading.protect) else {
                    over[reading.owner, default: []].append(snooze.identifier)
                    continue
                }
                await write(wanted, insteadOf: snooze, rewriting: rewriting)
                guard plan == generation else { return [] }
            }
        }
        let read = Set(readings.map(\.owner))
        var stale: [String] = []
        for snooze in snoozes where !read.contains(snooze.reminder.accountID) {
            guard retention.keeps(snooze.reminder) else {
                stale.append(snooze.identifier)
                continue
            }
            let wanted = snooze.with { allowed($0, by: retention) }
            await write(wanted, insteadOf: snooze, rewriting: rewriting)
            guard plan == generation else { return [] }
        }
        // Newer data may want one after all. The plan that reads it decides.
        for reading in readings where reading.revision == reading.source.reminderRevision {
            stale += over[reading.owner] ?? []
        }
        return stale
    }

    /// One whose time has come is left to the system, as in the plan.
    private func write(
        _ wanted: SnoozedReminderRequest, insteadOf snooze: SnoozedReminderRequest, rewriting: Bool
    ) async {
        guard rewriting || wanted != snooze, snooze.fireAt > scheduler.now() else { return }
        await scheduler.center.addSnooze(wanted)
    }

    /// `snooze` as it should be pending now; `nil` when it is over.
    private func wantedSnooze(
        _ snooze: SnoozedReminderRequest, by check: SnoozeCheck, of source: any ReminderSource,
        retention: ReminderRetention
    ) async -> SnoozedReminderRequest? {
        if let stored = check.current(snooze) { return stored }
        // The snapshot also leaves out a task that cannot be read. Its snooze stays, with what
        // the settings allow.
        guard !check.knows(snooze.reminder.reminderID), await source.isTaskOpenForSnooze(snooze.taskID) == nil
        else { return nil }
        return snooze.with { allowed($0, by: retention) }
    }

    @discardableResult
    private func enqueue(
        _ operation: @escaping @Sendable @MainActor (ReminderCoordinator) async -> Void
    ) -> Task<Void, Never> {
        let previous = tail
        let task = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            // First of all: every operation finds pending notifications by the identifiers this
            // build gives them, and could otherwise lose or double an earlier one.
            if self.mayHoldEarlier {
                let isDone = await self.scheduler.center.adoptEarlierReminders()
                self.mayHoldEarlier = !isDone
            }
            await operation(self)
        }
        tail = task
        return task
    }
}
