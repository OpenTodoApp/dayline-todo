#if os(macOS)
import OpenTodoModel

/// Whether the Mac may hand task content to something outside the app's windows (issue #81):
/// the Services menu, Copy (⌘C and the context menu's Copy, both onto the clipboard, which
/// Universal Clipboard and clipboard managers read) and File › Print…. Each one puts
/// decrypted titles and notes where the session no longer controls them.
///
/// It reads the account session's policy (``AppIntegrationPrivacy``), as the widgets,
/// Spotlight and Siri do, and asks for no particular account: only a policy that discloses
/// everything for any account (``IntegrationPrivacy/legacy``, every launch without an
/// encrypted session) lets the content out. A restricted session (`.unknown` for the
/// whole session, locked, verifying or unlocked without an explicit grant) keeps it in the
/// windows, so ordinary launches behave as before. An account that is open without encryption and
/// was reported as encrypted is still an ordinary one here (``AppIntegrationPrivacy/inApp``): the
/// user takes what a window shows, and nothing is offered by itself.
@MainActor
enum MacContentExport {
    /// Whether `privacy` lets the windows' task content leave the app.
    static func allows(_ privacy: IntegrationPrivacy) -> Bool {
        privacy.showsLists(for: nil)
    }

    /// Whether the policy in force lets the windows' task content leave the app.
    static var isAllowed: Bool { allows(AppIntegrationPrivacy.inApp) }
}
#endif
