import Foundation
import OpenTodoFeatures
import OpenTodoModel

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
@MainActor
enum AppIntegrationPrivacy {
    /// The policy last applied; ``IntegrationPrivacy/legacy`` until the session applies one.
    private(set) static var current = IntegrationPrivacy.legacy

    /// Hands the policies of `session`'s open account to every integration (`nil`: fixture data).
    static func apply(for session: AccountSession?) {
        // First, so a locked account's sealed shares are not opened any more. The share sheet may
        // seal new ones only for an account that was unlocked; it never reads anything.
        session?.settleShareInbox()
        AppExtensionLink.shared.applyShareInbox(session?.sealedShareReader())
        // The encrypted account database may contain decrypted registers, even before its first
        // exchange. Withhold all integration reads and writes for the whole session.
        apply(
            session?.contentExposure == .restricted ? .unknown : .legacy,
            notifications: session?.notificationPrivacy ?? .unencrypted)
    }

    /// Unlock can change access to notifications and the count while the list stays withheld.
    static func apply(_ privacy: IntegrationPrivacy, notifications: NotificationPrivacy) {
        // Notifications first: they can be on screen right now.
        AppReminders.shared.applyPrivacy(notifications)
        AppExtensionLink.shared.applyCountPrivacy(notifications)
        guard privacy != current else { return }
        current = privacy
        AppExtensionLink.shared.applyPrivacy(privacy)
        AppIntentBridge.shared.applyPrivacy(privacy)
        QuickAddIntentBridge.shared.applyPrivacy(privacy)
        #if os(iOS)
        AppQuickActions.shared.update()
        PhoneWatchLink.shared.applyPrivacy(privacy)
        #endif
    }
}
