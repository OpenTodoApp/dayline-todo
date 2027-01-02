import Foundation
import OpenTodoExtensionBridge
import OpenTodoModel
import OpenTodoRepository

/// Keeps the lists a widget can be set to (issue #128, ``SharedWidgetLists``) in step with the open
/// account, next to ``SharedTodayPublisher`` and under its conditions: `AppExtensionLink` starts it only
/// for an account whose Today list the folder gets with its titles, so never for an encrypted one.
///
/// - **When:** right away, then at most once per ``Timing/interval`` while a widget shows a list, and
///   once per ``Timing/idleInterval`` while none does. The lists nobody shows are kept as well, so a
///   widget that is set to one of them has something to show while the app does not run.
/// - **Reloads:** `onChange` asks WidgetKit to draw again only when a list changed that a widget shows.
///   Without such a widget nothing is ever reloaded because of a list.
/// - **After Today:** the folder takes the lists only while its Today state shows the same account. A
///   write that is refused because that state is still to come is made once it is there
///   (``todayWritten()``).
public actor WidgetListsPublisher {
    public struct Timing: Sendable {
        public var interval: TimeInterval
        public var idleInterval: TimeInterval
        /// Waiting; throws when cancelled.
        public var sleep: @Sendable (TimeInterval) async throws -> Void

        public init(
            interval: TimeInterval = 2, idleInterval: TimeInterval = 60,
            sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
        ) {
            self.interval = interval
            self.idleInterval = idleInterval
            self.sleep = sleep
        }
    }

    private let container: SharedContainer
    private let account: SharedAccount
    private let repository: any Repository
    private let dayStartMinutes: @Sendable () -> Int?
    private let calendar: Calendar
    private let timing: Timing
    private let now: @Sendable () -> Date
    private let workspaceName: @Sendable (Workspace) -> String
    private let shown: @Sendable () async -> Set<WidgetListID>?
    private let onChange: @Sendable () -> Void

    private var pending: Task<Void, Never>?
    /// The writes asked for and not over yet, in order. The first one runs, each other one waits for
    /// the one before it.
    private var writes: [Task<Void, Never>] = []
    private var retryingWrite = false
    private var isStopped = false
    /// The folder does not show this account's Today yet.
    private var waitsForToday = false

    /// - Parameters:
    ///   - repository: the account's own repository, not one scoped to a workspace.
    ///   - dayStartMinutes: as for ``SharedTodayPublisher``.
    ///   - workspaceName: a workspace's name as the app shows it.
    ///   - shown: the lists that widgets on this device are set to; `nil` when that can't be told.
    ///   - onChange: called after a list changed that a widget shows (reload the widgets).
    public init(
        container: SharedContainer, account: SharedAccount, repository: any Repository,
        dayStartMinutes: @escaping @Sendable () -> Int? = { nil }, calendar: Calendar = .autoupdatingCurrent,
        timing: Timing = Timing(), now: @escaping @Sendable () -> Date = { Date() },
        workspaceName: @escaping @Sendable (Workspace) -> String = \.name,
        shown: @escaping @Sendable () async -> Set<WidgetListID>?, onChange: @escaping @Sendable () -> Void
    ) {
        self.container = container
        self.account = account
        self.repository = repository
        self.dayStartMinutes = dayStartMinutes
        self.calendar = calendar
        self.timing = timing
        self.now = now
        self.workspaceName = workspaceName
        self.shown = shown
        self.onChange = onChange
    }

    /// Writes the lists now and after every change of what they are made of, until cancelled.
    public func run() async {
        guard !isStopped, !Task.isCancelled else { return }
        // Subscribe before reading. Only the value streams replay their current state. Consume
        // it before the read so a change during the read stays buffered on that same stream.
        let tasks = repository.reminderChanges()
        let sections = repository.sectionChanges()
        let days = repository.dayChanges()
        let projects = repository.listedProjects()
        let workspaces = repository.workspaces()
        let filter = OthersTasksFilter.updates(of: repository)
        await Self.consumeInitial(projects)
        await Self.consumeInitial(workspaces)
        await Self.consumeInitial(filter)
        guard !isStopped, !Task.isCancelled else { return }
        await publishNow()
        await withTaskGroup(of: Void.self) { group in
            follow(tasks, in: &group)
            follow(sections, in: &group)
            follow(days, in: &group)
            // A restore can change only the owner mark, leaving all project and task rows identical.
            follow(projects, in: &group)
            follow(workspaces, in: &group)
            follow(filter, in: &group)
            await group.waitForAll()
        }
        pending?.cancel()
        pending = nil
    }

    private static func consumeInitial<Value: Sendable>(_ values: AsyncStream<Value>) async {
        var iterator = values.makeAsyncIterator()
        _ = await iterator.next()
    }

    private func follow<Value: Sendable>(_ changes: AsyncStream<Value>, in group: inout TaskGroup<Void>) {
        group.addTask {
            for await _ in changes { await self.changed() }
        }
    }

    /// Writes nothing more. As with ``SharedTodayPublisher/stop()``, the app waits for it before the
    /// folder is given to the next account.
    public func stop() {
        isStopped = true
        pending?.cancel()
        pending = nil
        writes.first?.cancel()
    }

    /// The folder shows this account's Today now: a write that was refused before is made.
    public func todayWritten() async {
        guard waitsForToday else { return }
        await publishNow()
    }

    /// Writes the lists now when a change waits for its turn (the app leaves the screen).
    public func publishPending() async {
        // A write already reading the repository, or queued behind one that is, no longer
        // has a timer. Keep the caller's background time until the last one finishes. Today
        // may also have become available before its separate notification reaches this actor.
        while let last = writes.last { await last.value }
        guard !Task.isCancelled, !isStopped, pending != nil || waitsForToday else { return }
        await publishNow()
    }

    /// Writes the lists as they are now, without waiting (after a background sync).
    public func publishNow() async {
        pending?.cancel()
        pending = nil
        let previous = writes.last
        let task = Task {
            await previous?.value
            if !self.isStopped { await self.publish() }
            // Before the task ends, so who waited for it never finds it again.
            self.writes.removeFirst()
        }
        // Queued before anything else runs here: the change it writes has no timer any more, so
        // `publishPending()` has to find the write even while an earlier one is still running.
        writes.append(task)
        await task.value
    }

    private func changed(afterRepeatedFailure: Bool = false) {
        guard !isStopped, pending == nil else { return }
        let (timing, shown) = (self.timing, self.shown)
        pending = Task {
            let isShown =
                afterRepeatedFailure ? false : await shown()?.contains { $0.account == self.account.id } ?? true
            do {
                try await timing.sleep(isShown ? timing.interval : timing.idleInterval)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await self.publishNow()
        }
    }

    private func publish() async {
        let shown = await self.shown().map { lists in
            Set(lists.lazy.filter { $0.account == self.account.id }.map(\.place))
        }
        let lists = await WidgetListsReader.read(
            repository, account: account, shown: shown ?? [], dayStartMinutes: dayStartMinutes(), calendar: calendar,
            now: now, workspaceName: workspaceName)
        guard !isStopped else { return }
        guard let lists else { return changed() }
        do {
            let changes = try container.writeWidgetLists(lists)
            retryingWrite = false
            waitsForToday = false
            if shown.map({ !changes.isDisjoint(with: $0) }) ?? !changes.isEmpty { onChange() }
        } catch SharedContainerError.accountSignedOut, SharedContainerError.contentWithheld {
            // A signed-out or encrypted account's publisher is stopped by then.
            retryingWrite = false
            waitsForToday = true
        } catch {
            // Retry a brief interruption promptly. A locked or full folder should not
            // make us read every project every two seconds for the rest of the session.
            changed(afterRepeatedFailure: retryingWrite)
            retryingWrite = true
        }
    }
}
