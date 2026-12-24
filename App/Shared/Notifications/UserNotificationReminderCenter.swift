import Foundation
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import Synchronization
import UserNotifications

/// ``ReminderNotificationCenter`` on the system's `UNUserNotificationCenter` (issue #156):
/// local notifications only; nothing is registered with a push service.
///
/// Each notification fires at its reminder's `fire_at` (a time-interval trigger, so the
/// instant stays right when the device changes time zone) and carries the reminder in its
/// user info. The title is the task's title only when titles are on; otherwise the
/// discreet "OpenTodo reminder" (upstream docs/ios-app.md: "**OpenTodo reminder** for an
/// encrypted account or with task names off"). The second line is the task's due time and,
/// with titles on, its project (``ReminderNotificationBody``, issue #416).
///
/// With Time Sensitive on, a reminder at a time the user chose and its short snoozes have that
/// interruption level (issue #44); every other notification keeps the system's default. It needs
/// the entitlement of App/OpenTodo-iOS.entitlements and App/OpenTodo-Mac.entitlements. The system
/// applies the user's choice in its Settings when the notification shows.
final class UserNotificationReminderCenter: ReminderNotificationCenter, @unchecked Sendable {
    // UNUserNotificationCenter is thread-safe; it is not marked Sendable.
    private let center: UNUserNotificationCenter
    private let now: @Sendable () -> Date
    private let needsEarlierLookup = Mutex(false)

    init(center: UNUserNotificationCenter = .current(), now: @escaping @Sendable () -> Date = { Date() }) {
        self.center = center
        self.now = now
    }

    /// The content is the one the system holds, so nothing an earlier build wrote is read or
    /// written anew. A notification the system refuses to add, because the user turned the
    /// app's notifications off, stays as it was until a later call.
    func adoptEarlierReminders() async -> Bool {
        let pending = await center.pendingNotificationRequests()
        let adoption = EarlierReminderAdoption(
            pending.map { (identifier: $0.identifier, userInfo: $0.content.userInfo) }, at: now())
        var isDone = !adoption.leavesSome
        let canAdd = adoption.steps.contains { !$0.isScheduled } ? await authorization() == .authorized : false
        for step in adoption.steps {
            if !step.isScheduled {
                guard let earlier = pending.first(where: { $0.identifier == step.earlierIdentifier }) else { continue }
                // Permission and the preceding additions can take time.
                let instant = now()
                guard canAdd, step.fireAt.timeIntervalSince(instant) > EarlierReminderAdoption.margin else {
                    isDone = false
                    continue
                }
                do {
                    try await center.add(Self.adopted(earlier.content, by: step, at: instant))
                } catch {
                    isDone = false
                    continue
                }
            }
            center.removePendingNotificationRequests(withIdentifiers: [step.earlierIdentifier])
        }
        needsEarlierLookup.withLock { $0 = !isDone }
        return isDone
    }

    /// Only during an incomplete upgrade. Re-read before writing so that an already
    /// delivered or removed request cannot make a new snooze reuse a legacy identifier.
    private func earlierIdentifiers() async -> [String: String] {
        guard needsEarlierLookup.withLock({ $0 }) else { return [:] }
        return Self.earlierIdentifiers(in: await center.pendingNotificationRequests())
    }

    static func earlierIdentifiers(in pending: [UNNotificationRequest]) -> [String: String] {
        // Include requests about to fire. Replace them in place, never alongside the original.
        let all = EarlierReminderAdoption(
            pending.map { (identifier: $0.identifier, userInfo: $0.content.userInfo) }, at: .distantPast)
        var result: [String: String] = [:]
        for step in all.steps where !step.isScheduled {
            result[step.identifier] = step.earlierIdentifier
        }
        return result
    }

    /// The same notification under the identifier of `step`, at the time it had. Its own trigger
    /// would count its interval from now.
    static func adopted(
        _ content: UNNotificationContent, by step: EarlierReminderAdoption.Step, at now: Date
    ) -> UNNotificationRequest {
        UNNotificationRequest(
            identifier: step.identifier, content: content,
            trigger: UNTimeIntervalNotificationTrigger(
                timeInterval: max(1, step.fireAt.timeIntervalSince(now)), repeats: false))
    }

    func pendingReminders() async -> [PendingReminderNotification] {
        await center.pendingNotificationRequests().compactMap(Self.pendingReminder)
    }

    func pendingReminderSchedule() async -> (
        reminders: [PendingReminderNotification], snoozes: [SnoozedReminderRequest]
    ) {
        let pending = await center.pendingNotificationRequests()
        return (pending.compactMap(Self.pendingReminder), pending.compactMap(Self.pendingSnooze))
    }

    static func pendingReminder(_ request: UNNotificationRequest) -> PendingReminderNotification? {
        guard ReminderNotificationRequest.isReminderIdentifier(request.identifier) else { return nil }
        guard let parsed = ReminderNotificationRequest(userInfo: request.content.userInfo),
            [parsed.identifier, parsed.localIdentifier].contains(request.identifier)
        else { return PendingReminderNotification(identifier: request.identifier, request: nil) }
        return PendingReminderNotification(parsed)
    }

    func add(_ requests: [ReminderNotificationRequest]) async {
        let earlier = await earlierIdentifiers()
        let now = now()
        for request in requests {
            let trigger = UNTimeIntervalNotificationTrigger(
                timeInterval: max(1, request.fireAt.timeIntervalSince(now)), repeats: false)
            // A failure (the system refused one notification) leaves it out until the next
            // reschedule tries again.
            let notification = UNNotificationRequest(
                identifier: earlier[request.identifier] ?? request.identifier,
                content: Self.content(of: request), trigger: trigger)
            try? await center.add(notification)
        }
    }

    static func content(of request: ReminderNotificationRequest) -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = request.title ?? String(localized: "Dayline reminder", table: "Reminders")
        content.body = ReminderNotificationBody.text(
            for: request, shownAt: request.fireAt, calendar: .current, locale: .current, words: bodyWords)
        content.sound = .default
        content.userInfo = request.userInfo
        // Its buttons (issue #27, ``ReminderNotificationCategory/actions``).
        content.categoryIdentifier = request.category.rawValue
        if request.isTimeSensitive { content.interruptionLevel = .timeSensitive }
        return content
    }

    func removePending(_ identifiers: [String]) async {
        let earlier = await earlierIdentifiers()
        center.removePendingNotificationRequests(withIdentifiers: identifiers.map { earlier[$0] ?? $0 })
    }

    func removeAllReminders() async { await removeReminders(unless: { _ in false }) }

    func removeReminders(unless stays: @Sendable (ReminderNotificationRequest) -> Bool) async {
        let pending = Self.removable(await center.pendingNotificationRequests(), unless: stays)
        let delivered = Self.removable(await center.deliveredNotifications().map(\.request), unless: stays)
        center.removePendingNotificationRequests(withIdentifiers: pending)
        center.removeDeliveredNotifications(withIdentifiers: delivered)
    }

    /// The identifiers of the reminders and snoozes among `requests` that do not stay. The user
    /// info says what a notification shows: both are written from the same request.
    static func removable(
        _ requests: [UNNotificationRequest], unless stays: (ReminderNotificationRequest) -> Bool
    ) -> [String] {
        requests.filter { request in
            isReminderOrSnooze(request.identifier)
                && !(ReminderNotificationRequest(userInfo: request.content.userInfo).map(stays) ?? false)
        }.map(\.identifier)
    }

    func removeDelivered(of task: TaskRef) async {
        let delivered = await center.deliveredNotifications().filter { notification in
            Self.isReminderOrSnooze(notification.request.identifier)
                && ReminderNotificationRequest(userInfo: notification.request.content.userInfo)?.taskRef == task
        }
        center.removeDeliveredNotifications(withIdentifiers: delivered.map(\.request.identifier))
    }

    func deliveredTaskNotifications() async -> [DeliveredTaskNotification] {
        Self.taskNotifications(among: await center.deliveredNotifications().map(\.request))
    }

    static func taskNotifications(among requests: [UNNotificationRequest]) -> [DeliveredTaskNotification] {
        requests.compactMap {
            DeliveredTaskNotification(identifier: $0.identifier, userInfo: $0.content.userInfo)
        }
    }

    func removeDelivered(_ identifiers: [String]) async {
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    /// The snoozed notifications (issue #336): only this client's prefix, and only those
    /// whose user info still reads.
    func pendingSnoozes() async -> [SnoozedReminderRequest] {
        await center.pendingNotificationRequests().compactMap(Self.pendingSnooze)
    }

    /// An earlier build's snooze that ``adoptEarlierReminders()`` had to leave counts too: it
    /// exists nowhere else, and an account that closes must be able to keep it.
    static func pendingSnooze(_ request: UNNotificationRequest) -> SnoozedReminderRequest? {
        guard SnoozedReminderRequest.isSnoozeIdentifier(request.identifier),
            let snooze = SnoozedReminderRequest(userInfo: request.content.userInfo),
            [snooze.identifier, snooze.localIdentifier].contains(request.identifier)
        else { return nil }
        return snooze
    }

    /// The words of the second line (issue #416), in the app's language.
    private static var bodyWords: ReminderNotificationWords {
        ReminderNotificationWords(
            today: String(localized: "Today", table: "Reminders"),
            tomorrow: String(localized: "Tomorrow", table: "Reminders"),
            inbox: String(localized: "Inbox", table: "Reminders"))
    }

    /// The snoozed reminder at the snoozed time. Nothing is written anywhere else (issue #336).
    func addSnooze(_ request: SnoozedReminderRequest) async {
        let earlier = await earlierIdentifiers()
        let trigger = UNTimeIntervalNotificationTrigger(
            timeInterval: max(1, request.fireAt.timeIntervalSince(now())), repeats: false)
        // A failure (the system refused it) leaves the reminder as it was: delivered once.
        try? await center.add(
            UNNotificationRequest(
                identifier: earlier[request.identifier] ?? request.identifier,
                content: Self.content(of: request), trigger: trigger))
    }

    /// The same title, second line (the task's due time, not the snooze's), buttons and user info
    /// as the notification it repeats. A Tomorrow Morning snooze is never Time Sensitive.
    static func content(of request: SnoozedReminderRequest) -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = request.reminder.title ?? String(localized: "Dayline reminder", table: "Reminders")
        content.body = ReminderNotificationBody.text(
            for: request, calendar: .current, locale: .current, words: bodyWords)
        content.sound = .default
        content.userInfo = request.userInfo
        content.categoryIdentifier = request.reminder.category.rawValue
        if request.isTimeSensitive { content.interruptionLevel = .timeSensitive }
        return content
    }

    /// A reminder notification or a snoozed one (issue #336).
    private static func isReminderOrSnooze(_ identifier: String) -> Bool {
        ReminderNotificationRequest.isReminderIdentifier(identifier)
            || SnoozedReminderRequest.isSnoozeIdentifier(identifier)
    }

    func authorization() async -> ReminderAuthorization {
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined: .notDetermined
        case .denied: .denied
        // Authorized, provisional and (iPhone only) ephemeral all deliver.
        default: .authorized
        }
    }

    /// Only `disabled` is the user's choice. `notSupported` is a build without the entitlement (a
    /// Mac Debug build), or a permission that was never asked for.
    func isTimeSensitiveTurnedOff() async -> Bool {
        await center.notificationSettings().timeSensitiveSetting == .disabled
    }

    /// Alerts and sounds for reminders, and the badge for the app icon's count (issue
    /// #308): one question for all three, so the badge is never asked on its own.
    func requestAuthorization() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }
}

extension UserNotificationReminderCenter {
    /// Every notification category of the app with its buttons, registered once at launch:
    /// before a notification can arrive, so a cold start from a button finds them. One call
    /// for all of them (``AppNotificationCategory/all(locationReminders:)``), because
    /// `setNotificationCategories` replaces the whole set: the time reminders' (issue #27)
    /// and, on iPhone, the location reminders' (WP-46).
    static func registerCategories(on center: UNUserNotificationCenter = .current()) {
        #if os(iOS)
        let categories = AppNotificationCategory.all(locationReminders: true)
        #else
        let categories = AppNotificationCategory.all(locationReminders: false)
        #endif
        center.setNotificationCategories(Set(categories.compactMap(category)))
    }

    private static func category(_ category: AppNotificationCategory) -> UNNotificationCategory? {
        switch category {
        case .reminder(let reminder):
            return UNNotificationCategory(
                identifier: reminder.rawValue, actions: reminder.actions.map(action), intentIdentifiers: [],
                options: [])
        case .location, .locationWithoutDone:
            #if os(iOS)
            return UserNotificationLocationPoster.category(category)
            #else
            return nil
            #endif
        }
    }

    /// The button of a time reminder; Open is also the location category without Done's
    /// (``UserNotificationLocationPoster/category(_:)``).
    static func action(_ action: ReminderNotificationAction) -> UNNotificationAction {
        var options: UNNotificationActionOptions = []
        if action.opensApp { options.insert(.foreground) }
        if action.requiresUnlock { options.insert(.authenticationRequired) }
        let title: String
        let symbol: String
        switch action {
        case .complete:
            title = String(localized: "Complete", table: "Reminders")
            symbol = "checkmark.circle"
        case .open:
            title = String(localized: "Open", table: "Reminders")
            symbol = "arrow.up.forward.app"
        // Issue #336: the snoozes show the notification again on this device only.
        case .snoozeTenMinutes:
            title = String(localized: "Snooze 10 Min", table: "Reminders")
            symbol = "clock.arrow.circlepath"
        case .snoozeOneHour:
            title = String(localized: "Snooze 1 Hour", table: "Reminders")
            symbol = "clock.arrow.circlepath"
        case .snoozeTomorrowMorning:
            title = String(localized: "Tomorrow Morning", table: "Reminders")
            symbol = "sunrise"
        // Issue #44: changes the task's due date, after a question in the app.
        case .moveToTomorrow:
            title = String(localized: "Move to Tomorrow", table: "Reminders")
            symbol = "calendar"
        }
        return UNNotificationAction(
            identifier: action.rawValue, title: title, options: options,
            icon: UNNotificationActionIcon(systemImageName: symbol))
    }
}

/// Shows a follow-up when Done or Complete on a reminder notification completed nothing
/// (``ReminderFollowUpRequest``, issue #239): at once, with the time reminders' Open-only
/// category, so a tap or Open shows the task. The title names the task only when the
/// request carries it (Show task titles on, a plaintext title); otherwise the text is
/// generic. No sound: it answers the user's own button.
struct UserNotificationFollowUpPoster: ReminderFollowUpPoster, @unchecked Sendable {
    // UNUserNotificationCenter is thread-safe; it is not marked Sendable.
    private let center: UNUserNotificationCenter

    init(center: UNUserNotificationCenter = .current()) {
        self.center = center
    }

    func post(_ followUp: ReminderFollowUpRequest) async {
        let content = UNMutableNotificationContent()
        content.title = Self.title(followUp)
        content.body = Self.body(followUp)
        content.userInfo = followUp.userInfo
        content.categoryIdentifier = followUp.category.rawValue
        // A failure (the system refused it) leaves the user where they were without it.
        try? await center.add(UNNotificationRequest(identifier: followUp.identifier, content: content, trigger: nil))
        // One per task, also when the one before is an earlier build's (issue #60).
        let replaced = Self.replaced(by: followUp, among: await center.deliveredNotifications().map(\.request))
        if !replaced.isEmpty { center.removeDeliveredNotifications(withIdentifiers: replaced) }
    }

    /// The identifiers of the earlier build's follow-ups that `followUp` takes the place of.
    static func replaced(by followUp: ReminderFollowUpRequest, among requests: [UNNotificationRequest]) -> [String] {
        requests.filter { followUp.replaces(identifier: $0.identifier, userInfo: $0.content.userInfo) }
            .map(\.identifier)
    }

    func removeAllFollowUps() async {
        await removeFollowUps(except: [])
    }

    func removeFollowUps(except connected: Set<AccountID>) async {
        let delivered = await center.deliveredNotifications().compactMap { item -> String? in
            let request = item.request
            guard ReminderFollowUpRequest.isFollowUpIdentifier(request.identifier) else { return nil }
            if let owner = ReminderFollowUpRequest.target(fromUserInfo: request.content.userInfo)?.accountID,
                connected.contains(owner)
            {
                return nil
            }
            return request.identifier
        }
        center.removeDeliveredNotifications(withIdentifiers: delivered)
    }

    static func title(_ followUp: ReminderFollowUpRequest) -> String {
        guard let title = followUp.title else {
            return String(localized: "Couldn't complete the task", table: "Reminders")
        }
        return String(localized: "Couldn't complete “\(title)”", table: "Reminders")
    }

    static func body(_ followUp: ReminderFollowUpRequest) -> String {
        switch followUp.reason {
        case .needsConnection:
            String(
                localized: "Completing a repeating task needs a connection to your server. Open Dayline to try again.",
                table: "Reminders")
        case .accountLocked:
            String(localized: "Unlock your account in Dayline, then complete the task there.", table: "Reminders")
        case .accountUnavailable:
            String(
                localized: "This account can’t be used right now. Open it in Dayline, then complete the task there.",
                table: "Reminders")
        case .occurrenceMoved:
            String(
                localized:
                    "The occurrence this reminder was for has already been completed, skipped or moved. Nothing was completed.",
                table: "Reminders")
        }
    }
}
