import Foundation
import OpenTodoModel
import Synchronization

/// The iPhone side of the Watch bridge (docs/architecture.md, "Watch").
///
/// - **Intake.** Watch commands arrive as batches in Watch order. Each is turned into a
///   normal ``Command`` with the same ID and performed on the iPhone's Repository, so
///   there is no second sync path. Batches are processed one at a time, in arrival
///   order, and a batch stops at the first command that could not be stored (the Watch
///   sends it, and everything after it, again).
/// - **Dedupe.** A command ID taken in before, also before a restart (the ledger is kept
///   in a ``WatchBridgeStorage``), is not performed again; the Watch gets the current
///   ack instead. Should the ledger be lost, the Repository's own dedupe applies, and a
///   repeated dictation is recognised by its task ID. A dictated task can also come again
///   under a new command ID, when the Watch could not tell whether this account has it (audit
///   2): the ledger finds it by its task ID, does not perform it again, and the new ID reports
///   the progress of the command the Repository performed (``PhoneCommandLedger/Entry/progressID``).
/// - **Occurrences** (issue #10). A repeating task keeps its ID when it moves on, so a change to
///   one names the date the Watch showed (``WatchCommand/shown``). It is for that occurrence only:
///   once the series stands on another date, the Repository refuses the completion
///   (`CommandError.occurrenceMoved`), and the Watch gets `rejected`.
/// - **Another task with the same ID** (issue #81). A change can wait on the Watch while the server
///   is restored, and another project's task can have the ID by then. The rows of such a task are
///   marked (``TodaySnapshot/setNamesakes(_:)``), and a change goes to ``Port/perform`` with the
///   mark of its row. One made on the other task's row is refused, and the Watch gets `rejected`.
/// - **Acks.** `received` once the Repository stored the command (never before); then
///   `synced` only when ``Port/progress`` reports the server's confirmation, or `failed`
///   / `rejected`. Acks go through the queued channel and, when reachable, also as an
///   immediate message.
/// - **Snapshot.** Today and the days after it (``TodayAhead``), sorted at the time of
///   sending, plus Today's tasks completed today (from
///   the Repository's "completed today" query, so completions made on the iPhone or the
///   Mac count too, and from the Watch's own commands until the query shows them) and
///   the IDs of applied Watch commands, go to the Watch as application context when the
///   content changes, at most once per ``Timing/snapshotInterval``. Only a snapshot the
///   transport reports as ``WatchHandoff/accepted`` counts as sent (issue #405). Each
///   carries the next number of the app's ``WatchSnapshotSequence``. A Watch that asks
///   (``WatchSnapshotRequest``) gets it again even if unchanged, at once when reachable.
/// - **Lists** (issue #97). The Inbox, the next seven days and the favorite projects
///   (``WatchListSource``) go along in the same snapshot (``TodaySnapshot/lists``), so they are
///   always of its account. The first snapshot, and the one after a change to a listed task,
///   waits for them up to ``Timing/bucketsTimeout``.
/// - **Account** (issue #149). One bridge serves one account. Its snapshots carry the
///   account's opaque key (``TodaySnapshot/accountKey``), and a Watch command tagged with
///   another account's key is never performed, acked or recorded: the bridge publishes its
///   snapshot again instead, so the Watch learns which account is open and drops the
///   command. After ``close()`` (sign-out, account switch) it sends nothing more.
public actor PhoneWatchBridge {
    /// What the bridge needs from the iPhone's Repository.
    public struct Port: Sendable {
        /// `Repository.perform(_:)` for a change made on that row of the Watch: it throws when
        /// another task has the ID now (`LiveRepository.performFromWatch(_:for:)`, issue #81).
        public var perform: @Sendable (Command, ShownTask) async throws -> CommandID
        /// How far a performed command got, or `nil` when the repository cannot tell.
        /// The Watch then stays at "Sent to iPhone": the bridge never reports "Synced"
        /// without the server's confirmation.
        public var progress: @Sendable (_ command: CommandID, _ task: TaskID) async -> CommandProgress?
        /// Whether the task as stored now repeats, for a change whose row did not say
        /// (``WatchCommand/Shown/isRepeating``): made on a snapshot from an older iPhone app, or
        /// before the task got its rule. A command is not performed while this throws; the Watch
        /// sends it again.
        public var isRepeating: @Sendable (TaskID) async throws -> Bool
        /// The account's day start in minutes after midnight, as the Repository applies it
        /// to its Today list (`LiveRepository.dayStartMinutes`), read for every snapshot
        /// (``TodaySnapshot/dayStartMinutes``); `nil` when the repository has none, and the
        /// Watch's day turns at midnight. A changed day start restarts the Repository's
        /// Today stream, so a snapshot with the new value follows.
        public var dayStartMinutes: @Sendable () -> Int?
        /// Those of the tasks that a server restore took out of sight (issue #81,
        /// `LiveRepository.tasksHiddenByRestore(among:)`). The bridge keeps rows that the Watch
        /// completed today itself, so it has to ask; the lists follow the Repository.
        public var hiddenByRestore: @Sendable (Set<TaskID>) async -> Set<TaskID>

        public init(
            perform: @escaping @Sendable (Command, ShownTask) async throws -> CommandID,
            progress: @escaping @Sendable (_ command: CommandID, _ task: TaskID) async -> CommandProgress?,
            isRepeating: @escaping @Sendable (TaskID) async throws -> Bool = { _ in false },
            dayStartMinutes: @escaping @Sendable () -> Int? = { nil },
            hiddenByRestore: @escaping @Sendable (Set<TaskID>) async -> Set<TaskID> = { _ in [] }
        ) {
            self.perform = perform
            self.progress = progress
            self.isRepeating = isRepeating
            self.dayStartMinutes = dayStartMinutes
            self.hiddenByRestore = hiddenByRestore
        }

        /// A port on a repository with a per-command sync state (issue #75): `progress` is
        /// ``CommandProgress/init(_:)`` of `commandSyncState`, and `nil` when that read
        /// fails.
        public init(
            perform: @escaping @Sendable (Command, ShownTask) async throws -> CommandID,
            commandSyncState: @escaping @Sendable (CommandID) async throws -> CommandSyncState,
            isRepeating: @escaping @Sendable (TaskID) async throws -> Bool = { _ in false },
            dayStartMinutes: @escaping @Sendable () -> Int? = { nil },
            hiddenByRestore: @escaping @Sendable (Set<TaskID>) async -> Set<TaskID> = { _ in [] }
        ) {
            self.init(
                perform: perform,
                progress: { command, _ in
                    guard let state = try? await commandSyncState(command) else { return nil }
                    return CommandProgress(state)
                },
                isRepeating: isRepeating,
                dayStartMinutes: dayStartMinutes,
                hiddenByRestore: hiddenByRestore)
        }
    }

    /// Timing of snapshot publishing.
    public struct Timing: Sendable {
        /// The shortest time between two application-context updates.
        public var snapshotInterval: TimeInterval
        /// After taking in Watch commands, how long to wait for the Repository's next
        /// Today update before publishing anyway, so a snapshot does not list a command
        /// as applied while still showing the Today list from before it.
        public var bucketsTimeout: TimeInterval
        /// Waiting; throws when cancelled.
        public var sleep: @Sendable (TimeInterval) async throws -> Void

        public init(
            snapshotInterval: TimeInterval = 1,
            bucketsTimeout: TimeInterval = 2,
            sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
                try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
            }
        ) {
            self.snapshotInterval = snapshotInterval
            self.bucketsTimeout = bucketsTimeout
            self.sleep = sleep
        }

        /// No throttling and no waiting (tests).
        public static let immediate = Timing(snapshotInterval: 0, bucketsTimeout: 0, sleep: { _ in })

        /// How long to wait before publishing: the rest of the throttle interval, or,
        /// while a Today update is awaited, the rest of the timeout if that is longer.
        func publishDelay(now: Date, lastPublishedAt: Date?, awaitingBucketsSince: Date?) -> TimeInterval {
            var delay: TimeInterval = 0
            if let lastPublishedAt {
                delay = max(0, snapshotInterval - now.timeIntervalSince(lastPublishedAt))
            }
            if let awaitingBucketsSince {
                delay = max(delay, bucketsTimeout - now.timeIntervalSince(awaitingBucketsSince))
            }
            return delay
        }
    }

    private let transport: any WatchTransport
    private let storage: any WatchBridgeStorage
    private let port: Port
    /// The account this bridge serves. A missing key allows snapshots only.
    public nonisolated let accountKey: String?
    private let calendar: Calendar
    private let now: @Sendable () -> Date
    private let timing: Timing
    private let sequence: WatchSnapshotSequence
    /// The accounts signed in on the iPhone, read for every snapshot.
    private let enrolledAccounts: @Sendable () -> [String]?

    private var ledger: PhoneCommandLedger
    private var intakeChain: Task<Void, Never>?

    private var isRefreshing = false
    private var refreshAgain = false

    /// The Repository's latest list.
    private enum Latest {
        /// Today and the days after it; what Today is now follows from the clock.
        case ahead(TodayAhead)
        /// Today as it was sorted when it was reported, nothing about the days after it.
        case buckets(TodayBuckets)
    }
    private var latest: Latest?
    /// The Watch asked for a snapshot: the next one also goes as an immediate message.
    private var isSnapshotRequested = false
    /// Today rows completed from the Watch, until the task shows up open again or the day
    /// ends. In memory only: after a restart such rows come from ``completedToday`` alone.
    private var completedFromWatch: [TaskID: TodaySnapshot.Item] = [:]
    /// The Repository's tasks completed today, if it reports them (issue #75).
    private var completedToday: [TaskItem] = []
    /// Set when commands were applied and the Repository's Today update is still due.
    private var awaitingBucketsSince: Date?
    /// The lists next to Today, once known (issue #97).
    private var listSource: WatchListSource?
    /// Rows of those lists completed from the Watch, as ``completedFromWatch``.
    private var completedInLists: [TaskID: WatchListRow] = [:]
    /// Set while a first or a changed ``listSource`` is still due.
    private var awaitingListsSince: Date?
    /// What the changes just applied will do to the lists. Each list comes on its own, so the
    /// first one that arrives may be from before the change in another.
    private var awaitedInLists: [TaskID: AwaitedListChange] = [:]

    private enum AwaitedListChange {
        /// This open row goes, or changes (a repeating task moves on).
        case leaves(TaskItem)
        case joins

        func isDone(_ rows: [TaskItem]) -> Bool {
            switch self {
            case let .leaves(old): !rows.contains(old)
            case .joins: !rows.isEmpty
            }
        }
    }
    private var lastPublishedAt: Date?
    private var publishTask: Task<Void, Never>?

    /// Whether the Watch app speaks this build's schema, from its latest message.
    public private(set) var peerCompatibility: WatchPeerCompatibility = .unknown
    /// The snapshot WatchConnectivity most recently took. One that was skipped or refused
    /// is not kept, so the same content goes out again at the next occasion (issue #405).
    public private(set) var lastPublished: TodaySnapshot?
    /// When WatchConnectivity last took a snapshot ("Last sent" in Settings › Apple
    /// Watch); `nil` before the first one. ``republish()`` keeps it.
    public private(set) var lastSentAt: Date?
    /// What became of the snapshot most recently handed to the transport; `nil` before
    /// the first one.
    public private(set) var lastHandoff: WatchHandoff?
    /// `false` after the last ledger save failed (kept in memory, saved again next time).
    public private(set) var isLedgerPersisted = true
    private let closed = Mutex(false)

    /// - Parameter enrolledAccounts: the keys of the accounts signed in on the iPhone
    ///   (``TodaySnapshot/enrolledAccountKeys``); `nil` when the app did not say. After a change
    ///   call ``republish()``.
    public init(
        transport: any WatchTransport,
        storage: any WatchBridgeStorage,
        port: Port,
        accountKey: String? = nil,
        calendar: Calendar = .autoupdatingCurrent,
        timing: Timing = Timing(),
        sequence: WatchSnapshotSequence = WatchSnapshotSequence(),
        enrolledAccounts: @escaping @Sendable () -> [String]? = { nil },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.transport = transport
        self.enrolledAccounts = enrolledAccounts
        self.sequence = sequence
        self.storage = storage
        self.port = port
        self.accountKey = accountKey.flatMap { $0.isEmpty ? nil : $0 }
        self.calendar = calendar
        self.timing = timing
        self.now = now
        var ledger = storage.loadValue(PhoneCommandLedger.self) ?? PhoneCommandLedger()
        ledger.prune(now: now())
        self.ledger = ledger
    }

    /// Runs until cancelled: publishes Today updates, and re-checks the progress of
    /// outstanding commands at the start and on every Repository status change.
    public func run(today: AsyncStream<TodayAhead>, statusChanges: AsyncStream<Void>) async {
        await run(today: today, completedToday: nil, statusChanges: statusChanges)
    }

    /// ``run(today:statusChanges:)``, also publishing the Repository's tasks completed
    /// today (`Repository.completedToday()`), so completions made on the iPhone or the Mac
    /// stay visible on the Watch.
    public func run(
        today: AsyncStream<TodayAhead>, completedToday: AsyncStream<[TaskItem]>?, statusChanges: AsyncStream<Void>,
        lists: AsyncStream<WatchListSource>? = nil
    ) async {
        // Without this wait a relaunched iPhone app would first take the lists off the Watch.
        if lists != nil, listSource == nil { awaitingListsSince = now() }
        await refreshProgress()
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await ahead in today { await self.todayChanged(ahead) }
            }
            if let completedToday {
                group.addTask {
                    for await tasks in completedToday { await self.completedTodayChanged(tasks) }
                }
            }
            if let lists {
                group.addTask {
                    for await source in lists { await self.listsChanged(source) }
                }
            }
            group.addTask {
                for await _ in statusChanges { await self.refreshProgress() }
            }
        }
        publishTask?.cancel()
        publishTask = nil
    }

    /// Stops for good (the account signed out, or another one is about to open): no
    /// snapshot, ack, ledger write or command intake from now on, also from work already
    /// under way. Synchronous, and it waits for a send in progress, so whatever the caller
    /// sends next (the signed-out snapshot, the next account's) is the last word.
    public nonisolated func close() {
        closed.withLock { $0 = true }
    }

    /// `true` after ``close()``.
    public nonisolated var isClosed: Bool {
        closed.withLock { $0 }
    }

    /// Hands something to the transport unless closed, under the same lock as ``close()``.
    private func unlessClosed(_ send: () -> Void) -> Bool {
        closed.withLock { isClosed in
            guard !isClosed else { return false }
            send()
            return true
        }
    }

    // MARK: - Intake

    /// Handles a message from the Watch (`didReceiveUserInfo`, `didReceiveMessage`).
    /// Returns once its commands were processed. Commands for another account are
    /// dropped and answered with this account's snapshot.
    public func receive(_ envelope: WatchEnvelope) async {
        guard !isClosed else { return }
        let inbound = envelope.decode()
        peerCompatibility = peerCompatibility.updated(by: inbound)
        // Snapshots and acks only go the other way; anything else is not for us.
        if case .incompatible = inbound { republish() }
        if case .snapshotRequest = inbound {
            isSnapshotRequested = true
            republish()
        }
        guard let accountKey, case let .commands(received) = inbound, !received.isEmpty else { return }
        let commands = received.filter { $0.belongs(toAccount: accountKey) }
        if commands.count < received.count { republish() }
        guard !commands.isEmpty else { return }
        let previous = intakeChain
        let job = Task {
            await previous?.value
            await self.process(commands)
        }
        intakeChain = job
        await job.value
    }

    /// The IDs of every Watch command taken in, oldest first (tests, diagnostics).
    public var knownCommandIDs: [CommandID] { ledger.entries.map(\.commandID) }

    /// Performs a batch in order. Stops at the first command that could not be stored,
    /// so a later command never overtakes an earlier one.
    private func process(_ commands: [WatchCommand]) async {
        var appliedAny = false
        defer {
            if appliedAny { commandsApplied() }
        }
        for command in commands {
            guard !isClosed, isLedgerPersisted || persistLedger() else { return }
            if let known = ledger.entry(command.id) {
                // A repeated delivery or a status query: tell the Watch where it stands.
                send(known.ack)
                continue
            }
            if command.kind == .createFromDictation, let earlier = ledger.dictation(of: command.taskID) {
                // The same dictated task under a new delivery ID (audit 2): this account took it
                // in before. Not performed again; the new ID follows the earlier one's progress.
                ledger.record(
                    PhoneCommandLedger.Entry(
                        commandID: command.id, taskID: command.taskID, kind: command.kind, issuedAt: command.issuedAt,
                        receivedAt: now(), stage: earlier.stage, progressID: earlier.trackedID))
                guard persistLedger() else { return }
                if let entry = ledger.entry(command.id) { send(entry.ack) }
                continue
            }
            let stage: PhoneCommandLedger.Stage
            let result = await perform(command)
            // Closed meanwhile (signed out): the account's ledger is being deleted.
            guard !isClosed else { return }
            switch result {
            case .stored:
                stage = .received
            case let .refused(reason):
                stage = .rejected(reason: reason)
            case .notStored:
                return
            }
            // No suspension from here to the ack: `received` is on its way before any
            // progress check can send `synced`.
            ledger.record(
                PhoneCommandLedger.Entry(
                    commandID: command.id, taskID: command.taskID, kind: command.kind, issuedAt: command.issuedAt,
                    receivedAt: now(), stage: stage))
            let saved = persistLedger()
            if saved, let entry = ledger.entry(command.id) { send(entry.ack) }
            if stage == .received {
                noteApplied(command)
                appliedAny = true
            }
            guard saved else { return }
        }
        await refreshProgress()
    }

    private enum PerformResult: Equatable {
        case stored
        case refused(reason: String)
        /// Not stored (for example the database could not be written). Not acked; the
        /// Watch sends it again.
        case notStored
    }

    /// Turns a Watch command into a ``Command`` with the same ID and performs it.
    private func perform(_ watchCommand: WatchCommand) async -> PerformResult {
        let command: Command
        switch watchCommand.payload {
        case let .task(taskID) where watchCommand.kind == .complete:
            let occurrence: CalendarDay?
            do {
                occurrence = try await self.occurrence(of: watchCommand)
            } catch {
                return .notStored
            }
            // Closed while the task was read: nothing more is performed for this account.
            guard !isClosed else { return .notStored }
            command = .complete(
                id: watchCommand.id, taskID: taskID, completedAt: watchCommand.issuedAt, occurrence: occurrence)
        case let .task(taskID) where completedRecord(of: taskID) != nil:
            // A repeating task the Watch completed moved on to its next occurrence; the
            // server wrote a completed record of today's (issue #221). Reopening it on
            // the Watch reopens that record, as unchecking it in a list does.
            guard let record = reopenedOccurrence(of: taskID, on: watchCommand.shown?.due),
                let completedAt = record.completedAt
            else { return .refused(reason: "invalid") }
            command = .uncomplete(id: watchCommand.id, taskID: record.id, previouslyCompletedAt: completedAt)
        case let .task(taskID):
            // The completion time is only the inverse's data (for undo on the iPhone);
            // the Watch does not know it for tasks completed elsewhere.
            let completedAt =
                completedFromWatch[taskID]?.completedAt ?? ledger.lastCompletion(of: taskID) ?? watchCommand.issuedAt
            command = .uncomplete(id: watchCommand.id, taskID: taskID, previouslyCompletedAt: completedAt)
        case let .dictation(taskID, title):
            // The date and time the Watch read from the dictated words, with the title
            // without them (issue #350); every word as the title without one.
            let recognised = watchCommand.recognised
            let draft = TaskDraft(title: recognised?.title ?? title, due: recognised?.due)
            guard draft.canSave else { return .refused(reason: "invalid") }
            command = .create(
                id: watchCommand.id, task: TaskItem(draft: draft, id: taskID, createdAt: watchCommand.issuedAt))
        }
        do {
            // The row's task: reopening an occurrence is about its record.
            _ = try await port.perform(command, ShownTask(watchCommand.taskID, namesake: watchCommand.namesake))
            return .stored
        } catch let refusal as WatchCommandRefusal {
            return .refused(reason: refusal.reason)
        } catch let error as CommandError {
            switch error {
            case .taskAlreadyExists where watchCommand.kind == .createFromDictation:
                // The task ID was generated on the Watch for this command: an earlier
                // delivery already created it.
                return .stored
            case .taskNotFound:
                return .refused(reason: "not_found")
            default:
                return .refused(reason: "invalid")
            }
        } catch {
            return .notStored
        }
    }

    /// The occurrence a completion is for (`Command.occurrence`): the date its row showed, when
    /// that was a repeating task's or the task repeats now. `nil` for a task that does not
    /// repeat, whose due date may change without making the completion wrong, and for a Watch app
    /// that does not send the date.
    private func occurrence(of command: WatchCommand) async throws -> CalendarDay? {
        guard let shown = command.shown else { return nil }
        if shown.isRepeating == true { return shown.due }
        return try await port.isRepeating(command.taskID) ? shown.due : nil
    }

    /// Keeps a Today row that the Watch completed in the snapshot, completed, for the
    /// rest of the day. The series may have moved on by now: its next occurrence is never the
    /// row that was completed (``WatchCommand/concerns(_:)``).
    private func noteApplied(_ command: WatchCommand) {
        noteAppliedToLists(command)
        switch command.kind {
        case .complete:
            let current =
                buckets(at: now()).flatMap { buckets in
                    buckets.all.first { $0.id == command.taskID }.map {
                        TodaySnapshot.Item(
                            $0, isOverdue: buckets.overdue.contains($0), isEvening: buckets.evening.contains($0))
                    }
                }.flatMap { command.concerns($0) ? $0 : nil } ?? lastPublished?.items.first(where: command.concerns)
            guard var item = current else { return }
            item.isCompleted = true
            item.completedAt = command.issuedAt
            item.namesake = command.namesake
            completedFromWatch[command.taskID] = item
        case .uncomplete:
            completedFromWatch[command.taskID] = nil
        case .createFromDictation:
            break
        }
    }

    /// The same for the lists next to Today. A change to a listed task makes the next snapshot
    /// wait for the lists that show it, so the row does not turn back for a moment.
    private func noteAppliedToLists(_ command: WatchCommand) {
        let id = command.taskID
        switch command.kind {
        case .complete:
            guard let listSource, let task = listSource.rows(of: id).first else { return }
            let places = listSource.places(of: id, after: today(at: now()))
            var item = TodaySnapshot.Item(task, isOverdue: false)
            guard !places.isEmpty, command.concerns(item) else { return }
            item.isCompleted = true
            item.completedAt = command.issuedAt
            item.namesake = command.namesake
            completedInLists[id] = WatchListRow(item: item, places: places)
            awaitChange(.leaves(task), of: id)
        case .uncomplete:
            if completedInLists.removeValue(forKey: id) != nil { awaitChange(.joins, of: id) }
        case .createFromDictation:
            if listSource != nil { awaitChange(.joins, of: id) }
        }
    }

    private func awaitChange(_ change: AwaitedListChange, of id: TaskID) {
        awaitedInLists[id] = change
        awaitingListsSince = now()
    }

    // MARK: - Progress

    /// Asks the Repository about every outstanding command and acks what changed.
    /// Concurrent calls are folded into one more pass of the running call.
    public func refreshProgress() async {
        if isRefreshing {
            refreshAgain = true
            return
        }
        isRefreshing = true
        repeat {
            refreshAgain = false
            for entry in ledger.outstanding {
                guard let progress = await port.progress(entry.trackedID, entry.taskID) else { continue }
                apply(progress, to: entry.commandID)
            }
            await dropHiddenByRestore()
        } while refreshAgain
        isRefreshing = false
    }

    /// Rows completed on the Watch today whose task a server restore took out of sight (issue
    /// #81): nothing else would take them off before the day ends. The next snapshot is without
    /// them. The Watch shows its last one until it gets that.
    private func dropHiddenByRestore() async {
        let kept = Set(completedFromWatch.keys).union(completedInLists.keys)
        guard !kept.isEmpty, !isClosed else { return }
        let hidden = await port.hiddenByRestore(kept)
        guard !hidden.isEmpty, !isClosed else { return }
        for id in hidden {
            completedFromWatch[id] = nil
            completedInLists[id] = nil
        }
        schedulePublish()
    }

    private func apply(_ progress: CommandProgress, to id: CommandID) {
        guard !isClosed, let entry = ledger.entry(id), !entry.stage.isFinal else { return }
        let next: PhoneCommandLedger.Stage
        switch progress {
        case .pending:
            // Back from failed after a retry: the Watch keeps "Not synced" until synced.
            guard entry.stage != .received else { return }
            next = .received
        case .synced:
            next = .synced
        case let .failed(error):
            guard entry.stage != .failed(error) else { return }
            next = .failed(error)
        case let .rejected(reason):
            next = .rejected(reason: reason)
        }
        let before = ledger
        ledger.setStage(next, of: id)
        guard persistLedger() else {
            ledger = before
            return
        }
        if next != .received, let updated = ledger.entry(id) {
            send(updated.ack)
        }
    }

    // MARK: - Snapshot

    /// A new list of Today and the days after it from the Repository.
    public func todayChanged(_ ahead: TodayAhead) {
        todayChanged(.ahead(ahead))
    }

    /// A new Today list from the Repository, without the days after it.
    public func todayChanged(_ buckets: TodayBuckets) {
        todayChanged(.buckets(buckets))
    }

    private func todayChanged(_ new: Latest) {
        latest = new
        awaitingBucketsSince = nil
        schedulePublish()
    }

    /// New lists next to Today from the Repository (issue #97).
    public func listsChanged(_ source: WatchListSource) {
        guard source != listSource else { return }
        listSource = source
        awaitedInLists = awaitedInLists.filter { !$1.isDone(source.rows(of: $0)) }
        if awaitedInLists.isEmpty { awaitingListsSince = nil }
        schedulePublish()
    }

    private func today(at date: Date) -> CalendarDay {
        dayContext(at: date).context.today
    }

    /// The account's day at `date` with the day start the Repository applies now
    /// (``Port/dayStartMinutes``), read once, so the buckets, the completed rows and the day
    /// start the snapshot carries all follow the same one; `minutes` is that day start as
    /// the port gave it (`nil` when the repository has none).
    private func dayContext(at date: Date) -> (context: DayContext, minutes: Int?) {
        let minutes = port.dayStartMinutes()
        return (DayContext(at: date, calendar: calendar, dayStartMinutes: minutes ?? 0), minutes)
    }

    /// Today at `date`. From ``TodayAhead`` by the clock, so it is right also when the app
    /// was suspended since the list came, and the day turned.
    private func buckets(at date: Date) -> TodayBuckets? {
        buckets(at: date, in: dayContext(at: date).context)
    }

    /// Today at `date` on the account's day of `context`.
    private func buckets(at date: Date, in context: DayContext) -> TodayBuckets? {
        switch latest {
        case let .ahead(ahead): ahead.buckets(now: context.accountTime(date), calendar: calendar)
        case let .buckets(buckets): buckets
        case nil: nil
        }
    }

    /// A new "completed today" list from the Repository (most recently completed first).
    public func completedTodayChanged(_ tasks: [TaskItem]) {
        completedToday = tasks
        schedulePublish()
    }

    /// Publishes the current snapshot again, even if unchanged (the Watch app was
    /// installed, another Watch was paired, Send Today Now).
    ///
    /// Returns what became of it when it went out at once (``WatchHandoff``), so Send Today Now
    /// says "sent" only for a snapshot WatchConnectivity took (audit G-9). `nil` when nothing
    /// went out now: no Today from the Repository yet, the bridge is closed, or Watch commands
    /// were just applied and the snapshot waits for the Repository's Today
    /// (``Timing/bucketsTimeout``).
    @discardableResult
    public func republish() -> WatchHandoff? {
        lastPublished = nil
        lastPublishedAt = nil
        return schedulePublish()
    }

    private func commandsApplied() {
        awaitingBucketsSince = now()
        schedulePublish()
    }

    private var publishGeneration = 0

    /// Publishes now or after the throttle. Returns the handoff of a snapshot that went out
    /// at once, `nil` otherwise.
    @discardableResult
    private func schedulePublish() -> WatchHandoff? {
        guard !isClosed, latest != nil else { return nil }
        let delay = timing.publishDelay(
            now: now(), lastPublishedAt: lastPublishedAt,
            awaitingBucketsSince: [awaitingBucketsSince, awaitingListsSince].compactMap(\.self).max())
        publishGeneration += 1
        publishTask?.cancel()
        publishTask = nil
        guard delay > 0 else {
            return publishNow()
        }
        let generation = publishGeneration
        let sleep = timing.sleep
        publishTask = Task {
            do {
                try await sleep(delay)
            } catch {
                return
            }
            self.publishScheduled(generation)
        }
        return nil
    }

    private func publishScheduled(_ generation: Int) {
        guard generation == publishGeneration else { return }
        publishTask = nil
        // Not coming, or not changed by the command: what is known goes out.
        awaitingListsSince = nil
        awaitedInLists = [:]
        publishNow()
    }

    /// Hands the current snapshot to the transport and returns what became of it; `nil` when
    /// nothing was handed over (closed, no Today yet, or unchanged since it was taken).
    @discardableResult
    private func publishNow() -> WatchHandoff? {
        guard !isClosed, var snapshot = makeSnapshot() else { return nil }
        snapshot.setEnrolledAccounts(enrolledAccounts())
        if let lastPublished, lastPublished.hasSameContent(as: snapshot) { return nil }
        snapshot.order = sequence.next()
        guard let envelope = try? WatchEnvelope.snapshot(snapshot) else { return nil }
        var handoff = WatchHandoff.skipped
        let isRequested = isSnapshotRequested
        guard unlessClosed({
            handoff = transport.updateLatest(envelope)
            // The application context may take its time; the Watch waits for this one.
            if isRequested, transport.isReachable { transport.sendNow(envelope) }
        }) else { return nil }
        isSnapshotRequested = false
        lastHandoff = handoff
        // The throttle counts every attempt; the content and "Last sent" only what
        // WatchConnectivity took. A skipped or refused snapshot is not remembered, so the
        // next Today update, activation or "Send Today Now" sends it again even if nothing
        // changed.
        lastPublishedAt = now()
        guard handoff == .accepted else { return handoff }
        lastPublished = snapshot
        lastSentAt = lastPublishedAt
        return handoff
    }

    private func makeSnapshot() -> TodaySnapshot? {
        let date = now()
        // "Today" is the account's day, which turns at its day start (as the Repository's
        // Today list and the Watch's re-bucketing); one reading of the day start for all of it.
        let (context, dayStartMinutes) = dayContext(at: date)
        guard let latest, let buckets = buckets(at: date, in: context) else { return nil }
        let today = context.today
        let isToday: @Sendable (TodaySnapshot.Item) -> Bool = { item in
            item.completedAt.map { context.day(of: $0) == today } ?? false
        }
        // A repeating task the Watch completed shows as the record the server wrote for
        // today's occurrence (issue #221), not as the series, which moved on.
        completedFromWatch = completedFromWatch.filter { isToday($1) && completedRecord(of: $0) == nil }
        // The Repository's completions win over the Watch's own copy of the same task.
        var completedByID = completedFromWatch
        for item in TodaySnapshot.completedItems(
            of: completedToday, now: context.accountTime(date), calendar: calendar)
        where isToday(item) {
            completedByID[item.id] = item
        }
        // An open row wins: the task was reopened on the iPhone (or the Today list is
        // from just before the completion). The most recent completions fit.
        let open = Set(buckets.all.map(\.id))
        let completed = completedByID.values
            .filter { !open.contains($0.id) }
            .sorted { ($0.completedAt ?? .distantPast, $0.id) < ($1.completedAt ?? .distantPast, $1.id) }
            .suffix(TodaySnapshot.maximumCompletedItemCount)
        let applied = ledger.entries.filter { entry in
            if case .rejected = entry.stage { return false }
            return true
        }
        let appliedIDs = applied.suffix(TodaySnapshot.maximumAppliedCommandCount).map(\.commandID)
        var snapshot: TodaySnapshot
        switch latest {
        case let .ahead(ahead):
            snapshot = TodaySnapshot(
                at: date, ahead: ahead, calendar: calendar, completed: Array(completed), appliedCommandIDs: appliedIDs,
                dayStartMinutes: dayStartMinutes, accountKey: accountKey)
        case .buckets:
            snapshot = TodaySnapshot(
                generatedAt: date, buckets: buckets, completed: Array(completed), appliedCommandIDs: appliedIDs,
                dayStartMinutes: dayStartMinutes, accountKey: accountKey)
        }
        completedInLists = completedInLists.filter { isToday($1.item) }
        snapshot.setLists(
            listSource.map { WatchLists(source: $0, today: today, completed: Array(completedInLists.values)) })
        if case let .ahead(ahead) = latest { snapshot.setNamesakes(ahead.namesakes) }
        return snapshot
    }

    /// The most recently completed record of the repeating task `seriesID` among the
    /// Repository's tasks completed today, or `nil` (also for a task that does not repeat).
    private func completedRecord(of seriesID: TaskID) -> TaskItem? {
        Self.latest(completedToday.filter { $0.serverFacts.seriesID == seriesID })
    }

    /// What "Mark as not done" on the repeating task `seriesID` reopens: its record of the date
    /// `day` the Watch showed, or the series itself when it ended on that date. Several
    /// occurrences can be completed on one day, and only the one shown was meant. Without a date
    /// (an older Watch app) the most recently completed record. `nil`: nothing to reopen.
    private func reopenedOccurrence(of seriesID: TaskID, on day: CalendarDay?) -> TaskItem? {
        guard let day else { return completedRecord(of: seriesID) }
        return Self.latest(
            completedToday.filter {
                ($0.id == seriesID || $0.serverFacts.seriesID == seriesID)
                    && ($0.serverFacts.occurrenceDate ?? $0.due?.date) == day
            })
    }

    private static func latest(_ tasks: [TaskItem]) -> TaskItem? {
        tasks.filter { $0.isCompleted && !$0.isDeleted }
            .max { ($0.completedAt ?? .distantPast) < ($1.completedAt ?? .distantPast) }
    }

    // MARK: - Sending

    private func send(_ ack: Ack) {
        guard let envelope = try? WatchEnvelope.ack(ack) else { return }
        _ = unlessClosed {
            transport.transfer(envelope)
            if transport.isReachable { transport.sendNow(envelope) }
        }
    }

    @discardableResult
    private func persistLedger() -> Bool {
        var pruned = ledger
        pruned.prune(now: now())
        // A sign-out must not race a write that recreates the deleted account folder.
        guard unlessClosed({ isLedgerPersisted = storage.saveValue(pruned) }) else { return false }
        if isLedgerPersisted { ledger = pruned }
        return isLedgerPersisted
    }
}

extension TodaySnapshot {
    /// The tasks among `completed`, a Repository's tasks completed today, that belong on the
    /// Watch's Today list: those that would be in Today, This Evening or Overdue if they were
    /// still open (a completed Inbox task without a date never was). `now` is already moved back
    /// by the day start.
    static func completedItems(of completed: [TaskItem], now: Date, calendar: Calendar) -> [Item] {
        completed.compactMap { task in
            var open = task
            open.completedAt = nil
            guard let group = TodayBucketing.todayGroup(for: open, now: now, calendar: calendar) else { return nil }
            return Item(task, isOverdue: group == .overdue, isEvening: group == .evening)
        }
    }
}
