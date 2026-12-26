import Foundation
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository

/// The one input through which the account session tells the Apple integrations what they
/// may show and change (issue #81, ``IntegrationPrivacy``): the widgets and the Share
/// extension (``AppExtensionLink``), Spotlight (``AppIntentBridge``), Siri and Shortcuts
/// (``QuickAddIntentBridge``), and on iPhone the Watch (``PhoneWatchLink``). Local
/// notifications, the badge and location reminders (``AppReminders``) have a policy of their
/// own, ``NotificationPrivacy``: they can be of use without showing anything.
///
/// Apply the policy before connecting any integration, including when a new
/// sign-in changes the encryption state. Encrypted accounts keep `.unknown`
/// even after unlocking, and their notifications follow the unlock without any content.
/// Ordinary accounts use `.legacy`.
///
/// An ordinary account whose server says that it is encrypted now gets `.reported` until the new
/// sign-in (``AccountSession/integrationPrivacy``): its titles and names leave Spotlight, Siri and
/// Shortcuts, the Watch and the notifications in the step that stores the report. Two things keep
/// treating it as an ordinary account (``IntegrationPrivacy/ignoringReport``): Dayline's own windows
/// (``inApp``), and the shared folder, which withholds it by a rule of its own
/// (``AppExtensionLink/applyWithheldAccounts(_:listLeft:)``) and still takes in what waits for it.
@MainActor
final class AppIntegrationPrivacy {
    static let shared = AppIntegrationPrivacy(.app)

    /// What the app's integrations go by now.
    static var current: IntegrationPrivacy { shared.current }
    /// What Dayline's own windows go by now: Copy, Print and Services, the cover in the app
    /// switcher and the questions before a shared project gets unencrypted text. There the user takes
    /// content out. ``current`` is about what Dayline hands to the system by itself.
    static var inApp: IntegrationPrivacy { shared.current.ignoringReport }

    /// Who is told. The app's own are ``app``; a test passes stand-ins and touches none of the
    /// system's services.
    struct Integrations {
        var sealedShares: @MainActor (SealedShareReader?) -> Void
        var notifications: @MainActor (NotificationPrivacy) -> Void
        var widgetCount: @MainActor (NotificationPrivacy) -> Void
        var extensions: @MainActor (IntegrationPrivacy) -> Void
        var spotlight: @MainActor (IntegrationPrivacy) -> Void
        var intents: @MainActor (IntegrationPrivacy) -> Void
        /// The app icon's quick actions, which read ``current``.
        var homeScreen: @MainActor () -> Void
        var watch: @MainActor (IntegrationPrivacy) -> Void
    }

    /// The policy last applied; ``IntegrationPrivacy/legacy`` until the session applies one.
    private(set) var current = IntegrationPrivacy.legacy
    private let integrations: Integrations

    init(_ integrations: Integrations) {
        self.integrations = integrations
    }

    /// Applies the policies of `session`'s open account now and whenever one of its callbacks says
    /// that they may have changed. Once, from `AppAccounts.connect()`, before anything follows the
    /// account. Every callback applies the policies before it goes on with what the app does.
    /// - Parameters:
    ///   - accountsChanged: ``AccountSession/onConnectedAccountsChange``.
    ///   - repositoryWillFollow: what comes before the policies when the repository changed.
    ///   - repositoryChanged: ``AccountSession/onRepositoryChange``.
    func follow(
        _ session: some IntegrationPrivacySession, accountsChanged: @escaping @MainActor () -> Void,
        repositoryWillFollow: @escaping @MainActor () -> Void,
        repositoryChanged: @escaping @MainActor ((any Repository)?) -> Void
    ) {
        apply(for: session)
        // Unlocked or locked while it stays open: its reminders and the badge follow (issue #81).
        session.onEncryptedSessionStatusChange = { [weak self, weak session] in
            if let session { self?.apply(for: session) }
        }
        session.onConnectedAccountsChange = { [weak self, weak session] in
            if let session { self?.reportChanged(in: session) }
            accountsChanged()
        }
        session.onRepositoryChange = { [weak self, weak session] repository in
            repositoryWillFollow()
            // The profile can change on sign-in or reauthentication. Publish the policy
            // before any integration follows a newly opened repository.
            if let session { self?.apply(for: session) }
            repositoryChanged(repository)
        }
    }

    /// Hands the policies of `session`'s open account to every integration.
    private func apply(for session: some IntegrationPrivacySession) {
        // First, so a locked account's sealed shares are not opened any more. The share sheet may
        // seal new ones only for an account that was unlocked; it never reads anything.
        session.settleShareInbox()
        integrations.sealedShares(session.sealedShareReader())
        apply(session.integrationPrivacy, notifications: session.notificationPrivacy)
    }

    /// The account list changed while the account stays open. Only a report that it is encrypted now
    /// comes, or goes with a new sign-in, without another callback, so nothing else is applied here.
    private func reportChanged(in session: some IntegrationPrivacySession) {
        let privacy = session.integrationPrivacy
        guard privacy.encryption == .reported || current.encryption == .reported else { return }
        apply(privacy, notifications: session.notificationPrivacy)
    }

    /// Unlock can change access to notifications and the count while the list stays withheld.
    private func apply(_ privacy: IntegrationPrivacy, notifications: NotificationPrivacy) {
        let isReported = privacy.encryption == .reported
        // Notifications first: they can be on screen right now.
        integrations.notifications(notifications)
        // A reported account's reminders go on without titles. Its widgets show no number either.
        integrations.widgetCount(isReported ? .unencrypted : notifications)
        guard privacy != current else { return }
        current = privacy
        integrations.extensions(privacy.ignoringReport)
        integrations.spotlight(privacy)
        integrations.intents(privacy)
        integrations.homeScreen()
        integrations.watch(privacy)
    }
}

/// What ``AppIntegrationPrivacy`` asks of the account session: ``AccountSession``, or a test's
/// stand-in.
@MainActor
protocol IntegrationPrivacySession: AnyObject, Sendable {
    var integrationPrivacy: IntegrationPrivacy { get }
    var notificationPrivacy: NotificationPrivacy { get }
    var onEncryptedSessionStatusChange: (@MainActor () -> Void)? { get set }
    var onConnectedAccountsChange: (@MainActor () -> Void)? { get set }
    var onRepositoryChange: (@MainActor ((any Repository)?) -> Void)? { get set }
    func settleShareInbox()
    func sealedShareReader() -> SealedShareReader?
}

extension AccountSession: IntegrationPrivacySession {}

extension AppIntegrationPrivacy.Integrations {
    /// The app's own, which reach the system.
    @MainActor
    static let app = Self(
        sealedShares: { AppExtensionLink.shared.applyShareInbox($0) },
        notifications: { AppReminders.shared.applyPrivacy($0) },
        widgetCount: { AppExtensionLink.shared.applyCountPrivacy($0) },
        extensions: { AppExtensionLink.shared.applyPrivacy($0) },
        spotlight: { AppIntentBridge.shared.applyPrivacy($0) },
        intents: { QuickAddIntentBridge.shared.applyPrivacy($0) },
        homeScreen: {
            #if os(iOS)
            AppQuickActions.shared.update()
            #endif
        },
        watch: { privacy in
            #if os(iOS)
            PhoneWatchLink.shared.applyPrivacy(privacy)
            #endif
        })
}
