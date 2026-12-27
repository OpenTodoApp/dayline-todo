import Foundation

/// How the app authenticates to Cloudflare for one server (docs/cloudflare.md,
/// "Connection modes the app supports"). The OpenTodo API token is sent in every mode.
///
/// Mode D (device enrolled in Cloudflare One) looks like mode A to the app and is
/// stored as ``tunnelOnly``.
public enum ConnectionMode: String, Hashable, Sendable, Codable, CaseIterable {
    /// Mode A: no Cloudflare credential.
    case tunnelOnly
    /// Mode B: Cloudflare Access login in the app's own, non-persistent web view.
    case accessLogin
    /// Mode C: a Cloudflare Access service token (Client ID and Client Secret) that the
    /// user created in Cloudflare Zero Trust and entered in the app.
    case accessServiceToken
}

/// A way to get past Cloudflare Access.
public enum AccessMethod: String, Hashable, Sendable, Codable, CaseIterable {
    /// Mode B.
    case login
    /// Mode C.
    case serviceToken

    /// The connection mode this method leads to.
    public var connectionMode: ConnectionMode {
        switch self {
        case .login: .accessLogin
        case .serviceToken: .accessServiceToken
        }
    }
}

/// Where the Cloudflare Access login of mode B runs. Either way it returns the same kind
/// of application token, sent the same way; only the browser differs.
public enum AccessLoginRoute: String, Hashable, Sendable, Codable, CaseIterable {
    /// The app's own web view with a non-persistent data store: the one-time PIN by email,
    /// and GitHub (owner decision 2026-12-08, issue #115, Q7). Google refuses it, and the
    /// passkeys of an identity provider don't work in it; on such a provider's page the
    /// sheet offers the browser (``AccessLoginWebResult/continueInBrowser``, TF-1).
    case webView
    /// The system browser (`ASWebAuthenticationSession`) with Cloudflare's token handover,
    /// "mode T" (issue #115): every sign-in method of the Access application, such as
    /// Google, GitHub, passkeys or the user's own identity provider, with the browser's own
    /// session.
    case systemBrowser
}

/// What the probe of a server address found.
public struct ServerProbe: Hashable, Sendable {
    /// What protects the server.
    public enum Protection: Hashable, Sendable {
        /// Mode A (or D): the server answers directly.
        case tunnelOnly
        /// Cloudflare Access is in front of the server. `methods` lists the ways in
        /// that the server allows, most preferred first; never empty.
        case cloudflareAccess(methods: [AccessMethod])
    }

    public var protection: Protection
    /// The version the server reported, as it reported it. `nil` when unknown, for
    /// example behind Access before the Access login.
    public var serverVersion: String?

    public init(protection: Protection, serverVersion: String? = nil) {
        self.protection = protection
        self.serverVersion = serverVersion
    }
}

/// A secret value (API token, Cloudflare credential) that must never be shown, logged
/// or printed. `description`, `debugDescription`, string interpolation and `dump`
/// all print a fixed placeholder instead of the value.
public struct Secret: Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
{
    /// The secret itself. Read it only to send it or store it in the Keychain.
    public let revealedValue: String

    public init(_ value: String) {
        revealedValue = value
    }

    public var isEmpty: Bool { revealedValue.isEmpty }

    public var description: String { "<redacted>" }
    public var debugDescription: String { "Secret(<redacted>)" }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// A Cloudflare Access service token (mode C), as the user entered it.
public struct ServiceToken: Hashable, Sendable, CustomStringConvertible {
    /// Sent as `CF-Access-Client-Id`. Not secret on its own, but never logged either.
    public var clientID: Secret
    /// Sent as `CF-Access-Client-Secret`.
    public var clientSecret: Secret

    public init(clientID: Secret, clientSecret: Secret) {
        self.clientID = clientID
        self.clientSecret = clientSecret
    }

    public var description: String { "ServiceToken(<redacted>)" }
}

/// The Cloudflare Access credential the app sends with every request (modes B and C).
/// It is never displayed: the app does not ask for, show or log `CF_Authorization`.
public enum AccessCredential: Hashable, Sendable, CustomStringConvertible {
    /// Mode B: the token from the app's own Access login web view, sent as the
    /// `cf-access-token` header.
    case loginToken(Secret)
    /// Mode C: sent as `CF-Access-Client-Id` and `CF-Access-Client-Secret`.
    case serviceToken(ServiceToken)

    public var connectionMode: ConnectionMode {
        switch self {
        case .loginToken: .accessLogin
        case .serviceToken: .accessServiceToken
        }
    }

    public var description: String { "AccessCredential.\(connectionMode.rawValue)(<redacted>)" }
}

/// How the Access login in the web view ended.
public enum AccessLoginOutcome: Hashable, Sendable {
    case signedIn(AccessCredential)
    /// The user closed the login. Not an error; the step stays as it was.
    case cancelled
    /// The user left the web view's login to go on in the system browser
    /// (``AccessLoginWebResult/continueInBrowser``); nothing was signed in yet.
    case continueInBrowser
}

/// The scope of an OpenTodo API token, as `GET /api/v1/me` reports it
/// (server-contract.md, "Scopes"). Unknown values are kept, because the server may add
/// scopes within 1.x.
public enum TokenScope: Hashable, Sendable, Codable {
    case full
    case read
    case agent
    case admin
    case app
    case other(String)

    public init(serverValue: String) {
        switch serverValue {
        case "full": self = .full
        case "read": self = .read
        case "agent": self = .agent
        case "admin": self = .admin
        case "app": self = .app
        default: self = .other(serverValue)
        }
    }

    /// Whether the token can sync. `/api/v1/sync` and every write need `full`
    /// (`admin` and `app` act as `full`); `read` and `agent` tokens are refused with
    /// `insufficient_scope`.
    public var canSync: Bool {
        switch self {
        case .full, .admin, .app: true
        case .read, .agent, .other: false
        }
    }
}

/// What the server said about a pasted API token.
public struct TokenInfo: Hashable, Sendable {
    public var scope: TokenScope
    /// The token's name in OpenTodo, if the server reports it.
    public var tokenName: String?
    /// The account's display name, if the server reports it.
    public var accountName: String?
    /// The server version, if it was reported.
    public var serverVersion: String?
    /// The account's ID on the server (`user.id` of `GET /api/v1/me`), if reported. Tells a
    /// new sign-in to the same account apart from one to another account on that server.
    public var userID: String?
    /// The account's end-to-end encryption setting when the token was checked
    /// (`encryption.enabled` of `GET /api/v1/me`); `nil` when the server did not say. The
    /// sign-in stores it as ``SignedInAccount/encryptionEnabled``.
    public var encryptionEnabled: Bool?

    public init(
        scope: TokenScope, tokenName: String? = nil, accountName: String? = nil, serverVersion: String? = nil,
        userID: String? = nil, encryptionEnabled: Bool? = nil
    ) {
        self.scope = scope
        self.tokenName = tokenName
        self.accountName = accountName
        self.serverVersion = serverVersion
        self.userID = userID
        self.encryptionEnabled = encryptionEnabled
    }
}

/// A signed-in account: what the rest of the app may show and store outside the
/// Keychain. Contains no secrets.
public struct SignedInAccount: Hashable, Sendable, Codable {
    public var server: ServerAddress
    public var connectionMode: ConnectionMode
    public var accountName: String?
    public var tokenName: String?
    public var serverVersion: String?
    /// The account's ID on the server, if it was reported (see ``TokenInfo/userID``).
    public var userID: String?
    /// Mode B: where the account's Access login ran last; "Sign in again" uses it again.
    /// `nil` in other modes and for accounts stored before issue #115 (the web view). Not a
    /// secret.
    public var accessLoginRoute: AccessLoginRoute?
    /// Whether the account uses end-to-end encryption (issue #81), as the verified
    /// `GET /api/v1/me` of a sign-in reported it (``TokenInfo/encryptionEnabled``).
    ///
    /// - `true`: the account was seen encrypted. Sticky: a later sign-in of the same stored
    ///   account that reports `false` or nothing keeps `true` (``AccountManager``), so its
    ///   database is never silently treated as an ordinary one.
    /// - `false`: the server said the account was not encrypted: at the latest sign-in, or
    ///   for an account stored as `nil`, in a later check of the open account
    ///   (``AccountManager/confirmUnencrypted(_:of:)``).
    /// - `nil`: unknown: stored before this field existed, the server did not say, or 1.0
    ///   wrote the list since and dropped it (``AccountManager/hasLostEncryption(_:)``).
    ///   Never read as "not encrypted".
    ///
    /// Says what the server reported, not what the local database holds. Optional so
    /// profiles stored by earlier builds decode, and earlier builds ignore it. Not a secret.
    public var encryptionEnabled: Bool?

    public init(
        server: ServerAddress,
        connectionMode: ConnectionMode,
        accountName: String? = nil,
        tokenName: String? = nil,
        serverVersion: String? = nil,
        userID: String? = nil,
        accessLoginRoute: AccessLoginRoute? = nil,
        encryptionEnabled: Bool? = nil
    ) {
        self.server = server
        self.connectionMode = connectionMode
        self.accountName = accountName
        self.tokenName = tokenName
        self.serverVersion = serverVersion
        self.userID = userID
        self.accessLoginRoute = accessLoginRoute
        self.encryptionEnabled = encryptionEnabled
    }
}

/// The credentials a finished sign-in produced, for the Keychain. Printing it
/// never reveals a value.
public struct SignInCredentials: Hashable, Sendable, CustomStringConvertible {
    public var apiToken: Secret
    /// `nil` in mode A.
    public var access: AccessCredential?

    public init(apiToken: Secret, access: AccessCredential?) {
        self.apiToken = apiToken
        self.access = access
    }

    public var description: String { "SignInCredentials(<redacted>)" }
}

/// The result of a finished sign-in.
public struct SignInResult: Hashable, Sendable {
    public var account: SignedInAccount
    public var credentials: SignInCredentials
    /// When the flow asked the server about ``account``; `nil` when that isn't known. The user may
    /// finish it much later, and the account can be reported as encrypted meanwhile
    /// (``AccountManager/recordReportedEncryption(of:keepingStatus:)``).
    var askedAt: ContinuousClock.Instant?

    public init(account: SignedInAccount, credentials: SignInCredentials) {
        self.account = account
        self.credentials = credentials
    }
}
