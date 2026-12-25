import Foundation
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import Testing
import UserNotifications
@testable import OpenTodo

/// Which of the system's notifications a removal takes, read from what the system stores
/// (issue #81), and what becomes of those an earlier build left (issue #60). Nothing is handed
/// to the notification center. Invented identifiers only.
@MainActor
struct ReminderRemovalTests {
    private static let owner = AccountID(rawValue: "account-a")
    private static let fireAt = Date(timeIntervalSince1970: 1_800_000_000)

    private func reminder(
        _ id: ReminderID, title: String? = nil, of account: AccountID? = owner
    ) -> ReminderNotificationRequest {
        ReminderNotificationRequest(
            reminderID: id, taskID: "t", fireAt: Self.fireAt, title: title, accountID: account)
    }

    private func stored(_ identifier: String, _ userInfo: [String: String]) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.userInfo = userInfo
        return UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
    }

    private func stored(_ request: ReminderNotificationRequest) -> UNNotificationRequest {
        stored(request.identifier, request.userInfo)
    }

    @Test func onlyContentFreeOnesOfTheAccountStay() {
        let titled = reminder("titled", title: "Buy milk")
        let foreign = reminder("foreign", of: AccountID(rawValue: "account-b"))
        let snooze = SnoozedReminderRequest(reminder: reminder("snoozed"), fireAt: Self.fireAt)
        let titledSnooze = SnoozedReminderRequest(
            reminder: reminder("titled-snooze", title: "Buy milk"), fireAt: Self.fireAt)
        let requests = [
            stored(reminder("kept")), stored(titled), stored(foreign), stored(reminder("legacy", of: nil)),
            stored(snooze.identifier, snooze.userInfo), stored(titledSnooze.identifier, titledSnooze.userInfo),
            stored("opentodo.reminder.unreadable", [:]),
            // Not reminders: other code removes them.
            stored("opentodo.team.assigned.t.1", [:]), stored("opentodo.followup.t", [:]),
        ]
        let owner = Self.owner
        #expect(
            UserNotificationReminderCenter.removable(requests, unless: { $0.isContentFree(of: owner) }) == [
                titled.identifier, foreign.identifier, reminder("legacy", of: nil).identifier,
                titledSnooze.identifier, "opentodo.reminder.unreadable",
            ])
    }

    @Test func removingAllTakesEveryReminderAndSnooze() {
        let snooze = SnoozedReminderRequest(reminder: reminder("snoozed"), fireAt: Self.fireAt)
        let requests = [
            stored(reminder("a")), stored(snooze.identifier, snooze.userInfo),
            stored("opentodo.team.assigned.t.1", [:]),
        ]
        #expect(
            UserNotificationReminderCenter.removable(requests, unless: { _ in false })
                == [reminder("a").identifier, snooze.identifier])
    }

    /// Two accounts with the same reminder ID and time, as this build and Dayline 1.0 name them.
    @Test func removalGoesByTheUserInfoInBothForms() {
        let (mine, foreign) = (reminder("r"), reminder("r", of: AccountID(rawValue: "account-b")))
        let owner = Self.owner
        #expect(mine.identifier != foreign.identifier)
        #expect(
            UserNotificationReminderCenter.removable(
                [stored(mine), stored(foreign), stored(mine.localIdentifier, mine.userInfo)],
                unless: { $0.isContentFree(of: owner) }) == [foreign.identifier])
        #expect(
            UserNotificationReminderCenter.removable(
                [stored(mine), stored(foreign.localIdentifier, foreign.userInfo)],
                unless: { $0.isContentFree(of: owner) }) == [foreign.localIdentifier])
    }

    /// What a server restore can take away (issue #81): every kind that names a task and its account,
    /// read from what the system stores. Which of them go is decided for each account.
    @Test func taskNotificationsAreReadFromWhatTheSystemStores() {
        let mine = reminder("r", title: "Buy milk")
        let foreign = reminder("r", title: "Buy milk", of: AccountID(rawValue: "account-b"))
        let snooze = SnoozedReminderRequest(reminder: mine, fireAt: Self.fireAt)
        let followUp = ReminderFollowUpRequest(
            reason: .needsConnection, taskID: "t", title: "Buy milk", accountID: Self.owner)
        let team = TeamNotificationRequest(
            kind: .completed, taskID: "t", title: "Buy milk", accountID: Self.owner, at: Self.fireAt)
        var place = LocationNotificationRequest(
            reminderID: "r", taskID: "t", direction: .arrive, firedAt: Self.fireAt, title: "Buy milk",
            placeName: "Shop")
        place.accountID = Self.owner
        let requests = [
            stored(mine), stored(foreign), stored(snooze.identifier, snooze.userInfo),
            stored(followUp.identifier, followUp.userInfo), stored(team.identifier, team.userInfo),
            stored(place.identifier, place.userInfo),
            // Nobody's: without an account, under another account's identifier, or not about a task.
            stored(reminder("legacy", of: nil)), stored(foreign.identifier, mine.userInfo),
            stored("opentodo.reminder.unreadable", [:]), stored("something.else", mine.userInfo),
        ]
        let found = UserNotificationReminderCenter.taskNotifications(among: requests)
        #expect(
            found.map(\.identifier) == [
                mine.identifier, foreign.identifier, snooze.identifier, followUp.identifier, team.identifier,
                place.identifier,
            ])
        #expect(found.allSatisfy { $0.taskID == "t" })
        #expect(found.filter { $0.accountID != Self.owner }.map(\.identifier) == [foreign.identifier])
    }

    @Test func anEarlierSnoozeKeepsItsContentAndTime() throws {
        let snooze = SnoozedReminderRequest(reminder: reminder("r", title: "Buy milk"), fireAt: Self.fireAt)
        let content = UserNotificationReminderCenter.content(of: snooze)
        let now = Self.fireAt.addingTimeInterval(-90)
        let adoption = EarlierReminderAdoption(
            [(identifier: snooze.localIdentifier, userInfo: content.userInfo)], at: now)
        let request = UserNotificationReminderCenter.adopted(content, by: try #require(adoption.steps.first), at: now)
        #expect(request.identifier == snooze.identifier)
        #expect(request.content.title == "Buy milk")
        #expect(request.content.body == content.body)
        #expect(request.content.categoryIdentifier == content.categoryIdentifier)
        let trigger = try #require(request.trigger as? UNTimeIntervalNotificationTrigger)
        #expect(trigger.timeInterval == 90)
        #expect(!trigger.repeats)

        // Read back in either form, but not under another account's identifier.
        #expect(UserNotificationReminderCenter.pendingSnooze(request) == snooze)
        let earlier = stored(snooze.localIdentifier, snooze.userInfo)
        #expect(UserNotificationReminderCenter.pendingSnooze(earlier) == snooze)
        var foreign = snooze
        foreign.reminder.accountID = AccountID(rawValue: "account-b")
        #expect(UserNotificationReminderCenter.pendingSnooze(stored(foreign.identifier, snooze.userInfo)) == nil)
    }

    @Test func earlierRequestsAboutToFireAreUpdatedInPlace() throws {
        let mine = reminder("r")
        let snooze = SnoozedReminderRequest(reminder: mine, fireAt: Self.fireAt)
        let old = stored(mine.localIdentifier, mine.userInfo)
        let oldSnooze = stored(snooze.localIdentifier, snooze.userInfo)
        let pending = [old, oldSnooze]
        let adoption = EarlierReminderAdoption(
            pending.map { (identifier: $0.identifier, userInfo: $0.content.userInfo) },
            at: Self.fireAt.addingTimeInterval(-1))
        #expect(adoption.steps.isEmpty && adoption.leavesSome)
        let names = UserNotificationReminderCenter.earlierIdentifiers(in: pending)
        #expect(names == [mine.identifier: old.identifier, snooze.identifier: oldSnooze.identifier])
        let scheduled = try #require(UserNotificationReminderCenter.pendingReminder(old))
        #expect(scheduled.identifier == mine.identifier)
        #expect(scheduled.request == mine)
        let other = reminder("r", of: AccountID(rawValue: "b"))
        #expect(names[other.identifier] == nil)
        #expect(names[SnoozedReminderRequest(reminder: other, fireAt: Self.fireAt).identifier] == nil)

        let both = pending + [stored(mine), stored(snooze.identifier, snooze.userInfo)]
        #expect(UserNotificationReminderCenter.earlierIdentifiers(in: both).isEmpty)
        #expect(UserNotificationReminderCenter.earlierIdentifiers(in: []).isEmpty)
    }

    @Test func aFollowUpTakesThePlaceOfAnEarlierBuilds() {
        let followUp = ReminderFollowUpRequest(
            reason: .needsConnection, taskID: "t", title: nil, accountID: Self.owner)
        var foreign = followUp
        foreign.accountID = AccountID(rawValue: "account-b")
        #expect(
            UserNotificationFollowUpPoster.replaced(
                by: followUp,
                among: [
                    stored(followUp.localIdentifier, followUp.userInfo), stored(followUp.identifier, followUp.userInfo),
                ]) == [followUp.localIdentifier])
        #expect(
            UserNotificationFollowUpPoster.replaced(
                by: followUp, among: [stored(foreign.localIdentifier, foreign.userInfo)]
            ).isEmpty)
    }
}
