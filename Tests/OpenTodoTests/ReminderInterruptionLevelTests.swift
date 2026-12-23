import Foundation
import OpenTodoFeatures
import OpenTodoModel
import Testing
import UserNotifications
@testable import OpenTodo

/// What the system gets for a Time Sensitive reminder (issue #44): the interruption level, only
/// where the request has it. Invented identifiers only.
@MainActor
struct ReminderInterruptionLevelTests {
    private func request(isTimeSensitive: Bool) -> ReminderNotificationRequest {
        ReminderNotificationRequest(
            reminderID: "invented", taskID: "invented", fireAt: Date(timeIntervalSince1970: 1_796_724_000),
            title: nil, isTimeSensitive: isTimeSensitive)
    }

    @Test(arguments: [false, true])
    func reminder(isTimeSensitive: Bool) {
        let request = request(isTimeSensitive: isTimeSensitive)
        let content = UserNotificationReminderCenter.content(of: request)
        let expected: UNNotificationInterruptionLevel = isTimeSensitive ? .timeSensitive : .active
        #expect(content.interruptionLevel == expected)
        #expect(ReminderNotificationRequest(userInfo: content.userInfo) == request)
    }

    @Test(arguments: ReminderSnoozeChoice.allCases, [false, true])
    func snooze(choice: ReminderSnoozeChoice, isTimeSensitive: Bool) {
        let snooze = SnoozedReminderRequest(
            reminder: request(isTimeSensitive: isTimeSensitive),
            fireAt: Date(timeIntervalSince1970: 1_796_727_600), choice: choice)
        let content = UserNotificationReminderCenter.content(of: snooze)
        let expected: UNNotificationInterruptionLevel =
            isTimeSensitive && choice != .tomorrowMorning ? .timeSensitive : .active
        #expect(content.interruptionLevel == expected)
        #expect(SnoozedReminderRequest(userInfo: content.userInfo) == snooze)
    }
}
