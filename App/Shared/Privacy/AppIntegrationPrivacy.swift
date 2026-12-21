import Foundation
import OpenTodoModel

/// The one input through which the account session tells the Apple integrations what they
/// may show and change (issue #81, ``IntegrationPrivacy``): the widgets and the Share
/// extension (``AppExtensionLink``), Spotlight (``AppIntentBridge``), Siri and Shortcuts
/// (``QuickAddIntentBridge``), local notifications, the badge and location reminders
/// (``AppReminders``), and on iPhone the Watch (``PhoneWatchLink``).
///
/// Apply the policy before connecting any integration, including when a new
/// sign-in changes the encryption state. Encrypted accounts keep `.unknown`
/// even after unlocking. Ordinary accounts use `.legacy`.
@MainActor
enum AppIntegrationPrivacy {
    /// The policy last applied; ``IntegrationPrivacy/legacy`` until the session applies one.
    private(set) static var current = IntegrationPrivacy.legacy

    /// Hands `privacy` to every integration. Does nothing when it is the policy in force.
    static func apply(_ privacy: IntegrationPrivacy) {
        guard privacy != current else { return }
        current = privacy
        // Notifications first: they can be on screen right now.
        AppReminders.shared.applyPrivacy(privacy)
        AppExtensionLink.shared.applyPrivacy(privacy)
        AppIntentBridge.shared.applyPrivacy(privacy)
        QuickAddIntentBridge.shared.applyPrivacy(privacy)
        #if os(iOS)
        AppQuickActions.shared.update()
        PhoneWatchLink.shared.applyPrivacy(privacy)
        #endif
    }
}
