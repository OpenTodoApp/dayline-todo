/// Why the signed-in account has to sign in again, as the app tells the user about it. Which
/// one applies is decided in OpenTodoFeatures (`SignInGateModel`); the words are the design
/// system's (`ErrorPresentation`).
///
/// Never stored. What an account list keeps is `AccountStatus`, which says only whether a
/// credential works.
public enum SignInAgainReason: String, Hashable, Sendable, CaseIterable {
    /// The Cloudflare Access session ended. The Access login alone renews it.
    case accessExpired
    /// The server no longer accepts the OpenTodo token, or the token may not sync.
    case tokenRejected
    /// The account's entry lost that the account is encrypted (1.0 drops it, issue #81). Says
    /// nothing about the token, which may still work: only a complete sign-in to the same
    /// account confirms the encryption, and nothing of the account is opened before.
    case encryptionUnconfirmed
}
