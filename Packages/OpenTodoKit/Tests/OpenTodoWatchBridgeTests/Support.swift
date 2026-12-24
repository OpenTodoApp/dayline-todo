import Foundation
import OpenTodoModel
import OpenTodoRepository
import Synchronization
@testable import OpenTodoWatchBridge

/// Records what the bridge hands to WatchConnectivity.
final class FakeTransport: WatchTransport {
    enum Channel: Hashable, Sendable {
        case latest, transfer, now
    }

    private struct State {
        var isReachable = true
        var latestResult = WatchHandoff.accepted
        var notTaken: [WatchEnvelope] = []
        var sent: [(channel: Channel, envelope: WatchEnvelope)] = []
    }

    private let state = Mutex(State())

    init(isReachable: Bool = true) {
        state.withLock { $0.isReachable = isReachable }
    }

    var isReachable: Bool { state.withLock { $0.isReachable } }

    func setReachable(_ reachable: Bool) {
        state.withLock { $0.isReachable = reachable }
    }

    /// What `updateLatest` answers from now on: `.skipped` for no Watch app to send to,
    /// `.failed` for an update WatchConnectivity refuses. Only an accepted one is recorded
    /// as sent.
    func setLatestResult(_ result: WatchHandoff) {
        state.withLock { $0.latestResult = result }
    }

    /// The application-context updates that were skipped or refused, in order.
    var notTaken: [WatchEnvelope] { state.withLock { $0.notTaken } }

    func updateLatest(_ envelope: WatchEnvelope) -> WatchHandoff {
        state.withLock { state in
            if state.latestResult == .accepted {
                state.sent.append((.latest, envelope))
            } else {
                state.notTaken.append(envelope)
            }
            return state.latestResult
        }
    }
    func transfer(_ envelope: WatchEnvelope) { record(.transfer, envelope) }
    func sendNow(_ envelope: WatchEnvelope) { record(.now, envelope) }

    private func record(_ channel: Channel, _ envelope: WatchEnvelope) {
        state.withLock { $0.sent.append((channel, envelope)) }
    }

    func clear() {
        state.withLock { $0.sent.removeAll() }
    }

    /// Everything sent since the last call, in order, and forgets it.
    func drain() -> [(channel: Channel, envelope: WatchEnvelope)] {
        state.withLock { state in
            defer { state.sent.removeAll() }
            return state.sent
        }
    }

    /// Acks sent through `channel`, in order.
    func acks(_ channel: Channel = .transfer) -> [Ack] {
        state.withLock { $0.sent }.filter { $0.channel == channel }.compactMap { sent in
            if case let .ack(ack) = sent.envelope.decode() { return ack }
            return nil
        }
    }

    /// The stages acked for one command through the queued channel, in order.
    func stages(of id: CommandID) -> [Ack.Stage] {
        acks().filter { $0.id == id }.map(\.stage)
    }

    /// Snapshots published as application context, in order.
    var snapshots: [TodaySnapshot] {
        state.withLock { $0.sent }.filter { $0.channel == .latest }.compactMap { sent in
            if case let .snapshot(snapshot) = sent.envelope.decode() { return snapshot }
            return nil
        }
    }
}

/// A Repository stand-in with scripted results.
final class FakePort: Sendable {
    private struct State {
        var performed: [Command] = []
        var shown: [CommandID: ShownTask] = [:]
        var failures: [CommandID: any Error & Sendable] = [:]
        var progress: [CommandID: CommandProgress] = [:]
        var hidden: Set<TaskID> = []
        var asked: [Set<TaskID>] = []
        var whileAsked: (@Sendable () -> Void)?
    }

    private let state = Mutex(State())

    var performed: [Command] { state.withLock { $0.performed } }
    var performedIDs: [CommandID] { performed.map(\.id) }
    /// The row that the performed command `id` was made on.
    func shown(_ id: CommandID) -> ShownTask? { state.withLock { $0.shown[id] } }

    /// `perform` of `id` throws `error` (until cleared with `nil`).
    func fail(_ id: CommandID, with error: (any Error & Sendable)?) {
        state.withLock { $0.failures[id] = error }
    }

    func setProgress(_ progress: CommandProgress?, of id: CommandID) {
        state.withLock { $0.progress[id] = progress }
    }

    /// A server restore takes `tasks` out of sight (issue #81).
    func hide(_ tasks: Set<TaskID>) {
        state.withLock { $0.hidden = tasks }
    }

    /// What happens while the answer about a server restore is on its way.
    func whileAskedAboutHidden(_ action: @escaping @Sendable () -> Void) {
        state.withLock { $0.whileAsked = action }
    }

    /// The tasks the bridge asked about, whether a restore hid them.
    var askedAboutHidden: [Set<TaskID>] { state.withLock { $0.asked } }

    var port: PhoneWatchBridge.Port {
        PhoneWatchBridge.Port(
            perform: { command, shown in
                try self.state.withLock { state in
                    if let failure = state.failures[command.id] { throw failure }
                    state.performed.append(command)
                    state.shown[command.id] = shown
                    return command.id
                }
            },
            progress: { id, _ in self.state.withLock { $0.progress[id] } },
            hiddenByRestore: { tasks in
                let (hidden, meanwhile) = self.state.withLock { state in
                    state.asked.append(tasks)
                    return (state.hidden.intersection(tasks), state.whileAsked)
                }
                meanwhile?()
                return hidden
            }
        )
    }
}

/// What the iPhone app wires for `FixtureRepository` (App/iOS/WatchLink).
func fixturePort(_ repository: FixtureRepository) -> PhoneWatchBridge.Port {
    PhoneWatchBridge.Port(
        perform: { command, _ in try await repository.perform(command) },
        progress: { commandID, taskID in
            let queued = await repository.pendingCommands().contains { $0.id == commandID }
            return CommandProgress(isQueued: queued, taskState: await repository.task(taskID)?.syncState)
        },
        isRepeating: { await repository.task($0)?.isRecurring ?? false }
    )
}

/// An envelope as the Watch would send it.
func commandsEnvelope(_ commands: WatchCommand...) -> WatchEnvelope {
    let tagged = commands.map { command -> WatchCommand in
        guard command.accountKey == nil else { return command }
        switch command.payload {
        case let .task(task) where command.kind == .complete:
            return .complete(
                task, id: command.id, issuedAt: command.issuedAt, accountKey: fixtureAccountKey, shown: command.shown,
                namesake: command.namesake)
        case let .task(task):
            return .uncomplete(
                task, id: command.id, issuedAt: command.issuedAt, accountKey: fixtureAccountKey, shown: command.shown,
                namesake: command.namesake)
        case let .dictation(task, title):
            return .createFromDictation(
                title: title, taskID: task, id: command.id, issuedAt: command.issuedAt, accountKey: fixtureAccountKey,
                recognised: command.recognised)
        }
    }
    return try! WatchEnvelope.commands(tagged)
}

let fixtureAccountKey = "fixture-account"

enum TestFailure: Error, Hashable {
    case diskFull
}

/// Fixed times around the fixtures' reference date (Wednesday 11 March 2026, 11:00 Berlin).
enum Times {
    static let now = Date(timeIntervalSince1970: 1_773_223_200)
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }()
    static let today = CalendarDay(year: 2026, month: 3, day: 11)

    static func at(_ seconds: TimeInterval) -> Date {
        now.addingTimeInterval(seconds)
    }
}

/// Invented tasks; no real content.
enum Tasks {
    static func task(_ name: String, due: Due?, completedAt: Date? = nil) -> TaskItem {
        TaskItem(
            id: TaskID("task-\(name)"), title: "Task \(name)", due: due, completedAt: completedAt,
            createdAt: Times.at(-86_400))
    }

    static let overdue = task("overdue", due: .allDay(Times.today.adding(days: -2)))
    static let today = task("today", due: .allDay(Times.today))
    static let timed = task("timed", due: .floating(Times.today, hour: 15))
    static let tomorrow = task("tomorrow", due: .allDay(Times.today.adding(days: 1)))
    static let inbox = task("inbox", due: nil)

    static var all: [TaskItem] { [overdue, today, timed, tomorrow, inbox] }

    static var buckets: TodayBuckets {
        TodayBucketing.buckets(for: all, now: Times.now, calendar: Times.calendar)
    }
}

/// A clock tests can move.
final class TestClock: Sendable {
    private let value = Mutex(Times.now)

    var now: Date { value.withLock { $0 } }

    func advance(by seconds: TimeInterval) {
        value.withLock { $0 = $0.addingTimeInterval(seconds) }
    }

    var closure: @Sendable () -> Date { { self.now } }
}
