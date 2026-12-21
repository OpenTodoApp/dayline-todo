import Foundation
import OpenTodoModel

/// The one input through which the account session tells the Apple integrations what they
/// may show and change (issue #81, ``IntegrationPrivacy``): the widgets and the Share
/// extension (``AppExtensionLink``), Spotlight (``AppIntentBridge``), Siri and Shortcuts
/// (``QuickAddIntentBridge``), local notifications, the badge and location reminders
/// (``AppReminders``), and on iPhone the Watch (``PhoneWatchLink``).
///
/// **Contract for the account session** (`AppAccounts`, not wired yet):
/// - Call ``apply(_:)`` whenever the open account or what is known about its encryption
///   changes: `.unencrypted(id)` for an account without encryption, `.unknown` (or
///   `IntegrationPrivacy(accountID: id, encryption: .unknown)`) while it is not known yet,
///   `.locked(id)` and `.unlocked(id)` for an encrypted one, `id` being the local account ID
///   (`AccountID.rawValue`). An export grant (`allowsDecryptedExport`) only once the user
///   chose it explicitly; nothing offers that yet.
/// - Order does not matter for safety: a policy names its account, so one that arrives
///   before or after the integrations follow another account withholds everything for that
///   account until the right policy arrives. Applying the same policy again does nothing.
/// - On a lock or a sign-out, apply the new policy before or together with the integrations'
///   own follow calls: each integration withdraws its copy at once (widget state replaced,
///   Spotlight cleared, notifications removed, Watch told), on the main actor.
/// - Fixture and demo modes keep ``IntegrationPrivacy/legacy``: they never hold an account's
///   data, and a policy bound to an account would withhold the fixtures' Watch link.
///
/// Until it is called the integrations use ``IntegrationPrivacy/legacy``: Release builds and
/// accounts without encryption behave exactly as in 1.0.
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
        PhoneWatchLink.shared.applyPrivacy(privacy)
        #endif
    }
}
