import Foundation
import OpenTodoCredentials
@testable import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import OpenTodoSync
import Testing

private let local = AccountID(rawValue: "local-1")
private let me = "account-me"
private let other = "account-other"
private let everyKind = TeamNotificationPreferences(assignedToMe: true, completedOrReopened: true, comments: true)

private func event(
    _ kind: TeamNotificationKind = .assigned, task: TaskID = "t1", comment: CommentID? = nil, minutesAgo: Double = 10
) -> NotificationEvent {
    NotificationEvent(
        kind: kind, taskID: task, commentID: comment, actorID: other, at: reminderNow.adding(minutes: -minutesAgo))
}

@Suite("Notification inbox: what is kept")
@MainActor
struct NotificationInboxTests {
    private func makeInbox(_ store: any NotificationInboxStore = InMemoryNotificationInboxStore()) -> NotificationInbox {
        let inbox = NotificationInbox(now: { reminderNow })
        inbox.follow(local, store: store)
        return inbox
    }

    @Test("A signal becomes an entry by the team notification rules, with the notification's name in the account")
    func fromSignal() throws {
        func signal(_ change: TeamSignal.Change, actor: String? = other) -> TeamSignal {
            TeamSignal(
                change: change, taskID: "t1", actor: actor, at: reminderNow, assigneeID: me, taskTitle: "Secret")
        }
        let comment = try #require(NotificationEvent(signal(.commented("c1")), me: me, preferences: everyKind))
        #expect(comment.commentID == "c1" && comment.actorID == other)
        let request = TeamNotificationRequest(kind: .commented, taskID: "t1", title: "Secret", at: reminderNow)
        #expect(comment.id == request.localIdentifier)
        #expect(NotificationEvent(signal(.completed, actor: me), me: me, preferences: everyKind) == nil)
        #expect(NotificationEvent(signal(.completed, actor: nil), me: me, preferences: everyKind) == nil)
        #expect(
            NotificationEvent(
                signal(.completed), me: me, preferences: TeamNotificationPreferences(comments: true)) == nil)
    }

    @Test("The same change is kept once; ticking and unticking keeps the last state, unread")
    func repeats() {
        let inbox = makeInbox()
        let completed = event(.completed, minutesAgo: 9)
        inbox.record([completed, completed], for: local)
        inbox.markRead([completed.id: completed.at])
        inbox.record([event(.reopened, minutesAgo: 7)], for: local)
        #expect(inbox.log.events.map(\.kind) == [.reopened])
        #expect(!inbox.isRead(inbox.log.events[0].id))
        // An older state that arrives later changes nothing; five minutes on it is news.
        inbox.record([event(.completed, minutesAgo: 8), event(.completed, minutesAgo: 1)], for: local)
        #expect(inbox.log.events.map(\.kind) == [.reopened, .completed])
    }

    @Test("Entries and read marks go after 30 days, and only the newest 100 stay")
    func bounds() {
        let inbox = makeInbox()
        let day = 24.0 * 60
        inbox.record([event(minutesAgo: 31 * day), event(task: "t2", minutesAgo: 29 * day)], for: local)
        #expect(inbox.log.events.map(\.taskID) == ["t2"])
        inbox.markRead(["old": reminderNow.adding(days: -31), "new": reminderNow])
        #expect(!inbox.isRead("old") && inbox.isRead("new"))
        inbox.record((1...150).map { event(task: TaskID("n\($0)"), minutesAgo: Double($0)) }, for: local)
        #expect(inbox.log.events.count == 100)
        #expect(inbox.log.events.last?.taskID == "n1")
    }

    @Test("Another account's changes, taps and marks are not taken in; each account has its own log")
    func accounts() throws {
        let first = InMemoryNotificationInboxStore()
        let inbox = makeInbox(first)
        let entry = event()
        inbox.record([entry], for: AccountID(rawValue: "local-2"))
        #expect(inbox.log.events.isEmpty)
        inbox.record([entry], for: local)

        func tap(_ account: String) throws -> NotificationInbox.Opened {
            let request = TeamNotificationRequest(
                kind: .assigned, taskID: "t1", title: nil, accountID: AccountID(rawValue: account), at: entry.at)
            return try #require(NotificationInbox.Opened(identifier: request.identifier, userInfo: request.userInfo))
        }
        inbox.markRead(try tap("local-2"))
        #expect(!inbox.isRead(entry.id))

        inbox.follow(AccountID(rawValue: "local-2"), store: InMemoryNotificationInboxStore())
        #expect(inbox.log.events.isEmpty)
        inbox.follow(nil)
        inbox.markRead([entry.id: entry.at])
        #expect(inbox.log == NotificationInboxLog())

        inbox.follow(local, store: first)
        #expect(inbox.log.events == [entry])
        inbox.markRead(try tap("local-1"))
        #expect(inbox.isRead(entry.id))
        #expect(first.load().read.keys.sorted() == [entry.id])
    }

    @Test("A tapped reminder or snoozed reminder marks the reminder read; a location reminder is not listed")
    func tappedReminder() throws {
        let inbox = makeInbox()
        let request = ReminderNotificationRequest(
            reminderID: "r1", taskID: "t1", fireAt: reminderNow.adding(minutes: -5), title: nil, accountID: local)
        let snooze = SnoozedReminderRequest(reminder: request, fireAt: reminderNow)
        inbox.markRead(
            try #require(NotificationInbox.Opened(identifier: snooze.identifier, userInfo: snooze.userInfo)))
        #expect(inbox.isRead(request.localIdentifier))
        #expect(
            NotificationInbox.Opened(
                identifier: LocationNotificationRequest.identifierPrefix + "r1", userInfo: request.userInfo) == nil)
    }

    /// The read marks on disk are from before the update to identifiers with an account.
    @Test("A notification of Dayline 1.0 and one of this build mark the same item read; a damaged one marks none")
    func tappedEitherForm() throws {
        let entry = event()
        let team = TeamNotificationRequest(kind: .assigned, taskID: "t1", title: nil, accountID: local, at: entry.at)
        let reminder = ReminderNotificationRequest(
            reminderID: "r1", taskID: "t1", fireAt: reminderNow.adding(minutes: -5), title: nil, accountID: local)
        for (ofTeam, ofReminder) in [
            (team.localIdentifier, reminder.localIdentifier), (team.identifier, reminder.identifier),
        ] {
            let inbox = makeInbox()
            inbox.record([entry], for: local)
            inbox.markRead(try #require(NotificationInbox.Opened(identifier: ofTeam, userInfo: team.userInfo)))
            inbox.markRead(try #require(NotificationInbox.Opened(identifier: ofReminder, userInfo: reminder.userInfo)))
            #expect(
                inbox.log.read.keys.sorted() == [
                    "opentodo.reminder.r1.1796723700000", "opentodo.team.assigned.t1.1796723400000",
                ])
        }
        var foreign = reminder
        foreign.accountID = AccountID(rawValue: "local-2")
        #expect(NotificationInbox.Opened(identifier: foreign.identifier, userInfo: reminder.userInfo) == nil)
        #expect(NotificationInbox.Opened(identifier: "opentodo.team.a1/.assigned.t1.1", userInfo: team.userInfo) == nil)
    }

    @Test("The file holds no text, survives a relaunch and never brings a deleted account folder back")
    func file() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("notification-inbox-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = FileNotificationInboxStore(url: AccountDataFolder(url: root).notificationInbox)
        #expect(store.load() == NotificationInboxLog())
        let inbox = makeInbox(store)
        let entry = event(.commented, comment: "c1")
        inbox.record([entry], for: local)
        inbox.markRead([entry.id: entry.at])
        #expect(store.load() == inbox.log)
        #expect(makeInbox(store).isRead(entry.id))

        try Data("damaged".utf8).write(to: store.url)
        #expect(store.load() == NotificationInboxLog())
        try FileManager.default.removeItem(at: root)
        inbox.record([event(task: "t2")], for: local)
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }
}

@Suite("Notification inbox: filled by the team notifications")
@MainActor
struct NotificationInboxPipelineTests {
    private func record(
        _ signals: [TeamSignal], _ preferences: TeamNotificationPreferences, authorization: ReminderAuthorization
    ) async -> (entries: [NotificationEvent], posted: Int) {
        let store = InMemoryTeamNotificationStore(preferences)
        let poster = TeamNotificationCoordinatorTests.Poster()
        let inbox = NotificationInbox(now: { reminderNow })
        inbox.follow(local)
        let coordinator = TeamNotificationCoordinator(
            settings: TeamNotificationSettingsModel(
                store: store, center: FakeNotificationCenter(authorization: authorization)),
            poster: poster, logs: store, inbox: inbox, now: { reminderNow })
        coordinator.follow(
            TeamNotificationAccount(
                id: local, serverID: me, signals: AsyncStream { $0.finish() }, comments: { _ in AsyncStream { $0.finish() } }))
        coordinator.receive(signals, for: local)
        await coordinator.settle()
        return (inbox.log.events, poster.all.count)
    }

    private func assigned(_ task: TaskID, minutesAgo: Double) -> TeamSignal {
        TeamSignal(
            change: .assigned(to: me), taskID: task, actor: other, at: reminderNow.adding(minutes: -minutesAgo),
            assigneeID: me)
    }

    @Test("What the system did not show is kept: too old, within five minutes, or not allowed")
    func missed() async {
        let comment = TeamSignal(
            change: .commented("c1"), taskID: "t1", actor: other, at: reminderNow.adding(minutes: -1), assigneeID: me)
        let signals = [assigned("t1", minutesAgo: 2), comment, assigned("t2", minutesAgo: 2 * 24 * 60)]
        let allowed = await record(signals, everyKind, authorization: .authorized)
        #expect(allowed.posted == 1)
        #expect(allowed.entries.map(\.taskID) == ["t2", "t1", "t1"])
        let denied = await record(signals, everyKind, authorization: .denied)
        #expect(denied.posted == 0)
        #expect(denied.entries.count == 3)
    }

    @Test("A switch that is off keeps its changes out")
    func switches() async {
        let signals = [assigned("t1", minutesAgo: 2)]
        #expect(await record(signals, TeamNotificationPreferences(), authorization: .authorized).entries.isEmpty)
        let comments = TeamNotificationPreferences(comments: true)
        #expect(await record(signals, comments, authorization: .authorized).entries.isEmpty)
    }
}

@Suite("Notification list")
@MainActor
struct NotificationListModelTests {
    init() async { await rushIsOver() }

    /// One window on invented data and what the bell reads.
    private struct Window {
        var base: FixtureRepository
        var selection: WorkspaceSelection
        var inbox: NotificationInbox
        var reminders: ReminderSettingsModel
        var team: TeamNotificationSettingsModel
        var model: NotificationListModel
    }

    private func makeWindow(
        tasks: [TaskItem], reminders: [Reminder] = [], projects: [Project] = [], comments: [TaskComment] = [],
        team: Team = .none, workspaces: [Workspace] = [], owner: RouteOwner = .account(local),
        preferences: TeamNotificationPreferences = everyKind, remindersOn: Bool = true
    ) -> Window {
        let base = FixtureRepository(
            projects: projects, tasks: tasks, reminders: reminders, comments: comments, now: { reminderNow },
            workspaces: workspaces, team: team)
        let selection = WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore())
        let lists = TaskLists(
            repository: WorkspaceScopedRepository(base: base, selection: selection), owner: owner,
            now: { reminderNow })
        let inbox = NotificationInbox(now: { reminderNow })
        inbox.follow(local, store: InMemoryNotificationInboxStore())
        let center = FakeNotificationCenter()
        let reminderSettings = ReminderSettingsModel(
            store: InMemoryReminderPreferencesStore(ReminderPreferences(isEnabled: remindersOn)), center: center)
        let teamSettings = TeamNotificationSettingsModel(
            store: InMemoryTeamNotificationStore(preferences), center: center)
        return Window(
            base: base, selection: selection, inbox: inbox, reminders: reminderSettings, team: teamSettings,
            model: NotificationListModel(
                lists: lists, inbox: inbox, reminders: reminderSettings, team: teamSettings))
    }

    @Test("Team activity and past reminders, newest first, with names, titles and a comment's first words")
    func lists() async throws {
        let window = makeWindow(
            tasks: [reminderTask("t1", title: "Trip"), reminderTask("t2", title: "enc:v1:dGl0bGU")],
            reminders: [
                timeReminder("past", task: "t1", fireAt: reminderNow.adding(minutes: -5)),
                timeReminder("future", task: "t1", fireAt: reminderNow.adding(minutes: 5)),
                timeReminder(
                    "dismissed", task: "t1", fireAt: reminderNow.adding(minutes: -6), dismissedAt: reminderNow),
                timeReminder("ancient", task: "t1", fireAt: reminderNow.adding(days: -31)),
            ],
            comments: [TaskComment(id: "c1", taskID: "t1", authorID: other, body: "Can you\ncheck?")],
            team: Team(
                me: UserID(me),
                memberships: [
                    ProjectMembership(
                        projectID: "p", role: .editor, members: [ProjectMember(id: UserID(other), name: "Alex")])
                ]))
        window.inbox.record(
            [
                event(.commented, comment: "c1", minutesAgo: 1), event(.assigned, task: "t2", minutesAgo: 20),
                // A comment that is gone has nothing to show.
                event(.commented, comment: "c2", minutesAgo: 2),
            ], for: local)
        #expect(!window.model.hasLoaded)
        await window.model.refresh()
        let items = window.model.items
        #expect(window.model.hasLoaded)
        try #require(items.count == 3)
        guard case let .team(comment) = items[0].content, case let .team(assigned) = items[2].content else {
            Issue.record("Team activity expected")
            return
        }
        #expect(comment.kind == .commented && comment.excerpt == "Can you check?" && comment.actorName == "Alex")
        #expect(items[0].title == "Trip")
        #expect(items[1].content == .reminder && items[1].at == reminderNow.adding(minutes: -5))
        #expect(assigned.kind == .assigned && items[2].title == nil, "an encrypted title is never shown")
        #expect(window.model.unreadCount == 3)
    }

    @Test("All and Unread, mark one read, open one, mark all read")
    func reading() async {
        let window = makeWindow(
            tasks: [reminderTask("t1"), reminderTask("t2")],
            reminders: [timeReminder("r1", task: "t1", fireAt: reminderNow.adding(minutes: -5))])
        window.inbox.record([event(task: "t1"), event(task: "t2", minutesAgo: 20)], for: local)
        let model = window.model
        await model.refresh()
        let items = model.items
        #expect(items.count == 3)
        model.filter = .unread
        model.markRead(items[0])
        #expect(model.shownItems == Array(items[1...]))
        #expect(await model.open(items[1]) == "t1")
        #expect(model.unreadCount == 1)
        model.markAllRead()
        #expect(model.unreadCount == 0 && model.shownItems.isEmpty)
        model.filter = .all
        #expect(model.shownItems == items, "read entries stay under All")
    }

    @Test("A task that is gone, deleted or no longer shared, is not listed and does not open")
    func removedAccess() async throws {
        let window = makeWindow(tasks: [reminderTask("t1"), reminderTask("t2", deleted: true)])
        window.inbox.record([event(task: "t1"), event(task: "t2"), event(task: "never-here")], for: local)
        await window.model.refresh()
        #expect(window.model.items.map(\.taskID) == ["t1"])
        let item = try #require(window.model.items.first)
        _ = try await window.base.perform(.delete(reminderTask("t1"), at: reminderNow))
        #expect(await window.model.open(item) == nil)
        #expect(window.model.items.isEmpty)
    }

    @Test("Only the current workspace's, and Mark All as Read leaves the others unread")
    func workspaces() async {
        let window = makeWindow(
            tasks: [reminderTask("t1", projectID: "home"), reminderTask("t2", projectID: "office")],
            reminders: [timeReminder("r1", task: "t2", fireAt: reminderNow.adding(minutes: -5))],
            projects: [Project(id: "home", name: "Home"), Project(id: "office", name: "Office", workspaceID: "work")],
            workspaces: [
                Workspace(id: "personal", name: "Personal", isDefault: true), Workspace(id: "work", name: "Work"),
            ])
        window.inbox.record([event(task: "t1"), event(task: "t2")], for: local)
        await window.model.refresh()
        #expect(window.model.items.map(\.taskID) == ["t1"])
        window.model.markAllRead()

        let run = Task { await window.model.run() }
        window.selection.choose("work")
        #expect(await eventually { window.model.items.map(\.taskID) == ["t2", "t2"] })
        #expect(window.model.unreadCount == 2)
        run.cancel()
        await run.value
    }

    @Test("Another account, the demo and the fixtures list nothing", arguments: [
        RouteOwner.account(AccountID(rawValue: "local-2")), .demo, .fixtures,
    ])
    func owners(_ owner: RouteOwner) async {
        let window = makeWindow(
            tasks: [reminderTask("t1")],
            reminders: [timeReminder("r1", task: "t1", fireAt: reminderNow.adding(minutes: -5))], owner: owner)
        window.inbox.record([event()], for: local)
        await window.model.refresh()
        #expect(window.model.hasLoaded && window.model.items.isEmpty)
    }

    @Test("Mark all survives reopening and a stale window cannot mark another account's identical event")
    func markAllAcrossAccounts() async throws {
        let window = makeWindow(tasks: [reminderTask("t1"), reminderTask("t2"), reminderTask("t3")])
        let first = InMemoryNotificationInboxStore()
        let other = AccountID(rawValue: "local-2")
        let sameEvent = event(task: "t1")
        window.inbox.follow(nil)
        window.inbox.follow(local, store: first)
        window.inbox.record([sameEvent, event(task: "t2")], for: local)
        await window.model.refresh()
        #expect(window.model.unreadCount == 2)
        window.model.markRead(try #require(window.model.items.first))
        #expect(window.model.unreadCount == 1)
        window.model.markAllRead()
        window.inbox.follow(other, store: InMemoryNotificationInboxStore())
        window.inbox.record([sameEvent], for: other)
        window.model.markAllRead()
        #expect(!window.inbox.isRead(sameEvent.id))
        window.inbox.follow(local, store: first)
        await window.model.refresh()
        #expect(window.model.shownItems.count == 2)
        #expect(window.model.unreadCount == 0)
        window.model.markAllRead()
        window.inbox.record([event(task: "t3")], for: local)
        await window.model.refresh()
        let next = try #require(window.model.unreadItems.first)
        #expect(window.model.unreadCount == 1)
        #expect(await window.model.open(next) == "t3")
    }

    @Test("Switching the account empties the open list at once")
    func signOut() async {
        let window = makeWindow(tasks: [reminderTask("t1")])
        window.inbox.record([event()], for: local)
        await window.model.refresh()
        #expect(window.model.unreadCount == 1)
        window.inbox.follow(nil)
        #expect(window.model.items.isEmpty && window.model.unreadCount == 0)
    }

    @Test("Each kind is listed only while its switch is on")
    func preferences() async {
        let reminders = [timeReminder("r1", task: "t1", fireAt: reminderNow.adding(minutes: -5))]
        let window = makeWindow(tasks: [reminderTask("t1")], reminders: reminders, remindersOn: false)
        window.inbox.record([event(.assigned), event(.completed, minutesAgo: 8)], for: local)
        await window.model.refresh()
        #expect(window.model.items.count == 2)
        #expect(!window.model.isOff)

        let run = Task { await window.model.run() }
        await window.team.set(.assignedToMe, isOn: false)
        #expect(await eventually { window.model.items.count == 1 })
        await window.team.set(.completedOrReopened, isOn: false)
        await window.team.set(.comments, isOn: false)
        #expect(await eventually { window.model.items.isEmpty })
        #expect(window.model.isOff)
        await window.reminders.setRemindersEnabled(true)
        #expect(await eventually { window.model.items.map(\.content) == [.reminder] })
        run.cancel()
        await run.value
    }

    @Test("While shown, the list follows new entries and completed tasks")
    func follows() async throws {
        let task = reminderTask("t1")
        let window = makeWindow(
            tasks: [task], reminders: [timeReminder("r1", task: "t1", fireAt: reminderNow.adding(minutes: -5))])
        let run = Task { await window.model.run() }
        #expect(await eventually { window.model.items.map(\.content) == [.reminder] })
        window.inbox.record([event(.reopened)], for: local)
        #expect(await eventually { window.model.items.count == 2 })
        // Completing the task takes its reminder away; what others did stays.
        _ = try await window.base.perform(.complete(task, at: reminderNow))
        #expect(await eventually { window.model.items.map(\.content) != [.reminder] && window.model.items.count == 1 })
        run.cancel()
        await run.value
    }
}
