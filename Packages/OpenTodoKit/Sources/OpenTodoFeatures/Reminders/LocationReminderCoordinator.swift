import Foundation
import OpenTodoCredentials
import OpenTodoAPI
import OpenTodoModel
import OpenTodoRepository

/// The account whose location reminders the phone watches.
public struct LocationReminderAccount: Sendable {
    public var id: AccountID?
    /// Where Done and Dismiss write (locally first, then through the outbox).
    public var repository: any Repository
    /// The local copy the reminders are read from.
    public var source: any ReminderSource
    /// The account's firing log (``AccountDataFolder/locationReminderFirings``).
    public var firings: any LocationFiringStore

    public init(repository: any Repository, source: any ReminderSource, firings: any LocationFiringStore) {
        self.repository = repository
        self.source = source
        self.firings = firings
    }

    /// The live account: its repository and the log in its data folder (in memory without
    /// one).
    public init(repository: any Repository, dataFolder: AccountDataFolder?, id: AccountID?) {
        self.init(
            repository: repository, source: RepositoryReminderSource(repository: repository),
            firings: dataFolder.map { FileLocationFiringStore(url: $0.locationReminderFirings) }
                ?? InMemoryLocationFiringStore())
        self.id = id
    }
}

/// A change of side the region monitor reported.
public struct LocationRegionEvent: Hashable, Sendable {
    /// The circle's identifier (``WatchedRegion/identifier``).
    public var identifier: String
    /// The side the device is on now; `nil` when the monitor does not know.
    public var state: RegionState?
    /// When the monitor saw it.
    public var date: Date

    public init(identifier: String, state: RegionState?, date: Date) {
        self.identifier = identifier
        self.state = state
        self.date = date
    }
}

/// What a notification action did.
public enum LocationReminderActionOutcome: Hashable, Sendable {
    /// Done: the task (with its open subtasks unless the account keeps them) is completed
    /// locally and queued for sync; for a repeating task, its current occurrence is
    /// completed through the server (issue #235).
    case completed
    /// Dismiss: `dismissed_at` is written locally and queued for sync.
    case dismissed
    /// Nothing to do: the task was completed, or the reminder dismissed, already.
    case unchanged
    /// The task or reminder is unknown or deleted, or no account is open.
    case notFound
    /// The task repeats but has no date, so it has no current occurrence to complete
    /// (``UnsupportedWrite/recurringCompletion``, issue #221). Nothing was written. Such a
    /// task's notification has no Done (``LocationNotificationRequest/offersDone``, issue
    /// #240), so this answers only a notification posted while the task still had a date.
    case repeats
    /// The task repeats and no longer stands on the occurrence the notification fired for
    /// (completed, skipped or moved since, here or on another device), or the
    /// notification does not say which one it was. Nothing was written: Done never
    /// completes an occurrence the notification was not about.
    case occurrenceMoved
    /// The task repeats, and completing its occurrence needs the server, which could not
    /// be reached (issue #221: the client never plans the next date itself). Nothing was
    /// written.
    case needsConnection
    /// The change could not be stored on this device.
    case notStored
}

/// Watches the location reminders of the open account on the iPhone (WP-46, issue #93):
/// picks the places, keeps the region monitor in step, turns crossings into
/// notifications and performs their actions.
///
/// **Picking.** The armed reminders (``LocationReminderSelection/armed(_:)``), the 19
/// nearest to the last known position. Again after a relevant local commit, when the app becomes
/// active, when the setting or a permission changes, after a notification action, and on
/// every significant change of position (``positionChanged(_:)``): "picks again when you
/// travel". Unchanged circles are left alone. Nothing is watched unless the setting is on
/// with "Always" and notifications allowed (``LocationReminderSettingsModel/status``).
///
/// **Crossings.** A report of the monitor (``regionEvent(_:)``) fires the reminder when the
/// device changed side in the reminder's direction and it did not fire within the hour
/// (``LocationCrossing``); the reminder is read again from the local copy at that moment,
/// so one completed, dismissed or deleted meanwhile never fires.
///
/// **Accounts.** ``follow(_:)`` with another account picks for it: the other account's
/// circles go, since each names its account (``WatchedRegion/identifier``), and so do its
/// delivered notifications. A crossing counts only for the account its circle names, also
/// when it is reported late or waited while no account was open (issue #60). With `nil`
/// (signed out, fixture data) every circle and every delivered location notification is
/// removed.
/// ``pause()`` keeps the circles while the account is stored but its data cannot be read
/// yet (a launch before the first unlock): reports wait until it opens.
///
/// **Follow-up (issue #239).** When Done wrote nothing because the occurrence needs a
/// connection or has moved on, a short notification says so (``ReminderFollowUpRequest``,
/// handed to `postFollowUp`); tapping it opens the task.
///
/// **Privacy.** The position is held in memory for picking only: never stored, sent or
/// logged.
///
/// Operations run one after another in the order asked; a pick asked for while another is
/// still waiting to start is the same one.
@MainActor
public final class LocationReminderCoordinator {
    public let settings: LocationReminderSettingsModel
    /// The open account; `nil` while signed out or paused.
    public private(set) var account: LocationReminderAccount?
    /// The latest pick.
    public private(set) var pick = LocationReminderPick()

    /// How many reports are kept while no account is open.
    public static let pendingEventLimit = 64

    private let monitor: any LocationRegionMonitor
    private let notifications: any LocationNotificationPoster
    private let position: any LocationPositionSource
    private let showsTitles: @MainActor () -> Bool
    private let postFollowUp: @MainActor (ReminderFollowUpRequest) async -> Void
    private let now: @Sendable () -> Date

    private var lastPosition: Coordinate?
    private var pendingEvents: [LocationRegionEvent] = []
    private var tail: Task<Void, Never>?
    private var waitingPick: Task<Void, Never>?
    private var reminderChanges: Task<Void, Never>?
    private var generation = 0
    /// Counts the changes of the open account. Following the same account again (a changed
    /// privacy policy) is not one.
    private var opening = 0
    private var lastArmed: [WatchedRegion]?
    private var forcePick = false
    /// The last account followed, also while paused: another one removes its notifications.
    private var lastAccountID: AccountID?
    /// Whether a circle of an earlier build, which names no account, can still be reported:
    /// until the first pick of this launch replaced them.
    private var acceptsUnownedEvents = true

    public init(
        settings: LocationReminderSettingsModel, monitor: any LocationRegionMonitor,
        notifications: any LocationNotificationPoster, position: any LocationPositionSource,
        showsTitles: @escaping @MainActor () -> Bool = { false },
        postFollowUp: @escaping @MainActor (ReminderFollowUpRequest) async -> Void = { _ in },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.settings = settings
        self.monitor = monitor
        self.notifications = notifications
        self.position = position
        self.showsTitles = showsTitles
        self.postFollowUp = postFollowUp
        self.now = now
        settings.onChange = { [weak self] in self?.repick() }
    }

    deinit { reminderChanges?.cancel() }

    /// Follows the open account (`nil`: signed out). Reports that arrived while no account
    /// was open are handled first for the new one, then the places are picked.
    public func follow(_ account: LocationReminderAccount?) {
        generation += 1
        if account == nil || self.account == nil || account?.id != self.account?.id { opening += 1 }
        self.account = account
        reminderChanges?.cancel()
        reminderChanges = nil
        waitingPick = nil
        lastArmed = nil
        guard let account else {
            lastAccountID = nil
            pendingEvents = []
            lastPosition = nil
            pick = LocationReminderPick()
            settings.setArmedCount(0)
            enqueue { coordinator in await coordinator.stopWatching(removingNotifications: true) }
            return
        }
        if let lastAccountID, lastAccountID != account.id {
            enqueue { coordinator in await coordinator.notifications.removeAll() }
        }
        lastAccountID = account.id
        let waiting = pendingEvents
        pendingEvents = []
        for event in waiting {
            enqueue { coordinator in await coordinator.handle(event) }
        }
        let updates = account.source.reminderChanges()
        reminderChanges = Task { [weak self] in
            for await _ in updates {
                guard let self, !Task.isCancelled else { return }
                if self.settings.preferences.isEnabled { self.requestPick(force: false) }
            }
        }
        repick()
    }

    /// The account is stored but its data cannot be read now: the circles stay watched and
    /// reports wait for ``follow(_:)``.
    public func pause() {
        generation += 1
        opening += 1
        account = nil
        reminderChanges?.cancel()
        reminderChanges = nil
        waitingPick = nil
        lastArmed = nil
    }

    /// The app became active: reads the permissions again and picks.
    public func appBecameActive() {
        repick()
    }

    /// A significant change of position: picks the nearest places again. The position is
    /// kept in memory only.
    public func positionChanged(_ position: Coordinate) {
        guard position.isValid else { return }
        lastPosition = position
        repick()
    }

    /// Asks for a pick; returns at once.
    @discardableResult
    public func repick() -> Task<Void, Never> {
        requestPick(force: true)
    }

    @discardableResult
    private func requestPick(force: Bool) -> Task<Void, Never> {
        forcePick = forcePick || force
        if let waitingPick { return waitingPick }
        let current = generation
        let task = enqueue { coordinator in
            guard current == coordinator.generation else { return }
            coordinator.waitingPick = nil
            let force = coordinator.forcePick
            coordinator.forcePick = false
            await coordinator.performPick(generation: current, force: force)
        }
        waitingPick = task
        return task
    }

    /// A report of the region monitor. Kept until an account is open.
    public func regionEvent(_ event: LocationRegionEvent) {
        guard account != nil else {
            pendingEvents.append(event)
            if pendingEvents.count > Self.pendingEventLimit { pendingEvents.removeFirst() }
            return
        }
        enqueue { coordinator in await coordinator.handle(event) }
    }

    /// A notification action: Done completes the task, Dismiss turns the reminder off on
    /// all devices. Both are written locally first and synced later, so they work
    /// offline. The places are picked again afterwards.
    ///
    /// Done on a repeating task completes its current occurrence exactly as a list's
    /// checkmark does (the `complete` command, which the repository sends as an
    /// occurrence action, issue #221), and only while the series still stands on
    /// `occurrence`, the date the notification fired for
    /// (``LocationNotificationRequest/occurrence``). That needs a connection: offline
    /// nothing is written (``LocationReminderActionOutcome/needsConnection``). The
    /// reminder stays on the series and fires again for the next occurrence (upstream
    /// docs/recurrence.md v1.15.0: a record gets copies of relative reminders only).
    ///
    /// When Done wrote nothing for one of those two reasons, a follow-up says so
    /// (``ReminderFollowUpRequest/init(after:task:showsTitles:)``).
    ///
    /// Both buttons change only the task the notification was about. When a server restore gave
    /// its ID to another one, which `namesake` (``LocationNotificationRequest/namesake``) tells,
    /// nothing is written (``LocationReminderActionOutcome/notFound``, issue #81).
    public func perform(
        _ action: LocationNotificationRequest.Action, reminderID: ReminderID, taskID: TaskID,
        occurrence: CalendarDay? = nil, accountID: AccountID? = nil, namesake: String? = nil
    ) async -> LocationReminderActionOutcome {
        let outcome = await withCheckedContinuation { continuation in
            enqueue { coordinator in
                guard coordinator.account?.id == accountID else {
                    continuation.resume(returning: LocationReminderActionOutcome.notFound)
                    return
                }
                let outcome = await coordinator.performAction(
                    action, reminderID: reminderID, on: ShownTask(taskID, namesake: namesake),
                    occurrence: occurrence)
                continuation.resume(returning: outcome)
            }
        }
        repick()
        return outcome
    }

    /// Waits until every operation asked for so far is done.
    public func waitUntilIdle() async {
        while let current = tail {
            await current.value
            if tail == current { return }
        }
    }

    // MARK: - Private

    private func performPick(generation current: Int, force: Bool) async {
        guard let account else { return }
        await settings.refresh()
        guard current == generation else { return }
        guard settings.status.isWatching else {
            lastArmed = nil
            settings.setArmedCount(0)
            await stopWatching(removingNotifications: false)
            return
        }
        guard let snapshot = try? await account.source.reminderSnapshot(), current == generation,
            settings.status.isWatching
        else { return }
        let armed = LocationReminderSelection.armed(snapshot, account: account.id)
        guard force || armed != lastArmed else { return }
        lastArmed = armed
        settings.setArmedCount(armed.count)
        if lastPosition == nil {
            let saved = await position.lastKnownPosition()
            guard current == generation else { return }
            if lastPosition == nil { lastPosition = saved }
        }
        let position = lastPosition
        let pick = LocationReminderSelection.nearest(armed, to: position)
        self.pick = pick
        let monitored = await monitor.monitoredRegions()
        let plan = LocationRegionPlan.diff(monitored: monitored, wanted: pick.watched, position: position)
        guard current == generation else { return }
        if !plan.remove.isEmpty { await monitor.remove(plan.remove) }
        if !plan.add.isEmpty { await monitor.add(plan.add) }
        // An earlier build's circles are gone from here on.
        let replacesUnowned = acceptsUnownedEvents
        acceptsUnownedEvents = false
        var log = account.firings.load()
        for addition in plan.add {
            guard let id = WatchedRegion.reminderID(fromIdentifier: addition.region.identifier) else { continue }
            // The same circle under an earlier build's identifier: the side last seen still
            // counts when the position does not tell.
            if replacesUnowned, addition.assumed == nil {
                var unowned = addition.region
                unowned.identifier = WatchedRegion.identifier(for: id)
                if monitored.contains(where: { $0.isSameCircle(as: unowned) }) { continue }
            }
            log.setState(addition.assumed, for: id)
        }
        log.prune(watched: Set(pick.watched.map(\.reminderID)), now: now())
        account.firings.save(log)
        await self.position.setFollowsSignificantChanges(true)
    }

    /// Stops watching: every circle goes; with `removingNotifications` (another account or
    /// sign-out) the delivered location notifications too.
    private func stopWatching(removingNotifications: Bool) async {
        pick = LocationReminderPick()
        await position.setFollowsSignificantChanges(false)
        let identifiers = await monitor.monitoredRegions().map(\.identifier)
        if !identifiers.isEmpty { await monitor.remove(identifiers) }
        if removingNotifications { await notifications.removeAll() }
    }

    private func handle(_ event: LocationRegionEvent) async {
        guard let account else {
            pendingEvents.append(event)
            return
        }
        guard let (owner, reminderID) = WatchedRegion.target(fromIdentifier: event.identifier) else { return }
        // Another account's circle: reported late, or kept while no account was open.
        if owner != account.id {
            // An earlier build named no account. Its circle can only be the open account's
            // when that account watched this reminder before.
            guard owner == nil, acceptsUnownedEvents, account.firings.load().state(reminderID) != nil else { return }
        }
        let current = generation
        await settings.refresh()
        guard current == generation else { return }
        var log = account.firings.load()
        let previous = log.state(reminderID)
        log.setState(event.state, for: reminderID)
        let snapshot = settings.status.isWatching ? try? await account.source.reminderSnapshot() : nil
        guard current == generation else { return }
        let region = snapshot.flatMap { snapshot in
            LocationReminderSelection.armed(snapshot, account: account.id).first { $0.reminderID == reminderID }
        }
        var outcome = LocationCrossing.Outcome.ignored
        if let region, settings.status.isWatching {
            outcome = LocationCrossing.evaluate(
                new: event.state, previous: previous, direction: region.direction,
                lastFired: log.lastFired(reminderID), now: event.date)
        }
        if outcome == .fire { log.lastFired[reminderID.rawValue] = event.date }
        account.firings.save(log)
        if outcome == .fire, let region, let snapshot {
            let task = snapshot.tasks.first { $0.id == region.taskID }
            var request = LocationNotificationRequest(region, firedAt: event.date, showsTitles: showsTitles(), task: task)
            request.accountID = account.id
            request.namesake = snapshot.namesakes[region.taskID]
            await notifications.post(request)
        }
    }

    private func performAction(
        _ action: LocationNotificationRequest.Action, reminderID: ReminderID, on shown: ShownTask,
        occurrence: CalendarDay?
    ) async -> LocationReminderActionOutcome {
        guard let repository = account?.repository else { return .notFound }
        // Another account (or none) opened while the button's work waited: nothing is written.
        let current = opening
        switch action {
        case .done:
            let (outcome, task) = await complete(shown, occurrence: occurrence, in: repository, opening: current)
            if current == opening,
                var followUp = ReminderFollowUpRequest(after: outcome, task: task, showsTitles: showsTitles())
            {
                followUp.accountID = account?.id
                await postFollowUp(followUp)
            }
            return outcome
        case .dismiss:
            let reminders = await Self.first(repository.reminders(of: shown.id)) ?? []
            guard let reminder = reminders.first(where: { $0.id == reminderID }), !reminder.isDeleted else {
                return .notFound
            }
            guard let command = Command.dismissReminder(reminder, at: now()) else { return .unchanged }
            guard current == opening else { return .notFound }
            do {
                _ = try await repository.perform(command, for: shown, ifUnchangedSince: nil)
                return .dismissed
            } catch CommandError.taskNotFound(_) {
                return .notFound
            } catch {
                return .notStored
            }
        }
    }

    /// The outcome, and the task as stored when Done was used (for the follow-up).
    private func complete(
        _ shown: ShownTask, occurrence: CalendarDay?, in repository: any Repository, opening: Int
    ) async -> (LocationReminderActionOutcome, TaskItem?) {
        let stored: TaskItem?
        let isAnother: Bool
        do {
            stored = try await repository.currentTask(shown.id)
            isAnother = try await repository.isAnother(shown)
        } catch { return (.notStored, nil) }
        guard let task = stored, !task.isDeleted, !isAnother else {
            return (.notFound, nil)
        }
        let outcome = await complete(
            task, shown: shown, occurrence: occurrence, in: repository, opening: opening)
        return (outcome, outcome == .notFound ? nil : task)
    }

    /// The same commands as completing in a list (``SubtreeCompletion``); a repeating
    /// task's `complete` goes to the server as an occurrence action (issue #221).
    private func complete(
        _ task: TaskItem, shown: ShownTask, occurrence: CalendarDay?, in repository: any Repository,
        opening current: Int
    ) async -> LocationReminderActionOutcome {
        if task.isCompleted { return .unchanged }
        if task.isRecurring {
            guard task.canActOnOccurrence else { return .repeats }
            guard let occurrence, occurrence == task.currentOccurrence else { return .occurrenceMoved }
        }
        let date = now()
        guard let commands = try? await SubtreeCompletion.commands(completing: task, at: date, repository: repository)
        else { return .notStored }
        guard current == opening else { return .notFound }
        var stored = 0
        for command in commands {
            do {
                _ = try await repository.perform(command, for: shown, ifUnchangedSince: nil)
                stored += 1
            } catch {
                // The task itself was not stored: nothing happened. A subtask that could
                // not be stored stays open, as in the lists.
                guard stored == 0 else { continue }
                if case CommandError.taskNotFound = error { return .notFound }
                // The occurrence was completed or moved on while Done ran (C-3).
                if case CommandError.occurrenceMoved = error { return .occurrenceMoved }
                if task.isRecurring {
                    if case CommandError.unsupported = error { return .repeats }
                    if let error = error as? AppError, error.isTransient { return .needsConnection }
                    // The server's series stood on a later date already (another device).
                    if let refusal = error as? OpenTodoRefusal, refusal.code == .notAnOccurrence {
                        return .occurrenceMoved
                    }
                }
                return .notStored
            }
        }
        return .completed
    }

    @discardableResult
    private func enqueue(
        _ operation: @escaping @Sendable @MainActor (LocationReminderCoordinator) async -> Void
    ) -> Task<Void, Never> {
        let previous = tail
        let task = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            await operation(self)
        }
        tail = task
        return task
    }

    /// The first element of a query: its current snapshot.
    private static func first<Element: Sendable>(_ stream: AsyncStream<Element>) async -> Element? {
        for await element in stream { return element }
        return nil
    }
}
