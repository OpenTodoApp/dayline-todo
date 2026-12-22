import Foundation
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI
import UserNotifications

/// Reminders as local notifications for the app (issue #156; docs/architecture.md ›
/// Reminders): the settings, the scheduler on `UNUserNotificationCenter`, the
/// notification buttons and opening a notification (issue #27), and the background
/// refresh's steps (asked for by `AppBackgroundSync`, issue #377). On iPhone also the location reminders (WP-46, issue #93; docs/architecture.md
/// › Location reminders). The team notifications too (issue #159): local notifications about
/// shared tasks, from what this device pulls when it syncs (``team``). One for the app's
/// lifetime.
///
/// `AppAccounts` connects it from the app's `init()` (so a background launch has it too),
/// points it at each new account repository (none while signed out or on fixture data,
/// which removes every reminder notification) and reports the scene phase.
///
/// Privacy (issue #81): ``applyPrivacy(_:)`` takes the account session's
/// ``IntegrationPrivacy``. While it discloses nothing of the open account (locked or
/// unknown), the account is followed as if none were open: every reminder, team, follow-up
/// and location notification is removed, the badge shows no count, and no button or tap
/// changes anything. While it redacts (encrypted and unlocked, no export grant), reminders
/// still fire but name no task, project or place, whatever Show Task Titles says. A step
/// down removes what was delivered under the previous policy. ``IntegrationPrivacy/legacy``
/// (the default) keeps the 1.0 behavior.
@MainActor
final class AppReminders {
    static let shared = AppReminders()

    /// Settings › Notifications binds to it (``ReminderSettingsSection``).
    let settings: ReminderSettingsModel
    /// The count on the app icon (issue #308); Settings › Notifications binds to it
    /// (``AppBadgeSettingsSection``). It follows the same account as the reminders.
    let badge: AppBadgeModel
    let coordinator: ReminderCoordinator
    /// Acts on a tap or a button of a notification, for the open account only.
    let responses: ReminderResponseHandler
    /// Team notifications (issue #159); Settings › Notifications › Shared Tasks binds to
    /// its settings (``TeamNotificationSettingsSection``).
    let team: TeamNotificationCoordinator
    /// The notifications bell's entries and read marks (``NotificationBell``).
    let inbox: NotificationInbox
    /// The task a tapped notification asks to show.
    var router: ReminderTaskRouter { responses.router }
    #if os(iOS)
    /// Location reminders on this iPhone; Settings › Notifications binds to its settings
    /// (``LocationReminderSettingsSection``).
    let location: LocationReminderCoordinator
    private let regions: CoreLocationRegionMonitor
    private let locationAccess: CoreLocationAccess
    #endif

    private let delegate: ReminderNotificationDelegate
    private var isConnected = false
    private var session: AccountSession?
    private var repository: (any Repository)?
    /// What notifications may show and do (issue #81); the 1.0 behavior until the account
    /// session connects a policy (`AppIntegrationPrivacy`).
    private(set) var privacy = IntegrationPrivacy.legacy
    /// The session of the last ``follow(_:session:)``, followed again when ``privacy`` changes.
    private var followedSession: AccountSession?
    /// Whose repository ``repository`` is: the session names the next account before its
    /// repository is followed.
    private var followedAccount: String?
    /// Whether the follow-ups, team and location notifications may name tasks, projects and
    /// places: off while ``privacy`` redacts, whatever Show Task Titles says.
    private let titleGate: NotificationTitleGate

    private init() {
        let center = Self.notificationCenter()
        let settings = ReminderSettingsModel(store: UserDefaultsReminderPreferencesStore(), center: center)
        self.settings = settings
        let titleGate = NotificationTitleGate()
        self.titleGate = titleGate
        badge = AppBadgeModel(store: UserDefaultsAppBadgePreferencesStore(), system: Self.badgeSystem())
        let coordinator = ReminderCoordinator(scheduler: ReminderScheduler(center: center), settings: settings)
        self.coordinator = coordinator
        // A follow-up says why Complete or Done wrote nothing (issue #239). After a button
        // the queue is read again: a snooze takes a slot of the system's 64 (finding D-7).
        let responses = ReminderResponseHandler(
            center: center, serialized: { await coordinator.serialized($0) },
            reschedule: { await coordinator.rescheduleNow(reconcileSince: .now) },
            followUps: UserNotificationFollowUpPoster(),
            showsTitles: { settings.preferences.showsTitles && titleGate.showsTitles })
        self.responses = responses
        let teamStore = UserDefaultsTeamNotificationStore()
        let inbox = NotificationInbox()
        self.inbox = inbox
        // Shared-task notifications follow Show task titles like reminders.
        team = TeamNotificationCoordinator(
            settings: TeamNotificationSettingsModel(store: teamStore, center: center),
            poster: UserNotificationTeamPoster(showsTitles: {
                settings.preferences.showsTitles && titleGate.showsTitles
            }),
            logs: teamStore, inbox: inbox)
        #if os(iOS)
        let access = CoreLocationAccess()
        let regions = CoreLocationRegionMonitor()
        let location = LocationReminderCoordinator(
            settings: LocationReminderSettingsModel(
                store: UserDefaultsLocationReminderPreferencesStore(), authorizer: access, notifications: center),
            monitor: regions, notifications: UserNotificationLocationPoster(), position: access,
            showsTitles: { settings.preferences.showsTitles && titleGate.showsTitles },
            postFollowUp: { followUp in await responses.postFollowUp(followUp, for: followUp.accountID) })
        access.onPosition = { [weak location] position in location?.positionChanged(position) }
        self.location = location
        self.regions = regions
        locationAccess = access
        delegate = ReminderNotificationDelegate(responses: responses, inbox: inbox, location: location)
        #else
        delegate = ReminderNotificationDelegate(responses: responses, inbox: inbox)
        #endif
    }

    /// The system's notification centre; in UI tests that ask for it, one whose permission
    /// answers at once (``UITestPermissionReminderCenter``, Debug builds only).
    private static func notificationCenter() -> any ReminderNotificationCenter {
        let system = UserNotificationReminderCenter()
        #if DEBUG
        if UITestPermissionReminderCenter.isRequested { return UITestPermissionReminderCenter(wrapped: system) }
        #endif
        return system
    }

    /// The app icon's badge; in UI tests that stub the permission, one whose permission
    /// answers at once (``UITestPermissionAppBadge``, Debug builds only).
    private static func badgeSystem() -> any AppBadgeSystem {
        let system = SystemAppBadge()
        #if DEBUG
        if UITestPermissionReminderCenter.isRequested { return UITestPermissionAppBadge(wrapped: system) }
        #endif
        return system
    }

    /// Once, from the app's `init()`: the notification categories (every kind in one call:
    /// time reminders, and on iPhone location reminders) and delegate (a tap or a button
    /// that launched the app arrives right after launch) and the background refresh.
    func connect(session: AccountSession?) {
        guard !isConnected else { return }
        isConnected = true
        self.session = session
        UserNotificationReminderCenter.registerCategories()
        UNUserNotificationCenter.current().delegate = delegate
        #if os(iOS)
        // At every launch, also a background one for a crossed circle: the monitor of the
        // same name reports it (kept until the account is open).
        let location = location
        regions.startEvents { event in await location.regionEvent(event) }
        #endif
        // Registered at every launch, before the app finishes launching, with or without a
        // live session (issue #303): going to the background asks for the next refresh, and
        // iOS ends the app for a request whose task was never registered. Without a session
        // (fixture data) a refresh has nothing to do and completes at once. A refresh also
        // updates the app icon's count (issue #308).
        let (coordinator, badge, team) = (coordinator, badge, team)
        #if os(iOS)
        let locationReminders: LocationReminderCoordinator? = location
        #else
        let locationReminders: LocationReminderCoordinator? = nil
        #endif
        Task { @MainActor in
            for await _ in NotificationCenter.default.notifications(named: .NSSystemClockDidChange) {
                coordinator.appBecameActive()
            }
        }
        // The second line of a pending notification is written in the language, 12/24-hour
        // setting and time zone of the moment it was scheduled (issue #416): a change of
        // either writes the pending ones again.
        Task { @MainActor in
            for await _ in NotificationCenter.default.notifications(
                named: NSLocale.currentLocaleDidChangeNotification)
            {
                coordinator.textFormatChanged()
            }
        }
        Task { @MainActor in
            for await _ in NotificationCenter.default.notifications(named: .NSSystemTimeZoneDidChange) {
                coordinator.textFormatChanged()
            }
        }
        BackgroundRefreshTask.register { kind in
            guard let session else { return nil }
            return BackgroundRefreshSteps.live(
                session: session, reminders: coordinator, badge: badge, teamNotifications: team,
                locationReminders: locationReminders, kind: kind,
                // Commands queued by the extensions (WP-51) go into the same sync run.
                beforeSync: { await AppExtensionLink.shared.takeIn(sendsChanges: false) },
                // The widgets and the Watch show what the run brought (issue #377).
                publish: { await AppBackgroundSync.publish() },
                scheduleNext: { BackgroundRefreshTask.scheduleNext() })
        }
        // The first request follows from `AppBackgroundSync.connect` (issue #377).
    }

    /// The account's repository changed: every notification of the previous account is
    /// removed, then the new account's are scheduled (none for `nil`); taps and buttons act
    /// on the new account only. An account that stays signed in gets its snoozes back when it
    /// opens again, also after a restart of the app.
    func follow(_ repository: (any Repository)?, session: AccountSession?) {
        self.repository = repository
        followedSession = session
        followedAccount = repository == nil ? nil : session?.account?.id.rawValue
        // Issue #81: what the policy allows for the open account. Without a repository there
        // is nothing to show either way.
        let disclosure: IntegrationPrivacy.Disclosure =
            repository == nil ? .full : privacy.disclosure(for: session?.account?.id.rawValue)
        titleGate.showsTitles = disclosure == .full
        coordinator.setHidesTitles(disclosure != .full)
        // The repository the notifications may follow: none while nothing may be disclosed.
        let notified = disclosure == .none ? nil : repository
        coordinator.follow(
            notified.map { RepositoryReminderSource(repository: $0) },
            account: notified == nil ? nil : session?.account?.id,
            // Issue #60: a switch keeps the snoozes of the account that closes, in its own
            // data folder. None without a live account's folder (fixture data).
            holdingSnoozesOf: ReminderCoordinator.snoozeHolders(
                in: session, disclosesOpenAccount: disclosure == .full),
            heldIn: HeldSnoozeFiles(session: session))
        responses.follow(session: notified == nil ? nil : session)
        // Before the team notifications, which write into it. Its file goes with the
        // account's data folder at sign-out. In the app only, so not withheld.
        inbox.follow(
            repository == nil ? nil : session?.account?.id,
            store: session?.dataFolder.map { FileNotificationInboxStore(url: $0.notificationInbox) })
        // Team notifications come only from a live account's sync runs, and only once the
        // server has reported the account's ID ("never for your own changes").
        team.follow(
            notified.flatMap { repository in
                TeamNotificationAccount.live(
                    repository, account: session?.account?.id, serverID: session?.account?.account.userID)
            })
        // The account's own repository: every workspace counts (issue #308).
        badge.follow(notified)
        #if os(iOS)
        if repository != nil, notified == nil {
            // Withheld: the circles and their notifications go; they come back with the policy.
            location.follow(nil)
        } else {
            followLocation(notified)
        }
        #endif
    }

    /// The account session's privacy policy for notifications (issue #81). A change of what
    /// it allows for the open account follows the account again; a step down first removes
    /// the team, follow-up and location notifications delivered under the previous policy
    /// (the reminders' own are removed by ``ReminderCoordinator``).
    func applyPrivacy(_ privacy: IntegrationPrivacy) {
        let account = followedAccount
        let previous = self.privacy.disclosure(for: account)
        self.privacy = privacy
        let next = privacy.disclosure(for: account)
        guard let repository, previous != next else { return }
        if next < previous {
            team.follow(nil)
            responses.follow(session: nil)
            #if os(iOS)
            location.follow(nil)
            #endif
        }
        // A switch is under way: this repository is not the session's account's, and must not
        // be followed under its name. The next account is followed under the new policy.
        guard followedSession?.account?.id.rawValue == followedAccount else { return }
        follow(repository, session: followedSession)
    }

    #if os(iOS)
    /// Location reminders follow the account too. Without a repository the circles stay
    /// while an account is still stored (its data could not be opened yet, or another
    /// account is about to open): sign-out removes the account right after closing its
    /// repository, so that is checked once the current change is done.
    private func followLocation(_ repository: (any Repository)?) {
        if let repository {
            location.follow(LocationReminderAccount(repository: repository, dataFolder: session?.dataFolder, id: session?.account?.id))
            return
        }
        guard session != nil else {
            // Fixture data: nothing is watched.
            location.follow(nil)
            return
        }
        location.pause()
        Task { @MainActor in
            guard self.repository == nil, self.session?.account == nil else { return }
            self.location.follow(nil)
        }
    }
    #endif

    /// Reschedules when the app becomes active. (The next background run is asked for by
    /// `AppBackgroundSync` when the app goes to the background.)
    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active:
            coordinator.appBecameActive()
            // Badges may have been switched off or on in the system Settings meanwhile.
            let badge = badge
            Task { await badge.refreshPermission() }
            #if os(iOS)
            location.appBecameActive()
            #endif
        default: break
        }
    }
}

/// Whether notifications other than the time reminders may name tasks, projects and places
/// (issue #81): ``AppReminders`` turns it off while the privacy policy redacts. Read by the
/// title closures of the follow-ups, team and location notifications.
@MainActor
final class NotificationTitleGate {
    var showsTitles = true
}

/// Shows reminder notifications while the app is in front too, and hands a tap or a button
/// (Complete, Open) to ``ReminderResponseHandler``. The system waits for a background
/// button's work (the completion, its sync run, a follow-up) before it suspends the app
/// again. On iPhone, a location notification's Done and Dismiss (WP-46) are performed by
/// ``LocationReminderCoordinator``; a tap on one opens its task like a time reminder's. A
/// tap on a follow-up (issue #239), or its Open, opens its task too.
///
/// **Main actor (TestFlight crash TF-2, issue #49).** The system calls the Objective-C
/// method with a completion handler, and UIKit's handler for a tap must run on the main
/// thread. For an `async` witness, Swift runs the work in a task of its own and calls the
/// handler when that task ends, on the task's executor: a `nonisolated` witness ended on
/// a thread of the concurrency pool, and UIKit stopped the app when a reminder was tapped.
/// The main-actor witness's task starts on the main actor and calls the handler there. It
/// asserts nothing about the thread the system calls it on, and the conformance is
/// isolated, so nothing else can call it off the main actor. `willPresent` stays
/// `nonisolated` and answers at once, on the thread it is called on.
@MainActor
final class ReminderNotificationDelegate: NSObject, @MainActor UNUserNotificationCenterDelegate {
    private let responses: ReminderResponseHandler
    private let inbox: NotificationInbox
    #if os(iOS)
    private let location: LocationReminderCoordinator

    init(responses: ReminderResponseHandler, inbox: NotificationInbox, location: LocationReminderCoordinator) {
        self.responses = responses
        self.inbox = inbox
        self.location = location
    }
    #else
    init(responses: ReminderResponseHandler, inbox: NotificationInbox) {
        self.responses = responses
        self.inbox = inbox
    }
    #endif

    /// The system may call it on a queue of its own: it reads only the identifier and
    /// answers before it returns.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler(Self.presentation(of: notification.request.identifier))
    }

    nonisolated private static func presentation(of identifier: String) -> UNNotificationPresentationOptions {
        if ReminderFollowUpRequest.isFollowUpIdentifier(identifier) { return [.banner, .list] }
        if TeamNotificationRequest.isTeamIdentifier(identifier) { return [.banner, .list, .sound] }
        return ReminderNotificationRequest.isReminderIdentifier(identifier)
            || SnoozedReminderRequest.isSnoozeIdentifier(identifier)
            || LocationNotificationRequest.isLocationIdentifier(identifier)
            ? [.banner, .list, .sound] : []
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let request = response.notification.request
        let userInfo = request.content.userInfo
        // Read in the bell too, once the open account is known (after a cold start).
        let opened = NotificationInbox.Opened(identifier: request.identifier, userInfo: userInfo)
        if ReminderFollowUpRequest.isFollowUpIdentifier(request.identifier) {
            // A tap or Open shows the task; dismissing it does nothing.
            guard
                ReminderFollowUpRequest.opensTask(
                    actionIdentifier: response.actionIdentifier,
                    isDefaultAction: response.actionIdentifier == UNNotificationDefaultActionIdentifier)
            else { return }
            await responses.openFollowUp(
                identifier: request.identifier, target: ReminderFollowUpRequest.target(fromUserInfo: userInfo))
            return
        }
        if TeamNotificationRequest.isTeamIdentifier(request.identifier) {
            // A tap opens the task in the account it names (issue #159); dismissing it does
            // nothing.
            guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
            await responses.openTeamNotification(
                identifier: request.identifier, taskID: TeamNotificationRequest.taskID(fromUserInfo: userInfo),
                accountID: TeamNotificationRequest.accountID(fromUserInfo: userInfo))
            if let opened { inbox.markRead(opened) }
            return
        }
        if LocationNotificationRequest.isLocationIdentifier(request.identifier) {
            guard let owner = LocationNotificationRequest.owner(in: userInfo) else { return }
            #if os(iOS)
            if let action = LocationNotificationRequest.Action(rawValue: response.actionIdentifier),
                let target = LocationNotificationRequest.target(fromUserInfo: userInfo)
            {
                // The button started the app: its account's database may still be opening.
                await QuickAddIntentBridge.shared.waitForAccount?()
                // Written locally first and synced later, so it works offline; a repeating
                // task's occurrence needs the server (issue #235).
                let (reminderID, taskID) = target
                _ = await location.perform(
                    action, reminderID: reminderID, taskID: taskID,
                    occurrence: LocationNotificationRequest.occurrence(fromUserInfo: userInfo), accountID: owner)
                return
            }
            #endif
            // A tap opens the task, as a time reminder's does, and so does Open of the
            // Open-only category (a repeating task without a date, issue #240); dismissing
            // it does nothing.
            guard
                LocationNotificationRequest.opensTask(
                    actionIdentifier: response.actionIdentifier,
                    isDefaultAction: response.actionIdentifier == UNNotificationDefaultActionIdentifier)
            else { return }
            await responses.openLocationNotification(
                identifier: request.identifier, taskID: ReminderNotificationRequest.taskID(fromUserInfo: userInfo),
                accountID: owner)
            return
        }
        // A tap on the notification is Open; dismissing it does nothing.
        let action: ReminderNotificationAction? =
            response.actionIdentifier == UNNotificationDefaultActionIdentifier
            ? .open : ReminderNotificationAction(rawValue: response.actionIdentifier)
        guard let action else { return }
        let reminderResponse = ReminderNotificationResponse(
            identifier: request.identifier, action: action,
            request: ReminderNotificationRequest(userInfo: userInfo))
        await responses.handle(reminderResponse)
        if let opened { inbox.markRead(opened) }
    }
}

extension View {
    /// Calls `open` with the task of a tapped reminder notification, once per tap, in the
    /// window in use (``SwiftUI/View/tracksRequestWindow()``). On the Mac a window opens for
    /// it when none is on screen (``MacRequestWindowOpener``).
    func opensReminderTasks(_ open: @escaping @MainActor (TaskID) -> Void) -> some View {
        modifier(OpensReminderTasks(router: AppReminders.shared.router, open: open))
    }
}

private struct OpensReminderTasks: ViewModifier {
    let router: ReminderTaskRouter
    @Environment(\.routeOwner) private var owner
    let open: @MainActor (TaskID) -> Void
    @Environment(\.takesRequests) private var takesRequests

    func body(content: Content) -> some View {
        content
            .onChange(of: router.pending, initial: true) { _, _ in take() }
            .onChange(of: takesRequests) { _, _ in take() }
    }

    private func take() {
        guard takesRequests, let taskID = router.take(for: owner) else { return }
        open(taskID)
    }
}
