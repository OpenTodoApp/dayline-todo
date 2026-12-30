import Foundation
import OpenTodoModel
import Synchronization
@testable import OpenTodoFeatures

/// A fixed "now" for the reminder tests: 2026-12-08 10:00 UTC.
let reminderNow = Date(timeIntervalSince1970: 1_796_724_000)

extension Date {
    /// `self` plus whole minutes.
    func adding(minutes: Double) -> Date { addingTimeInterval(minutes * 60) }
    /// `self` plus whole days.
    func adding(days: Double) -> Date { addingTimeInterval(days * 86_400) }
}

func reminderTask(
    _ id: String, title: String? = nil, projectID: ProjectID? = nil, completed: Bool = false, deleted: Bool = false
) -> TaskItem {
    TaskItem(
        id: TaskID(id), title: title ?? "Task \(id)",
        completedAt: completed ? reminderNow.adding(minutes: -5) : nil,
        deletedAt: deleted ? reminderNow.adding(minutes: -5) : nil,
        projectID: projectID, createdAt: reminderNow.adding(days: -1))
}

func timeReminder(
    _ id: String, task: String, kind: ReminderKind? = .absolute, fireAt: Date?, offset: Int? = nil,
    dismissedAt: Date? = nil, deliveredAt: Date? = nil, deleted: Bool = false
) -> Reminder {
    Reminder(
        id: ReminderID(id), taskID: TaskID(task), kind: kind, offsetMinutes: offset, fireAt: fireAt,
        deliveredAt: deliveredAt, dismissedAt: dismissedAt, createdAt: reminderNow.adding(days: -1),
        deletedAt: deleted ? reminderNow.adding(minutes: -1) : nil)
}

/// A notification centre in memory: what is pending and delivered, every call, and the
/// permission with the answer to the system's question.
final class FakeNotificationCenter: ReminderNotificationCenter {
    struct State {
        var pending: [String: PendingReminderNotification] = [:]
        /// Pending snoozed notifications by identifier (issue #336).
        var snoozes: [String: SnoozedReminderRequest] = [:]
        /// Delivered notifications by identifier, with their task when known.
        var delivered: [String: TaskRef?] = [:]
        /// What the delivered ones were made from, when known.
        var deliveredRequests: [String: ReminderNotificationRequest] = [:]
        /// The user info of the delivered ones, when known.
        var deliveredInfo: [String: [String: String]] = [:]
        /// The delivered ones that are neither a reminder nor a snooze. As with the system's
        /// centre, removing reminders leaves them alone.
        var deliveredOthers: Set<String> = []
        var calls: [String] = []
        /// The system adds no notification of these reminders, and says nothing about it.
        var refused: Set<ReminderID> = []
        var authorization: ReminderAuthorization = .authorized
        var answer = true
        var requests = 0
        /// Time Sensitive is off for the app in the system Settings (issue #44).
        var timeSensitiveTurnedOff = false
    }

    let state = Mutex(State())
    /// Awaited before a snooze is added, as the system takes its time.
    let beforeSnooze = Mutex<(@Sendable () async -> Void)?>(nil)
    /// Awaited before every reminder notification is removed.
    let beforeRemoveAll = Mutex<(@Sendable () async -> Void)?>(nil)

    init(authorization: ReminderAuthorization = .authorized, answer: Bool = true) {
        state.withLock { state in
            state.authorization = authorization
            state.answer = answer
        }
    }

    var pendingRequests: [ReminderNotificationRequest] {
        state.withLock { $0.pending.values.compactMap(\.request) }.sorted { $0.fireAt < $1.fireAt }
    }

    var calls: [String] { state.withLock { $0.calls } }
    var permissionRequests: Int { state.withLock { $0.requests } }

    func setPending(_ notifications: [PendingReminderNotification]) {
        state.withLock { state in
            for notification in notifications { state.pending[notification.identifier] = notification }
        }
    }

    /// What an earlier build scheduled (Dayline 1.0): the identifiers name no account.
    func setEarlier(_ requests: [ReminderNotificationRequest] = [], snoozes: [SnoozedReminderRequest] = []) {
        state.withLock { state in
            for request in requests {
                state.pending[request.localIdentifier] = PendingReminderNotification(
                    identifier: request.localIdentifier, request: request)
            }
            for snooze in snoozes { state.snoozes[snooze.localIdentifier] = snooze }
        }
    }

    /// What an earlier build delivered.
    func deliverEarlier(_ request: ReminderNotificationRequest) {
        state.withLock { state in
            state.delivered[request.localIdentifier] = .some(request.taskRef)
            state.deliveredRequests[request.localIdentifier] = request
        }
    }

    /// The identifiers of everything pending, snoozes included.
    var pendingIdentifiers: [String] {
        state.withLock { Array($0.pending.keys) + Array($0.snoozes.keys) }.sorted()
    }

    /// Moves them as the app's centre does. Without permission the system adds nothing.
    func adoptEarlierReminders() async -> Bool {
        state.withLock { state in
            var pending: [(identifier: String, userInfo: [AnyHashable: Any])] = []
            for (identifier, notification) in state.pending {
                pending.append((identifier: identifier, userInfo: notification.request?.userInfo ?? [:]))
            }
            for (identifier, snooze) in state.snoozes {
                pending.append((identifier: identifier, userInfo: snooze.userInfo))
            }
            let adoption = EarlierReminderAdoption(pending, at: reminderNow)
            var isDone = !adoption.leavesSome
            for step in adoption.steps {
                if !step.isScheduled {
                    guard state.authorization == .authorized else {
                        isDone = false
                        continue
                    }
                    if let request = state.pending[step.earlierIdentifier]?.request {
                        state.pending[step.identifier] = PendingReminderNotification(request)
                    }
                    if let snooze = state.snoozes[step.earlierIdentifier] { state.snoozes[step.identifier] = snooze }
                }
                state.pending[step.earlierIdentifier] = nil
                state.snoozes[step.earlierIdentifier] = nil
                state.calls.append("adopt \(step.identifier)")
            }
            return isDone
        }
    }

    func deliver(_ identifier: String) {
        state.withLock { $0.delivered[identifier] = .some(nil) }
    }

    /// Delivers a notification of any kind: a follow-up, a team or a location one.
    func deliver(_ identifier: String, userInfo: [String: String]) {
        state.withLock { state in
            state.delivered[identifier] = .some(nil)
            state.deliveredInfo[identifier] = userInfo
            state.deliveredOthers.insert(identifier)
        }
    }

    /// Delivers `request`: it leaves the pending notifications.
    func deliver(_ request: ReminderNotificationRequest) {
        state.withLock { state in
            state.pending[request.identifier] = nil
            state.delivered[request.identifier] = .some(request.taskRef)
            state.deliveredRequests[request.identifier] = request
            state.deliveredInfo[request.identifier] = request.userInfo
        }
    }

    var delivered: Set<String> { state.withLock { Set($0.delivered.keys) } }

    /// The pending snoozed notifications, earliest first.
    var snoozes: [SnoozedReminderRequest] {
        state.withLock { Array($0.snoozes.values) }.sorted { $0.fireAt < $1.fireAt }
    }

    /// Delivers a snoozed notification: it leaves the pending ones.
    func deliver(_ snooze: SnoozedReminderRequest) {
        state.withLock { state in
            state.snoozes[snooze.identifier] = nil
            state.delivered[snooze.identifier] = .some(snooze.reminder.taskRef)
            state.deliveredRequests[snooze.identifier] = snooze.reminder
            state.deliveredInfo[snooze.identifier] = snooze.userInfo
        }
    }

    func setAuthorization(_ value: ReminderAuthorization) {
        state.withLock { $0.authorization = value }
    }

    func setTimeSensitiveTurnedOff(_ value: Bool) {
        state.withLock { $0.timeSensitiveTurnedOff = value }
    }

    func pendingReminders() async -> [PendingReminderNotification] {
        state.withLock { state in
            state.calls.append("pending")
            return state.pending.values.sorted { $0.identifier < $1.identifier }
        }
    }

    func add(_ requests: [ReminderNotificationRequest]) async {
        state.withLock { state in
            state.calls.append("add \(requests.count)")
            for request in requests where !state.refused.contains(request.reminderID) {
                state.pending[request.identifier] = PendingReminderNotification(request)
            }
        }
    }

    func removePending(_ identifiers: [String]) async {
        state.withLock { state in
            state.calls.append("remove \(identifiers.count)")
            for identifier in identifiers {
                state.pending[identifier] = nil
                state.snoozes[identifier] = nil
            }
        }
    }

    func removeAllReminders() async {
        let hold = beforeRemoveAll.withLock { $0 }
        await hold?()
        state.withLock { state in
            state.calls.append("removeAll")
            state.pending = [:]
            state.snoozes = [:]
            let others = state.deliveredOthers
            state.delivered = state.delivered.filter { others.contains($0.key) }
        }
    }

    func removeReminders(unless stays: @Sendable (ReminderNotificationRequest) -> Bool) async {
        let hold = beforeRemoveAll.withLock { $0 }
        await hold?()
        state.withLock { state in
            state.calls.append("removeOthers")
            state.pending = state.pending.filter { $0.value.request.map(stays) ?? false }
            state.snoozes = state.snoozes.filter { stays($0.value.reminder) }
            let (requests, others) = (state.deliveredRequests, state.deliveredOthers)
            state.delivered = state.delivered.filter {
                others.contains($0.key) || requests[$0.key].map(stays) ?? false
            }
        }
    }

    func pendingSnoozes() async -> [SnoozedReminderRequest] {
        state.withLock { $0.snoozes.values.sorted { $0.identifier < $1.identifier } }
    }

    func addSnooze(_ request: SnoozedReminderRequest) async {
        let hold = beforeSnooze.withLock { $0 }
        await hold?()
        state.withLock { state in
            state.calls.append("addSnooze \(request.identifier)")
            state.snoozes[request.identifier] = request
        }
    }

    func removeDelivered(of task: TaskRef) async {
        state.withLock { state in
            state.calls.append("removeDelivered \(task.value.rawValue)")
            state.delivered = state.delivered.filter { $0.value != task }
        }
    }

    func deliveredTaskNotifications() async -> [DeliveredTaskNotification] {
        state.withLock { state in
            state.delivered.keys.sorted().compactMap { identifier in
                DeliveredTaskNotification(identifier: identifier, userInfo: state.deliveredInfo[identifier] ?? [:])
            }
        }
    }

    func removeDelivered(_ identifiers: [String]) async {
        state.withLock { state in
            state.calls.append("removeDelivered \(identifiers.count) by identifier")
            for identifier in identifiers { state.delivered[identifier] = nil }
        }
    }

    func authorization() async -> ReminderAuthorization {
        state.withLock { $0.authorization }
    }

    func isTimeSensitiveTurnedOff() async -> Bool {
        state.withLock { $0.timeSensitiveTurnedOff }
    }

    func requestAuthorization() async -> Bool {
        state.withLock { state in
            state.requests += 1
            guard state.authorization == .notDetermined else { return state.authorization == .authorized }
            state.authorization = state.answer ? .authorized : .denied
            return state.answer
        }
    }
}

/// A reminder source with a snapshot the test sets, counting its reads.
final class FakeReminderSource: ReminderSource {
    private let state: Mutex<(snapshot: ReminderSnapshot, reads: Int, revision: UInt64)>

    private let firstReadGate: AsyncStream<Void>?
    private let moves: ReminderMovePolicy?
    private let protected: ProtectedReminders
    private let changes = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))

    init(
        _ snapshot: ReminderSnapshot = ReminderSnapshot(), firstReadGate: AsyncStream<Void>? = nil,
        moves: ReminderMovePolicy? = nil, protected: ProtectedReminders = .readOnly
    ) {
        state = Mutex((snapshot, 0, 0))
        self.protected = protected
        self.firstReadGate = firstReadGate
        self.moves = moves
    }

    func reminderMovePolicy() async -> ReminderMovePolicy? { moves }

    func protectedReminders() async -> ProtectedReminders { protected }

    var reads: Int { state.withLock { $0.reads } }

    var reminderRevision: UInt64 { state.withLock { $0.revision } }

    func reminderChanges() -> AsyncStream<Void> { changes.stream }

    /// The tasks that can be read, and whether they are open. Any other task's status is
    /// unknown, so its snooze is kept.
    private let readable = Mutex<[TaskID: Bool]>([:])

    /// The task of a snooze is completed or gone.
    func closeForSnooze(_ id: TaskID) { readForSnooze(id, isOpen: false) }

    func readForSnooze(_ id: TaskID, isOpen: Bool) {
        readable.withLock { $0[id] = isOpen }
    }

    func isTaskOpenForSnooze(_ id: TaskID) async -> Bool? {
        readable.withLock { $0[id] }
    }

    func set(_ snapshot: ReminderSnapshot) {
        state.withLock {
            $0.snapshot = snapshot
            $0.revision += 1
        }
        changes.continuation.yield()
    }

    func reminderSnapshot() async -> ReminderSnapshot {
        let (snapshot, reads) = state.withLock { state in
            state.reads += 1
            return (state.snapshot, state.reads)
        }
        if reads == 1, let firstReadGate {
            for await _ in firstReadGate { break }
        }
        return snapshot
    }
}

/// Follow-ups in memory (issue #239): what was posted, and how often they were removed.
final class FakeFollowUpPoster: ReminderFollowUpPoster {
    let state = Mutex<(posted: [ReminderFollowUpRequest], removals: Int)>(([], 0))

    var posted: [ReminderFollowUpRequest] { state.withLock { $0.posted } }
    var removals: Int { state.withLock { $0.removals } }

    func post(_ followUp: ReminderFollowUpRequest) async {
        state.withLock { $0.posted.append(followUp) }
    }

    func removeAllFollowUps() async {
        state.withLock { $0.removals += 1 }
    }
}
