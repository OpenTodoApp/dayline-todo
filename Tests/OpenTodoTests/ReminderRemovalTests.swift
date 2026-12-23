import Foundation
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import Testing
import UserNotifications
@testable import OpenTodo

/// Which of the system's notifications a removal takes, read from what the system stores
/// (issue #81). Nothing is handed to the notification center. Invented identifiers only.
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
}
