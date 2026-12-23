import Foundation
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoSync
import Synchronization
import Testing

/// Issue #159 (T5): which pulled changes become local notifications, the five-minute limit,
/// the switches and posting. Account IDs and titles are invented.
@Suite("Team notifications")
struct TeamNotificationRulesTests {
    static let me = "account-me"
    static let other = "account-other"
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let all = TeamNotificationPreferences(assignedToMe: true, completedOrReopened: true, comments: true)

    static func signal(
        _ change: TeamSignal.Change, task: TaskID = "t1", actor: String? = other, assignee: String? = nil,
        creator: String? = nil, createdHere: Bool = false, secondsAgo: TimeInterval = 10, title: String = "Plan the trip"
    ) -> TeamSignal {
        TeamSignal(
            change: change, taskID: task, actor: actor, at: now.addingTimeInterval(-secondsAgo), assigneeID: assignee,
            creatorID: creator, createdOnThisDevice: createdHere, taskTitle: title)
    }

    static func kind(_ signal: TeamSignal, _ preferences: TeamNotificationPreferences = all) -> TeamNotificationKind? {
        TeamNotificationRules.kind(of: signal, me: me, preferences: preferences)
    }

    @Test("Assigned to me: someone else assigns the user a task")
    func assigned() {
        #expect(Self.kind(Self.signal(.assigned(to: Self.me))) == .assigned)
        // To someone else, by the user, or by an unknown author: nothing.
        #expect(Self.kind(Self.signal(.assigned(to: "account-third"))) == nil)
        #expect(Self.kind(Self.signal(.assigned(to: Self.me), actor: Self.me)) == nil)
        #expect(Self.kind(Self.signal(.assigned(to: Self.me), actor: nil)) == nil)
        #expect(Self.kind(Self.signal(.assigned(to: Self.me), actor: "")) == nil)
        #expect(Self.kind(Self.signal(.assigned(to: Self.me)), TeamNotificationPreferences(completedOrReopened: true)) == nil)
    }

    @Test("Completed or reopened: someone else, on a task assigned to the user")
    func completedOrReopened() {
        #expect(Self.kind(Self.signal(.completed, assignee: Self.me)) == .completed)
        #expect(Self.kind(Self.signal(.reopened, assignee: Self.me)) == .reopened)
        #expect(Self.kind(Self.signal(.completed, assignee: Self.other)) == nil)
        #expect(Self.kind(Self.signal(.completed)) == nil)
        // Created by the user but assigned to nobody: not for this switch.
        #expect(Self.kind(Self.signal(.completed, creator: Self.me)) == nil)
        #expect(Self.kind(Self.signal(.completed, actor: Self.me, assignee: Self.me)) == nil)
        #expect(Self.kind(Self.signal(.reopened, assignee: Self.me), TeamNotificationPreferences(assignedToMe: true)) == nil)
    }

    @Test("Comments: someone else, on a task assigned to or created by the user")
    func comments() {
        let comment = TeamSignal.Change.commented("c1")
        #expect(Self.kind(Self.signal(comment, assignee: Self.me)) == .commented)
        #expect(Self.kind(Self.signal(comment, creator: Self.me)) == .commented)
        #expect(Self.kind(Self.signal(comment, createdHere: true)) == .commented)
        #expect(Self.kind(Self.signal(comment, assignee: Self.other, creator: Self.other)) == nil)
        #expect(Self.kind(Self.signal(comment, actor: Self.me, assignee: Self.me)) == nil)
        #expect(Self.kind(Self.signal(comment, assignee: Self.me), TeamNotificationPreferences(assignedToMe: true)) == nil)
        // Without the account's ID nothing is "mine".
        #expect(TeamNotificationRules.kind(of: Self.signal(comment, assignee: ""), me: "", preferences: Self.all) == nil)
    }

    @Test("Everything is off by default")
    func offByDefault() {
        let off = TeamNotificationPreferences()
        #expect(!off.isAnyOn)
        #expect(Self.kind(Self.signal(.assigned(to: Self.me)), off) == nil)
        #expect(Self.kind(Self.signal(.completed, assignee: Self.me), off) == nil)
        #expect(Self.kind(Self.signal(.commented("c1"), assignee: Self.me), off) == nil)
    }

    @Test("At most one per task every five minutes, oldest change first")
    func rateLimit() {
        var log = TeamNotificationLog()
        let first = TeamNotificationRules.requests(
            for: [
                Self.signal(.reopened, assignee: Self.me, secondsAgo: 5),
                Self.signal(.completed, assignee: Self.me, secondsAgo: 20),
                Self.signal(.assigned(to: Self.me), task: "t2", secondsAgo: 15),
            ], me: Self.me, account: AccountID(rawValue: "local-1"), preferences: Self.all, now: Self.now, log: &log)
        #expect(first.map(\.kind) == [.completed, .assigned])
        #expect(first.map(\.taskID) == ["t1", "t2"])
        #expect(first[0].accountID == AccountID(rawValue: "local-1"))
        #expect(first[0].title == "Plan the trip")
        // Four minutes later the same tasks give nothing; a third task does.
        let later = Self.now.addingTimeInterval(4 * 60)
        let second = TeamNotificationRules.requests(
            for: [
                Self.signal(.reopened, assignee: Self.me, secondsAgo: -230),
                Self.signal(.assigned(to: Self.me), task: "t3", secondsAgo: -230),
            ], me: Self.me, account: nil, preferences: Self.all, now: later, log: &log)
        #expect(second.map(\.taskID) == ["t3"])
        // Five minutes after the first, t1 may notify again.
        let afterLimit = Self.now.addingTimeInterval(5 * 60)
        #expect(log.allows("t1", at: afterLimit))
        #expect(!log.allows("t3", at: afterLimit))
        log.prune(at: afterLimit)
        #expect(log.lastNotified.keys.sorted() == ["t3"])
    }

    @Test("A change pulled more than a day late gives no notification")
    func stale() {
        var log = TeamNotificationLog()
        let requests = TeamNotificationRules.requests(
            for: [
                Self.signal(.assigned(to: Self.me), secondsAgo: 25 * 60 * 60),
                Self.signal(.assigned(to: Self.me), task: "t2", secondsAgo: 23 * 60 * 60),
            ], me: Self.me, account: nil, preferences: Self.all, now: Self.now, log: &log)
        #expect(requests.map(\.taskID) == ["t2"])
    }

    @Test("Encrypted titles and comments are never shown; an excerpt is one short line")
    func texts() {
        var log = TeamNotificationLog()
        let requests = TeamNotificationRules.requests(
            for: [
                Self.signal(.assigned(to: Self.me), title: "enc:v1:dGl0bGU"),
                Self.signal(.commented("c1"), task: "t2", assignee: Self.me),
                Self.signal(.commented("c2"), task: "t3", assignee: Self.me),
                Self.signal(.commented("c3"), task: "t4", assignee: Self.me, title: "  "),
            ], me: Self.me, account: nil, preferences: Self.all, now: Self.now, log: &log,
            excerpts: ["c1": "First line\n\nsecond  line", "c2": "enc:v1:Ym9keQ"])
        #expect(requests.count == 4)
        #expect(requests[0].title == nil)
        #expect(requests[1].excerpt == "First line second  line")
        #expect(requests[1].title == "Plan the trip")
        #expect(requests[2].excerpt == nil)
        #expect(requests[3].title == nil)
        #expect(requests[3].excerpt == nil)
        var longLog = TeamNotificationLog()
        let long = TeamNotificationRules.requests(
            for: [Self.signal(.commented("c1"), assignee: Self.me)], me: Self.me, account: nil, preferences: Self.all,
            now: Self.now, log: &longLog, excerpts: ["c1": String(repeating: "word ", count: 100)])
        let excerpt = long.first?.excerpt ?? ""
        #expect(excerpt.count == TeamNotificationRules.excerptLength)
        #expect(excerpt.hasSuffix("…"))
    }

    @Test("A request names who made the change where the memberships give a name (issue #334)")
    func actorNames() {
        let team = Team(
            me: UserID(Self.me),
            memberships: [
                ProjectMembership(
                    projectID: "p", role: .editor,
                    members: [
                        ProjectMember(id: UserID(Self.other), name: "Alex"), ProjectMember(id: "nameless", name: ""),
                    ])
            ])
        var log = TeamNotificationLog()
        let requests = TeamNotificationRules.requests(
            for: [
                Self.signal(.assigned(to: Self.me), task: "t1"),
                Self.signal(.assigned(to: Self.me), task: "t2", actor: "nameless"),
                Self.signal(.assigned(to: Self.me), task: "t3", actor: "stranger"),
            ],
            me: Self.me, account: nil, preferences: Self.all, now: Self.now, log: &log, team: team)
        #expect(requests.map(\.actorName) == ["Alex", nil, nil])
    }

    @Test("The identifier and user info name the kind, the task and the account")
    func identifiers() {
        let request = TeamNotificationRequest(
            kind: .completed, taskID: "t1", title: nil, accountID: AccountID(rawValue: "local-1"),
            at: Date(timeIntervalSince1970: 1_800_000_000.5))
        #expect(request.identifier == "opentodo.team.a1/bG9jYWwtMQ==.completed.t1.1800000000500")
        #expect(TeamNotificationRequest.isTeamIdentifier(request.identifier))
        #expect(!TeamNotificationRequest.isTeamIdentifier("opentodo.reminder.r1.1"))
        let info: [AnyHashable: Any] = request.userInfo
        #expect(TeamNotificationRequest.taskID(fromUserInfo: info) == "t1")
        #expect(TeamNotificationRequest.accountID(fromUserInfo: info) == AccountID(rawValue: "local-1"))
        #expect(TeamNotificationRequest.taskID(fromUserInfo: [:]) == nil)
    }

    @Test("The log is kept per account in UserDefaults; only the current account's stays")
    func logStore() throws {
        let suite = "wp-159-team-notifications-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsTeamNotificationStore(defaults: defaults)
        #expect(store.load() == TeamNotificationPreferences())
        store.save(TeamNotificationPreferences(comments: true))
        #expect(store.load() == TeamNotificationPreferences(comments: true))
        let one = AccountID(rawValue: "local-1")
        var log = TeamNotificationLog()
        log.record("t1", at: Self.now)
        store.save(log, for: one)
        #expect(store.load(one) == log)
        store.save(TeamNotificationLog(), for: AccountID(rawValue: "local-2"))
        #expect(store.load(one) == TeamNotificationLog())
        store.save(log, for: one)
        store.removeAll()
        #expect(store.load(one) == TeamNotificationLog())
    }
}

/// The switches and the coordinator.
@Suite("Team notifications: settings and posting")
@MainActor
struct TeamNotificationCoordinatorTests {
    final class Poster: TeamNotificationPoster {
        let posted = Mutex<[[TeamNotificationRequest]]>([])
        let removals = Mutex(0)
        func post(_ requests: [TeamNotificationRequest]) async { posted.withLock { $0.append(requests) } }
        func removeAll() async { removals.withLock { $0 += 1 } }
        var all: [TeamNotificationRequest] { posted.withLock { $0.flatMap { $0 } } }
    }

    static let me = "account-me"
    nonisolated static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let local = AccountID(rawValue: "local-1")

    @Test("Turning a switch on asks for permission once; refused, it stays off")
    func permission() async {
        let center = FakeNotificationCenter(authorization: .notDetermined, answer: false)
        let store = InMemoryTeamNotificationStore()
        let settings = TeamNotificationSettingsModel(store: store, center: center)
        #expect(!settings.isOn(.assignedToMe))
        #expect(await settings.set(.assignedToMe, isOn: true) == false)
        #expect(!settings.isOn(.assignedToMe))
        #expect(settings.authorization == .denied)
        #expect(center.permissionRequests == 1)

        let allowing = FakeNotificationCenter(authorization: .notDetermined, answer: true)
        let allowed = TeamNotificationSettingsModel(store: store, center: allowing)
        #expect(await allowed.set(.comments, isOn: true))
        #expect(await allowed.set(.completedOrReopened, isOn: true))
        #expect(allowing.permissionRequests == 1)
        #expect(allowed.postsNotifications)
        #expect(store.load() == TeamNotificationPreferences(completedOrReopened: true, comments: true))
        #expect(await allowed.set(.comments, isOn: false) == false)
        #expect(store.load() == TeamNotificationPreferences(completedOrReopened: true))
    }

    private func makeCoordinator(
        _ preferences: TeamNotificationPreferences, authorization: ReminderAuthorization = .authorized
    ) -> (TeamNotificationCoordinator, Poster, InMemoryTeamNotificationStore) {
        let store = InMemoryTeamNotificationStore(preferences)
        let poster = Poster()
        let settings = TeamNotificationSettingsModel(
            store: store, center: FakeNotificationCenter(authorization: authorization))
        let coordinator = TeamNotificationCoordinator(
            settings: settings, poster: poster, logs: store, now: { Self.now })
        return (coordinator, poster, store)
    }

    private func account(
        _ signals: AsyncStream<[TeamSignal]>, id: AccountID = local, comments: [TaskComment] = [],
        team: Team = .none, protectsContent: Bool = false
    ) -> TeamNotificationAccount {
        TeamNotificationAccount(
            id: id, serverID: Self.me, signals: signals,
            comments: { taskID in
                AsyncStream { continuation in
                    continuation.yield(comments.filter { $0.taskID == taskID })
                    continuation.finish()
                }
            },
            team: {
                AsyncStream { continuation in
                    continuation.yield(team)
                    continuation.finish()
                }
            }, protectsContent: protectsContent)
    }

    /// Issue #81: the system stores a notification, so it holds nothing that was decrypted.
    @Test("An encrypted account's notifications name no task and no member and quote no comment")
    func protectedContent() async {
        let (coordinator, poster, _) = makeCoordinator(
            TeamNotificationPreferences(assignedToMe: true, completedOrReopened: true, comments: true))
        let team = Team(
            me: UserID(Self.me),
            memberships: [
                ProjectMembership(
                    projectID: "p", role: .editor, members: [ProjectMember(id: "account-other", name: "Alex")])
            ])
        let comment = TaskComment(id: "c1", taskID: "t2", authorID: "account-other", body: "Can you check?")
        coordinator.follow(
            account(AsyncStream { $0.finish() }, comments: [comment], team: team, protectsContent: true))
        let at = Self.now.addingTimeInterval(-30)
        coordinator.receive(
            [
                TeamSignal(
                    change: .assigned(to: Self.me), taskID: "t1", actor: "account-other", at: at, taskTitle: "Trip"),
                TeamSignal(
                    change: .commented("c1"), taskID: "t2", actor: "account-other", at: at, assigneeID: Self.me,
                    taskTitle: "Budget"),
            ], for: Self.local)
        await coordinator.settle()
        #expect(poster.all.map(\.kind) == [.assigned, .commented])
        #expect(poster.all.map(\.taskID) == ["t1", "t2"], "A tap still finds the task")
        #expect(poster.all.allSatisfy { $0.title == nil && $0.excerpt == nil && $0.actorName == nil })
    }

    @Test("Each exchange's changes become notifications, with a comment's excerpt and the limit across exchanges")
    func posts() async {
        let (coordinator, poster, store) = makeCoordinator(
            TeamNotificationPreferences(assignedToMe: true, completedOrReopened: true, comments: true))
        let (signals, continuation) = AsyncStream.makeStream(of: [TeamSignal].self)
        let comment = TaskComment(id: "c1", taskID: "t2", authorID: "account-other", body: "Can you check?")
        let team = Team(
            me: UserID(Self.me),
            memberships: [
                ProjectMembership(
                    projectID: "p", role: .editor, members: [ProjectMember(id: "account-other", name: "Alex")])
            ])
        coordinator.follow(account(signals, comments: [comment], team: team))
        let at = Self.now.addingTimeInterval(-30)
        continuation.yield([
            TeamSignal(change: .assigned(to: Self.me), taskID: "t1", actor: "account-other", at: at, taskTitle: "Trip"),
            TeamSignal(
                change: .commented("c1"), taskID: "t2", actor: "account-other", at: at, assigneeID: Self.me,
                taskTitle: "Budget"),
            // The user's own change on another device.
            TeamSignal(change: .assigned(to: Self.me), taskID: "t3", actor: Self.me, at: at, taskTitle: "Mine"),
        ])
        #expect(await eventually { poster.all.count == 2 })
        await coordinator.settle()
        #expect(poster.all.map(\.kind) == [.assigned, .commented])
        #expect(poster.all[1].excerpt == "Can you check?")
        // Who made the change, by the name the memberships give (issue #334).
        #expect(poster.all.map(\.actorName) == ["Alex", "Alex"])
        #expect(poster.all.allSatisfy { $0.accountID == Self.local })
        #expect(store.load(Self.local).lastNotified.keys.sorted() == ["t1", "t2"])
        // The next exchange, a moment later: t1 is within five minutes.
        coordinator.receive(
            [TeamSignal(change: .completed, taskID: "t1", actor: "account-other", at: Self.now, assigneeID: Self.me)],
            for: Self.local)
        await coordinator.settle()
        #expect(poster.all.count == 2)
        continuation.finish()
    }

    @Test("Nothing is posted while every switch is off or notifications are not allowed")
    func silent() async {
        let signal = TeamSignal(change: .assigned(to: Self.me), taskID: "t1", actor: "account-other", at: Self.now)
        let (off, offPoster, _) = makeCoordinator(TeamNotificationPreferences())
        off.follow(account(AsyncStream { $0.finish() }))
        off.receive([signal], for: Self.local)
        await off.settle()
        #expect(offPoster.all.isEmpty)

        let (denied, deniedPoster, _) = makeCoordinator(
            TeamNotificationPreferences(assignedToMe: true), authorization: .denied)
        denied.follow(account(AsyncStream { $0.finish() }))
        denied.receive([signal], for: Self.local)
        await denied.settle()
        #expect(deniedPoster.all.isEmpty)

        // Signals of an account that is no longer followed are dropped.
        let (other, otherPoster, _) = makeCoordinator(TeamNotificationPreferences(assignedToMe: true))
        other.follow(account(AsyncStream { $0.finish() }))
        other.receive([signal], for: AccountID(rawValue: "local-old"))
        await other.settle()
        #expect(otherPoster.all.isEmpty)
    }

    @Test("A switch while a comment is read posts nothing and brings no log back", .timeLimit(.minutes(1)))
    func switchDuringRead() async {
        let (coordinator, poster, store) = makeCoordinator(TeamNotificationPreferences(assignedToMe: true))
        let gate = WriteGate()
        var first = account(AsyncStream { $0.finish() })
        first.team = {
            AsyncStream { continuation in
                Task {
                    await gate.pass()
                    continuation.yield(Team.none)
                    continuation.finish()
                }
            }
        }
        coordinator.follow(first)
        coordinator.receive(
            [TeamSignal(change: .assigned(to: Self.me), taskID: "t1", actor: "account-other", at: Self.now)],
            for: Self.local)
        await gate.reached()
        coordinator.follow(account(AsyncStream { $0.finish() }, id: AccountID(rawValue: "local-2")))
        await gate.open()
        await coordinator.settle()
        #expect(poster.all.isEmpty)
        #expect(store.load(Self.local).lastNotified.isEmpty)
    }

    @Test("Another account, or none, removes the previous account's notifications and log")
    func accountChange() async {
        let (coordinator, poster, store) = makeCoordinator(TeamNotificationPreferences(assignedToMe: true))
        coordinator.follow(account(AsyncStream { $0.finish() }))
        coordinator.receive(
            [TeamSignal(change: .assigned(to: Self.me), taskID: "t1", actor: "account-other", at: Self.now)],
            for: Self.local)
        await coordinator.settle()
        #expect(store.load(Self.local).lastNotified.count == 1)
        // The same account again (a relaunch, a reopened repository): nothing removed.
        coordinator.follow(account(AsyncStream { $0.finish() }))
        await coordinator.settle()
        #expect(poster.removals.withLock { $0 } == 0)
        coordinator.follow(nil)
        await coordinator.settle()
        #expect(poster.removals.withLock { $0 } == 1)
        #expect(store.load(Self.local).lastNotified.isEmpty)
        #expect(coordinator.account == nil)
    }
}
