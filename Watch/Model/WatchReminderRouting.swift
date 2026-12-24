import Foundation
import Observation
import OpenTodoModel
import OpenTodoWatchBridge
import UserNotifications

/// The iPhone's reminder notifications on the Watch (issue #27): the Watch schedules none
/// of its own and registers no categories, so it shows the iPhone's notifications with the
/// iPhone's buttons. When watchOS hands a tap or a button to the Watch app, this shows the
/// task (``pendingTaskID``, taken by ``WatchTodayView``) or queues its completion
/// (``WatchTodayStore/completeFromReminder(_:accountKey:due:namesake:)``: only a task the Watch shows
/// open, and of a repeating task only the occurrence the notification is about). A notification can still be on the Watch after the iPhone opened another account,
/// where its task ID can name another task: the response is dropped unless the Watch shows
/// the account the notification names (issue #60, `WatchReminderResponse.isAllowed`). A tap
/// or Open on the iPhone's follow-up (Complete could not complete, issue #239) shows its
/// task the same way (issue #248), and so does a tap or Open on the iPhone's location
/// notification (issue #263; its Done and Dismiss run on the iPhone, never here).
@Observable
@MainActor
final class WatchReminderRouter {
    /// The task a tapped notification asks to show, until the Today list takes it.
    private(set) var pending: WatchTaskRoute?
    var pendingTaskID: TaskID? { pending?.id }
    @ObservationIgnored private var complete: ((TaskID, String?, CalendarDay?, String?) -> Void)?
    @ObservationIgnored private var opens: ((TaskID, String?) -> Bool)?
    private let delegate = WatchReminderDelegate()

    /// Becomes the notification delegate, at launch (a tap that launched the app arrives
    /// right after).
    /// - Parameters:
    ///   - opens: whether a notification of that account may show its task here.
    ///   - complete: queues a completion for a notification of that account, which names that due
    ///     date and namesake.
    func start(
        opens: @escaping (TaskID, String?) -> Bool,
        complete: @escaping (TaskID, String?, CalendarDay?, String?) -> Void
    ) {
        self.opens = opens
        self.complete = complete
        delegate.router = self
        UNUserNotificationCenter.current().delegate = delegate
    }

    /// - Parameters:
    ///   - accountKey: the account the notification names
    ///     (`WatchReminderResponse.accountKey(fromUserInfo:)`).
    ///   - due: the due date it names (`WatchReminderResponse.due(fromUserInfo:)`).
    ///   - namesake: which task it is about (`WatchReminderResponse.namesake(fromUserInfo:)`).
    func handle(
        _ response: WatchReminderResponse, accountKey: String?, due: CalendarDay? = nil, namesake: String? = nil
    ) {
        guard let accountKey, !accountKey.isEmpty else { return }
        switch response {
        case let .open(taskID):
            guard opens?(taskID, accountKey) == true else { return }
            pending = WatchTaskRoute(id: taskID, account: .account(accountKey))
        case let .complete(taskID): complete?(taskID, accountKey, due, namesake)
        }
    }

    /// The task to show, once.
    func take() -> WatchTaskRoute? {
        defer { pending = nil }
        guard let pending, opens?(pending.id, pending.account.key) == true else { return nil }
        return pending
    }

    /// How a notification is shown while the Watch app is in front: a reminder or a
    /// location notification with its sound, a follow-up without one (as on the iPhone),
    /// anything else not at all.
    nonisolated static func presentationOptions(forIdentifier identifier: String) -> UNNotificationPresentationOptions {
        guard let kind = WatchReminderResponse.Kind(identifier: identifier) else { return [] }
        return kind.playsSound ? [.banner, .list, .sound] : [.banner, .list]
    }
}

/// Reads a tap or a button of a reminder notification, a follow-up or a location
/// notification for ``WatchReminderRouter``.
@MainActor
private final class WatchReminderDelegate: NSObject, @MainActor UNUserNotificationCenterDelegate {
    // Set once, on the main actor, before the delegate is installed; read on the main actor.
    weak var router: WatchReminderRouter?

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler(WatchReminderRouter.presentationOptions(forIdentifier: notification.request.identifier))
    }

    // As on iPhone, finish the system's tap callback on the main actor (TF-2).
    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let request = response.notification.request
        guard
            let reminder = WatchReminderResponse(
                identifier: request.identifier, actionIdentifier: response.actionIdentifier,
                isDefaultAction: response.actionIdentifier == UNNotificationDefaultActionIdentifier,
                userInfo: request.content.userInfo)
        else { return }
        guard let accountKey = WatchReminderResponse.accountKey(fromUserInfo: request.content.userInfo) else { return }
        let due = WatchReminderResponse.due(fromUserInfo: request.content.userInfo)
        let namesake = WatchReminderResponse.namesake(fromUserInfo: request.content.userInfo)
        router?.handle(reminder, accountKey: accountKey, due: due, namesake: namesake)
    }
}
