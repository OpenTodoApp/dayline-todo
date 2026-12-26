import OpenTodoCredentials
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

private let owner = AccountID(rawValue: "account-a")
private let other = AccountID(rawValue: "account-b")

/// Issue #81: what local notifications and the app icon's count may do with an account.
@Suite("Notification privacy (issue #81)")
struct NotificationPrivacyTests {
    private typealias Access = NotificationPrivacy.Access

    private func access(
        _ status: EncryptedSessionStatus?, wasUnlocked: Bool = false, exposure: AccountContentExposure = .restricted,
        of account: AccountID? = owner, for asked: AccountID? = owner
    ) -> Access {
        NotificationPrivacy(account: account, exposure: exposure, status: status, wasUnlocked: wasUnlocked)
            .access(for: asked)
    }

    @Test("An account without encryption has everything, as before")
    func unencrypted() {
        #expect(access(nil, exposure: .allowed) == .full)
        #expect(access(.ordinary, exposure: .allowed) == .full)
        #expect(NotificationPrivacy.unencrypted.access(for: owner) == .full)
        #expect(
            NotificationPrivacy(account: owner, exposure: .allowed, status: nil, wasUnlocked: false) == .unencrypted)
    }

    @Test("Only an unlocked session schedules, and never with content")
    func unlocked() {
        #expect(access(.unlocked) == .contentFree)
        // The key is still good while a change waits for the user's review.
        #expect(access(.transferPaused(.unsupportedWrite), wasUnlocked: true) == .contentFree)
        let everything: [EncryptedSessionStatus?] = [
            nil, .verifying, .ordinary, .locked, .unlocked, .transferPaused(.invalidResponse),
            .blocked(.encryptionChanged),
        ]
        for status in everything {
            for wasUnlocked in [false, true] {
                #expect(access(status, wasUnlocked: wasUnlocked) < .full, "\(String(describing: status))")
            }
        }
    }

    @Test("An open account that was reported as encrypted still reminds, without content")
    func reported() {
        let reported = NotificationPrivacy.reported(owner)
        #expect(reported.access(for: owner) == .contentFree)
        #expect(reported.access(forAccountID: owner.rawValue) == .contentFree)
        #expect(reported.access(for: other) == .withheld)
        #expect(reported.access(for: nil) == .withheld)
    }

    @Test("Before the server answered, nothing is decided")
    func waiting() {
        #expect(access(nil) == .waiting)
        #expect(access(.verifying) == .waiting)
        #expect(access(.transferPaused(.invalidResponse), wasUnlocked: true) == .waiting)
    }

    @Test("Locked since the start keeps what names nothing; a key that stopped working takes everything")
    func locked() {
        #expect(access(.locked) == .locked)
        #expect(access(.locked, wasUnlocked: true) == .withheld)
    }

    @Test("A blocked session, and one the server calls ordinary, get nothing")
    func blocked() {
        #expect(access(.ordinary) == .withheld)
        let blocks: [EncryptedSessionStatus.Block] = [
            .unknownUser, .wrongAccount, .identityConflict, .encryptionChanged, .closed,
        ]
        for block in blocks {
            #expect(access(.blocked(block)) == .withheld)
            #expect(access(.blocked(block), wasUnlocked: true) == .withheld)
        }
    }

    @Test("It speaks only for the account it was determined for")
    func otherAccount() {
        #expect(access(.unlocked, for: other) == .withheld)
        #expect(access(.verifying, for: nil) == .withheld)
        #expect(access(.unlocked, of: nil, for: nil) == .withheld)
        #expect(access(.unlocked, of: nil, for: owner) == .withheld)
    }

    @Test("The widget's folder names an account by its local ID: the same answer")
    func accountByLocalID() {
        let unlocked = NotificationPrivacy(account: owner, exposure: .restricted, status: .unlocked, wasUnlocked: true)
        #expect(unlocked.access(forAccountID: owner.rawValue) == .contentFree)
        #expect(unlocked.access(forAccountID: other.rawValue) == .withheld)
        #expect(NotificationPrivacy.unencrypted.access(forAccountID: owner.rawValue) == .full)
    }

    @Test("From nothing to everything")
    func order() {
        let all: [Access] = [.withheld, .locked, .waiting, .contentFree, .full]
        #expect(all.sorted() == all)
    }
}

/// What is taken out of an encrypted account's reminders, and which buttons stay.
@Suite("Protected reminders (issue #81)")
struct ProtectedRemindersTests {
    private let team = Team(me: "u-me", memberships: [ProjectMembership(projectID: "shared", role: .editor)])

    private func rules(occurrences: Bool = false, moves: Bool = false) -> ProtectedReminders {
        ProtectedReminders(team: team, completesOccurrences: occurrences, movesReminders: moves)
    }

    private func request(_ category: ReminderNotificationCategory) -> ReminderNotificationRequest {
        ReminderNotificationRequest(
            reminderID: "r", taskID: "t", fireAt: reminderNow, title: "Buy milk", accountID: owner,
            category: category, due: Due(date: CalendarDay(year: 2026, month: 12, day: 8)),
            project: .named("Errands"))
    }

    private func category(
        of category: ReminderNotificationCategory = .reminder, _ task: TaskItem?, projects: [Project] = [],
        by rules: ProtectedReminders
    ) -> ReminderNotificationCategory {
        let snapshot = ReminderSnapshot(tasks: task.map { [$0] } ?? [], reminders: [], projects: projects)
        return rules.request(request(category), in: .init(snapshot)).category
    }

    @Test("Title, project and due date go; what finds the task again stays")
    func content() {
        let snapshot = ReminderSnapshot(tasks: [reminderTask("t")], reminders: [])
        let protected = rules().request(request(.reminder), in: .init(snapshot))
        #expect(protected.title == nil)
        #expect(protected.project == nil)
        #expect(protected.due == nil)
        #expect(protected.identifier == request(.reminder).identifier)
        #expect(protected.taskRef == TaskRef("t", owner: .account(owner)))
        #expect(protected.isContentFree(of: owner))
        #expect(!protected.isContentFree(of: other))
        #expect(!request(.reminder).isContentFree(of: owner))
        let keys = ReminderNotificationRequest.UserInfoKey.self
        #expect(
            Set(protected.userInfo.keys) == [
                keys.reminderID, keys.taskID, keys.fireAt, keys.category, keys.accountID,
            ], "Everything the system stores")
    }

    @Test("Each single piece of content counts")
    func contentFree() {
        let bare = request(.reminder).withoutContent()
        #expect(bare.isContentFree(of: owner))
        var titled = bare
        titled.title = "Buy milk"
        var placed = bare
        placed.project = .inbox
        var dated = bare
        dated.due = Due(date: CalendarDay(year: 2026, month: 12, day: 8))
        var legacy = bare
        legacy.accountID = nil
        for request in [titled, placed, dated, legacy] { #expect(!request.isContentFree(of: owner)) }
    }

    @Test("Complete only where it needs no question: not in a shared project or below one")
    func sharedProjects() {
        let parent = Project(id: "shared", name: "Team")
        var child = Project(id: "child", name: "Below")
        child.parentID = "shared"
        #expect(category(reminderTask("t"), by: rules()) == .reminder)
        #expect(category(reminderTask("t", projectID: "own"), by: rules()) == .reminder)
        #expect(category(reminderTask("t", projectID: "shared"), by: rules()) == .reminderWithoutComplete)
        #expect(
            category(reminderTask("t", projectID: "child"), projects: [parent, child], by: rules())
                == .reminderWithoutComplete)
        // A loop in the stored parents ends.
        var a = Project(id: "a", name: "A")
        a.parentID = "b"
        var b = Project(id: "b", name: "B")
        b.parentID = "a"
        #expect(category(reminderTask("t", projectID: "a"), projects: [a, b], by: rules()) == .reminder)
    }

    @Test("Complete on a repeating task only once the encrypted sync completes occurrences")
    func repeating() {
        var series = reminderTask("t")
        series.serverFacts.recurrence = "every day"
        #expect(category(series, by: rules()) == .reminderWithoutComplete)
        #expect(category(series, by: rules(occurrences: true)) == .reminder)
        series.projectID = "shared"
        #expect(category(series, by: rules(occurrences: true)) == .reminderWithoutComplete)
    }

    @Test("Move to Tomorrow only once the encrypted sync sends reminders")
    func moves() {
        let task = reminderTask("t")
        #expect(category(of: .reminderWithMove, task, by: rules()) == .reminder)
        #expect(category(of: .reminderWithMove, task, by: rules(moves: true)) == .reminderWithMove)
        #expect(category(of: .reminder, task, by: rules(moves: true)) == .reminder, "Nothing is added")
        let shared = reminderTask("t", projectID: "shared")
        #expect(category(of: .reminderWithMove, shared, by: rules(moves: true)) == .reminderWithoutComplete)
    }

    @Test("Without the task or the shared projects no button writes")
    func unknown() {
        #expect(category(nil, by: rules(occurrences: true, moves: true)) == .reminderWithoutComplete)
        #expect(category(reminderTask("t"), by: .readOnly) == .reminderWithoutComplete)
        #expect(category(of: .openOnly, reminderTask("t"), by: rules()) == .openOnly)
        #expect(
            category(of: .reminderWithoutComplete, reminderTask("t"), by: rules()) == .reminderWithoutComplete)
    }
}
