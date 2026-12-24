import Foundation
import OpenTodoCredentials
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

/// Whose task a delivered notification is about (issue #81). Only a sure answer may remove one.
@Suite("Delivered notifications about a task")
struct DeliveredTaskNotificationTests {
    private static let alpha = AccountID(rawValue: "account-alpha")
    private static let beta = AccountID(rawValue: "account-beta")

    /// One of every kind about task "t", as the app hands it to the system.
    private static func all(of account: AccountID?) -> [(identifier: String, userInfo: [String: String])] {
        let reminder = ReminderNotificationRequest(
            reminderID: "r", taskID: "t", fireAt: reminderNow, title: "Leftover", accountID: account)
        let snooze = SnoozedReminderRequest(reminder: reminder, fireAt: reminderNow)
        let followUp = ReminderFollowUpRequest(
            reason: .occurrenceMoved, taskID: "t", title: "Leftover", accountID: account)
        let team = TeamNotificationRequest(
            kind: .assigned, taskID: "t", title: "Leftover", accountID: account, at: reminderNow)
        var place = LocationNotificationRequest(
            reminderID: "r", taskID: "t", direction: .leave, firedAt: reminderNow, title: "Leftover", placeName: nil)
        place.accountID = account
        return [
            (reminder.identifier, reminder.userInfo), (snooze.identifier, snooze.userInfo),
            (followUp.identifier, followUp.userInfo), (team.identifier, team.userInfo),
            (place.identifier, place.userInfo),
        ]
    }

    @Test("Every kind names its task and account")
    func kinds() {
        for (identifier, userInfo) in Self.all(of: Self.alpha) {
            #expect(
                DeliveredTaskNotification(identifier: identifier, userInfo: userInfo)
                    == DeliveredTaskNotification(identifier: identifier, accountID: Self.alpha, taskID: "t"))
        }
    }

    @Test("Without an account, or under another account's identifier, it is nobody's")
    func unsure() {
        for (identifier, userInfo) in Self.all(of: nil) {
            #expect(DeliveredTaskNotification(identifier: identifier, userInfo: userInfo) == nil)
            #expect(DeliveredTaskNotification(identifier: identifier, userInfo: [:]) == nil)
        }
        for (mine, theirs) in zip(Self.all(of: Self.alpha), Self.all(of: Self.beta)) {
            #expect(DeliveredTaskNotification(identifier: theirs.identifier, userInfo: mine.userInfo) == nil)
        }
    }

    @Test("An earlier build's identifier names no account, so its user info says whose it is")
    func earlier() {
        for (old, new) in zip(Self.all(of: nil), Self.all(of: Self.alpha)) {
            let notification = DeliveredTaskNotification(identifier: old.identifier, userInfo: new.userInfo)
            #expect(notification?.accountID == Self.alpha)
            #expect(notification?.taskID == "t")
        }
    }

    @Test("Any other notification is left alone")
    func others() {
        let userInfo = Self.all(of: Self.alpha)[0].userInfo
        for identifier in ["", "opentodo.region.r", "something.else"] {
            #expect(DeliveredTaskNotification(identifier: identifier, userInfo: userInfo) == nil)
        }
    }
}
