import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync
import Synchronization

/// Wall-clock time and sleeping, injected so that tests control both.
public struct LiveRepositoryClock: Sendable {
    public var now: @Sendable () -> Date
    public var sleep: @Sendable (TimeInterval) async throws -> Void

    public init(
        now: @escaping @Sendable () -> Date,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void
    ) {
        self.now = now
        self.sleep = sleep
    }

    /// The device clock and `Task.sleep`.
    public static let system = LiveRepositoryClock(
        now: { Date() },
        sleep: { seconds in try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000)) }
    )
}

/// Something worth recording that is not an error the user must see.
public enum LiveRepositoryDiagnostic: Hashable, Sendable {
    /// Reported by the sync engine (WP-30): a pulled value that did not decode, a local
    /// op that cannot be sent, a refused request.
    case sync(SyncDiagnostic)
}

/// A local change the server refused for good (``SyncState/rejected(reason:)``).
///
/// The rows show the server's value of the refused fields (the server sends its winning
/// op of each refused field in the same answer); the user's input is kept in the outbox
/// until a new edit of the same task or reminder, or
/// ``LiveRepository/discardRejectedChanges(of:)``, replaces it, so nothing typed is lost.
/// A refused change of one of the task's reminders is listed under the task, whose row
/// says "Change refused" (issue #22).
public struct RejectedChange: Hashable, Sendable {
    public var taskID: TaskID
    /// The server's reason code of the latest refusal (`forbidden`, `invalid`, …).
    public var reason: String
    /// The refused fields, by their wire name (`title`, `due`, …), in outbox order.
    public var fields: [String]
    /// The task as stored, with the server's value of the refused fields once known.
    public var current: TaskItem
    /// ``current`` with the refused input applied: what the user wanted.
    public var attempted: TaskItem
    /// The refused fields of the task's reminders, by their wire name (`kind`,
    /// `radius_m`, `fire_at`, …), in outbox order (issue #22). The reminders show the
    /// server's values; ``attempted`` leaves them out.
    public var reminderFields: [String] = []
    /// The reminders with refused input, each with that input applied, in the order of
    /// their first refused op (issue #299): what the user wanted of them.
    public var attemptedReminders: [Reminder] = []
    /// The refused fields of each reminder in ``attemptedReminders``, by wire name, in
    /// outbox order (issue #299).
    public var refusedReminderFields: [ReminderID: [String]] = [:]

    public init(
        taskID: TaskID, reason: String, fields: [String], current: TaskItem, attempted: TaskItem,
        reminderFields: [String] = [], attemptedReminders: [Reminder] = [],
        refusedReminderFields: [ReminderID: [String]] = [:]
    ) {
        self.taskID = taskID
        self.reason = reason
        self.fields = fields
        self.current = current
        self.attempted = attempted
        self.reminderFields = reminderFields
        self.attemptedReminders = attemptedReminders
        self.refusedReminderFields = refusedReminderFields
    }
}

/// The ``Repository`` backed by the local store and the OpenTodo server (WP-23).
///
/// - **Reads** come only from the ``LocalStore``'s observable queries and never wait on
///   the network.
/// - **Writes** (``perform(_:)``) apply the command to the stored row and enqueue its
///   field ops in one ``LocalStoreTransaction/applyLocalChange(_:)`` transaction. Op IDs
///   are generated there once and persisted; they are not command IDs. The UI sees the
///   change at once; sending happens afterwards, through the ``syncEngine``
///   (debounced after each change unless ``Options/autoSync`` is off). A call with the ID
///   of a command still being performed waits for its result (``performOnce(_:start:)``).
/// - **Sync** is the official protocol (``SyncEngine``, WP-30): every exchange of
///   `POST /api/v1/sync` pushes outbox ops and pulls other devices' ops from the stored
///   cursor, and the answer is applied field by field with the winner rule. A resend
///   after a lost response is deduplicated by the server by op ID. Offline, tunnel and
///   timeout failures leave the ops pending. A blocked request keeps its ops failed
///   until a successful exchange and the retry delay allow automatic recovery, or the
///   user chooses Retry (``retryFailed()``). Refused ops are kept
///   as rejected and the row gets the server's value (``rejectedChanges()``).
/// - **Undo** cancels the command's ops if none of them can have been sent and no later
///   op of the task depends on them; otherwise it enqueues the inverse command with a
///   fresh ID.
/// - **Data safety** (issue #77): a write the server treats differently from a plain
///   field write (completing a repeating series, editing a note document or an encrypted
///   value, …) is refused with ``CommandError/unsupported(_:_:)`` before any op exists,
///   and a due change carries the `fire_at` of the task's relative reminders in the same
///   batch, a deadline change that of its deadline reminders (see ``WriteSafety``).
///
/// Sync runs never overlap; the engine queues them in the order requested. The app
/// reports launch, foreground, network and wake-up events to ``syncEngine`` (see
/// ``SyncEngine``, "What the app must call").
public actor LiveRepository: Repository {
    /// Behaviour switches.
    public struct Options: Sendable {
        /// Sync after every local change (debounced), and retry transient failures in the
        /// background with ``flushRetry``. Off: only ``flush()``, ``refresh()``,
        /// ``retryFailed()`` and the engine's triggers sync (tests, previews).
        public var autoSync: Bool
        /// Backoff for background re-runs after a transient failure (``RetryPolicy``
        /// rules: offline waits for ``SyncTrigger/networkAvailable``; rate limits honour
        /// Retry-After). Only sync requests without changes can retry inside the client.
        public var flushRetry: RetryPolicy
        /// Ops per sync request (whole entities; the server's maximum is 1,000).
        public var batchSize: Int
        /// A random value in `0...1` for backoff jitter.
        public var jitter: @Sendable () -> Double

        public init(
            autoSync: Bool = true,
            flushRetry: RetryPolicy = RetryPolicy(maximumAttempts: 6),
            batchSize: Int = 500,
            jitter: @escaping @Sendable () -> Double = { Double.random(in: 0...1) }
        ) {
            self.autoSync = autoSync
            self.flushRetry = flushRetry
            self.batchSize = batchSize
            self.jitter = jitter
        }
    }

    struct LogEntry {
        var command: Command
        var isUndone = false
        /// The updates of a series' open occurrence records that went with `command` in
        /// its batch (a new time or zone carried to them, issue #223). Undo takes back
        /// those still as they were written (``CarryPlan/restore(_:)``).
        var carried: [Command] = []
        var reminderUndo: DefaultReminder.Undo?
        /// Only a default created with the task, unchanged since that write, may accompany a shared redo.
        var createdReminder: Reminder?
        /// Binds undo to the destination of a confirmed shared change.
        var textDestination: (project: ProjectID, owner: String)?
        /// `command` is a confirmed deletion of a shared task, the undo of one or its redo
        /// (issue #81). Bringing the task back and deleting it again each ask the user, unless
        /// the command before is still unsent and can be dropped here. The redo is never taken
        /// for ``SharedCreationUndo``, which deletes only the user's own new task unasked.
        var isSharedDeletion = false
        /// A command that is never undone without a confirmation: the deletion that took
        /// back an attempted confirmed shared creation or one of its restores
        /// (``SharedCreationUndo``). Its undo goes through ``confirmsRedoOf``.
        var refusesUndo = false
        /// For the deletion that took back an attempted confirmed shared creation or one of
        /// its restores: the command it took back. Its undo (a restore of the creation) is
        /// performed only after a fresh confirmation (``redoSharedCreation(_:entry:original:)``),
        /// never silently.
        var confirmsRedoOf: (creation: CommandID, deletedAt: Data)?
        /// For the deletions and restores that followed an attempted confirmed shared
        /// creation: the creation's command and every deletion and restore of it since, this
        /// one included, in order. Only their ops may wait in the outbox for the task when
        /// the next deletion or restore is planned. Empty for every other command.
        var creationChain: [CommandID] = []
        /// What was in reach when `command` was written. Its undo and redo keep it: they are
        /// about the same items (``UndoProtection``).
        var scope = UndoScope()
    }

    /// How ``plan(_:now:calendar:carry:in:)`` writes a series' open occurrence records.
    enum CarryPlan {
        /// A performed command: a new time or zone of a series' due goes to its open
        /// records (``WriteSafety/carriedDues(for:current:in:)``).
        case derive
        /// An undo or redo: the inverses of the record updates the command being undone
        /// carried (`updates` are those updates), only for records that are not deleted,
        /// done or skipped and still hold the due that update wrote. Upstream
        /// web/src/lib/undo.ts v1.15.0 leaves "an open occurrence record the batch edits
        /// without finishing it … once it is done or skipped" (`#L63-L64`, `#L277`) and a
        /// field changed again since the batch (its clock, `#L283-L290`); here a due that
        /// no longer matches counts as changed again.
        case restore(_ updates: [Command])
    }

    let store: any LocalStore
    let clock: LiveRepositoryClock
    /// The user's calendar and time zone, read again for every calculation and stream.
    let calendars: CalendarProvider
    /// The calendar now. A write takes one copy, so its ops never mix two time zones.
    nonisolated var calendar: Calendar { calendars.current }
    private let options: Options
    /// When "today" may have moved: the given or default timer, time-zone changes and sync
    /// runs that found a new day or day start (``dayChanges()``).
    private let dayChangeSignal: DayChangeSignal

    private enum AccountList { case current }
    private nonisolated let todayRowsFeed = SharedObservation<AccountList, TodayBuckets>()
    private nonisolated let upcomingRowsFeed = SharedObservation<AccountList, [UpcomingDay]>()
    private nonisolated let countsFeed = SharedObservation<AccountList, OpenTaskCounts>()
    private nonisolated let completedCountsFeed = SharedObservation<AccountList, [ProjectID: Int]>()
    private nonisolated let inboxRowsFeed = SharedObservation<AccountList, [TaskItem]>()
    private nonisolated let plannedRowsFeed = SharedObservation<AccountList, [TaskItem]>()
    private nonisolated let assignedRowsFeed = SharedObservation<UserID, [TaskItem]>()
    private nonisolated let labelRowsFeed = SharedObservation<LabelID, [TaskItem]>()
    private nonisolated let labelCountsFeed = SharedObservation<AccountList, [LabelID: Int]>()
    /// Every window's outline reads all subtask rows (``TaskLists``): one observation for all
    /// of them, not one per window (audit A-4). After a commit it reads only the children of
    /// the parents the commit touched, and nothing for a commit that touched none (audit R6).
    private nonisolated let subtaskRowsFeed = SharedObservation<AccountList, [TaskItem]>()
    private nonisolated let projectRowsFeed = SharedObservation<ProjectID, [TaskItem]>()
    private nonisolated let groupedRowsFeed = SharedObservation<ProjectID, [SectionGroup]>()
    private nonisolated let searchRowsFeed = SharedObservation<String, [TaskItem]>()
    /// The outbox counts of every ``status()`` observer: one query per change, not one each
    /// (issue #61). Only for readers of the counts. Equal counts are not sent again here, so
    /// what takes the outbox as a signal to read something else
    /// (``observeSyncedValue(default:also:_:)``) follows its commits instead.
    private nonisolated let outboxFeed = SharedObservation<AccountList, OutboxSummary>()
    /// The account's `user_prefs.day_start`, applied to Today, Upcoming and the counts.
    private let dayStart: AccountDayStart

    /// Sends and pulls (WP-30). The app reports its sync triggers here
    /// (``SyncEngine/trigger(_:)``); local changes are reported by the repository.
    public nonisolated let syncEngine: SyncEngine

    /// Commands performed in this session, for undo and duplicate detection: only those
    /// whose change was written (a command still being performed is in
    /// ``runningCommands``). Commands still in the outbox are also recognised after a
    /// restart.
    var log: [CommandID: LogEntry] = [:]
    /// The notes the newest command in ``log`` wrote to each task, as that entry holds them
    /// (``keepingLoggedNotes(_:)``). They are the log's own strings, so this keeps nothing
    /// alive that the log does not.
    var loggedNotes: [TaskID: String] = [:]
    /// Commands being performed, by ID (``performOnce(_:start:)``): reserved before the
    /// first suspension, so that a second call with the same ID waits for the same result
    /// instead of returning before the change was written or performing it again.
    var runningCommands: [CommandID: CommandRun] = [:]
    /// Occurrence actions of repeating series and their undos performed in this session
    /// (issue #221, LiveRepository+Occurrences.swift).
    var occurrenceSteps: [CommandID: OccurrenceStep] = [:]
    /// Structure changes (issue #320) and their undos performed in this session, with
    /// the field writes each made (LiveRepository+Structure.swift).
    var structureSteps: [CommandID: StructureStep] = [:]
    /// A move between two shared projects of an encrypted account, or its undo, is being
    /// performed (issue #81, LiveRepository+SharedProjectMove.swift).
    var isMovingBetweenSharedProjects = false
    /// Occurrence actions whose request failed without an answer, by the action's ID, for
    /// Retry (issue #223): the first attempt may have been applied.
    var occurrenceAttempts: [CommandID: OccurrenceAttempt] = [:]
    /// The occurrences that a completion naming them or a skip is being performed for, with
    /// that command's ID (C-3, ``takeOccurrence(of:)``).
    var completingOccurrences: [CompletingOccurrence: CommandID] = [:]
    /// Repairs of series that stood on a recorded date (issue #223,
    /// LiveRepository+SeriesRepair.swift).
    var seriesRepairs = SeriesRepairLog()
    /// The occurrence records that got their series' text in this session of an encrypted
    /// account (issue #81, LiveRepository+EncryptedOccurrences.swift).
    var filledOccurrences: Set<TaskID> = []
    /// The occurrence actions the user approved in this session for a series in a shared project
    /// of an encrypted account (issue #81, LiveRepository+SharedOccurrences.swift).
    var sharedOccurrences: [CommandID: SharedOccurrenceApproval] = [:]
    /// Sends occurrence actions; `nil` refuses them (tests of other parts).
    let occurrences: (any OccurrenceTransport)?
    /// Sends place searches (issue #93); `nil` answers ``PlaceSearchError/unavailable``.
    let placeSearch: (any PlaceSearchTransport)?
    /// The signed-in account's ID on the server (issue #159): ``Team/me`` and
    /// ``assignedToMe()``. `nil` while it is unknown: an account signed in before the app
    /// knew about teams learns it after its next sync run (``AccountIdentity``).
    public nonisolated var userID: UserID? { identity.current }
    /// The account's ID, as given or learned (``AccountIdentity``).
    nonisolated let identity: AccountIdentity
    /// Asks the server for the account's ID (`GET /api/v1/me`) when it is unknown; `nil`
    /// never asks (tests of other parts).
    let identityTransport: (any AccountIdentityTransport)?
    /// Asks the user before a move discloses a task to a shared project (issue #81). Set
    /// only for an encrypted session; `nil` keeps every move as it was.
    let disclosureGate: SharedDisclosureGate?
    /// Explicit discards remain final for the lifetime of this account’s undo history.
    private let wasDiscarded: (@Sendable (CommandID) -> Bool)?
    /// The account's profile pictures (issue #397, LiveRepository+Avatars.swift).
    nonisolated let avatars: AvatarStore
    /// Sends Quick Add's parse requests (issue #313); `nil` recognises nothing.
    nonisolated let quickAddParse: (any QuickAddParseTransport)?
    /// The account's budget of parse requests (60 a minute, and the pause after a `429`).
    let quickAddParseLimiter = QuickAddParseLimiter()
    /// Counts for Settings diagnostics over this account session. No request data is retained.
    public internal(set) var quickAddParseFailures: [QuickAddParseFailure: Int] = [:]
    /// The workspace directory and the memberships as last read (``workspaces()``, ``team()``).
    let workspaceDirectory = LastRead<[Workspace]>(empty: []) { try WorkspaceDirectory.read($0) }
    let teamDirectory = LastRead<[ProjectMembership]>(empty: []) { try TeamDirectory.read($0) }
    /// Signals a dismissed purge notice to ``purgedUnsentChanges()`` (issue #299), a
    /// dismissed warning to ``restoreAccessNotice()`` or ``stoppedMoveNotice()`` (issue #81) and
    /// a discarded refusal to ``refusedStructureChanges()`` (issue #26).
    private let noticeDismissals = ChangeSignal()
    /// Signals a choice about links to other apps to ``appLinks()`` (issue #120): kept in
    /// `sync_meta`, which no store observation reports.
    nonisolated let appLinkChoices = ChangeSignal()

    /// - Parameters:
    ///   - store: the local working copy and outbox (``SQLiteLocalStore`` in the app).
    ///   - client: the API client for the signed-in server.
    ///   - clock: time and sleeping.
    ///   - calendar: pins one calendar and time zone (tests); `nil` follows `calendars`.
    ///   - calendars: the user's calendar and time zone, for Today, Upcoming, the counts and
    ///     the reminder times a due change writes. "Today" starts at the account's synced day
    ///     start (``dayStartMinutes``). When it changes (travel), the lists and counts are
    ///     re-evaluated and the wait for the next day starts over.
    ///   - options: see ``Options``.
    ///   - dayChanges: when Today, Upcoming and the counts must be re-evaluated; by
    ///     default at every start of day of `calendar` (midnight plus the day start).
    ///     They are also re-evaluated after a sync run that changed the day start or found
    ///     that the day has changed.
    ///   - userID: the signed-in account's ID on the server (`user.id` of `GET /api/v1/me`),
    ///     for its assignments (issue #159); `nil` when unknown, and then the repository asks
    ///     `client` for it after the next sync run (``AccountIdentity``).
    ///   - avatarFolder: where the account's profile pictures are cached (issue #397), in
    ///     the account's data folder; `nil` keeps them in memory.
    public init(
        store: any LocalStore,
        client: OpenTodoClient,
        clock: LiveRepositoryClock = .system,
        calendar: Calendar? = nil,
        calendars: CalendarProvider = .system,
        options: Options = Options(),
        dayChanges: DayChangeSignal? = nil,
        userID: UserID? = nil,
        avatarFolder: URL? = nil
    ) {
        self.init(
            store: store, transport: client, versionCheck: client, ownership: client, clock: clock, calendar: calendar,
            calendars: calendars, options: options, dayChanges: dayChanges, occurrences: client, placeSearch: client,
            quickAddParse: client, identity: client, userID: userID, avatars: client, avatarFolder: avatarFolder)
    }

    /// The seam behind which sync runs: `transport` sends each exchange, `versionCheck`
    /// reads the server's version before the first exchange after a reconnect (issue #31;
    /// `nil` never reads it), `ownership` proves the account's own projects after a server
    /// restore (issue #81), `occurrences` the occurrence actions of repeating series.
    init(
        store: any LocalStore,
        transport: any SyncTransport,
        versionCheck: (any ServerVersionCheck)? = nil,
        ownership: (any ProjectOwnershipSource)? = nil,
        clock: LiveRepositoryClock,
        calendar: Calendar? = nil,
        calendars: CalendarProvider = .system,
        options: Options,
        dayChanges: DayChangeSignal?,
        occurrences: (any OccurrenceTransport)? = nil,
        placeSearch: (any PlaceSearchTransport)? = nil,
        quickAddParse: (any QuickAddParseTransport)? = nil,
        identity: (any AccountIdentityTransport)? = nil,
        userID: UserID? = nil,
        avatars: (any AvatarTransport)? = nil,
        avatarFolder: URL? = nil,
        disclosureGate: SharedDisclosureGate? = nil,
        wasDiscarded: (@Sendable (CommandID) -> Bool)? = nil
    ) {
        self.wasDiscarded = wasDiscarded
        self.disclosureGate = disclosureGate
        self.avatars = AvatarStore(transport: avatars, folder: avatarFolder, now: clock.now)
        self.occurrences = occurrences
        self.placeSearch = placeSearch
        self.quickAddParse = quickAddParse
        self.identityTransport = identity
        self.identity = AccountIdentity(userID)
        self.store = store
        self.clock = clock
        let calendars = calendar.map { .fixed($0) } ?? calendars
        self.calendars = calendars
        self.options = options
        let afterPull = AfterPullForwarder()
        let syncEngine = SyncEngine(
            store: store, transport: transport, versionCheck: versionCheck, ownership: ownership,
            clock: SyncEngineClock(now: clock.now, sleep: clock.sleep),
            configuration: SyncEngineConfiguration(
                opsPerRequest: options.batchSize, automaticSync: options.autoSync, retry: options.flushRetry,
                jitter: options.jitter, timeZone: { calendars.current.timeZone }),
            afterPull: { _ in await afterPull.run() })
        self.syncEngine = syncEngine
        let dayStart = AccountDayStart()
        self.dayStart = dayStart
        self.dayChangeSignal = (dayChanges ?? .dayStarts(calendars: calendars, clock: clock) { dayStart.current })
            .merging(DayChangeSignal(changes: calendars.changes))
            .merging(
                dayStart.changes(
                    store: store, calendars: calendars, now: clock.now, activity: { syncEngine.activity() }))
        // The synced day start is known without an open list too (``dayStartMinutes``: Siri,
        // Quick Entry and the intents read it): the stored value right away, and the one a
        // pull brought after every pull.
        Task { await dayStart.reload(from: store) }
        afterPull.forward { [weak self] in
            // Finish updating the local cache even when the background grant ended.
            // The repair below can use the network and must inherit cancellation.
            await Task { await dayStart.reload(from: store) }.value
            guard !Task.isCancelled else { return }
            // Issue #81: records the server wrote for an encrypted account have no text yet.
            await self?.fillOccurrencesAfterPull()
            #if canImport(CryptoKit)
            await self?.fillSharedOccurrencesAfterPull()
            #endif
            // Issue #223: after every pull, a series that stands on a recorded date moves on.
            await self?.repairSeriesAfterPull()
        }
    }

    /// The account's day start (`user_prefs.day_start`) in minutes after midnight, as
    /// last read from the synced registers; 0 (midnight) until one was synced. Today,
    /// Upcoming, the counts and completed today count a time before it as the previous
    /// day; the When picker and Quick Add plan Today and Tomorrow with it.
    public nonisolated var dayStartMinutes: Int { dayStart.currentMinutes }

    /// Every start of the account's day, every time-zone change and every sync run that
    /// found a new day or day start (audit C-1): the signal that restarts Today, Upcoming and
    /// the counts, for what names today without depending on their rows.
    public nonisolated func dayChanges() -> AsyncStream<Void> {
        dayChangeSignal.changes()
    }

    // MARK: - Reads

    /// Starts `query` with the calendar and the account's "now" of the moment, and again on
    /// every day or time zone change. Holds no reference to the repository.
    private nonisolated func observing<Element: Sendable>(
        _ query: @escaping @Sendable (any LocalStore, Calendar, @escaping @Sendable () -> Date) -> AsyncStream<Element>
    ) -> @Sendable () -> AsyncStream<Element> {
        let (store, calendars, now, dayStart, signal) = (store, calendars, clock.now, dayStart, dayChangeSignal)
        return {
            signal.restarting {
                let calendar = calendars.current
                return query(store, calendar, dayStart.logicalNow(now, calendar: calendar))
            }
        }
    }

    package nonisolated func spotlightTasks() -> AsyncStream<[TaskSummary]> {
        observing { $0.observeSpotlightTasks(calendar: $1, now: $2) }().mapDistinct { $0 }
    }

    /// Today, re-evaluated after every change and on every day change (the store's query
    /// does not tick at midnight on its own, so the stream re-subscribes). The day starts
    /// at the account's day start (``dayStartMinutes``).
    public nonisolated func today() -> AsyncStream<TodayBuckets> {
        observing { $0.observeToday(calendar: $1, now: $2) }()
    }

    /// ``today()`` as it will be `days` days from now, which holds every task that is in
    /// Today on a day up to then (``TodayAhead``): one query, so the days never disagree.
    /// Like ``today()``, each restart reads the calendar of the moment, so after a trip the
    /// days count in the new time zone (audit A-2).
    public nonisolated func todayAhead(days: Int) -> AsyncStream<TodayAhead> {
        observing { store, calendar, now in
            let later: @Sendable () -> Date = { calendar.date(byAdding: .day, value: days, to: now()) ?? now() }
            return store.observeToday(calendar: calendar, now: later)
                .mapDistinct { TodayAhead(tasks: $0.all, through: CalendarDay(later(), in: calendar)) }
        }().mapDistinct { $0 }
    }

    /// Upcoming, re-evaluated after every change and on every day change, like ``today()``.
    public nonisolated func upcoming() -> AsyncStream<[UpcomingDay]> {
        observing { $0.observeUpcoming(calendar: $1, now: $2) }()
    }

    /// The counts, re-evaluated after every change and on every day change (the Today
    /// count depends on the date), like ``today()``.
    public nonisolated func openTaskCounts() -> AsyncStream<OpenTaskCounts> {
        observing { $0.observeOpenTaskCounts(calendar: $1, now: $2) }()
    }

    public nonisolated func todayRows() -> AsyncStream<TodayBuckets> {
        todayRowsFeed.stream(.current, observe: observing { $0.observeTodayRows(calendar: $1, now: $2) })
    }

    public nonisolated func upcomingRows() -> AsyncStream<[UpcomingDay]> {
        upcomingRowsFeed.stream(.current, observe: observing { $0.observeUpcomingRows(calendar: $1, now: $2) })
    }

    public nonisolated func sidebarCounts() -> AsyncStream<OpenTaskCounts> {
        countsFeed.stream(.current, observe: observing { $0.observeOpenTaskCounts(calendar: $1, now: $2) })
    }

    public nonisolated func completedTaskCounts() -> AsyncStream<[ProjectID: Int]> {
        let store = store
        return completedCountsFeed.stream(.current) { store.observeCompletedTaskCounts() }
    }

    public nonisolated func inboxRows() -> AsyncStream<[TaskItem]> {
        let store = store
        return inboxRowsFeed.stream(.current) { store.observeInboxRows() }
    }

    public nonisolated func plannedRows() -> AsyncStream<[TaskItem]> {
        let store = store
        return plannedRowsFeed.stream(.current) { store.observePlannedRows() }
    }

    public nonisolated func labelRows(_ id: LabelID) -> AsyncStream<[TaskItem]> {
        let store = store
        return labelRowsFeed.stream(id) { store.observeLabelRows(id) }
    }

    /// One query for every label and every window that shows them (``LocalStore/observeLabelCounts()``).
    public nonisolated func labelCounts() -> AsyncStream<[LabelID: Int]> {
        let store = store
        return labelCountsFeed.stream(.current) { store.observeLabelCounts() }
    }

    public nonisolated func assignedRows() -> AsyncStream<[TaskItem]> {
        let (store, feed) = (store, assignedRowsFeed)
        return assigned { user in feed.stream(user) { store.observeAssignedRows(to: user) } }
    }

    public nonisolated func projectRows(_ id: ProjectID) -> AsyncStream<[TaskItem]> {
        let store = store
        return projectRowsFeed.stream(id) { store.observeProjectRows(id) }
    }

    public nonisolated func groupedProjectRows(_ id: ProjectID) -> AsyncStream<[SectionGroup]> {
        let store = store
        return groupedRowsFeed.stream(id) { store.observeGroupedProjectRows(id) }
    }

    public nonisolated func searchRows(_ text: String) -> AsyncStream<[TaskItem]> {
        let store = store
        return searchRowsFeed.stream(text) { store.observeSearchRows(text) }
    }

    public nonisolated func inbox() -> AsyncStream<[TaskItem]> {
        store.observeInbox()
    }

    /// The stored planned tasks after every change (``LocalStore/observePlanned()``). Not
    /// restarted at a day change: which group a task is in is worked out by the caller.
    public nonisolated func planned() -> AsyncStream<[TaskItem]> {
        store.observePlanned()
    }

    public nonisolated func projects() -> AsyncStream<[Project]> {
        store.observeProjects()
    }

    public nonisolated func project(_ id: ProjectID) -> AsyncStream<[TaskItem]> {
        store.observeProject(id)
    }

    public nonisolated func sections(_ projectID: ProjectID) -> AsyncStream<[ProjectSection]> {
        store.observeSections(projectID)
    }

    public nonisolated func groupedProject(_ id: ProjectID) -> AsyncStream<[SectionGroup]> {
        store.observeGroupedProject(id)
    }

    public nonisolated func labels() -> AsyncStream<[TaskLabel]> {
        store.observeLabels()
    }

    public nonisolated func labelTasks(_ id: LabelID) -> AsyncStream<[TaskItem]> {
        store.observeLabelTasks(id)
    }

    public nonisolated func places() -> AsyncStream<[Place]> {
        store.observePlaces()
    }

    public nonisolated var reminderRevision: UInt64 { store.reminderRevision }

    public nonisolated func reminderChanges() -> AsyncStream<Void> { store.reminderChanges() }

    public nonisolated func sectionChanges() -> AsyncStream<Void> { store.sectionChanges() }

    public nonisolated func reminderSnapshot() async throws -> ReminderSnapshot {
        // Read before the tasks: after a restore in between, a button is refused at worst. The same
        // when they can't be read; the reminders themselves are shown all the same.
        let namesakes = (try? await store.read { try WithheldTasks.marks(in: $0) }) ?? [:]
        var snapshot = try await store.reminderSnapshot()
        if !namesakes.isEmpty {
            let listed = Set(snapshot.tasks.map(\.id))
            snapshot.namesakes = namesakes.filter { listed.contains($0.key) }
        }
        return snapshot
    }

    public nonisolated func reminders(of taskID: TaskID) -> AsyncStream<[Reminder]> {
        store.observeReminders(of: taskID)
    }

    public nonisolated func subtaskRows() -> AsyncStream<[TaskItem]> {
        let store = store
        return subtaskRowsFeed.stream(.current) { store.observeSubtaskRows() }
    }

    public nonisolated func subtasks(of taskID: TaskID) -> AsyncStream<[TaskItem]> {
        store.observeSubtasks(of: taskID)
    }

    public nonisolated func subtaskChecklist(of taskID: TaskID) -> AsyncStream<[SubtaskChecklist.Row]> {
        store.observeSubtaskChecklist(of: taskID)
    }

    public nonisolated func comments(of taskID: TaskID) -> AsyncStream<[TaskComment]> {
        store.observeComments(of: taskID)
    }

    public nonisolated func task(_ id: TaskID) -> AsyncStream<TaskItem?> {
        store.observeVisibleTask(id)
    }

    /// Read directly from the existing registers so previously synced tasks need no
    /// migration. A pending copy across sharing scopes can already have an origin.
    public nonisolated func taskOrigin(_ id: TaskID) -> AsyncStream<TaskOrigin> {
        observeSyncedValue(default: TaskOrigin.absent) { store in
            try await store.read { tx in
                let entity = EntityRef.task(id)
                let register = try tx.fieldRegister(entity, field: "origin")
                let winners = RowMaterializer.winners(
                    registers: register.map { [$0] } ?? [],
                    pending: try tx.pendingOps(.entity(entity), limit: nil).filter { $0.field == "origin" })
                guard let value = winners["origin"]?.value else { return .absent }
                return TaskOrigin(register: value)
            }
        }
    }

    public nonisolated func currentTask(_ id: TaskID) async throws -> TaskItem? {
        try await store.visibleTaskSnapshot(id)
    }

    public nonisolated func currentSubtasks(of taskID: TaskID) async throws -> [TaskItem] {
        try await store.subtasksSnapshot(of: taskID)
    }

    public nonisolated func currentProjects() async throws -> [Project] {
        try await store.projectsSnapshot()
    }

    public nonisolated func currentSections(_ projectID: ProjectID) async throws -> [ProjectSection] {
        try await store.sectionsSnapshot(projectID)
    }

    public nonisolated func localDataHealth() -> AsyncStream<LocalDataHealth> { store.observeDataHealth() }

    public nonisolated func retryLocalReads() { store.retryFailedReads() }

    /// Read (``CompleteSubtasksPreference``) now, after every change of the outbox and
    /// after every change of the sync engine's activity (``writablePreferenceSwitch(_:)``).
    /// Without any readable value `false` (the default: complete the subtasks).
    public nonisolated func keepsOpenSubtasks() -> AsyncStream<Bool> {
        writablePreferenceSwitch { store in try await CompleteSubtasksPreference.keepsOpenSubtasks(in: store) }
    }

    /// Read (``TodayAssigneesPreference``) now, after every change of the outbox and after
    /// every change of the sync engine's activity (``writablePreferenceSwitch(_:)``).
    /// Without any readable value `false` (the default: others' tasks hidden).
    public nonisolated func showsOthersTasks() -> AsyncStream<Bool> {
        writablePreferenceSwitch { store in try await TodayAssigneesPreference.showsOthersTasks(in: store) }
    }

    /// A `user_prefs` switch this device also writes, read with `read` now, after every
    /// change of the outbox and after every change of the sync engine's activity, without
    /// repeats. A change made on this device enters the outbox and counts at once; one made
    /// on another device arrives when a sync run pulls it, and every run that reaches the
    /// server ends with an activity change, so it shows up once the run that pulled it has
    /// stored it. A failed read keeps the last value; `false` when there is none.
    nonisolated func writablePreferenceSwitch(
        _ read: @escaping @Sendable (any LocalStore) async throws -> Bool
    ) -> AsyncStream<Bool> {
        observeSyncedValue(default: false, read)
    }

    /// What `read` returns now, after every change of the outbox, after every change of the
    /// sync engine's activity and after every element of `signals`, without repeats.
    ///
    /// SQLite signals the commits that change an op or store an exchange, without counting the
    /// outbox for it (``SQLiteLocalStore/outboxChanges()``, issue #61). Any other store sends
    /// its counts, the one in memory after every commit; `read` must not write, or it would
    /// follow itself there.
    ///
    /// The stream stays open through failed reads (audit A-5): it keeps the last value, or
    /// sends `unreadable` when there is none, and reads again after a growing delay
    /// (``readRetryDelay(afterFailures:)``) or at the next change.
    nonisolated func observeSyncedValue<Value: Equatable & Sendable>(
        default unreadable: Value? = nil, also signals: AsyncStream<Void>? = nil,
        _ read: @escaping @Sendable (any LocalStore) async throws -> Value
    ) -> AsyncStream<Value> {
        let store = store
        // Both are followed before the first read, which the current activity starts.
        let activity = syncEngine.activity()
        let commits = (store as? SQLiteLocalStore)?.outboxChanges()
        let (stream, continuation) = AsyncStream.makeStream(of: Value.self, bufferingPolicy: .bufferingNewest(1))
        let task = Task {
            // One reader for both sources, so an older read never follows a newer one.
            let (changes, change) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
            let feeders = Task {
                await withDiscardingTaskGroup { group in
                    group.addTask { for await _ in activity { change.yield() } }
                    if let signals {
                        group.addTask { for await _ in signals { change.yield() } }
                    }
                    group.addTask {
                        if let commits {
                            for await _ in commits { change.yield() }
                        } else {
                            for await _ in store.observeOutbox() { change.yield() }
                        }
                    }
                }
                change.finish()
            }
            let retry = TaskSlot()
            var last: Value?
            var failures = 0
            for await _ in changes {
                retry.cancel()
                let value: Value
                do {
                    value = try await read(store)
                    failures = 0
                } catch {
                    guard !Task.isCancelled else { break }
                    failures += 1
                    let delay = Self.readRetryDelay(afterFailures: failures)
                    retry.replace(
                        with: Task {
                            guard (try? await Task.sleep(for: delay)) != nil else { return }
                            change.yield()
                        })
                    guard last == nil, let unreadable else { continue }
                    value = unreadable
                }
                guard value != last else { continue }
                last = value
                continuation.yield(value)
            }
            retry.cancel()
            feeders.cancel()
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// The wait before ``observeSyncedValue(default:also:_:)`` reads again after its `failures`-th
    /// failed read in a row: half a second, doubled each time, at most 30 seconds, as the
    /// store's observed lists wait (`SQLiteLocalStore.retryDelay(afterFailures:)`).
    static func readRetryDelay(afterFailures failures: Int) -> Duration {
        .milliseconds(min(500 << min(max(failures, 1) - 1, 6), 30_000))
    }

    /// The account's day order (``UserPreferences/dayOrder(in:)-(LocalStore)``, issue #390),
    /// read now, after every change of the outbox (a move made here) and after every
    /// change of the sync engine's activity (one made elsewhere), without repeats. A
    /// failed read keeps the last order; ``DayOrderSettings/none`` only before the first.
    public nonisolated func dayOrder() -> AsyncStream<DayOrderSettings> {
        observeSyncedValue(default: DayOrderSettings.none) { store in
            try await UserPreferences.dayOrder(in: store)
        }
    }

    /// The synced `user_prefs.day_parts` (``DayPartsPreference``), re-read after every sync
    /// activity, without repeats.
    public nonisolated func groupsTodayByDayPart() -> AsyncStream<Bool> {
        preferenceSwitch { store in try await DayPartsPreference.isOn(in: store) }
    }

    /// The synced `user_prefs.time_sectors` (``TimeSectorsPreference``), re-read after every
    /// sync activity, without repeats, like ``groupsTodayByDayPart()``.
    public nonisolated func offersTimeSectors() -> AsyncStream<Bool> {
        preferenceSwitch { store in try await TimeSectorsPreference.isOn(in: store) }
    }

    /// The workspace directory the last exchange stored (``WorkspaceDirectory``, issue #196),
    /// re-read after every sync activity, without repeats. A failed read keeps the last
    /// directory that was read (``LastRead``).
    public nonisolated func workspaces() -> AsyncStream<[Workspace]> {
        let (store, directory) = (store, workspaceDirectory)
        let activity = syncEngine.activity()
        let (stream, continuation) = AsyncStream.makeStream(
            of: [Workspace].self, bufferingPolicy: .bufferingNewest(1))
        let task = Task {
            var last: [Workspace]?
            for await _ in activity {
                let value = await directory(store)
                guard value != last else { continue }
                last = value
                continuation.yield(value)
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// The account's ID and the memberships the last exchange stored (``TeamDirectory``,
    /// issue #159), re-read after every sync activity and once the account's ID becomes
    /// known (``AccountIdentity``), without repeats. A failed read keeps the last
    /// memberships that were read (``LastRead``).
    public nonisolated func team() -> AsyncStream<Team> {
        let (store, identity, server, directory) = (store, identity, identityTransport, teamDirectory)
        let activity = syncEngine.activity()
        let identityActivity = syncEngine.activity()
        let identities = identity.changes()
        let (stream, continuation) = AsyncStream.makeStream(of: Team.self, bufferingPolicy: .bufferingNewest(1))
        let task = Task {
            let (changes, change) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
            let feeders = Task {
                await withDiscardingTaskGroup { group in
                    group.addTask { for await _ in activity { change.yield() } }
                    group.addTask { for await _ in identities { change.yield() } }
                    group.addTask {
                        await AccountIdentity.follow(identity, activity: identityActivity, store: store, server: server)
                    }
                }
                change.finish()
            }
            var last: Team?
            for await _ in changes {
                let memberships = await directory(store)
                let value = Team(me: identity.current, memberships: memberships)
                guard value != last else { continue }
                last = value
                continuation.yield(value)
            }
            feeders.cancel()
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// The open tasks assigned to ``userID`` from the store, after every change; an empty
    /// list while the account's ID is unknown, and the account's tasks once it is learned
    /// (``AccountIdentity``).
    public nonisolated func assignedToMe() -> AsyncStream<[TaskItem]> {
        let store = store
        return assigned { user in store.observeAssigned(to: user) }
    }

    private nonisolated func assigned(
        observe: @escaping @Sendable (UserID) -> AsyncStream<[TaskItem]>
    ) -> AsyncStream<[TaskItem]> {
        let (store, identity, server) = (store, identity, identityTransport)
        let identityActivity = syncEngine.activity()
        let identities = identity.changes()
        let (stream, continuation) = AsyncStream.makeStream(
            of: [TaskItem].self, bufferingPolicy: .bufferingNewest(1))
        let task = Task {
            await withDiscardingTaskGroup { group in
                group.addTask {
                    await AccountIdentity.follow(identity, activity: identityActivity, store: store, server: server)
                }
                group.addTask {
                    var observation: Task<Void, Never>?
                    for await id in identities {
                        observation?.cancel()
                        guard let id else {
                            continuation.yield([])
                            continue
                        }
                        let assigned = observe(id)
                        observation = Task { for await tasks in assigned { continuation.yield(tasks) } }
                    }
                    observation?.cancel()
                }
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// A synced `user_prefs` switch read with `read` now and again after every change of
    /// the sync engine's activity, without repeats. A failed read keeps the last value;
    /// `false` when there is none.
    nonisolated func preferenceSwitch(
        _ read: @escaping @Sendable (any LocalStore) async throws -> Bool
    ) -> AsyncStream<Bool> {
        let store = store
        let activity = syncEngine.activity()
        let (stream, continuation) = AsyncStream.makeStream(of: Bool.self, bufferingPolicy: .bufferingNewest(1))
        let task = Task {
            var last: Bool?
            for await _ in activity {
                let value = (try? await read(store)) ?? last ?? false
                guard value != last else { continue }
                last = value
                continuation.yield(value)
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// Search runs over the local copy. Note: the stores match word starts (FTS5
    /// prefix terms), not arbitrary substrings like ``FixtureRepository``.
    public nonisolated func search(_ text: String) -> AsyncStream<[TaskItem]> {
        store.observeSearch(text)
    }

    /// The outbox counts and the last sync time from the store, plus the state of the
    /// last sync run (offline, last error). Repeats of the same status are not sent.
    ///
    /// The observers share the query of the counts (``outboxFeed``); each follows the sync
    /// engine itself. One that joins others starts with the counts they were last sent, so a
    /// change committed just before may follow as a second status.
    public nonisolated func status() -> AsyncStream<RepositoryStatus> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: RepositoryStatus.self, bufferingPolicy: .bufferingNewest(1))
        let (store, outbox) = (store, outboxFeed)
        let activity = syncEngine.activity()
        let latest = StatusParts()
        let task = Task {
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    for await summary in outbox.stream(.current, observe: { store.observeOutbox() }) {
                        if let status = latest.set(summary) { continuation.yield(status) }
                    }
                }
                group.addTask {
                    for await state in activity {
                        if let status = latest.set(isOffline: state.isOffline, lastError: state.lastError) {
                            continuation.yield(status)
                        }
                    }
                }
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// The current status, once (tests, diagnostics).
    public func statusSnapshot() async throws -> RepositoryStatus {
        let summary = try await store.outboxSummary()
        let state = syncEngine.currentActivity
        return RepositoryStatus(
            isOffline: state.isOffline, pendingChangeCount: summary.pendingChangeCount,
            failedChangeCount: summary.failedChangeCount, lastSyncedAt: summary.lastSyncedAt,
            lastError: state.lastError)
    }

    /// Tasks completed today, re-evaluated after every change and on every day change,
    /// like ``today()``. The day starts at the account's day start (``dayStartMinutes``,
    /// issue #139): with 04:30, a task completed yesterday evening is still listed at
    /// 02:00. A changed day start restarts the stream with the new value.
    public nonisolated func completedToday() -> AsyncStream<[TaskItem]> {
        let (store, calendars, now, dayStart) = (store, calendars, clock.now, dayStart)
        return dayChangeSignal.restarting {
            store.observeCompletedToday(calendar: calendars.current, dayStartMinutes: dayStart.currentMinutes, now: now)
        }
    }

    /// The first `limit` completed tasks in `scope` and how many there are, from the local
    /// copy (issues #89, #168).
    public nonisolated func completed(_ scope: CompletedScope, limit: Int) -> AsyncStream<CompletedPage> {
        store.observeCompleted(scope, limit: limit)
    }

    /// Derived from the store's ``CommandRecord`` (issue #75): while ops of the command are
    /// in the outbox, from their statuses and attempts; once they have left, from the
    /// outcome the store recorded in the same transaction (the server's acknowledgement of
    /// the last op, a refusal, or an undo before sending). Both survive a restart, so a
    /// command performed before it is still answered. ``CommandSyncState/unknown`` for a
    /// command this store never held, or whose ops left without an outcome (a purge).
    public nonisolated func commandSyncState(_ id: CommandID) -> AsyncStream<CommandSyncState> {
        store.observeCommandRecord(id).mapDistinct { $0.syncState }
    }

    public func commandSyncStateSnapshot(_ id: CommandID) async throws -> CommandSyncState {
        try await store.commandRecord(id).syncState
    }

    /// Read from the stored `user_prefs` register (``UserPreferences/weekStart(in:)``) now
    /// and again after every change of the sync engine's activity. The register only
    /// changes when a sync run pulls it (this client never writes `week_start`), and every
    /// run that reaches the server ends with an activity change, so a new value shows up
    /// once the run that pulled it has stored it. A failed read keeps the last value;
    /// ``WeekStart/system`` when there is none.
    public nonisolated func weekStart() -> AsyncStream<WeekStart> {
        let store = store
        let activity = syncEngine.activity()
        let (stream, continuation) = AsyncStream.makeStream(of: WeekStart.self, bufferingPolicy: .bufferingNewest(1))
        let task = Task {
            var last: WeekStart?
            for await _ in activity {
                let value = (try? await UserPreferences.weekStart(in: store)) ?? last ?? .system
                guard value != last else { continue }
                last = value
                continuation.yield(value)
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// Diagnostics of the most recent sync runs, oldest first; at most 100.
    public func diagnostics() async -> [LiveRepositoryDiagnostic] {
        await syncEngine.diagnostics().map { .sync($0) }
    }

    /// Every task with changes the server refused for good, its reminders' included
    /// (issue #22). Read in one transaction, so the ops and the rows agree.
    public func rejectedChanges() async throws -> [RejectedChange] {
        try await store.write { tx in
            var order: [TaskID] = []
            var byTask: [TaskID: [PendingOp]] = [:]
            for op in try tx.pendingOps(.all, limit: nil) where op.status.isRejected {
                guard let id = try Self.owningTask(of: op, in: tx) else { continue }
                if byTask[id] == nil { order.append(id) }
                byTask[id, default: []].append(op)
            }
            var result: [RejectedChange] = []
            for id in order {
                guard let ops = byTask[id], let current = try tx.task(id) else { continue }
                let taskOps = ops.filter { $0.entity.kind == .task }
                var attempted = current
                for op in taskOps { try TaskField(rawValue: op.field)?.apply(op.value, to: &attempted) }
                var reason = ""
                if case let .rejected(latest)? = ops.last?.status { reason = latest }
                let reminderOps = ops.filter { $0.entity.kind == .reminder }
                let (reminders, reminderFields) = try Self.attemptedReminders(reminderOps, in: tx)
                result.append(
                    RejectedChange(
                        taskID: id, reason: reason, fields: taskOps.map(\.field), current: current,
                        attempted: attempted, reminderFields: reminderOps.map(\.field),
                        attemptedReminders: reminders, refusedReminderFields: reminderFields))
            }
            return result
        }
    }

    /// The refused changes of one task (``rejectedChanges()``), `nil` when it has none:
    /// what "Keep Server's Version" shows (issue #299).
    public func rejectedChange(of taskID: TaskID) async throws -> RejectedChange? {
        try await rejectedChanges().first { $0.taskID == taskID }
    }

    /// Each reminder of `ops` (refused reminder ops, in outbox order) with its refused
    /// input applied, by the same rule the rows are derived with (``SyncedRows``), and
    /// its refused fields. A reminder without a row is left out.
    private static func attemptedReminders(
        _ ops: [PendingOp], in tx: any LocalStoreTransaction
    ) throws -> ([Reminder], [ReminderID: [String]]) {
        var order: [ReminderID] = []
        var byReminder: [ReminderID: [PendingOp]] = [:]
        for op in ops {
            let id = ReminderID(op.entity.id)
            if byReminder[id] == nil { order.append(id) }
            byReminder[id, default: []].append(op)
        }
        var reminders: [Reminder] = []
        var fields: [ReminderID: [String]] = [:]
        for id in order {
            guard let refused = byReminder[id], let current = try tx.reminder(id) else { continue }
            var winners: [String: FieldRegister] = [:]
            for op in refused { winners[op.field] = op.register }
            guard let attempted = SyncedRows.reminder(id, current: current, winners: winners).row else { continue }
            reminders.append(attempted)
            fields[id] = refused.map(\.field)
        }
        return (reminders, fields)
    }

    /// Removes the refused ops of a task and of its reminders once the user has seen the
    /// refusal; the task keeps the server's values.
    public func discardRejectedChanges(of taskID: TaskID) async throws {
        try await store.write { try Self.discardRejectedChanges(of: taskID, in: $0) }
    }

    static func discardRejectedChanges(of taskID: TaskID, in tx: any LocalStoreTransaction) throws {
        let refused = try tx.pendingOps(.all, limit: nil).filter { op in
            op.status.isRejected && (try? owningTask(of: op, in: tx)) == taskID
        }
        try tx.removePendingOps(refused.map(\.id))
    }

    /// Tasks with unsent changes that a sync exchange deleted because the server purged
    /// them or their shared project left the account (``PurgedUnsentChanges``, issue
    /// #299), read after every sync activity and every dismissal, without repeats. A failed
    /// read keeps the last count; 0 when there is none.
    public nonisolated func purgedUnsentChanges() -> AsyncStream<Int> {
        let store = store
        let activity = syncEngine.activity()
        let dismissals = noticeDismissals.stream()
        let (events, eventSink) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let (stream, continuation) = AsyncStream.makeStream(of: Int.self, bufferingPolicy: .bufferingNewest(1))
        let forwarding = Task {
            await withDiscardingTaskGroup { group in
                group.addTask { for await _ in activity { eventSink.yield() } }
                group.addTask { for await _ in dismissals { eventSink.yield() } }
            }
            eventSink.finish()
        }
        let task = Task {
            var last: Int?
            for await _ in events {
                let value = (try? await store.read { tx in try PurgedUnsentChanges.count(tx) }) ?? last ?? 0
                guard value != last else { continue }
                last = value
                continuation.yield(value)
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in
            forwarding.cancel()
            task.cancel()
        }
        return stream
    }

    /// Clears the count of ``purgedUnsentChanges()``: the user has seen the notice.
    public func dismissPurgedUnsentChanges() async {
        _ = try? await store.write { tx in try PurgedUnsentChanges.dismiss(in: tx) }
        noticeDismissals.signal()
    }

    /// The warning about shared projects lost in a server restore (``RestoreAccessLoss``,
    /// issue #81).
    public nonisolated func restoreAccessNotice() -> AsyncStream<RestoreAccessNotice?> {
        storedNotice { tx in try RestoreAccessLoss.notice(tx) }
    }

    /// The notice about a move between shared projects that was stopped (``StoppedMoves``,
    /// issue #81).
    public nonisolated func stoppedMoveNotice() -> AsyncStream<StoppedMoveNotice?> {
        storedNotice { tx in try StoppedMoves.notice(tx) }
    }

    /// What `current` finds in the store, read after every sync activity and every dismissal,
    /// without repeats. A failed read changes nothing.
    private nonisolated func storedNotice<Notice: Equatable & Sendable>(
        _ current: @escaping @Sendable (any LocalStoreTransaction) throws -> Notice?
    ) -> AsyncStream<Notice?> {
        let store = store
        let activity = syncEngine.activity()
        let dismissals = noticeDismissals.stream()
        let (events, eventSink) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let (stream, continuation) = AsyncStream.makeStream(
            of: Notice?.self, bufferingPolicy: .bufferingNewest(1))
        let forwarding = Task {
            await withDiscardingTaskGroup { group in
                group.addTask { for await _ in activity { eventSink.yield() } }
                group.addTask { for await _ in dismissals { eventSink.yield() } }
            }
            eventSink.finish()
        }
        let task = Task {
            for await _ in events {
                do {
                    let notice = try await store.read { tx in try current(tx) }
                    continuation.yield(notice)
                } catch {
                    continue
                }
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in
            forwarding.cancel()
            task.cancel()
        }
        return stream.mapDistinct { $0 }
    }

    /// Clears the warning of ``restoreAccessNotice()``: the user has seen it.
    public func dismissRestoreAccessNotice(_ id: RestoreAccessNotice.ID) async {
        _ = try? await store.write { tx in try RestoreAccessLoss.dismiss(id, in: tx) }
        noticeDismissals.signal()
    }

    /// Clears the notice of ``stoppedMoveNotice()``: the user has seen it.
    public func dismissStoppedMoveNotice(_ id: StoppedMoveNotice.ID) async {
        _ = try? await store.write { tx in try StoppedMoves.dismiss(id, in: tx) }
        noticeDismissals.signal()
    }

    /// The refused changes to projects, sections and labels of this account's store
    /// (``RefusedStructureChanges``, issue #26), read after every sync activity and every
    /// dismissal, without repeats. A failed read keeps the last list. In a write transaction:
    /// reading also drops the records of items that are gone.
    public nonisolated func refusedStructureChanges() -> AsyncStream<[RefusedStructureChange]> {
        let store = store
        let activity = syncEngine.activity()
        let dismissals = noticeDismissals.stream()
        let (events, eventSink) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let (stream, continuation) = AsyncStream.makeStream(
            of: [RefusedStructureChange].self, bufferingPolicy: .bufferingNewest(1))
        let forwarding = Task {
            await withDiscardingTaskGroup { group in
                group.addTask { for await _ in activity { eventSink.yield() } }
                group.addTask { for await _ in dismissals { eventSink.yield() } }
            }
            eventSink.finish()
        }
        let task = Task {
            var last: [RefusedStructureChange]?
            for await _ in events {
                let value = (try? await store.write { tx in try RefusedStructureChanges.changes(in: tx) }) ?? last ?? []
                guard value != last else { continue }
                last = value
                continuation.yield(value)
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in
            forwarding.cancel()
            task.cancel()
        }
        return stream
    }

    /// Discards what the user entered for a refused change (``refusedStructureChanges()``).
    public func dismissRefusedStructureChange(_ id: CommandID) async {
        _ = try? await store.write { tx in try RefusedStructureChanges.dismiss(id, in: tx) }
        noticeDismissals.signal()
    }

    /// The task an outbox op belongs to: its own, or its reminder's task; `nil` for other
    /// kinds and for a reminder without a row.
    static func owningTask(of op: PendingOp, in tx: any LocalStoreTransaction) throws -> TaskID? {
        switch op.entity.kind {
        case .task: TaskID(op.entity.id)
        case .reminder: try tx.reminder(ReminderID(op.entity.id))?.taskID
        default: nil
        }
    }

    /// The changes that exist only on this device, read fresh from the store: pending,
    /// failed and refused ones (``rejectedChanges()``), each change counted once like in
    /// ``RepositoryStatus/pendingChangeCount``. Deleting the account's data (sign-out, an
    /// account switch) loses them, so that warning shows this count. It includes projects a
    /// server restore left without a confirmed owner (``RestoreAccessNotice``), which no other
    /// count does.
    public func unsentChangeCount() async throws -> Int {
        let (ops, withheld) = try await store.read { tx in
            (try tx.pendingOps(.all, limit: nil), try RestoreAccessLoss.withheldChangeCount(tx))
        }
        let queued = Set(ops.map { op in op.commandID.map { "c:" + $0.rawValue } ?? "o:" + op.id.rawValue })
        return queued.count + withheld
    }

    // MARK: - Writes

    public func completionRevisions(of ids: [TaskID]) async throws -> [TaskID: CompletionRevision] {
        try await store.read { tx in
            var revisions: [TaskID: CompletionRevision] = [:]
            for id in ids { revisions[id] = try Self.completionRevision(of: id, in: tx) }
            return revisions
        }
    }

    static func completionRevision(of id: TaskID, in tx: any LocalStoreTransaction) throws -> CompletionRevision {
        let entity = EntityRef.task(id)
        let field = TaskField.completedAt.rawValue
        let register = try tx.fieldRegister(entity, field: field)
        let winners = RowMaterializer.winners(
            registers: register.map { [$0] } ?? [],
            pending: try tx.pendingOps(.entity(entity), limit: nil).filter { $0.field == field })
        guard let winner = winners[field] else { return .initial }
        // The first pull can supply an explicit null for an open task that had
        // no local register yet. A null from the creation snapshot is not a reopen.
        if winner.value == Data("null".utf8),
            let created = try tx.fieldRegister(entity, field: TaskField.createdAt.rawValue),
            created.ts == winner.ts, created.device == winner.device
        {
            return .initial
        }
        return .edited(timestamp: winner.ts, device: winner.device)
    }

    public func performCompletion(_ command: Command, ifUnchangedSince revision: CompletionRevision) async throws
        -> Bool
    {
        guard case .complete = command else { return false }
        do {
            _ = try await perform(command, expected: revision)
            return true
        } catch is CompletionSuperseded {
            return false
        }
    }

    @discardableResult
    public func perform(_ command: Command) async throws -> CommandID {
        guard let shown = command.reviewedRow else { return try await perform(command, expected: nil) }
        // Move to Tomorrow in a notification, and Plan Today: the ID can belong to another task by
        // now (issue #81).
        _ = try await perform(command, for: shown, ifUnchangedSince: nil)
        return command.id
    }

    /// - Parameter protection: of a change that is tried again (``performUnlessKeptAway(_:since:on:)``).
    func perform(
        _ command: Command, expected: CompletionRevision?, retrying protection: UndoProtection? = nil
    ) async throws -> CommandID {
        try await performOnce(command.id) {
            // C-3: one completion of an occurrence at a time, taken before the first suspension.
            let taken = try takeOccurrence(of: command)
            return { repository in
                defer { if let taken { repository.completingOccurrences[taken] = nil } }
                return try await repository.performNow(command, expected: expected, retrying: protection)
            }
        }
    }

    /// The run of ``perform(_:)``: its ID is reserved, and ``log`` gets the command
    /// once its change is written.
    private func performNow(
        _ command: Command, expected: CompletionRevision?, retrying protection: UndoProtection?
    ) async throws -> Bool {
        // Issue #334: a move into another sharing scope is a copy plus tombstones, planned
        // and undone like a structure change.
        if case let .move(_, taskID, _, to) = command, try await isMoveAcrossSharing(command) {
            // An encrypted session asks first (``performStructureNow(_:)``, issue #81).
            return try await performStructureNow(
                StructureCommand(.moveTaskAcrossScopes(taskID, to: to), id: command.id), retrying: protection)
        }
        // Issue #221: completing an open series is an occurrence action the server plans.
        if let action = try await occurrenceAction(for: command, expected: expected) {
            return try await actOnOccurrenceNow(action, retrying: protection)
        }
        if try await !store.pendingOps(.command(command.id), limit: 1).isEmpty {
            // Still queued from an earlier run (for example a repeated Watch delivery).
            log[command.id] = LogEntry(command: keepingLoggedNotes(command))
            return false
        }
        #if canImport(CryptoKit)
        let approval = try await confirmSharedTextEdit(command, retrying: protection, now: clock.now())
        #endif
        let now = clock.now()
        let calendar = calendar
        // A due date brings a task back from Someday, and dating a task clears its time
        // sector, a series keeps its dates together or ends without one, judged on the
        // stored task with its server facts (``Command/resolved(current:)``); the log
        // keeps the resolved command so that undo restores every field.
        var entry = try await store.write { tx in
            // A sync can have applied a restore since Retry asked (issue #81).
            try protection?.check(in: tx)
            let current = try WriteSafety.current(command.taskID, in: tx)
            // Recheck inside the write transaction, after all suspensions.
            if let expected, try Self.completionRevision(of: command.taskID, in: tx) != expected {
                throw CompletionSuperseded()
            }
            try WriteSafety.checkScheduleReview(of: command, current: current, in: tx)
            // A sync can change the destination after the editor checked it. Keep
            // this final check in the same transaction as the outbox write.
            switch command {
            case let .create(_, task):
                // Undo and the Trash bring a deleted task back, and neither comes this way. A
                // create over a deleted task was delivered again, such as a share the intake
                // could not note as taken in (issue #81): the task stays deleted.
                if current?.isDeleted == true { throw CommandError.taskAlreadyExists(task.id) }
                // Without an approval the encrypted shared outbox cannot authorize a parent
                // relationship. Refuse the entire write before a child can block the rest of
                // the queue. An approval checks every parent again when it is recorded below.
                #if canImport(CryptoKit)
                let isApproved = approval != nil
                #else
                let isApproved = false
                #endif
                if !isApproved, let parentID = task.parentID,
                    try tx.syncMetadata(AccountIdentity.encryptionMarker) != nil
                {
                    let memberships = try TeamDirectory.read(tx)
                    var next: TaskID? = parentID
                    var seen: Set<TaskID> = [task.id]
                    if let id = task.projectID, memberships.contains(where: { $0.projectID == id }) {
                        throw CommandError.unsupported(task.id, .readOnlyProject)
                    }
                    while let id = next {
                        guard seen.insert(id).inserted, let parent = try tx.task(id), !parent.isDeleted else {
                            throw CommandError.taskNotFound(id)
                        }
                        if let project = parent.projectID, memberships.contains(where: { $0.projectID == project }) {
                            throw CommandError.unsupported(task.id, .readOnlyProject)
                        }
                        next = parent.parentID
                    }
                }
                // Every list hides a deleted project's tasks: one written there would be
                // out of sight with its changes queued (audit 5). A project without a row
                // here yet, read by the server from the typed line, still takes it.
                if let project = task.projectID,
                    try tx.projectDeletedAt(project) != nil || tx.project(project)?.isArchived == true
                {
                    throw CommandError.unsupported(task.id, .readOnlyProject)
                }
                if let id = task.sectionID {
                    guard let section = try tx.section(id), section.deletedAt == nil,
                        section.projectID == task.projectID
                    else { throw CommandError.unsupported(task.id, .readOnlyProject) }
                }
            case let .move(_, _, _, to):
                // A restore took the project away since it was chosen. The move would wait, and go to
                // whoever has the ID when a project with it is listed again (issue #81).
                if let project = to.projectID,
                    try RestoreProtection.protectedEntities(in: tx).contains(.project(project))
                {
                    throw StructureError.cannotMoveTask
                }
            case .uncomplete:
                if let project = current?.projectID, try tx.project(project)?.isArchived == true {
                    throw CommandError.unsupported(command.taskID, .readOnlyProject)
                }
            default: break
            }
            let resolved: Command
            if case let .delete(id, deleted) = command, var fullTask = current {
                // Undo may need to recreate the task after a purge. Keep its full
                // stored contents even when the list supplied a projected row.
                fullTask.deletedAt = deleted.deletedAt
                #if canImport(CryptoKit)
                // The undo of a confirmed deletion takes back exactly this one, by its time.
                if approval != nil, fullTask.deletedAt == nil { fullTask.deletedAt = now }
                #endif
                resolved = .delete(id: id, task: fullTask)
            } else {
                resolved = command.resolved(current: current)
            }
            let plan = try Self.plan(
                resolved, now: now, calendar: calendar, carry: .derive, user: self.userID, in: tx)
            #if canImport(CryptoKit)
            if approval != nil { try SharedTextApproval.refuseCarried(plan.carried, of: resolved) }
            let change = SharedTextApproval.Change(
                command: resolved, previous: current, updated: plan.updated,
                previousComment: try resolved.commentID.flatMap { try tx.comment($0) },
                updatedComment: plan.comments.first, ops: plan.ops)
            try approval?.validate(change, in: tx)
            let approved: Set<EntityRef> = approval == nil ? [] : [change.entity]
            #else
            let approved: Set<EntityRef> = []
            #endif
            try EncryptedWriteGuard.check(resolved, ops: plan.ops, approved: approved, in: tx)
            let queued = try tx.applyLocalChange(
                LocalChange(
                    commandID: command.id, tasks: [plan.updated] + plan.records, reminders: plan.reminders,
                    comments: plan.comments, ops: plan.ops, now: now))
            #if canImport(CryptoKit)
            try approval?.record(change, queued: queued, at: now, in: tx)
            #endif
            try WriteSafety.refreshReminderRows(touchedBy: plan.ops, except: resolved.reminderID, in: tx)
            return try plan.logEntry(for: resolved, in: tx)
        }
        entry.command = keepingLoggedNotes(entry.command)
        log[command.id] = entry
        #if canImport(CryptoKit)
        if let request = approval?.confirmed {
            log[command.id]?.textDestination = (request.destinationProjectID, request.ownerID)
            log[command.id]?.isSharedDeletion = entry.command.kind == .delete
        }
        #endif
        await syncEngine.trigger(.localChange)
        return true
    }

    /// `command` as ``log`` keeps it: the old notes of an `update` take the storage of the
    /// notes the task's newest logged command wrote when both hold the same UTF-8 bytes
    /// (``loggedNotes``). An edit reads its old notes from the store, a copy of the text
    /// the previous edit wrote, so without this each edit of a task's notes kept two copies
    /// of a text for undo (audit R8). Text that is only canonically equal (`==`, say NFC
    /// and NFD) keeps its own bytes: undo writes back exactly what the edit replaced.
    func keepingLoggedNotes(_ command: Command) -> Command {
        guard case let .update(id, taskID, changes) = command, var notes = changes.notes else { return command }
        if let old = notes.old, let written = loggedNotes[taskID], Self.hasSameBytes(old, written) {
            notes.old = written
        }
        loggedNotes[taskID] = notes.new
        var kept = changes
        kept.notes = notes
        return .update(id: id, taskID: taskID, changes: kept)
    }

    /// `true` when `a` and `b` hold the same UTF-8 bytes.
    static func hasSameBytes(_ a: String, _ b: String) -> Bool {
        let count = a.utf8.count
        guard count == b.utf8.count else { return false }
        let compared = a.utf8.withContiguousStorageIfAvailable { bytesOfA in
            b.utf8.withContiguousStorageIfAvailable { bytesOfB in
                // The same count: both are empty when either has no storage.
                guard let start = bytesOfA.baseAddress, let other = bytesOfB.baseAddress else { return true }
                return memcmp(start, other, count) == 0
            }
        }
        return (compared ?? nil) ?? a.utf8.elementsEqual(b.utf8)
    }

    // MARK: - One run per command ID

    /// What a ``CommandRun`` does, on the repository: `true` when it wrote the command,
    /// `false` when it found it written before or had nothing to write.
    typealias CommandWork = @Sendable (isolated LiveRepository) async throws -> Bool

    /// `true` when this session wrote the command `id`: it is in the history that undo and
    /// duplicate detection read. A command still being performed is not.
    func isPerformed(_ id: CommandID) -> Bool {
        log[id] != nil || occurrenceSteps[id] != nil || structureSteps[id] != nil
    }

    /// Performs the command `id` once for every caller with that ID: a double tap, two
    /// windows, a repeated delivery.
    ///
    /// - A command this session wrote returns its ID at once (``isPerformed(_:)``).
    /// - Otherwise the first caller reserves the ID in ``runningCommands`` before its first
    ///   suspension. `start` runs before that, without suspending: it takes what must be
    ///   taken first (C-3) or refuses the command. The work it returns runs in a task of the
    ///   repository (``CommandRun``).
    /// - A caller with the same ID that comes while the work runs waits for it. Every waiter
    ///   gets the same result: the ID once the change is written, or the work's error. None
    ///   is told of success earlier, and none performs the command again. After an error the
    ///   ID is free, so a later call tries the command again.
    /// - Cancelling one waiter neither ends its wait nor cancels the work for the others: it
    ///   gets the work's result like them. Once every waiter is cancelled, the work is
    ///   cancelled, as a lone caller's work always was. A later caller then waits for its
    ///   end and starts it again unless the change was written.
    /// - ``undo(_:)`` knows the command only once its change is written.
    ///
    /// The work must not perform its own ID through this method, or it would wait for itself:
    /// it calls the run variants (``performStructureNow(_:)``, ``actOnOccurrenceNow(_:)``).
    func performOnce(_ id: CommandID, start: () throws -> CommandWork) async throws -> CommandID {
        while !isPerformed(id) {
            let run: CommandRun
            if let running = runningCommands[id] {
                guard running.join() else {
                    // Its waiters were all cancelled, and the work with them.
                    await running.end()
                    continue
                }
                run = running
            } else {
                run = startRun(id, try start())
            }
            _ = try await run.wait()
            break
        }
        return id
    }

    /// Starts `work` as the run of the command `id`, which is not running, and joins it.
    func startRun(_ id: CommandID, _ work: @escaping CommandWork) -> CommandRun {
        assert(runningCommands[id] == nil, "One run per command ID")
        let run = CommandRun(Task { try await self.execute(id, work) })
        runningCommands[id] = run
        _ = run.join()
        return run
    }

    /// The task of a run: `work`, after which the ID is free. A caller that comes later
    /// finds the command in the history, or performs it anew.
    private func execute(_ id: CommandID, _ work: CommandWork) async throws -> Bool {
        defer { runningCommands[id] = nil }
        return try await work(self)
    }

    /// `true` when `command` moves a task into another sharing scope and the user may write
    /// both projects: ``perform(_:)-(Command)`` then copies it (issue #334). A viewer's move
    /// goes on to the command path, which refuses it.
    private func isMoveAcrossSharing(_ command: Command) async throws -> Bool {
        guard case .move = command else { return false }
        return try await store.write { tx in
            let team = Team(me: nil, memberships: try TeamDirectory.read(tx))
            let current = try WriteSafety.current(command.taskID, in: tx)
            return team.refusal(for: command, current: current) == nil
                && team.isMoveAcrossSharing(command, current: current)
        }
    }

    /// Writes `user_prefs.complete_subtasks` (``CompleteSubtasksPreference/op(keeps:)``,
    /// issue #148) with ``writePreference(_:)``.
    public func setKeepsOpenSubtasks(_ keeps: Bool) async throws {
        try await writePreference(CompleteSubtasksPreference.op(keeps: keeps))
    }

    /// Writes `user_prefs.today_assignees` (``TodayAssigneesPreference/op(shows:)``, issue
    /// #159) with ``writePreference(_:)``.
    public func setShowsOthersTasks(_ shows: Bool) async throws {
        try await writePreference(TodayAssigneesPreference.op(shows: shows))
    }

    /// Writes one `user_prefs` field (``SyncedUserPreference/queue(_:now:in:)``) and syncs.
    private func writePreference(_ op: LocalOp) async throws {
        let now = clock.now()
        try await store.write { tx in try SyncedUserPreference.queue(op, now: now, in: tx) }
        await syncEngine.trigger(.localChange)
    }

    /// Takes `commandID` back, or repeats it when it is an undo itself.
    ///
    /// A step about something this account cannot reach any more, or that a server restore left
    /// without a confirmed owner, is refused whole with ``CommandError/alreadyUndone(_:)``
    /// (issue #81, ``UndoProtection``). Nothing is written, sent or asked then.
    @discardableResult
    public func undo(_ commandID: CommandID) async throws -> CommandID {
        do {
            return try await performUndo(commandID)
        } catch is UndoProtection.Refusal {
            throw CommandError.alreadyUndone(commandID)
        }
    }

    private func performUndo(_ commandID: CommandID) async throws -> CommandID {
        if occurrenceSteps[commandID] != nil { return try await undoOccurrenceStep(commandID) }
        if structureSteps[commandID] != nil { return try await undoStructure(commandID) }
        guard let entry = log[commandID] else { throw CommandError.unknownCommand(commandID) }
        guard !entry.isUndone else { throw CommandError.alreadyUndone(commandID) }
        #if canImport(CryptoKit)
        if let original = entry.confirmsRedoOf {
            return try await redoSharedCreation(commandID, entry: entry, original: original)
        }
        #endif
        guard !entry.refusesUndo else { throw SharedDisclosureError.inverseUnsupported }
        log[commandID]?.isUndone = true
        let original = entry.command
        let chain = entry.creationChain.isEmpty ? [original.id] : entry.creationChain
        // A fresh ID, so a later redo is never mistaken for the original by the server.
        let inverse = original.inverse.withID(.generate())
        let protection = UndoProtection(inverse, carried: entry.carried, scope: entry.scope)
        let calendar = calendar
        var carried: [Command] = []
        var reminderUndo: DefaultReminder.Undo?
        var restore: (creation: CommandID, deletedAt: Data)?
        do {
            #if canImport(CryptoKit)
            // A discarded encrypted edit is refused before any approval is asked for; the
            // write below checks again in case it was discarded while the user was asked.
            if wasDiscarded?(commandID) == true { throw CommandError.alreadyUndone(commandID) }
            // Nobody is asked about an undo that is then refused.
            if entry.textDestination != nil { try await store.read { try protection.check(in: $0) } }
            if original.kind == .update, entry.textDestination != nil {
                let now = clock.now()
                if try await store.read({
                    try Self.isRetiredUpdate(original, inverse: inverse, sharedText: true, now: now, in: $0)
                }) {
                    throw CommandError.alreadyUndone(commandID)
                }
            }
            // A confirmed restore of a shared creation is only ever taken back by a new recorded
            // deletion, even unsent, so every later restore asks again (SharedCreationRedo).
            let restoresCreation = original.kind == .create && !entry.creationChain.isEmpty
            let approval: SharedTextApproval?
            // An attempted confirmed creation may only be taken back by a deletion
            // timestamp, checked and recorded in the write below (SharedCreationUndo).
            let deletesAttemptedCreation: Bool
            let attempted: Bool
            if entry.textDestination == nil {
                attempted = false
            } else if restoresCreation {
                attempted = true
            } else {
                attempted = try await !store.read({ try Self.canCancel(original, in: $0) })
            }
            if let destination = entry.textDestination, attempted {
                if disclosureGate != nil, !entry.isSharedDeletion,
                    SharedCreationUndo.covers(original, inverse: inverse)
                {
                    deletesAttemptedCreation = true
                    approval = nil
                } else {
                    deletesAttemptedCreation = false
                    // Never leave an unapproved delete or restore at the front of the outbox.
                    guard entry.isSharedDeletion || (original.kind != .create && original.kind != .delete) else {
                        throw SharedDisclosureError.inverseUnsupported
                    }
                    guard
                        let confirmed = try await confirmSharedTextEdit(
                            inverse, resolving: false, reversing: entry.reminderUndo, now: clock.now()),
                        confirmed.confirmed.destinationProjectID == destination.project,
                        confirmed.confirmed.ownerID == destination.owner
                    else { throw SharedDisclosureError.changed }
                    approval = confirmed
                }
            } else {
                deletesAttemptedCreation = false
                approval = nil
            }
            #endif
            let now = clock.now()
            let result = try await store.write { tx -> ([Command], Data?, DefaultReminder.Undo?) in
                try protection.check(in: tx)
                #if canImport(CryptoKit)
                // A size preflight or an explicit discard may have retired this edit after it
                // entered our in-memory undo history, even while the user was asked above.
                // Its inverse must not overwrite subsequent edits or be queued.
                if try self.wasDiscarded?(commandID) == true
                    || Self.isRetiredUpdate(
                        original, inverse: inverse, sharedText: entry.textDestination != nil, now: now, in: tx)
                {
                    throw CommandError.alreadyUndone(commandID)
                }
                if deletesAttemptedCreation, let destination = entry.textDestination {
                    guard let gate = self.disclosureGate else { throw SharedDisclosureError.changed }
                    try SharedCreationUndo.check(
                        original, chain: Set(chain), restores: restoresCreation, destination: destination,
                        gate: gate, in: tx)
                }
                #endif
                let plan = try Self.plan(
                    inverse, now: now, calendar: calendar, carry: .restore(entry.carried),
                    user: inverse.kind == .create ? self.userID : nil, reversing: entry.reminderUndo, in: tx)
                // Record updates that went with the command are taken back by their own ops.
                #if canImport(CryptoKit)
                // The deletion of an attempted shared creation is always a new, recorded op.
                let cancels = entry.carried.isEmpty && !deletesAttemptedCreation
                #else
                let cancels = entry.carried.isEmpty
                #endif
                if cancels, try Self.canCancel(original, in: tx) {
                    // Not sent yet: drop its ops instead of sending the change and its inverse.
                    let cancelled = try tx.pendingOps(.command(original.id), limit: nil)
                    try tx.applyLocalChange(
                        LocalChange(
                            commandID: inverse.id, tasks: [plan.updated], reminders: plan.reminders,
                            comments: plan.comments, cancelling: original.id, now: now))
                    #if canImport(CryptoKit)
                    if entry.textDestination != nil, let gate = self.disclosureGate {
                        guard try tx.syncMetadata(AccountIdentity.key) == Data(gate.user.utf8) else {
                            throw SharedDisclosureError.changed
                        }
                        let account = SharedIntentAccount(
                            accountID: gate.accountID, server: gate.server, user: gate.user)
                        _ = try SharedIntentLedger.reconcile(account: account, observation: nil, in: tx)
                    }
                    #endif
                    try WriteSafety.refreshReminderRows(
                        touchedBy: cancelled.map {
                            LocalOp(id: $0.id, entity: $0.entity, field: $0.field, value: $0.value)
                        },
                        except: inverse.reminderID, in: tx)
                } else {
                    // An unsent edit may have become in-flight since the read above.
                    // Retry the undo with a prompt instead of publishing an unapproved inverse.
                    #if canImport(CryptoKit)
                    if entry.textDestination != nil && approval == nil && !deletesAttemptedCreation {
                        throw SharedDisclosureError.changed
                    }
                    let change = SharedTextApproval.Change(
                        command: inverse, previous: try WriteSafety.current(inverse.taskID, in: tx),
                        updated: plan.updated,
                        previousComment: try inverse.commentID.flatMap { try tx.comment($0) },
                        updatedComment: plan.comments.first, ops: plan.ops)
                    try approval?.validate(change, in: tx)
                    let approved: Set<EntityRef> =
                        approval == nil && !deletesAttemptedCreation ? [] : [change.entity]
                    #else
                    let approved: Set<EntityRef> = []
                    #endif
                    try EncryptedWriteGuard.check(inverse, ops: plan.ops, approved: approved, in: tx)
                    let queued = try tx.applyLocalChange(
                        LocalChange(
                            commandID: inverse.id, tasks: [plan.updated] + plan.records, reminders: plan.reminders,
                            comments: plan.comments, ops: plan.ops, now: now))
                    #if canImport(CryptoKit)
                    try approval?.record(change, queued: queued, at: now, in: tx)
                    if deletesAttemptedCreation {
                        guard let destination = entry.textDestination, let gate = self.disclosureGate else {
                            throw SharedDisclosureError.changed
                        }
                        try SharedCreationUndo.record(
                            inverse, queued: queued, destination: destination, gate: gate, at: now, in: tx)
                    }
                    #endif
                    try WriteSafety.refreshReminderRows(touchedBy: plan.ops, except: inverse.reminderID, in: tx)
                }
                #if canImport(CryptoKit)
                if deletesAttemptedCreation {
                    return (plan.carried, TaskField.deletedAt.value(of: plan.updated), nil)
                }
                #endif
                return (plan.carried, nil, try plan.defaultReminder?.undo(in: tx))
            }
            carried = result.0
            reminderUndo = result.2
            if let deletedAt = result.1 { restore = (original.id, deletedAt) }
        } catch {
            // A retired edit stays undone: asking again would only reach the same refusal.
            if (error as? CommandError) != .alreadyUndone(commandID) { log[commandID]?.isUndone = false }
            throw error
        }
        log[inverse.id] = LogEntry(
            command: keepingLoggedNotes(inverse), carried: carried, reminderUndo: reminderUndo,
            createdReminder: restore == nil ? nil : entry.createdReminder,
            textDestination: entry.textDestination,
            isSharedDeletion: entry.isSharedDeletion,
            refusesUndo: restore != nil, confirmsRedoOf: restore,
            creationChain: restore == nil ? [] : chain + [inverse.id], scope: entry.scope)
        await syncEngine.trigger(.localChange)
        return inverse.id
    }

    /// Makes every failed change sendable again, clears the last error and syncs.
    public func retryFailed() async {
        _ = try? await store.retryFailedOps()
        await syncEngine.resetFailures()
        await syncEngine.sync()
    }

    // MARK: - Sync

    /// Sends the outbox now and waits until the sync run stopped (outbox empty or a
    /// failure, which is reported in ``status()``). Does nothing when no change waits to
    /// be sent (failed and refused changes wait for ``retryFailed()``). The exchanges
    /// that send also pull: the protocol has no push-only request in this client.
    public func flush() async {
        guard await hasChangesToSend() else { return }
        await syncEngine.sync()
    }

    /// `true` while a change waits in the outbox to be sent (failed and refused changes
    /// wait for ``retryFailed()`` and do not count). `false` when the store cannot be read.
    public func hasChangesToSend() async -> Bool {
        guard let sendable = try? await store.pendingOps(.sendable, limit: 1) else { return false }
        return !sendable.isEmpty
    }

    /// Runs a full sync (send the outbox and pull every change since the stored cursor)
    /// and waits for it. Failures are reported in ``status()``; nothing local is lost.
    ///
    /// - Parameter manual: `true` (the default) when the user asked (pull to refresh, ⌘R,
    ///   Sync Now); `false` for a run the app starts itself, which waits for the server's
    ///   `Retry-After` (``SyncEngine/sync(manual:)``).
    public func refresh(manual: Bool = true) async {
        await syncEngine.sync(manual: manual)
    }

    /// Waits until no sync run is queued, running or debounced.
    public func waitUntilIdle() async {
        await syncEngine.waitUntilIdle()
    }

    struct WritePlan {
        let updated: TaskItem
        var reminders: [Reminder] = []
        var comments: [TaskComment] = []
        var ops: [LocalOp] = []
        var records: [TaskItem] = []
        var carried: [Command] = []
        var defaultReminder: DefaultReminder?

        func logEntry(for command: Command, in tx: any LocalStoreTransaction) throws -> LogEntry {
            try LogEntry(
                command: command, carried: carried,
                reminderUndo: command.kind == .update ? try defaultReminder?.undo(in: tx) : nil,
                createdReminder: command.kind == .create ? try defaultReminder?.undo(in: tx).expected : nil,
                scope: UndoScope(of: command, in: tx))
        }
    }

    /// The task after `command` and the ops that send it, inside the write transaction.
    ///
    /// Data safety (issue #77): the stored task's server facts are re-read from its
    /// registers, ``Command/apply(to:at:)`` refuses what the task rules out, and
    /// ``WriteSafety`` refuses what other entities rule out (open occurrence records of a
    /// series), and adds the reminder ops every `due` op and every changed `deadline` op
    /// needs (refusing when a reminder's firing time is unclear). A refusal throws
    /// ``CommandError/unsupported(_:_:)`` before anything is written. On an encrypted account
    /// the callers also refuse ops it could not send (``EncryptedWriteGuard``).
    ///
    /// A reminder command (WP-45) needs its task to exist and not be deleted; its reminder
    /// is read from the registers and unconfirmed ops (``WriteSafety/currentReminder(_:in:)``),
    /// and ``Command/applyToReminder(_:at:)`` refuses what this client does not write.
    ///
    /// A series' open occurrence records that `carry` updates (issue #223) come back as
    /// `records` (their rows after the update) and `carried` (the updates written), their
    /// ops in the same batch as the series' (``carriedRecords(_:seriesID:calendar:in:)``).
    ///
    /// A comment command (issue #159) needs its task to exist and not be deleted too; its
    /// comment is the stored row (the rows follow the registers and this device's
    /// unconfirmed ops), and ``Command/applyToComment(_:at:)`` refuses what does not fit.
    static func plan(
        _ command: Command, now: Date, calendar: Calendar, carry: CarryPlan,
        user: UserID?, reversing: DefaultReminder.Undo? = nil, in tx: any LocalStoreTransaction
    ) throws -> WritePlan {
        let previous = try WriteSafety.current(command.taskID, in: tx)
        // A viewer's project (issue #159); a move across sharing scopes never gets here
        // (``isMoveAcrossSharing(_:)``, issue #334).
        let team = Team(me: nil, memberships: try TeamDirectory.read(tx))
        if let refusal = team.refusal(for: command, current: previous) {
            throw CommandError.unsupported(command.taskID, refusal)
        }
        let updated = try command.apply(to: previous, at: now)
        if let previous, let refusal = try WriteSafety.refusal(for: command, current: previous, in: tx) {
            throw CommandError.unsupported(command.taskID, refusal)
        }
        if let reminderID = command.reminderID {
            let current = try WriteSafety.currentReminder(reminderID, in: tx)
            guard let reminder = try command.applyToReminder(current, at: now) else {
                return WritePlan(updated: updated)
            }
            let restoring = try command.kind == .addReminder && current != nil
                && !tx.fieldRegisters(of: .reminder(reminderID)).isEmpty
            return WritePlan(
                updated: updated, reminders: [reminder],
                ops: CommandOps.reminderOps(for: command, restoring: restoring, updated: reminder))
        }
        if let commentID = command.commentID {
            let current = try tx.comment(commentID)
            guard let comment = try command.applyToComment(current, at: now) else {
                return WritePlan(updated: updated)
            }
            let restoring = try command.kind == .addComment && current != nil
                && !tx.fieldRegisters(of: .comment(commentID)).isEmpty
            return WritePlan(
                updated: updated, comments: [comment],
                ops: CommandOps.commentOps(for: command, restoring: restoring, updated: comment))
        }
        let restoring = try command.kind == .create && previous != nil
            && !tx.fieldRegisters(of: .task(command.taskID)).isEmpty
        var ops = CommandOps.ops(for: command, restoring: restoring, updated: updated)
        if previous != nil, ops.contains(where: { $0.field == TaskField.deadline.rawValue }),
            previous?.deadline != updated.deadline
        {
            ops += try WriteSafety.reminderOps(
                forDeadlineOf: updated.id, deadline: updated.deadline, calendar: calendar, in: tx)
        }
        var defaultReminder: DefaultReminder?
        // SharedCreationRedo replays only the task. It has already verified
        // the unchanged personal reminder. An unsent creation, by contrast,
        // needs to recreate its cancelled reminder with the user's defaults.
        let taskOnly =
            user == nil && command.kind == .create && previous?.isDeleted == true
            && previous?.due == updated.due
        if !taskOnly, ops.contains(where: { $0.field == TaskField.due.rawValue }) {
            var followUps = try WriteSafety.reminderOps(
                forDueOf: updated.id, due: updated.due, calendar: calendar, in: tx)
            if let user, command.kind == .create || command.kind == .update {
                defaultReminder = try DefaultReminder.plan(
                    user: user, previous: command.kind == .create ? nil : previous, updated: updated,
                    now: now, calendar: calendar, in: tx)
            } else if command.kind == .update {
                defaultReminder = try reversing?.plan(now: now, in: tx)
            }
            if let plan = defaultReminder {
                // A switch between timed and all-day also supplied the new firing time.
                followUps.removeAll { $0.entity == .reminder(plan.reminder.id) }
                followUps += CommandOps.reminderOps(plan)
            }
            ops += followUps
        }
        let updates: [Command]
        switch carry {
        case .derive:
            updates = try previous.map { try WriteSafety.carriedDues(for: command, current: $0, in: tx) } ?? []
        case let .restore(carried):
            updates = try carried.compactMap { update in try restorable(update, in: tx) }
        }
        let records = try carriedRecords(updates, seriesID: command.taskID, calendar: calendar, in: tx)
        return WritePlan(
            updated: updated, ops: ops + records.ops, records: records.rows, carried: updates,
            defaultReminder: defaultReminder)
    }

    /// The rows and ops of the record updates `updates`: each record with its new due (and
    /// a cleared time sector), the `due` op and the reminder ops of any due change. A
    /// reminder whose firing time is unclear refuses the series' change as a whole.
    private static func carriedRecords(
        _ updates: [Command], seriesID: TaskID, calendar: Calendar, in tx: any LocalStoreTransaction
    ) throws -> (rows: [TaskItem], ops: [LocalOp]) {
        var rows: [TaskItem] = []
        var ops: [LocalOp] = []
        for update in updates {
            guard case let .update(_, recordID, changes) = update, var record = try WriteSafety.current(recordID, in: tx)
            else { continue }
            // The record's date stays, so it stays the occurrence it stands for: the refusal
            // of a due change on a record without `occurrence_date` does not apply.
            changes.apply(to: &record)
            ops += CommandOps.ops(for: update, restoring: false, updated: record)
            do {
                ops += try WriteSafety.reminderOps(forDueOf: recordID, due: record.due, calendar: calendar, in: tx)
            } catch let CommandError.unsupported(_, reason) {
                throw CommandError.unsupported(seriesID, reason)
            }
            rows.append(record)
        }
        return (rows, ops)
    }

    /// The inverse of the record update `update` for an undo or redo, or `nil` when the
    /// record is deleted, done or skipped, or its due is no longer the one `update` wrote
    /// (``CarryPlan/restore(_:)``).
    private static func restorable(_ update: Command, in tx: any LocalStoreTransaction) throws -> Command? {
        guard case let .update(_, recordID, changes) = update, let written = changes.due,
            let record = try WriteSafety.current(recordID, in: tx), !record.isDeleted, !record.isCompleted,
            !record.serverFacts.isSkipped, record.due == written.new
        else { return nil }
        return update.inverse
    }

    #if canImport(CryptoKit)
    /// Whether `original`, an update in an encrypted session, was retired locally: a size
    /// preflight or an explicit discard of a revoked shared edit removed its ops and
    /// recorded it as ``CommandOutcome/cancelled``. Its inverse must neither be asked for
    /// nor queued. Ordinary sessions (no encryption marker) are never affected.
    ///
    /// The outcome lives in the store's bounded outcome log (1,000 entries), so after
    /// many later outcomes in one session a cancelled edit and an acknowledged one whose
    /// confirmation aged out look alike: no ops, no outcome. For a shared text edit that
    /// state counts as retired only when the stored task already holds every value the
    /// inverse would write, as the discard restored it; such an undo would change nothing
    /// but would still ask and publish the old text again. An acknowledged edit whose
    /// values are still in place, or whose outcome is still logged, is undone as before.
    /// The account's session also retains explicit discard IDs independently of this log.
    static func isRetiredUpdate(
        _ original: Command, inverse: Command, sharedText: Bool, now: Date, in tx: any LocalStoreTransaction
    ) throws -> Bool {
        guard original.kind == .update, try tx.syncMetadata(AccountBoundDatabase.encryptionMarker) != nil else {
            return false
        }
        let record = try tx.commandRecord(original.id)
        if record.outcome == .cancelled { return true }
        guard sharedText, record.ops.isEmpty, record.outcome == nil,
            let current = try WriteSafety.current(original.taskID, in: tx),
            let restored = try? inverse.apply(to: current, at: now)
        else { return false }
        return SharedTextApproval.hasSameContent(restored, current)
    }
    #endif

    /// `true` when undoing `command` may drop its ops: they are all still unsent (never
    /// handed to the network, not refused), and no later op of the same task (for a
    /// reminder or comment command: of the same reminder or comment) writes one of its
    /// fields (for a create, an added reminder or an added comment: no later op of it at
    /// all), so dropping them cannot leave the server with a different value than the
    /// device.
    private static func canCancel(_ command: Command, in tx: any LocalStoreTransaction) throws -> Bool {
        let ops = try tx.pendingOps(.command(command.id), limit: nil)
        guard let last = ops.map(\.sequence).max(),
            ops.allSatisfy({ $0.attempts == 0 && $0.status == .pending })
        else { return false }
        let fields = Set(ops.map(\.field))
        let entity =
            command.reminderID.map(EntityRef.reminder) ?? command.commentID.map(EntityRef.comment)
            ?? .task(command.taskID)
        let later = try tx.pendingOps(.entity(entity), limit: nil).filter { $0.sequence > last }
        if command.kind == .create || command.kind == .addReminder || command.kind == .addComment {
            return later.isEmpty
        }
        return !later.contains { fields.contains($0.field) }
    }
}

/// One performance of a command for all callers with its ID
/// (``LiveRepository/performOnce(_:start:)``). The work runs in a task of its own, so that
/// no single caller's cancellation cancels it for the others; it is cancelled once every
/// waiter was.
final class CommandRun: Sendable {
    private struct Waiters {
        var count = 0
        /// Every waiter was cancelled, and the work with them: no one can join any more.
        var isAbandoned = false
    }

    private let task: Task<Bool, any Error>
    private let waiters = Mutex(Waiters())

    init(_ task: Task<Bool, any Error>) {
        self.task = task
    }

    /// The waiters that were not cancelled.
    var waiterCount: Int { waiters.withLock { $0.count } }

    /// Counts the caller as a waiter, before it waits (``wait()``); `false` once the run
    /// was abandoned.
    func join() -> Bool {
        waiters.withLock { waiters in
            guard !waiters.isAbandoned else { return false }
            waiters.count += 1
            return true
        }
    }

    /// The work's result, for a caller that joined. Cancelling the caller does not end the
    /// wait; when it was the last waiter, it cancels the work.
    func wait() async throws -> Bool {
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            leave()
        }
    }

    /// Returns once the work has ended, whatever its result.
    func end() async {
        _ = await task.result
    }

    private func leave() {
        let isAbandoned = waiters.withLock { waiters in
            waiters.count -= 1
            if waiters.count == 0 { waiters.isAbandoned = true }
            return waiters.isAbandoned
        }
        if isAbandoned { task.cancel() }
    }
}

/// The latest outbox summary and activity, combined into a status once both are known.
/// A status equal to the last one returned is not returned again.
private final class StatusParts: Sendable {
    private struct Parts {
        var summary: OutboxSummary?
        var isOffline: Bool?
        var lastError: AppError?
        var lastSent: RepositoryStatus?
    }

    private let parts = Mutex(Parts())

    func set(_ summary: OutboxSummary) -> RepositoryStatus? {
        parts.withLock { parts in
            parts.summary = summary
            return Self.next(&parts)
        }
    }

    func set(isOffline: Bool, lastError: AppError?) -> RepositoryStatus? {
        parts.withLock { parts in
            parts.isOffline = isOffline
            parts.lastError = lastError
            return Self.next(&parts)
        }
    }

    private static func next(_ parts: inout Parts) -> RepositoryStatus? {
        guard let summary = parts.summary, let isOffline = parts.isOffline else { return nil }
        let status = RepositoryStatus(
            isOffline: isOffline, pendingChangeCount: summary.pendingChangeCount,
            failedChangeCount: summary.failedChangeCount, lastSyncedAt: summary.lastSyncedAt,
            lastError: parts.lastError)
        guard status != parts.lastSent else { return nil }
        parts.lastSent = status
        return status
    }
}
