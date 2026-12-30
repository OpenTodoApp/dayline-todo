import Foundation
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import OpenTodoSync

/// The text of Settings › Sync › Copy Diagnostics (docs/ux-concept.md §5): versions, sync
/// state and recent error codes, for a bug report.
///
/// It never contains a token, a Cloudflare Access credential (`CF_Authorization` or a
/// service token), a cookie, the server's address, the account's name, e-mail or user
/// ID, the token's name, or any task text (titles, notes, project or label names). Its
/// inputs carry none of the credentials, and it prints only counts, case names and
/// values from the server that have the shape of a version, Ray ID, error code or field
/// name (``code(_:as:)``). `SettingsDiagnosticsTests` builds
/// it from an account with a real-looking token, cookie and hostname and checks that
/// none of them appear.
///
/// Plain English on purpose: it is read by whoever answers the bug report.
public struct SettingsDiagnostics: Sendable {
    /// What the device keeps of the sign-in, for a report like "I had to sign in again"
    /// (issue #387): statuses and case names only, never a credential or an address.
    public struct SignIn: Hashable, Sendable {
        /// The storage notice the app shows, if any.
        public var storageNotice: StorageNotice?
        /// Whether the account list could be read at launch (or since).
        public var isStoreAvailable: Bool
        /// The Keychain's last error in this launch: its `OSStatus`, or `unreadable` for an
        /// item that did not decode. `nil` when every call worked.
        public var keychainError: CredentialStoreError?
        /// Why the account's status last changed (``AccountStatusChange``).
        public var statusChange: AccountStatusChange?

        public init(
            storageNotice: StorageNotice? = nil, isStoreAvailable: Bool = true,
            keychainError: CredentialStoreError? = nil, statusChange: AccountStatusChange? = nil
        ) {
            self.storageNotice = storageNotice
            self.isStoreAvailable = isStoreAvailable
            self.keychainError = keychainError
            self.statusChange = statusChange
        }
    }

    /// The app and the system it runs on.
    public struct AppInfo: Hashable, Sendable {
        public var version: String
        public var build: String
        /// For example "iOS 26.1" or "macOS 26.1".
        public var system: String

        public init(version: String, build: String, system: String) {
            self.version = version
            self.build = build
            self.system = system
        }
    }

    public var app: AppInfo
    public var account: SignedInAccount?
    /// Why the account needs a new sign-in, if it does.
    public var accountStatus: SignInAgainReason?
    public var status: RepositoryStatus?
    /// Diagnostics of recent sync runs (``LiveRepository/diagnostics()``), oldest first.
    public var syncDiagnostics: [SyncDiagnostic]
    /// Changes the server refused for good (``LiveRepository/rejectedChanges()``).
    public var rejectedChanges: [RejectedChange]
    /// Whether the repository is the live one or fixture data.
    public var isLive: Bool
    /// Whether the live-updates stream is connected (``LiveUpdates/isConnected``); `nil`
    /// when there is none (fixture data, signed out).
    public var liveUpdatesConnected: Bool?
    /// What the device keeps of the sign-in; `nil` on fixture data.
    public var signIn: SignIn?
    public var quickAddParseFailures: [QuickAddParseFailure: Int]
    public var generatedAt: Date

    /// The most recent sync diagnostics listed.
    public static let maximumSyncDiagnostics = 20

    public init(
        app: AppInfo,
        account: SignedInAccount?,
        accountStatus: SignInAgainReason? = nil,
        status: RepositoryStatus?,
        syncDiagnostics: [SyncDiagnostic] = [],
        rejectedChanges: [RejectedChange] = [],
        isLive: Bool,
        liveUpdatesConnected: Bool? = nil,
        signIn: SignIn? = nil,
        quickAddParseFailures: [QuickAddParseFailure: Int] = [:],
        generatedAt: Date
    ) {
        self.app = app
        self.account = account
        self.accountStatus = accountStatus
        self.status = status
        self.syncDiagnostics = syncDiagnostics
        self.rejectedChanges = rejectedChanges
        self.isLive = isLive
        self.liveUpdatesConnected = liveUpdatesConnected
        self.signIn = signIn
        self.quickAddParseFailures = quickAddParseFailures
        self.generatedAt = generatedAt
    }

    /// The text to copy.
    public var text: String {
        var lines = ["Dayline diagnostics"]
        lines.append("Generated: \(Self.timestamp(generatedAt))")
        lines.append("App: \(Self.code(app.version)) (\(Self.code(app.build)))")
        lines.append("System: \(Self.code(app.system))")
        lines.append("Data: \(isLive ? "live account" : "sample data")")

        if let account {
            lines.append("Server version: \(account.serverVersion.map { Self.code($0, as: .version) } ?? "unknown")")
            lines.append("Connection: \(account.connectionMode.rawValue)")
            lines.append("Account: \(accountStatus?.rawValue ?? AccountStatus.active.rawValue)")
        } else {
            lines.append("Account: not signed in")
        }
        if let signIn {
            lines.append("Account list: \(signIn.isStoreAvailable ? "readable" : "not readable")")
            lines.append("Keychain: \(signIn.keychainError.map(Self.code) ?? "ok")")
            lines.append("Storage notice: \(signIn.storageNotice?.rawValue ?? "none")")
            if let change = signIn.statusChange {
                let error = change.errorCode.map { ", " + Self.code($0, as: .name) } ?? ""
                lines.append(
                    "Last status change: \(Self.code(change.reason, as: .name))\(error) at \(Self.timestamp(change.at))")
            } else {
                lines.append("Last status change: not recorded")
            }
        }

        if let status {
            lines.append("Network: \(status.isOffline ? "offline" : "online")")
            lines.append("Last synced: \(status.lastSyncedAt.map(Self.timestamp) ?? "never")")
            lines.append("Unsent changes: \(status.pendingChangeCount)")
            lines.append("Failed changes: \(status.failedChangeCount)")
            lines.append("Last error: \(status.lastError.map(Self.code) ?? "none")")
        } else {
            lines.append("Sync status: not loaded")
        }
        if let liveUpdatesConnected {
            lines.append("Live updates: \(liveUpdatesConnected ? "connected" : "not connected")")
        }

        if isLive {
            let counts = QuickAddParseFailure.allCases.map { "\($0.rawValue)=\(quickAddParseFailures[$0, default: 0])" }
            lines.append("Quick Add parse failures: " + counts.joined(separator: ", "))
        }

        lines.append("Refused changes: \(rejectedChanges.count)")
        for change in rejectedChanges {
            let taskFields = change.fields.map { Self.code($0, as: .name) }
            let reminderFields = change.reminderFields.map { "reminder." + Self.code($0, as: .name) }
            let fields = (taskFields + reminderFields).joined(separator: ", ")
            lines.append("- \(Self.code(change.reason, as: .errorCode)): \(fields.isEmpty ? "no fields" : fields)")
        }

        let recent = Array(syncDiagnostics.suffix(Self.maximumSyncDiagnostics))
        lines.append("Recent sync diagnostics: \(recent.isEmpty ? "none" : String(recent.count))")
        for diagnostic in recent {
            lines.append("- \(Self.code(diagnostic))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Codes

    /// The error's case and its non-identifying details (status code, Cloudflare Ray ID,
    /// versions).
    public static func code(_ error: AppError) -> String {
        func withRay(_ name: String, _ ray: String?) -> String {
            ray.map { "\(name) (cf-ray \(code($0, as: .rayID)))" } ?? name
        }
        switch error {
        case .offline: return "offline"
        case .certificate: return "certificate"
        case let .tunnelUnavailable(ray): return withRay("tunnelUnavailable", ray)
        case let .timeout(ray): return withRay("timeout", ray)
        case .accessGate: return "accessGate"
        case .accessExpired: return "accessExpired"
        case let .accessDenied(ray): return withRay("accessDenied", ray)
        case let .challenge(ray): return withRay("challenge", ray)
        case .unauthorized: return "unauthorized"
        case .expired: return "expired"
        case .insufficientScope: return "insufficientScope"
        case let .rateLimited(retryAfter):
            // A server can send more seconds than fit in an Int.
            guard let retryAfter, retryAfter >= 0, let seconds = Int(exactly: retryAfter.rounded(.towardZero))
            else { return "rateLimited" }
            return "rateLimited (retry after \(seconds) s)"
        case let .server(statusCode): return "server (HTTP \(statusCode))"
        case let .contract(serverVersion, minimumVersion):
            let server = serverVersion.map { code($0, as: .version) } ?? "unknown"
            let minimum = minimumVersion.map { code($0, as: .version) } ?? "unknown"
            return "contract (server \(server), minimum \(minimum))"
        }
    }

    /// The Keychain's error as its `OSStatus` (a number, never a secret).
    public static func code(_ error: CredentialStoreError) -> String {
        switch error {
        case let .keychain(status): "OSStatus \(status)"
        case .unreadable: "unreadable item"
        }
    }

    /// A sync diagnostic by entity kind and field name; never an entity's ID or value.
    public static func code(_ diagnostic: SyncDiagnostic) -> String {
        switch diagnostic {
        case let .skippedValue(entity, field):
            "skipped value: \(code(entity.kind.rawValue, as: .name)).\(code(field, as: .name))"
        case let .unsendableOp(entity, field):
            "unsendable change: \(code(entity.kind.rawValue, as: .name)).\(code(field, as: .name))"
        case let .refusedRequest(statusCode, errorCode):
            "refused request: HTTP \(statusCode) \(code(errorCode.rawValue, as: .errorCode))"
        }
    }

    /// The longest code printed.
    public static let maximumCodeLength = 40

    /// What a value from the server must look like to be printed (``code(_:as:)``).
    public enum CodeKind: Sendable {
        /// `1.15.0`, `v1.15`, `1.16.0-rc.1`.
        case version
        /// A Cloudflare Ray ID: `8f3a2b1c4d5e6f70` or `8f3a2b1c4d5e6f70-FRA`.
        case rayID
        /// An OpenTodo error or refusal code: `insufficient_scope`.
        case errorCode
        /// A wire name of an entity kind or field: `task`, `title`, `projectId`.
        case name

        var pattern: String {
            switch self {
            case .version: #"v?[0-9]{1,6}(\.[0-9]{1,6}){0,3}([-+][0-9A-Za-z]{1,12}(\.[0-9]{1,4})?)?"#
            case .rayID: #"[0-9a-fA-F]{8,20}(-[A-Z]{3})?"#
            case .errorCode: #"[a-z][a-z0-9_]{0,39}"#
            case .name: #"[A-Za-z][A-Za-z0-9_]{0,39}"#
            }
        }
    }

    /// A value from the server as printed: itself when it has the shape of `kind`,
    /// otherwise `?`. So nothing that looks like an address, a cookie, a credential or
    /// free text can pass, whatever the server sends.
    public static func code(_ value: String, as kind: CodeKind) -> String {
        guard value.count <= maximumCodeLength, let regex = try? Regex(kind.pattern),
            (try? regex.wholeMatch(in: value)) != nil
        else { return "?" }
        return value
    }

    /// A value from this device (app version, build, system) as printed: letters, digits,
    /// spaces and `. _ - + ( )` only, at most ``maximumCodeLength`` characters; anything
    /// else prints as `?`.
    public static func code(_ value: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-+() ")
        guard !value.isEmpty, value.count <= maximumCodeLength, value.allSatisfy({ allowed.contains($0) })
        else { return "?" }
        return value
    }

    private static func timestamp(_ date: Date) -> String {
        date.formatted(.iso8601)
    }
}
