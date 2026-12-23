import Foundation
import OpenTodoCredentials
import OpenTodoModel

/// Keeps the account's time reminders in step with committed data, permission, settings
/// and the scheduling window. Account cleanup and notification writes are serialized.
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
    /// The accounts whose snoozes may be held, as of the last ``follow(_:account:holdingSnoozesOf:heldIn:)``.
    private var snoozeHolders: Set<AccountID> = []
    /// How many reminders may be pending next to the snoozes.
    private var reminderBudget: Int { max(0, scheduler.limit - snoozeCount) }
    /// An encrypted account is open (issue #81, ``NotificationPrivacy``). Titles, project names
    /// and due dates stay out of every notification, whatever Show Task Titles says, and only
    /// buttons that need no question stay (``ProtectedReminders``).
    public private(set) var hidesTitles = false
    /// Show Task Titles as the notifications apply it now.
    private var showsTitles: Bool { settings.preferences.showsTitles && !hidesTitles }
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
    }

    /// Removes the previous account's pending and delivered reminders before scheduling
    /// the new account's. Every notification names `account`.
    /// - Parameters:
    ///   - holders: The accounts whose pending snoozes are kept while another account is open,
    ///     and scheduled again when they return (``HeldSnoozes``). What is held of any other
    ///     account is dropped.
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
        self.account = source == nil ? nil : account
        snoozeHolders = holders
        if let files { heldSnoozes.use(files) }
        // Now, not in the queue: a sign-out deletes the account's folder right after this.
        heldSnoozes.keepOnly(holders)
        enqueue { coordinator in
            await coordinator.holdPendingSnoozes(of: holders)
            await coordinator.scheduler.removeAll(exceptContentFreeOf: coordinator.keptAccount(kept))
        }
        guard let source else {
            // What stays still follows the settings. A change just before the account locked, or
            // before the app ended, may not have reached it yet.
            if kept != nil { reschedule() }
            return
        }
        let updates = source.reminderChanges()
        changes = Task { [weak self] in
            for await _ in updates {
                guard let self, !Task.isCancelled else { return }
                if self.settings.preferences.isEnabled, source.reminderRevision != self.checkedRevision {
                    self.reschedule()
                }
            }
        }
        reschedule()
    }

    /// With reminders off nothing stays, whoever it belongs to.
    private func keptAccount(_ account: AccountID?) -> AccountID? {
        settings.preferences.isEnabled ? account : nil
    }

    /// Holds the pending snoozes of `holders` before their notifications are removed. Each
    /// snooze names its account, so this also finds those of a launch that ended before it
    /// could hold them, or while their account was open.
    private func holdPendingSnoozes(of holders: Set<AccountID>) async {
        let pending = holders.isEmpty ? [] : await scheduler.center.pendingSnoozes()
        guard settings.preferences.isEnabled else {
            heldSnoozes.dropAll()
            return
        }
        // An account that signed out or became restricted meanwhile holds nothing any more.
        let holders = holders.intersection(snoozeHolders)
        heldSnoozes.load(holders)
        for account in holders { heldSnoozes.hold(pending, of: account) }
        heldSnoozes.dropExpired(at: scheduler.now())
    }

    /// Keeps titles and project names out of the notifications (issue #81), or lets Show
    /// Task Titles decide again. Hiding them removes every pending and delivered reminder
    /// notification first, snoozed ones included, so none that names a task stays in
    /// Notification Center; the account's reminders are then scheduled again without titles.
    /// Showing them writes the pending ones again.
    /// - Parameter kept: As for ``follow(_:account:holdingSnoozesOf:heldIn:keepingContentFreeOf:)``.
    public func setHidesTitles(_ hides: Bool, keepingContentFreeOf kept: AccountID? = nil) {
        guard hides != hidesTitles else { return }
        hidesTitles = hides
        guard hides else {
            textFormatChanged()
            return
        }
        resetSchedule()
        enqueue { coordinator in
            // Snoozes too: the account that is opening may not be the one they belong to.
            await coordinator.holdPendingSnoozes(of: coordinator.snoozeHolders)
            await coordinator.scheduler.removeAll(exceptContentFreeOf: coordinator.keptAccount(kept))
        }
        guard source != nil else { return }
        reschedule()
    }

    /// Foreground entry or a system clock change rechecks permission and the OS queue.
    public func appBecameActive() {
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
    public func rescheduleNow(reconcileSince: ContinuousClock.Instant? = nil) async {
        guard !Task.isCancelled else { return }
        await requestReplan(reconcileSince: reconcileSince).value
    }

    /// Runs `work` on the notification centre in turn with the coordinator's own operations:
    /// after everything asked for so far, a launch's or an account switch's removal included,
    /// and before anything asked for later. `work` gets this coordinator, and must not wait for
    /// it or for anything that may take long.
    public func serialized(_ work: @escaping Work) async {
        await enqueue { coordinator in await work(coordinator) }.value
    }

    /// Keeps `snooze` for its account, which closed while the button was still reading the task
    /// (issue #44). It was never pending, so ``holdPendingSnoozes(of:)`` could not find it, and
    /// the same rules apply: nothing is held with reminders off, of an account that signed out
    /// or became restricted, or of a time that has passed. Whether it is still right is checked
    /// with the account's data when it returns (``SnoozeCheck``). Only in turn
    /// (``serialized(_:)``).
    func hold(_ snooze: SnoozedReminderRequest) {
        guard settings.preferences.isEnabled, let owner = snooze.reminder.accountID, snoozeHolders.contains(owner),
            snooze.fireAt > scheduler.now()
        else { return }
        heldSnoozes.load([owner])
        heldSnoozes.hold([snooze], of: owner)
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
            requestReplan(reconcileSince: .now)
        } else {
            resetSchedule()
            enqueue { coordinator in
                coordinator.heldSnoozes.dropAll()
                await coordinator.scheduler.removeAll()
            }
        }
    }

    private func resetSchedule() {
        generation += 1
        replan = nil
        boundary?.cancel()
        boundary = nil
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
                await coordinator.performReschedule(
                    generation: current, revision: revision, reconcileSince: reconcileSince)
                guard current == coordinator.generation else { return }
                coordinator.checkedRevision = revision
                if let pending = coordinator.reconcileSince, let last = coordinator.lastReconcile, last >= pending {
                    coordinator.reconcileSince = nil
                }
            } while coordinator.reconcileSince != nil
                || coordinator.checkedRevision != coordinator.source?.reminderRevision
            coordinator.replan = nil
        }
        replan = task
        return task
    }

    private func performReschedule(
        generation current: Int, revision: UInt64?, reconcileSince: ContinuousClock.Instant?
    ) async {
        boundary?.cancel()
        boundary = nil
        guard settings.preferences.isEnabled else { return }
        heldSnoozes.dropExpired(at: scheduler.now())
        let started = ContinuousClock.now
        await settings.refreshAuthorization()
        guard current == generation else { return }
        guard settings.schedulesReminders else {
            lastWanted = nil
            lastReconcile = nil
            return
        }
        guard let source, let snapshot = try? await source.reminderSnapshot() else {
            await withdrawDisallowed(generation: current)
            return
        }
        guard current == generation, settings.schedulesReminders else { return }
        let moves = await source.reminderMovePolicy()
        let protect = await protection(of: source, in: snapshot)
        guard current == generation, settings.schedulesReminders else { return }
        let now = scheduler.now()
        let candidates = scheduler.wanted(
            snapshot, at: now, showsTitles: showsTitles, account: account, moves: moves,
            allowsTimeSensitive: allowsTimeSensitive)
        var budget = reminderBudget
        var wanted = candidates.prefix(budget).map(protect)
        let needsReconcile =
            reconcileSince.map { requested in
                lastReconcile.map { $0 < requested } ?? true
            } ?? false
        let snoozes: [SnoozedReminderRequest]
        var rewritesSnoozes = false
        if wanted != lastWanted || needsReconcile {
            let pending = await scheduler.center.pendingReminderSchedule()
            guard current == generation else { return }
            // The first plan after the account opened: its held snoozes come back, unless the
            // reminder was snoozed again meanwhile.
            let pendingSnoozes = Set(pending.snoozes.map(\.identifier))
            let returning = heldSnoozes.returning(
                to: account, in: snapshot, now: now, showsTitles: self.showsTitles,
                allowsTimeSensitive: self.allowsTimeSensitive, moves: moves
            ).filter { !pendingSnoozes.contains($0.identifier) }
            snoozeCount = pending.snoozes.count + returning.count
            budget = reminderBudget
            wanted = candidates.prefix(budget).map(protect)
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
                await scheduler.center.addSnooze(snooze.with(protect))
            }
            guard current == generation else { return }
            // Only now: a plan that was cut short leaves them held for the next one.
            heldSnoozes.drop(account)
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
            snoozes, in: snapshot, of: source, moves: moves, protect: protect, rewriting: rewritesSnoozes,
            generation: current)
        guard current == generation else { return }
        if revision == source.reminderRevision, !stale.isEmpty {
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
        if let next = ReminderSelection.nextBoundary(
            snapshot, now: now, window: scheduler.window, limit: budget, scheduled: wanted)
        {
            let delay = max(0, next.timeIntervalSince(scheduler.now()))
            boundary = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                self?.reschedule()
            }
        }
    }

    /// Takes out of the pending notifications what the settings no longer allow
    /// (``allowed(_:)``), without the account's data: an encrypted account that is not unlocked
    /// has no ``source``, but its reminders and snoozes stay (issue #81), and a read can fail.
    /// Turning a setting on writes nothing here, because only the data has the titles and says
    /// which reminders are at a time the user chose. The next plan that can read it does.
    private func withdrawDisallowed(generation current: Int) async {
        guard current == generation, !showsTitles || !allowsTimeSensitive else { return }
        let pending = await scheduler.center.pendingReminderSchedule()
        guard current == generation else { return }
        // The next plan reads the queue, also when it wants what the last one wanted.
        lastWanted = nil
        // One whose time has come is left to the system, as in the plan.
        let now = scheduler.now()
        let reminders = pending.reminders.compactMap(\.request).filter { $0.fireAt > now && allowed($0) != $0 }
        if !reminders.isEmpty { await scheduler.center.add(reminders.map { allowed($0) }) }
        for snooze in pending.snoozes {
            guard current == generation else { return }
            let wanted = snooze.with { allowed($0) }
            guard wanted != snooze, snooze.fireAt > scheduler.now() else { continue }
            await scheduler.center.addSnooze(wanted)
        }
    }

    /// `request` with only what the settings allow now, as far as that needs no data: without
    /// title and project once titles are off (finding D-2), and without Time Sensitive once that
    /// is off (issue #44). Its identifier, time, account, due date and buttons stay. The due date
    /// of an encrypted account is never in one (issue #81).
    private func allowed(_ request: ReminderNotificationRequest) -> ReminderNotificationRequest {
        let shown = showsTitles ? request : request.hidingTask()
        return allowsTimeSensitive ? shown : shown.withoutTimeSensitive()
    }

    /// Changes a request as an encrypted account needs it; leaves any other's as it is.
    private typealias Protection = (ReminderNotificationRequest) -> ReminderNotificationRequest

    private func protection(of source: any ReminderSource, in snapshot: ReminderSnapshot) async -> Protection {
        guard hidesTitles else { return { $0 } }
        let rules = await source.protectedReminders()
        let known = ProtectedReminders.Snapshot(snapshot)
        return { rules.request($0, in: known) }
    }

    /// Writes the pending `snoozes` again where the account's data changed what they show, and
    /// returns the identifiers of those that are over (``SnoozeCheck``). The plan does neither:
    /// a snoozed notification is none of the reminders it schedules.
    /// - Parameter rewriting: Writes all of them again, for a new text format.
    private func updateSnoozes(
        _ snoozes: [SnoozedReminderRequest], in snapshot: ReminderSnapshot, of source: any ReminderSource,
        moves: ReminderMovePolicy?, protect: Protection, rewriting: Bool, generation current: Int
    ) async -> [String] {
        guard !snoozes.isEmpty else { return [] }
        let check = SnoozeCheck(
            snapshot, account: account, showsTitles: showsTitles, allowsTimeSensitive: allowsTimeSensitive,
            moves: moves)
        var over: [String] = []
        for snooze in snoozes {
            let wanted = await wantedSnooze(snooze, by: check, of: source)?.with(protect)
            guard current == generation else { return [] }
            guard let wanted else {
                over.append(snooze.identifier)
                continue
            }
            // One whose time has come is left to the system, as in the plan.
            guard rewriting || wanted != snooze, snooze.fireAt > scheduler.now() else { continue }
            await scheduler.center.addSnooze(wanted)
        }
        return over
    }

    /// `snooze` as it should be pending now; `nil` when it is over or another account's.
    private func wantedSnooze(
        _ snooze: SnoozedReminderRequest, by check: SnoozeCheck, of source: any ReminderSource
    ) async -> SnoozedReminderRequest? {
        guard snooze.reminder.accountID == account else { return nil }
        if let stored = check.current(snooze) { return stored }
        // The snapshot also leaves out a task that cannot be read. Its snooze stays, with what
        // the settings allow.
        guard !check.knows(snooze.reminder.reminderID), await source.isTaskOpenForSnooze(snooze.taskID) == nil
        else { return nil }
        return snooze.with { allowed($0) }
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
