import Foundation
import OpenTodoFeatures
import OpenTodoModel

#if DEBUG
/// UI tests only (`-OpenTodoStubPermissions YES`, PR #176): the notification permission
/// answers at once and is never asked. In the UI-test simulator the system's
/// `UNUserNotificationCenter.notificationSettings()` does not return, so a switch that
/// reads the permission first (Reminders, Location Reminders) never turned on there.
/// Everything else goes to the system's centre. The real permission flow is checked on a
/// device (docs/workflow.md, "UI tests"). Not compiled into release builds.
struct UITestPermissionReminderCenter: ReminderNotificationCenter {
    let wrapped: any ReminderNotificationCenter

    /// The launch argument that asks for it.
    static var isRequested: Bool {
        UserDefaults.standard.bool(forKey: "OpenTodoStubPermissions")
    }

    func adoptEarlierReminders() async -> Bool { await wrapped.adoptEarlierReminders() }

    func pendingReminders() async -> [PendingReminderNotification] { await wrapped.pendingReminders() }

    func pendingReminderSchedule() async -> (
        reminders: [PendingReminderNotification], snoozes: [SnoozedReminderRequest]
    ) {
        await wrapped.pendingReminderSchedule()
    }

    func add(_ requests: [ReminderNotificationRequest]) async { await wrapped.add(requests) }

    func removePending(_ identifiers: [String]) async { await wrapped.removePending(identifiers) }

    func removeAllReminders() async { await wrapped.removeAllReminders() }

    func removeReminders(unless stays: @Sendable (ReminderNotificationRequest) -> Bool) async {
        await wrapped.removeReminders(unless: stays)
    }

    func removeDelivered(of task: TaskRef) async { await wrapped.removeDelivered(of: task) }

    func deliveredTaskNotifications() async -> [DeliveredTaskNotification] {
        await wrapped.deliveredTaskNotifications()
    }

    func removeDelivered(_ identifiers: [String]) async { await wrapped.removeDelivered(identifiers) }

    func pendingSnoozes() async -> [SnoozedReminderRequest] { await wrapped.pendingSnoozes() }

    func addSnooze(_ request: SnoozedReminderRequest) async { await wrapped.addSnooze(request) }

    /// Not asked yet: turning a switch on shows what it would ask.
    func authorization() async -> ReminderAuthorization { .notDetermined }

    func isTimeSensitiveTurnedOff() async -> Bool { false }

    /// The test does not answer the system's question: as if the user said no.
    func requestAuthorization() async -> Bool { false }
}
#endif
