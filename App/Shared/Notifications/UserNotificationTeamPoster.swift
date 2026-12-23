import Foundation
import OpenTodoFeatures
import UserNotifications

/// Posts team notifications (issue #159, T5) through `UNUserNotificationCenter`, at once:
/// "Ben assigned you a task", "Ben completed a task", "Ben reopened a task" or "Ben
/// commented" where the memberships name the member (issue #334), else "Assigned to you",
/// "Completed by a team member", "Reopened by a team member" or "New comment"; with the
/// task's title, or "A shared task" when the title is encrypted, and a
/// new comment's first words. A tap opens the task (``ReminderNotificationDelegate``).
///
/// Upstream shows the title "when that device has the task" (docs/assignment-notifications.md
/// v1.15.0), which is always so here; an end-to-end encrypted title never appears. Like a
/// reminder, a team notification follows Show task titles (Settings › Notifications): with
/// it off, the text is "A shared task", without the title or a comment's words (December
/// 2026 audit). Who made the change still shows, except for an encrypted account, whose
/// requests carry nothing but the kind of change (issue #81).
struct UserNotificationTeamPoster: TeamNotificationPoster, @unchecked Sendable {
    // UNUserNotificationCenter is thread-safe; it is not marked Sendable.
    private let center: UNUserNotificationCenter
    /// Show task titles, read for every batch.
    private let showsTitles: @MainActor @Sendable () -> Bool

    init(center: UNUserNotificationCenter = .current(), showsTitles: @escaping @MainActor @Sendable () -> Bool) {
        self.center = center
        self.showsTitles = showsTitles
    }

    func post(_ requests: [TeamNotificationRequest]) async {
        let showsTitles = await showsTitles()
        for request in requests {
            let content = Self.content(request, showsTitles: showsTitles)
            // Best effort, as upstream's: one the system refuses is not tried again.
            try? await center.add(UNNotificationRequest(identifier: request.identifier, content: content, trigger: nil))
        }
    }

    /// The notification for `request`; `showsTitles` is Show task titles.
    static func content(_ request: TeamNotificationRequest, showsTitles: Bool) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = title(request)
        content.body = body(request, showsTitles: showsTitles)
        content.sound = .default
        content.threadIdentifier = "opentodo.team"
        content.userInfo = request.userInfo
        return content
    }

    func removeAll() async {
        let delivered = await center.deliveredNotifications().map(\.request.identifier)
            .filter(TeamNotificationRequest.isTeamIdentifier)
        center.removeDeliveredNotifications(withIdentifiers: delivered)
    }

    static func title(_ request: TeamNotificationRequest) -> String {
        // Who made the change, where the memberships name them (issue #334), as upstream's
        // push: "Ben assigned you a task" (web/src/locales/messages.json v1.15.0).
        if let name = request.actorName {
            switch request.kind {
            case .assigned: return String(localized: "\(name) assigned you a task", table: "TeamNotifications")
            case .completed: return String(localized: "\(name) completed a task", table: "TeamNotifications")
            case .reopened: return String(localized: "\(name) reopened a task", table: "TeamNotifications")
            case .commented: return String(localized: "\(name) commented", table: "TeamNotifications")
            }
        }
        return switch request.kind {
        case .assigned: String(localized: "Assigned to you", table: "TeamNotifications")
        case .completed: String(localized: "Completed by a team member", table: "TeamNotifications")
        case .reopened: String(localized: "Reopened by a team member", table: "TeamNotifications")
        case .commented: String(localized: "New comment", table: "TeamNotifications")
        }
    }

    static func body(_ request: TeamNotificationRequest, showsTitles: Bool) -> String {
        let sharedTask = String(localized: "A shared task", table: "TeamNotifications")
        guard showsTitles else { return sharedTask }
        let task = request.title ?? sharedTask
        guard request.kind == .commented, let excerpt = request.excerpt else { return task }
        return String(localized: "\(task): \(excerpt)", table: "TeamNotifications")
    }
}
