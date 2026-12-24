import Foundation
import OpenTodoModel

/// The iPhone's answers about an open encrypted account (issue #81), while it is unlocked and
/// only when the Watch asks (``ProtectedWatchRequest``).
///
/// - **Nothing is left behind.** The tasks go into the reply to one message and nowhere else: not
///   into the application context or a queued transfer, not into the ledger of Watch commands,
///   not into a field of this type.
/// - **Reopening from a list.** A task the Watch completed stays in its lists, completed, until the
///   unlocked period or the day ends. For that only IDs are kept, in memory and for this period:
///   which tasks, and where the Watch showed them. What such a row says is read again each time.
/// - **Asked every time.** ``Port/status`` is read again after every wait, right before a change
///   is performed and right before the reply goes out, in the same main-actor turn.
/// - **One unlocked period.** ``session`` names it. When the account locks, closes or is replaced
///   (``statusChanged()``, ``close()``), it ends, the Watch is told, and a change made on what it
///   showed is refused (``ProtectedWatchReply/Refusal/ended``).
/// - **One after the other.** Requests are answered in the order they came, so an answer never
///   shows less than the change before it.
/// - **What it does not change.** Repeating tasks, whose occurrences the server completes and
///   cannot read here, and tasks of a shared project, whose members would get unencrypted text
///   without the question Dayline asks in its windows (``Port/allowsChange``).
/// - **The task a row shows.** After a server restore another task can have an earlier one's ID.
///   As for an ordinary account the row is marked then (``TodaySnapshot/setNamesakes(_:)``), and
///   a change goes to ``Port/perform`` with the mark of its row. A mark says nothing of the task.
@MainActor
public final class ProtectedWatchAccess {
    public enum Status: Hashable, Sendable {
        /// Not checked yet, as when a message from the Watch started the app.
        case checking
        /// Locked, paused or blocked.
        case locked
        /// Verified and unlocked, on the repository of ``Port``.
        case unlocked
    }

    /// What the answers are made from. The app connects it to the account's session and
    /// repository (`App/iOS/WatchLink`).
    public struct Port: Sendable {
        /// Where the account stands at this moment.
        public var status: @MainActor @Sendable () -> Status
        /// Waits, for a limited time, while the status is ``Status/checking``.
        public var waitUntilChecked: @MainActor @Sendable () async -> Void
        /// The streams an ordinary account's bridge publishes from
        /// (``PhoneWatchAccountLink/Feeds``). Only the first value of each is read, each time.
        public var today: @MainActor @Sendable () -> AsyncStream<TodayAhead>
        public var completedToday: @MainActor @Sendable () -> AsyncStream<[TaskItem]>
        public var lists: @MainActor @Sendable () -> AsyncStream<WatchListSource>
        /// The task as stored now.
        public var task: @Sendable (TaskID) async throws -> TaskItem?
        /// Whether a change to this task stays in the account: not in a shared project.
        public var allowsChange: @Sendable (TaskItem) async throws -> Bool
        /// ``PhoneWatchBridge/Port/perform``: it throws when another task has the ID of that row
        /// now. A command it has stored before, under the same ID, is not performed again.
        public var perform: @Sendable (Command, ShownTask) async throws -> CommandID
        /// ``PhoneWatchBridge/Port/dayStartMinutes``.
        public var dayStartMinutes: @Sendable () -> Int?

        public init(
            status: @escaping @MainActor @Sendable () -> Status,
            waitUntilChecked: @escaping @MainActor @Sendable () async -> Void = {},
            today: @escaping @MainActor @Sendable () -> AsyncStream<TodayAhead>,
            completedToday: @escaping @MainActor @Sendable () -> AsyncStream<[TaskItem]>,
            lists: @escaping @MainActor @Sendable () -> AsyncStream<WatchListSource>,
            task: @escaping @Sendable (TaskID) async throws -> TaskItem?,
            allowsChange: @escaping @Sendable (TaskItem) async throws -> Bool,
            perform: @escaping @Sendable (Command, ShownTask) async throws -> CommandID,
            dayStartMinutes: @escaping @Sendable () -> Int? = { nil }
        ) {
            self.status = status
            self.waitUntilChecked = waitUntilChecked
            self.today = today
            self.completedToday = completedToday
            self.lists = lists
            self.task = task
            self.allowsChange = allowsChange
            self.perform = perform
            self.dayStartMinutes = dayStartMinutes
        }
    }

    /// How long the Watch may show an answer, from when it asked.
    public static let lifetime: TimeInterval = 60
    /// How long reading one of the lists may take.
    static let readLimit: Duration = .seconds(4)
    /// The most tasks kept in the lists after the Watch completed them. No list shows more than
    /// ``WatchLists/maximumCompletedRowCount`` of them.
    static let maximumCompletedCount = (2 + WatchLists.maximumProjectCount) * WatchLists.maximumCompletedRowCount

    /// The account's key (``TodaySnapshot/accountKey``).
    public let accountKey: String
    /// The current unlocked period; `nil` until the Watch asked during it.
    private(set) var session: String?
    /// Where the rows of the last answer stand in the lists next to Today. IDs only, for
    /// ``session``.
    private var listedPlaces: [TaskID: [WatchListRow.Place]] = [:]
    /// The listed tasks the Watch completed during ``session``, oldest first. IDs only.
    private var completedInLists: [(id: TaskID, places: [WatchListRow.Place])] = []

    private let port: Port
    private let transport: any WatchTransport
    private let calendar: Calendar
    private let now: @Sendable () -> Date
    private let readLimit: Duration
    /// What the Watch was last told, or could see from an answer.
    private var lastStatus: Status
    private var isClosed = false
    private var requests: Task<Void, Never>?

    init(
        accountKey: String, port: Port, transport: any WatchTransport, calendar: Calendar,
        readLimit: Duration = ProtectedWatchAccess.readLimit, now: @escaping @Sendable () -> Date
    ) {
        self.accountKey = accountKey
        self.port = port
        self.transport = transport
        self.calendar = calendar
        self.readLimit = readLimit
        self.now = now
        lastStatus = port.status()
    }

    // MARK: The account's state

    /// Call it with every change of what ``Port/status`` answers. The Watch then drops what it
    /// shows at once, or learns that it may ask.
    public func statusChanged() {
        guard !isClosed else { return }
        let status = port.status()
        guard status != lastStatus else { return }
        lastStatus = status
        if status == .unlocked {
            notify(.available)
        } else {
            endSession()
        }
    }

    /// Stops for good: the account closed, or its repository was replaced.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        endSession()
    }

    /// Tells the Watch only when it can have something of the period that ended.
    private func endSession() {
        guard session != nil else { return }
        session = nil
        listedPlaces = [:]
        completedInLists = []
        notify(.ended)
    }

    private func notify(_ event: ProtectedWatchNotice.Event) {
        // A Watch app that is not in front shows and holds nothing (``ProtectedWatchStore``).
        guard transport.isReachable,
            let envelope = try? WatchEnvelope.protected(
                .notice(ProtectedWatchNotice(accountKey: accountKey, event: event)))
        else { return }
        transport.sendNow(envelope)
    }

    private var isUnlocked: Bool { !isClosed && port.status() == .unlocked }

    /// Whether `session` is still the unlocked period.
    private func isCurrent(_ session: String) -> Bool { isUnlocked && self.session == session }

    /// The unlocked period, begun now if need be; `nil` while there is none.
    private func currentSession() -> String? {
        guard isUnlocked else {
            endSession()
            return nil
        }
        if session == nil { session = UUID().uuidString.lowercased() }
        return session
    }

    // MARK: Requests

    /// Answers `request`, after those before it. `send` is called once, on the main actor, with
    /// no suspension since the last look at the account's state.
    func answer(_ request: ProtectedWatchRequest, send: @escaping @MainActor (ProtectedWatchReply) -> Void) async {
        let previous = requests
        let job = Task {
            await previous?.value
            await self.process(request, send: send)
        }
        requests = job
        await job.value
    }

    private func process(
        _ request: ProtectedWatchRequest, send: @MainActor (ProtectedWatchReply) -> Void
    ) async {
        guard request.accountKey == accountKey, !isClosed else {
            return send(ProtectedWatchReply(request, refusal: .otherAccount))
        }
        await port.waitUntilChecked()
        guard let session = currentSession() else { return send(ProtectedWatchReply(request, refusal: refusal)) }
        var outcome: ProtectedWatchReply.Outcome?
        if let command = request.command {
            // Made on what another period showed, or for another account: never performed.
            guard request.sessionID == session, command.belongs(toAccount: accountKey) else {
                return send(ProtectedWatchReply(request, refusal: .ended))
            }
            outcome = await perform(command, in: session)
            // Not into the next period, when this one ended during the write.
            if outcome == .stored, isCurrent(session) { noteStored(command) }
        }
        let read = await readSnapshot(after: outcome == .stored ? request.command : nil, in: session)
        guard isCurrent(session) else {
            return send(ProtectedWatchReply(request, refusal: isUnlocked ? .ended : refusal, outcome: outcome))
        }
        guard let snapshot = read else {
            return send(ProtectedWatchReply(request, refusal: .unavailable, outcome: outcome))
        }
        listedPlaces = snapshot.lists?.places ?? [:]
        send(
            ProtectedWatchReply(
                request,
                content: ProtectedWatchReply.Content(
                    sessionID: session, validFor: Self.lifetime, snapshot: snapshot),
                outcome: outcome))
    }

    /// Why there is no unlocked period now.
    private var refusal: ProtectedWatchReply.Refusal {
        if isClosed { return .otherAccount }
        return port.status() == .checking ? .checking : .locked
    }

    // MARK: Changes

    private func perform(_ watchCommand: WatchCommand, in session: String) async -> ProtectedWatchReply.Outcome {
        let command: Command
        do {
            switch watchCommand.payload {
            case let .dictation(taskID, title):
                let recognised = watchCommand.recognised
                let draft = TaskDraft(title: recognised?.title ?? title, due: recognised?.due)
                guard draft.canSave else { return .refused }
                // The Watch made the task ID for this task: an earlier delivery created it.
                if let created = try await port.task(taskID) { return created.isDeleted ? .refused : .stored }
                command = .create(
                    id: watchCommand.id,
                    task: TaskItem(draft: draft, id: taskID, createdAt: watchCommand.issuedAt))
            case let .task(taskID):
                guard let task = try await port.task(taskID), !task.isDeleted, !task.isRecurring,
                    task.serverFacts.seriesID == nil, watchCommand.shown?.isRepeating != true,
                    try await port.allowsChange(task)
                else { return .refused }
                switch (watchCommand.kind, task.completedAt) {
                case (.complete, nil):
                    command = .complete(
                        id: watchCommand.id, taskID: taskID, completedAt: watchCommand.issuedAt, occurrence: nil)
                case let (.uncomplete, completedAt?):
                    command = .uncomplete(id: watchCommand.id, taskID: taskID, previouslyCompletedAt: completedAt)
                default:
                    // As the user wants it already: an answer that got lost, or another device.
                    return .stored
                }
            }
            // The last look before the write. The reads above can take a moment.
            guard isCurrent(session) else { return .notStored }
            _ = try await port.perform(command, ShownTask(watchCommand.taskID, namesake: watchCommand.namesake))
            return .stored
        } catch is CommandError {
            return .refused
        } catch is WatchCommandRefusal {
            return .refused
        } catch {
            return .notStored
        }
    }

    /// A listed task the Watch completed stays where it was, so that it can be reopened there, as
    /// an ordinary account's does (``PhoneWatchBridge``).
    private func noteStored(_ command: WatchCommand) {
        let id = command.taskID
        switch command.kind {
        case .complete:
            guard let places = listedPlaces[id] else { return }
            completedInLists.removeAll { $0.id == id }
            completedInLists.append((id, places))
            completedInLists.removeFirst(max(0, completedInLists.count - Self.maximumCompletedCount))
        case .uncomplete:
            completedInLists.removeAll { $0.id == id }
        case .createFromDictation:
            break
        }
    }

    // MARK: Reading

    /// Today and the lists as they are now; `nil` when Today cannot be read in time. The lists'
    /// first value can be from just before `change`, which was stored a moment ago.
    private func readSnapshot(after change: WatchCommand?, in session: String) async -> TodaySnapshot? {
        guard isUnlocked else { return nil }
        let (todayStream, completedStream, listsStream) = (port.today(), port.completedToday(), port.lists())
        let limit = readLimit
        async let firstToday = Self.first(of: todayStream, within: limit)
        async let firstCompleted = Self.first(of: completedStream, within: limit)
        async let firstLists = Self.first(of: listsStream, within: limit)
        let (ahead, done, source) = await (firstToday, firstCompleted, firstLists)
        guard let today = ahead else { return nil }
        let date = now()
        let minutes = port.dayStartMinutes()
        let context = DayContext(at: date, calendar: calendar, dayStartMinutes: minutes ?? 0)
        let accountNow = context.accountTime(date)
        let open = Set(today.buckets(now: accountNow, calendar: calendar).all.map(\.id))
        let completedItems = TodaySnapshot.completedItems(of: done ?? [], now: accountNow, calendar: calendar)
            .filter { item in
                !open.contains(item.id) && item.completedAt.map { context.day(of: $0) == context.today } == true
            }
            .sorted { ($0.completedAt ?? .distantPast, $0.id) < ($1.completedAt ?? .distantPast, $1.id) }
            .suffix(TodaySnapshot.maximumCompletedItemCount)
        var snapshot = TodaySnapshot(
            at: date, ahead: today, calendar: calendar, completed: Array(completedItems), dayStartMinutes: minutes,
            accountKey: accountKey)
        // Shown for a minute: the days ahead have no use, so they do not leave the iPhone.
        snapshot.ahead = nil
        snapshot.coveredThrough = nil
        if var lists = source {
            switch change?.kind {
            case .complete?: lists = lists.without(change?.taskID)
            case .uncomplete?: lists = await adding(reopened: change?.taskID, to: lists)
            case .createFromDictation?, nil: break
            }
            let completed = await completedRows(on: context, in: session)
            snapshot.setLists(WatchLists(source: lists, today: context.today, completed: completed))
        }
        snapshot.setNamesakes(today.namesakes)
        return snapshot
    }

    /// The rows of ``completedInLists`` as their tasks are stored now. Without those reopened or
    /// deleted since, and those of an earlier day.
    private func completedRows(on context: DayContext, in session: String) async -> [WatchListRow] {
        var rows: [WatchListRow] = []
        for (id, places) in completedInLists {
            let stored = try? await port.task(id)
            // Asked after every read, as before the reply.
            guard isCurrent(session) else { return [] }
            guard let task = stored, !task.isDeleted, let completedAt = task.completedAt,
                context.day(of: completedAt) == context.today
            else { continue }
            rows.append(WatchListRow(item: TodaySnapshot.Item(task, isOverdue: false), places: places))
        }
        return rows
    }

    /// `lists` with the task the Watch has just reopened where the Watch showed it, when they are
    /// from before the change. Otherwise its row would go for a moment.
    private func adding(reopened id: TaskID?, to lists: WatchListSource) async -> WatchListSource {
        guard let id, let places = listedPlaces[id], lists.rows(of: id).isEmpty,
            let task = try? await port.task(id), !task.isCompleted, !task.isDeleted
        else { return lists }
        return lists.adding(task, at: places)
    }

    /// The first value of `stream`; `nil` when it ends without one or `limit` passes.
    private nonisolated static func first<Value: Sendable>(
        of stream: AsyncStream<Value>, within limit: Duration
    ) async -> Value? {
        await withTaskGroup(of: Value?.self) { group in
            group.addTask {
                for await value in stream { return value }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: limit)
                return nil
            }
            let value = await group.next()
            group.cancelAll()
            return value ?? nil
        }
    }
}

extension WatchListSource {
    /// The lists without the open rows of the task `id`.
    fileprivate func without(_ id: TaskID?) -> WatchListSource {
        guard let id else { return self }
        var result = self
        result.inbox.removeAll { $0.id == id }
        for index in result.upcoming.indices { result.upcoming[index].tasks.removeAll { $0.id == id } }
        for index in result.projects.indices { result.projects[index].tasks.removeAll { $0.id == id } }
        return result
    }

    /// The lists with the open row `task` at `places`, after the others there.
    fileprivate func adding(_ task: TaskItem, at places: [WatchListRow.Place]) -> WatchListSource {
        var result = self
        for place in places {
            switch place.list {
            case .inbox:
                result.inbox.append(task)
            case .upcoming:
                guard let day = place.day else { continue }
                if let index = result.upcoming.firstIndex(where: { $0.day == day }) {
                    result.upcoming[index].tasks.append(task)
                } else {
                    let next = result.upcoming.firstIndex { $0.day > day } ?? result.upcoming.endIndex
                    result.upcoming.insert(UpcomingDay(day: day, tasks: [task]), at: next)
                }
            case let .project(id):
                guard let index = result.projects.firstIndex(where: { $0.id == id }) else { continue }
                result.projects[index].tasks.append(task)
            }
        }
        return result
    }
}
