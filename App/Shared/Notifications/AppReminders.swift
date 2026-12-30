import Foundation
import OpenTodoCredentials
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
/// points it at each new account repository (none while signed out or on fixture data) and
/// reports the scene phase.
///
/// **Several accounts (issue #60).** Time reminders, their snoozes included, are scheduled for
/// every connected account (``ConnectedReminderAccounts``), all within the system's one limit.
/// The badge, the bell, team notifications and location reminders follow the open account only.
///
/// Privacy (issue #81): ``applyPrivacy(_:)`` takes the account session's
/// ``NotificationPrivacy``, again whenever an encrypted account is unlocked, locked or blocked, or
/// an ordinary one is reported as encrypted.
///
/// - Unlocked, its reminders, team notifications and count work, but name no task, project,
///   due date or member, whatever Show Task Titles says.
/// - Until the unlock, what the last session scheduled stays, since it names nothing. Nothing
///   new is scheduled, and no button or tap reads or changes anything of the account.
/// - Once its key stopped working or the server's answer blocks it, everything is removed.
/// - Location reminders stay off throughout: the system would store the place's coordinates.
/// - While another account is open it is locked, so what it scheduled stays and nothing is added.
/// - An account that is open without encryption and was reported as encrypted is treated as an
///   unlocked one: it still reminds, and its snoozes come back without their titles.
///
/// A step down from an account without encryption removes what was delivered with its titles.
@MainActor
final class AppReminders {
    static let shared = AppReminders()

    /// Settings › Notifications binds to it (``ReminderSettingsSection``).
    let settings: ReminderSettingsModel
    /// The count on the app icon (issue #308); Settings › Notifications binds to it
    /// (``AppBadgeSettingsSection``). It follows the same account as the reminders.
    let badge: AppBadgeModel
    let coordinator: ReminderCoordinator
    /// Acts on a tap or a button of a notification.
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
    /// The coordinator was told which account is open, or that its data can't be opened.
    private var hasFollowed = false
    /// The account whose database can't be opened and whose notifications may name nothing.
    private var unopened: AccountID?
    private var session: AccountSession?
    private var repository: (any Repository)?
    /// What notifications may show and do (issue #81); everything until the account session
    /// connects a policy (`AppIntegrationPrivacy`).
    private(set) var privacy = NotificationPrivacy.unencrypted
    /// What ``privacy`` gave the followed account; ``NotificationPrivacy/Access/full`` for none.
    private var granted = NotificationPrivacy.Access.full
    /// The session of the last ``follow(_:session:)``, followed again when ``privacy`` changes.
    private var followedSession: AccountSession?
    /// Whose repository ``repository`` is: the session names the next account before its
    /// repository is followed.
    private var followedAccount: String?
    /// Whether the follow-ups, team and location notifications may name tasks, projects and
    /// places: off for an encrypted account, whatever Show Task Titles says.
    private let titleGate: NotificationTitleGate
    /// The encrypted account's team signals while the server has not said yet whether it is
    /// unlocked: the exchange that says so already brings some.
    private var heldTeam: TeamNotificationAccount?
    /// The repository ``team`` follows or ``heldTeam`` listens to.
    private var teamRepository: ObjectIdentifier?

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
        // the queue is read again: a snooze takes a slot of the system's 64 (finding D-7). The
        // button's sync waits for that, so it does not wait for other accounts' databases.
        let responses = ReminderResponseHandler(
            center: center, serialized: { await coordinator.serialized($0) },
            reschedule: { await coordinator.rescheduleNow(reconcileSince: .now, asksConnected: false) },
            followUps: UserNotificationFollowUpPoster(),
            showsTitles: { settings.preferences.showsTitles && titleGate.showsTitles },
            protectsContent: { !titleGate.showsTitles })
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
        if let session { connectAccounts(of: session) }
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

    /// The time reminders of the accounts that are not open (issue #60). Asked at every plan, so
    /// an account that signed out or locked meanwhile counts at once.
    private func connectAccounts(of session: AccountSession) {
        coordinator.connect(
            ConnectedReminderAccounts(
                known: { [weak self] in
                    // Before the first unlock the list cannot be read. Nobody signed out.
                    guard session.integrationAccounts != nil else { return nil }
                    var accounts = session.connectedReminderAccounts
                    // The open account is blocked: nothing of it stays (issue #81).
                    if let self, self.granted == .withheld {
                        accounts = accounts.filter { $0.rawValue != self.followedAccount }
                    }
                    return ConnectedReminderAccounts.Known(
                        accounts: accounts, locked: session.lockedReminderAccounts)
                },
                sources: { await session.connectedReminderSources() }))
    }

    /// Another account than the open one changed: it signed in or out, needs a new sign-in, or
    /// can or cannot be read any more. ``follow(_:session:)`` includes this.
    ///
    /// The open account's database may fail to open at launch (issue #28). ``follow(_:session:)``
    /// is not called then, because nothing of that account may be taken away. The others are
    /// planned all the same, from here on, and the open account's own notifications stay as they
    /// are until its database opens. Once it is reported as encrypted, only what names nothing stays.
    func connectedAccountsChanged() {
        if let session, session.databaseUnavailable != nil, let open = session.account,
            !hasFollowed || (session.integrationPrivacy.encryption == .reported && unopened != open.id)
        {
            hasFollowed = true
            // One without encryption keeps its titles. Of any other only what names nothing stays.
            let kept = session.notificationPrivacy.access(for: open.id) == .full ? nil : open.id
            unopened = kept
            coordinator.setHidesTitles(kept != nil, keepingContentFreeOf: kept)
            let holders = ReminderCoordinator.snoozeHolders(in: session, disclosesOpenAccount: kept == nil)
            coordinator.follow(
                nil, holdingSnoozesOf: holders, heldIn: HeldSnoozeFiles(session: session), keepingContentFreeOf: kept)
        }
        coordinator.connectedAccountsChanged()
        #if os(iOS)
        PhoneRelay.shared.reconcile()
        #endif
    }

    /// The account's repository changed. The notifications of an account that is not connected
    /// any more are removed, and the time reminders of the others stay; the team notifications,
    /// location reminders, bell and badge are the new account's only. An account whose
    /// notifications went but that stays signed in gets its snoozes back once its data can be
    /// read, also after a restart of the app.
    func follow(_ repository: (any Repository)?, session: AccountSession?) {
        hasFollowed = true
        unopened = nil
        let previous = granted
        self.repository = repository
        followedSession = session
        followedAccount = repository == nil ? nil : session?.account?.id.rawValue
        // Issue #81: what the policy allows for the open account. Without a repository there
        // is nothing to show either way.
        granted = repository == nil ? .full : privacy.access(for: session?.account?.id)
        titleGate.showsTitles = granted == .full
        // An encrypted account's own notifications name nothing, so they stay while it is
        // followed, locked or not. The coordinator removes any of its others.
        let kept = granted == .full || granted == .withheld ? nil : session?.account?.id
        coordinator.setHidesTitles(granted != .full, keepingContentFreeOf: kept)
        // The repository the notifications may read: none before the unlock.
        let notified = granted >= .contentFree ? repository : nil
        coordinator.follow(
            notified.map { RepositoryReminderSource(repository: $0) },
            account: notified == nil ? nil : session?.account?.id,
            // Issue #60: snoozes that are removed although their account stays signed in wait
            // in its own data folder. None without a live account's folder (fixture data).
            holdingSnoozesOf: ReminderCoordinator.snoozeHolders(
                in: session, disclosesOpenAccount: granted == .full),
            heldIn: HeldSnoozeFiles(session: session), keepingContentFreeOf: kept)
        #if os(iOS)
        if let session { PhoneRelay.shared.follow(session, reminders: coordinator) }
        #endif
        followResponses(session)
        // Before the team notifications, which write into it. Its file goes with the
        // account's data folder at sign-out. In the app only, so not withheld.
        inbox.follow(
            repository == nil ? nil : session?.account?.id,
            store: session?.dataFolder.map { FileNotificationInboxStore(url: $0.notificationInbox) })
        followTeam(repository, session: session, after: previous)
        // The account's own repository: every workspace counts (issue #308). Until the server
        // has answered, the icon keeps an encrypted account's number.
        if granted == .waiting { badge.pause() } else { badge.follow(notified) }
        #if os(iOS)
        // The system keeps the circles it watches, coordinates included, in its own storage, so
        // an encrypted account has none, unlocked or not (issue #81).
        if repository != nil, granted != .full {
            location.follow(nil)
        } else {
            followLocation(repository)
        }
        #endif
    }

    /// Taps and buttons act on the open account. Before its unlock nothing of an encrypted one
    /// is read or written; while the server has not answered yet, they wait for it.
    private func followResponses(_ session: AccountSession?) {
        switch (granted, session?.account?.id) {
        case (.waiting, let account?): responses.followLocked(account, isDecided: false)
        case (.locked, let account?): responses.followLocked(account, isDecided: true)
        case (.full, _), (.contentFree, _): responses.follow(session: repository == nil ? nil : session)
        case (.withheld, _), (.waiting, nil), (.locked, nil): responses.follow(session: nil)
        }
    }

    /// Team notifications come only from a live account's sync runs, and only once the server
    /// has reported the account's ID ("never for your own changes").
    /// - Parameter previous: What the policy allowed before. An encrypted account that closes
    ///   without having been unlocked still has the last session's notifications.
    private func followTeam(
        _ repository: (any Repository)?, session: AccountSession?, after previous: NotificationPrivacy.Access
    ) {
        let id = repository.map { ObjectIdentifier($0 as AnyObject) }
        // One that follows this repository already keeps the signals it has not handled yet.
        let isFollowing = id != nil && id == teamRepository && team.account?.protectsContent == (granted != .full)
        let held = id == teamRepository ? heldTeam : nil
        heldTeam = nil
        teamRepository = id
        func account() -> TeamNotificationAccount? {
            repository.flatMap { repository in
                TeamNotificationAccount.live(
                    repository, account: session?.account?.id, serverID: session?.account?.account.userID,
                    protectsContent: granted != .full)
            }
        }
        switch granted {
        case .full where repository == nil && previous != .full:
            team.removeAll()
        case .full, .contentFree:
            if !isFollowing { team.follow(held ?? account()) }
        case .waiting:
            guard !isFollowing else { return }
            team.follow(nil)
            heldTeam = held ?? account()
        case .locked:
            team.follow(nil)
        case .withheld:
            team.removeAll()
        }
    }

    /// The account session's policy for notifications (issue #81). A change of what it allows
    /// for the open account follows the account again. From an account without encryption, that
    /// first removes the team, follow-up and location notifications, which may name tasks (the
    /// reminders' own are removed by ``ReminderCoordinator``).
    func applyPrivacy(_ privacy: NotificationPrivacy) {
        self.privacy = privacy
        guard let repository else { return }
        // A switch or a sign-out is under way: this repository is not the session's account's,
        // and must not be followed under its name or its policy. Without encryption on either
        // side, the next account's opening replaces it.
        guard let followedAccount, followedSession?.account?.id.rawValue == followedAccount else {
            if granted != .full || privacy != .unencrypted { follow(nil, session: followedSession) }
            return
        }
        guard privacy.access(for: followedSession?.account?.id) != granted else { return }
        if granted == .full {
            team.follow(nil)
            responses.follow(session: nil)
            #if os(iOS)
            location.follow(nil)
            #endif
        }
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
            PhoneRelay.shared.becameActive()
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
        #if os(iOS)
        if notification.request.trigger is UNPushNotificationTrigger {
            let due = RelayWake(notification.request.content.userInfo) == .due
            completionHandler(due && PhoneRelay.showsAlert.withLock { $0 } ? [.banner, .list, .sound] : [])
            return
        }
        #endif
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
        #if os(iOS)
        // Remote alerts never carry a trusted task identity or a local action.
        if request.trigger is UNPushNotificationTrigger { return }
        #endif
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
            // Also for Done and Dismiss, which write (issue #60).
            guard let owner = LocationNotificationRequest.owner(of: request.identifier, userInfo: userInfo)
            else { return }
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
                    occurrence: LocationNotificationRequest.occurrence(fromUserInfo: userInfo), accountID: owner,
                    namesake: LocationNotificationRequest.namesake(fromUserInfo: userInfo))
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
