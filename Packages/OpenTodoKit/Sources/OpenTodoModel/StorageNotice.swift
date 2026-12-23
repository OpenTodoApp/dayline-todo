/// A problem with what the device keeps of the account (the account list, the Keychain,
/// a signed-out account's data), as the app tells the user about it in a status banner.
/// Which one applies is decided in OpenTodoFeatures (`AccountSession.storageNotice`); the
/// words are the design system's (`ErrorPresentation`).
public enum StorageNotice: String, Hashable, Sendable, CaseIterable {
    /// The account list could not be read at launch (security review S03): no account is
    /// shown and nothing was deleted. Trying again reads it once more.
    case storeUnavailable
    /// The account's credentials could not be read from the Keychain (before the first
    /// unlock, a Keychain that refuses; issue #387): the account stays signed in, nothing
    /// is sent until they can be read, and nothing is marked as rejected. Trying again
    /// reads them once more.
    case credentialsUnavailable
    /// A signed-out account's credentials or data could not be deleted yet (security
    /// review S02). Trying again deletes them.
    case signOutUnfinished
    /// This account is still open. Retry asks for confirmation with a fresh count.
    case signOutInterrupted
    /// The build is signed without the Keychain's entitlements (a Mac Release build
    /// without a provisioning profile, security review S10): the sign-in lasts for this
    /// launch only, and trying again cannot help.
    case signingProblem
    /// The sign-in could not be written (the Keychain or the account list refused): it
    /// lasts for this launch only.
    case signInNotSaved

    /// Whether "Retry" can change anything.
    public var canRetry: Bool {
        switch self {
        case .storeUnavailable, .credentialsUnavailable, .signOutUnfinished, .signOutInterrupted: true
        case .signingProblem, .signInNotSaved: false
        }
    }
}
