import Foundation
import Observation
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository

/// One line of the notifications bell.
public struct NotificationItem: Identifiable, Hashable, Sendable {
    public enum Content: Hashable, Sendable {
        /// Another member's change, as the system notification says it.
        case team(TeamNotificationRequest)
        /// A reminder whose time has passed.
        case reminder
    }

    /// The identifier of the system notification about the same thing.
    public var id: String
    public var content: Content
    public var taskID: TaskID
    /// The task's current title; `nil` when it is end-to-end encrypted or empty.
    public var title: String?
    public var at: Date
}

/// The notifications bell of one window: team activity (``NotificationInbox``) and the
/// reminders whose time has passed, newest first, with their read marks.
///
/// - **Account:** only the account the app's notifications follow. A window on the demo, the
///   fixtures or another account lists nothing.
/// - **Workspace:** like every list, only tasks of the window's current workspace.
/// - **Access:** every title, comment and name is read from the local copy for each
///   refresh. A task that is deleted or no longer shared with the user is not listed.
/// - **Preferences:** a kind is listed only while its switch in Settings › Notifications is
///   on. The system's permission is not needed: what it kept from appearing is listed here.
/// - **Reminders** follow upstream's rule for a shown reminder (docs/sync.md, "Reminders":
///   its time has passed, it is not dismissed, its task is open; ``ReminderSelection``), so
///   completing the task takes its reminder away.
@Observable
@MainActor
public final class NotificationListModel {
    public enum Filter: Hashable, Sendable, CaseIterable {
        case all
        case unread
    }

    public var filter = Filter.all
    /// The first refresh is done.
    public private(set) var hasLoaded = false
    private var loaded: [NotificationItem] = []

    @ObservationIgnored private let repository: any Repository
    @ObservationIgnored private let owner: RouteOwner
    private let inbox: NotificationInbox
    private let reminders: ReminderSettingsModel
    private let team: TeamNotificationSettingsModel
    @ObservationIgnored private var generation = 0
    /// When the next reminder joins the list.
    @ObservationIgnored private var nextReminder: Date?

    public init(
        lists: TaskLists, inbox: NotificationInbox, reminders: ReminderSettingsModel,
        team: TeamNotificationSettingsModel
    ) {
        repository = lists.repository
        owner = lists.owner
        self.inbox = inbox
        self.reminders = reminders
        self.team = team
    }

    /// Everything listed, newest first; empty as soon as another account is open.
    public var items: [NotificationItem] { account == nil ? [] : loaded }
    public var unreadItems: [NotificationItem] { items.filter(isUnread) }
    public var unreadCount: Int { unreadItems.count }
    /// What ``filter`` shows.
    public var shownItems: [NotificationItem] { filter == .all ? items : unreadItems }
    /// Every switch is off, so nothing can arrive here.
    public var isOff: Bool { !reminders.preferences.isEnabled && !team.preferences.isAnyOn }

    public func isUnread(_ item: NotificationItem) -> Bool { !inbox.isRead(item.id) }

    public func markRead(_ item: NotificationItem) {
        guard account != nil else { return }
        inbox.markRead([item.id: item.at])
    }

    /// Marks what this window lists read (the current workspace's).
    public func markAllRead() {
        inbox.markRead(Dictionary(unreadItems.map { ($0.id, $0.at) }, uniquingKeysWith: { first, _ in first }))
    }

    /// Marks `item` read and returns the task to show, or `nil` when it is gone meanwhile.
    public func open(_ item: NotificationItem) async -> TaskID? {
        guard account != nil else { return nil }
        markRead(item)
        if (try? await repository.currentTask(item.taskID)) != nil, account != nil { return item.taskID }
        await refresh()
        return nil
    }

    /// Keeps the list current until the calling task is cancelled: after a change of the
    /// tasks, the memberships, the workspace, the entries or the switches, and when the next
    /// reminder's time comes.
    public func run() async {
        let (triggers, trigger) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        // Asked for before the first refresh, so no change between the two is missed. Yields
        // on every change of a task, a project or a reminder.
        let changes = repository.reminderChanges()
        let teams = repository.team()
        let scopes = (repository as? WorkspaceScopedRepository)?.scopes()
        let inputs = Observations { [inbox, reminders, team] in
            Inputs(
                account: inbox.account, events: inbox.log.events, reminders: reminders.preferences.isEnabled,
                team: team.preferences)
        }
        trigger.yield()
        await withDiscardingTaskGroup { group in
            group.addTask { for await _ in changes { trigger.yield() } }
            group.addTask { for await _ in teams { trigger.yield() } }
            if let scopes { group.addTask { for await _ in scopes { trigger.yield() } } }
            group.addTask { for await _ in inputs { trigger.yield() } }
            group.addTask { await self.refresh(on: triggers) { trigger.yield() } }
        }
    }

    /// Reads the list again from the local copy.
    public func refresh() async {
        generation += 1
        let current = generation
        guard let account else {
            loaded = []
            nextReminder = nil
            hasLoaded = true
            return
        }
        let now = inbox.now()
        let (items, next) = await read(at: now)
        guard current == generation, account == self.account, !Task.isCancelled else { return }
        loaded = items
        nextReminder = next
        hasLoaded = true
    }

    // MARK: - Private

    private struct Inputs: Equatable, Sendable {
        var account: AccountID?
        var events: [NotificationEvent]
        var reminders: Bool
        var team: TeamNotificationPreferences
    }

    /// The window's account while the inbox follows it.
    private var account: AccountID? {
        guard case let .account(id) = owner, id == inbox.account else { return nil }
        return id
    }

    private func refresh(on triggers: AsyncStream<Void>, again: @escaping @Sendable () -> Void) async {
        var wake: Task<Void, Never>?
        defer { wake?.cancel() }
        for await _ in triggers {
            wake?.cancel()
            await refresh()
            guard let nextReminder else { continue }
            // A day at most: a changed clock is noticed then at the latest.
            let delay = min(max(nextReminder.timeIntervalSince(inbox.now()), 0) + 0.1, 24 * 60 * 60)
            wake = Task {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                again()
            }
        }
    }

    private func read(at now: Date) async -> ([NotificationItem], next: Date?) {
        let events = inbox.log.events.filter { allows($0.kind) }
        var tasks: [TaskID: TaskItem] = [:]
        for id in Set(events.map(\.taskID)) {
            tasks[id] = try? await repository.currentTask(id)
        }
        var due: [DueReminder] = []
        var next: Date?
        if reminders.preferences.isEnabled,
            let snapshot = try? await RepositoryReminderSource(repository: repository).reminderSnapshot()
        {
            let window = NotificationInboxLog.retention
            due = ReminderSelection.select(
                snapshot, now: now.addingTimeInterval(-window), window: window, limit: .max)
            next = ReminderSelection.select(snapshot, now: now, limit: 1).first?.fireAt
            for task in snapshot.tasks { tasks[task.id] = task }
        }
        let shown = await inCurrentWorkspace(Array(tasks.values))
        let team = await Self.first(repository.team()) ?? .none

        var items = due.filter { shown.contains($0.taskID) }.map { reminder in
            NotificationItem(
                id: ReminderNotificationRequest(reminder, showsTitles: false).localIdentifier, content: .reminder,
                taskID: reminder.taskID, title: reminder.taskTitle.flatMap(TeamNotificationRules.readableTitle),
                at: reminder.fireAt)
        }
        var comments: [TaskID: [TaskComment]] = [:]
        for event in events where shown.contains(event.taskID) {
            guard let task = tasks[event.taskID] else { continue }
            var excerpt: String?
            if let commentID = event.commentID {
                if comments[task.id] == nil {
                    comments[task.id] = await Self.first(repository.comments(of: task.id)) ?? []
                }
                // Deleted since: there is nothing left to read.
                guard let comment = comments[task.id]?.first(where: { $0.id == commentID }), !comment.isDeleted
                else { continue }
                excerpt = TeamNotificationRules.excerpt(comment.body)
            }
            let request = TeamNotificationRequest(
                kind: event.kind, taskID: task.id, title: TeamNotificationRules.readableTitle(task.title),
                excerpt: excerpt, at: event.at,
                actorName: team.memberName(of: UserID(event.actorID), in: task.projectID))
            items.append(
                NotificationItem(
                    id: event.id, content: .team(request), taskID: task.id, title: request.title, at: event.at))
        }
        items.sort { $0.at != $1.at ? $0.at > $1.at : $0.id < $1.id }
        return (items, next)
    }

    private func allows(_ kind: TeamNotificationKind) -> Bool {
        switch kind {
        case .assigned: team.preferences.assignedToMe
        case .completed, .reopened: team.preferences.completedOrReopened
        case .commented: team.preferences.comments
        }
    }

    private func inCurrentWorkspace(_ tasks: [TaskItem]) async -> Set<TaskID> {
        guard let scoped = repository as? WorkspaceScopedRepository else { return Set(tasks.map(\.id)) }
        // Waits for the first scope: before it is known, nothing may be shown as everything.
        guard let scope = await Self.first(scoped.scopes()) else { return [] }
        let parents = await ParentResolver(base: scoped.base).parents(of: tasks, in: scope)
        return Set(scope.tasks(tasks, parents: parents).map(\.id))
    }

    private static func first<Value: Sendable>(_ stream: AsyncStream<Value>) async -> Value? {
        for await value in stream { return value }
        return nil
    }
}
