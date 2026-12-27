import Foundation
import OpenTodoCredentials
import OpenTodoModel
import Synchronization

/// Whether an account can sync, or which credential the user has to renew.
public enum AccountStatus: String, Hashable, Sendable, Codable {
    /// Both credentials work as far as the app knows.
    case active
    /// The Cloudflare Access session ended (`accessExpired`): sync and background work
    /// stop; "Sign in again" runs only the Access login, the OpenTodo token is kept.
    case accessExpired
    /// OpenTodo no longer accepts the token, or it may not sync (`expired`,
    /// `unauthorized`, `insufficientScope`): the user pastes a new token.
    case tokenRejected

    /// The status an error from sync or sign-in leads to, or `nil` when the error needs no
    /// new sign-in (offline, tunnel down, …).
    public init?(signInError error: AppError) {
        switch error {
        case .accessGate, .accessExpired: self = .accessExpired
        case .unauthorized, .expired, .insufficientScope: self = .tokenRejected
        default: return nil
        }
    }

    /// The error that describes this status to the user (the design system's "Sign in
    /// again" wording, naming which of the two expired), or `nil` when active.
    public var error: AppError? {
        switch self {
        case .active: nil
        case .accessExpired: .accessExpired
        case .tokenRejected: .expired
        }
    }

    /// What "Sign in again" says for this status, or `nil` when active.
    public var signInAgainReason: SignInAgainReason? {
        switch self {
        case .active: nil
        case .accessExpired: .accessExpired
        case .tokenRejected: .tokenRejected
        }
    }
}

/// Why an account's ``AccountStatus`` last changed, kept with the account for Settings ›
/// Copy Diagnostics (issue #387): a tester can report what made the app ask for a new
/// sign-in. Holds no secret, no address and nothing from the server but an error's case
/// name.
public struct AccountStatusChange: Hashable, Sendable, Codable {
    /// What changed the status. An open set of short names (``Reason``), so a file written
    /// by a later build still decodes.
    public var reason: String
    /// The ``AppError`` case that asked for the sign-in (`unauthorized`, `expired`,
    /// `insufficientScope`, `accessGate`, `accessExpired`), when a request's answer did.
    public var errorCode: String?
    public var at: Date

    public init(_ reason: Reason, errorCode: String? = nil, at: Date) {
        self.reason = reason.rawValue
        self.errorCode = errorCode
        self.at = at
    }

    public enum Reason: String, Sendable {
        /// Launch: the account list names the account, the Keychain has no token for it.
        case tokenMissing
        /// Launch: no Access credential in the Keychain (mode B).
        case accessMissing
        /// Launch: the stored Access credential's own expiry has passed.
        case accessExpired
        /// A sync request's answer.
        case sync
        /// The check after an Access re-login.
        case accessLogin
        /// The launch's check of a stored "token rejected": the server accepted the token.
        case recheck
        /// A finished sign-in or Access re-login.
        case signedIn
    }
}

/// One signed-in server profile and account, as stored outside the Keychain. Holds no
/// secret: the credentials are Keychain items keyed by ``id``.
public struct StoredAccount: Hashable, Sendable, Codable, Identifiable {
    public var id: AccountID
    public var account: SignedInAccount
    public var status: AccountStatus
    public var signedInAt: Date
    /// Why ``status`` is what it is, when this build or a later one changed it; `nil` in a
    /// file an earlier build wrote.
    public var statusChange: AccountStatusChange?
    /// `true` when the server explicitly said that the account, opened as an ordinary one, is
    /// encrypted now: turned on elsewhere (issues #81 and #128). Its names and titles stay in the app
    /// (``isWithheldFromExtensions``) and it needs a new sign-in, which clears this once it was told
    /// how the account is. ``SignedInAccount/encryptionEnabled`` can't say it: that one decides how
    /// the database is opened, and a report must not change that. Otherwise `nil`, as in a file that
    /// an earlier build wrote.
    public var encryptionReported: Bool?

    /// Whether widgets and the share sheet may show nothing of the account, not even a name: it is
    /// known to be encrypted, or its server has said so and no new sign-in confirmed it yet.
    public var isWithheldFromExtensions: Bool { account.encryptionEnabled == true || encryptionReported == true }

    public init(
        id: AccountID, account: SignedInAccount, status: AccountStatus = .active, signedInAt: Date,
        statusChange: AccountStatusChange? = nil, encryptionReported: Bool? = nil
    ) {
        self.id = id
        self.account = account
        self.status = status
        self.signedInAt = signedInAt
        self.statusChange = statusChange
        self.encryptionReported = encryptionReported
    }
}

/// A sign-out whose deletion has not finished (security review S02): the account is off
/// the list, and its credentials, data folder and Access login web data are deleted, or
/// still have to be. Written to the account list before the sign-out is reported, so a
/// launch after an interruption finishes the deletion and never opens the account again.
/// Holds no secret.
public struct PendingSignOut: Hashable, Sendable, Codable {
    public var id: AccountID
    /// The account's server, whose Access login web data goes too.
    public var server: ServerAddress?

    public init(id: AccountID, server: ServerAddress? = nil) {
        self.id = id
        self.server = server
    }
}

/// How an ``AccountList`` is written to the registry (issue #53).
///
/// The two formats are the downgrade protection of multi-account storage. A build from
/// before issue #53 keeps one account per device: at launch it takes every account but the
/// current one off the list it reads and deletes their credentials and data folders, with
/// their unsent changes. It must therefore never read a list that deliberately holds more
/// than one account:
///
/// - ``single`` is the file those builds wrote and still read: `accounts`, `currentID` and
///   `pendingSignOuts` at the top level. A list with at most one account is always written
///   this way, so a device with one account upgrades in place and can go back to an older
///   build.
/// - ``multiple`` is written while more than one account is stored: `version` 2, with the
///   list nested under `registry`. It has no top-level `accounts`, so an older build
///   cannot decode it. To that build the account store is unavailable (security review
///   S03): it shows no account, deletes nothing as left over and writes neither the list
///   nor the Keychain. Every account is intact when a build that reads the format runs
///   again.
///
/// A list with a confirmed sign-out (``AccountList/confirmedSignOuts``) is written as `version`
/// 3 in either format, which it then names: a build that doesn't know the confirmation must
/// not open the account and let the user go on working in it.
///
/// A file with a version this build does not know fails to decode in the same way
/// (``AccountListError/unsupportedVersion(_:)``).
public enum AccountListFormat: Hashable, Sendable {
    /// At most one account by design: the format of every build before issue #53. More
    /// than one account in such a list was left by a build from before owner decision D7
    /// and is discarded at launch.
    case single
    /// More than one account, each enrolled on purpose. Unreadable to older builds.
    case multiple

    /// The `version` a ``multiple`` file carries. A ``single`` file has none.
    public static let multipleVersion = 2
    /// The `version` of a file with a confirmed sign-out, in either format.
    public static let confirmedSignOutVersion = 3
}

/// Why a stored ``AccountList`` could not be decoded although the file is intact.
public enum AccountListError: Error, Hashable, Sendable {
    /// A later build wrote the file in a format this one does not know. Nothing may be
    /// deleted or overwritten on its account.
    case unsupportedVersion(Int)
}

/// The stored accounts and the one the UI shows.
///
/// By default the list holds at most one account, and it is current (owner decision D7,
/// issue #154); a ``AccountListFormat/single`` list an earlier build left with more is
/// trimmed at launch (``AccountManager``). With multi-account storage enabled
/// (``AccountManager/allowsMultipleAccounts``, issue #53) it holds every enrolled account,
/// and ``currentID`` names the selected one, or none.
public struct AccountList: Hashable, Sendable, Codable {
    public var accounts: [StoredAccount]
    public var currentID: AccountID?
    /// Signed-out accounts whose deletion is not finished (``PendingSignOut``). None of
    /// them is in ``accounts``. A file written by an earlier build has no such entry.
    public var pendingSignOuts: [PendingSignOut]
    /// Accounts the user confirmed signing out, written before they are retired for the
    /// extensions for good (`SharedContainer.retire(_:if:)`) and cleared when they come off
    /// ``accounts`` (issue #81). One that is still here at a launch was interrupted in between.
    /// It says what the user wanted, not that it happened: only together with the retirement
    /// does it let a launch finish the sign-out (``AccountManager``).
    public var confirmedSignOuts: [AccountID]
    /// How the list was read and is written. ``AccountManager`` sets it from the number of
    /// accounts before every write.
    public var format: AccountListFormat

    public init(
        accounts: [StoredAccount] = [], currentID: AccountID? = nil, pendingSignOuts: [PendingSignOut] = [],
        confirmedSignOuts: [AccountID] = [], format: AccountListFormat = .single
    ) {
        self.accounts = accounts
        self.currentID = currentID
        self.pendingSignOuts = pendingSignOuts
        self.confirmedSignOuts = confirmedSignOuts
        self.format = format
    }

    private enum CodingKeys: String, CodingKey {
        case accounts, currentID, pendingSignOuts
        /// Only in a file with ``AccountListFormat/confirmedSignOutVersion``.
        case confirmedSignOuts, isMultiple
    }

    /// The keys of a file with a version (``AccountListFormat``). Deliberately none of
    /// ``CodingKeys``: an older build must fail to decode it.
    private enum VersionedKeys: String, CodingKey {
        case version, registry
    }

    public init(from decoder: any Decoder) throws {
        let versioned = try decoder.container(keyedBy: VersionedKeys.self)
        let container: KeyedDecodingContainer<CodingKeys>
        let version = try versioned.decodeIfPresent(Int.self, forKey: .version)
        if let version {
            guard [AccountListFormat.multipleVersion, AccountListFormat.confirmedSignOutVersion].contains(version)
            else { throw AccountListError.unsupportedVersion(version) }
            container = try versioned.nestedContainer(keyedBy: CodingKeys.self, forKey: .registry)
            format = .multiple
        } else {
            container = try decoder.container(keyedBy: CodingKeys.self)
            format = .single
        }
        accounts = try container.decode([StoredAccount].self, forKey: .accounts)
        currentID = try container.decodeIfPresent(AccountID.self, forKey: .currentID)
        pendingSignOuts = try container.decodeIfPresent([PendingSignOut].self, forKey: .pendingSignOuts) ?? []
        // Only the format that fences older builds may authorize a sign-out on launch.
        // Never reinterpret a version 2 multi-account list as a single-account list.
        guard version == AccountListFormat.confirmedSignOutVersion else {
            guard !container.contains(.confirmedSignOuts), !container.contains(.isMultiple) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .confirmedSignOuts, in: container, debugDescription: "Unexpected sign-out fields")
            }
            confirmedSignOuts = []
            return
        }
        let multiple = try container.decode(Bool.self, forKey: .isMultiple)
        let confirmations = try container.decode([AccountID].self, forKey: .confirmedSignOuts)
        let enrolled = Set(accounts.map(\.id))
        guard multiple || accounts.count <= 1, !confirmations.isEmpty,
              Set(confirmations).isSubset(of: enrolled) else {
            throw DecodingError.dataCorruptedError(
                forKey: .confirmedSignOuts, in: container, debugDescription: "Inconsistent sign-out record")
        }
        format = multiple ? .multiple : .single
        confirmedSignOuts = confirmations
    }

    public func encode(to encoder: any Encoder) throws {
        var container: KeyedEncodingContainer<CodingKeys>
        if format == .multiple || !confirmedSignOuts.isEmpty {
            var versioned = encoder.container(keyedBy: VersionedKeys.self)
            try versioned.encode(
                confirmedSignOuts.isEmpty
                    ? AccountListFormat.multipleVersion : AccountListFormat.confirmedSignOutVersion,
                forKey: .version)
            container = versioned.nestedContainer(keyedBy: CodingKeys.self, forKey: .registry)
        } else {
            container = encoder.container(keyedBy: CodingKeys.self)
        }
        try container.encode(accounts, forKey: .accounts)
        try container.encodeIfPresent(currentID, forKey: .currentID)
        try container.encode(pendingSignOuts, forKey: .pendingSignOuts)
        guard !confirmedSignOuts.isEmpty else { return }
        try container.encode(confirmedSignOuts, forKey: .confirmedSignOuts)
        try container.encode(format == .multiple, forKey: .isMultiple)
    }

    /// The account the UI shows; `nil` after sign-out, and while none is selected. Never
    /// one whose sign-out is on record.
    public var current: StoredAccount? {
        guard let currentID, !pendingSignOuts.contains(where: { $0.id == currentID }) else { return nil }
        return accounts.first { $0.id == currentID }
    }

    /// The account with `id`. Setting keeps a stored account's place in the list and adds
    /// a new one at the end.
    public subscript(id: AccountID) -> StoredAccount? {
        get { accounts.first { $0.id == id } }
        set {
            guard let index = accounts.firstIndex(where: { $0.id == id }) else {
                if let newValue { accounts.append(newValue) }
                return
            }
            if let newValue { accounts[index] = newValue } else { accounts.remove(at: index) }
        }
    }
}

/// Persists the ``AccountList``. Not secret, so not in the Keychain.
///
/// ``load()`` answers an empty list only when it knows that none is stored. When it cannot
/// tell (the directory is not available, the file cannot be read), it throws: the account
/// store is then unavailable, and ``AccountManager`` deletes and overwrites nothing
/// (security review S03).
public protocol AccountRegistry: Sendable {
    func load() throws -> AccountList
    func save(_ list: AccountList) throws
}

/// The registry of a launch whose storage directory could not be found: nothing can be
/// read or written. Never an empty list, which would read as "no account is stored" and
/// let the launch delete the stored account's credentials as left over (security review
/// S03).
public struct UnavailableAccountRegistry: AccountRegistry {
    public struct Unavailable: Error, Hashable, Sendable {}

    public init() {}

    public func load() throws -> AccountList { throw Unavailable() }

    public func save(_ list: AccountList) throws { throw Unavailable() }
}

/// The ``AccountList`` as a JSON file (in the app: `<Application Support>/OpenTodo/
/// accounts.json`). Written atomically; on iOS and watchOS protected until the first
/// unlock, like the database.
///
/// The file is kept out of backups like the accounts' data (security review S07, "start
/// clean"): a restored device has no account list and starts at the sign-in. An atomic
/// write puts a new file in place, so the file is marked after every write, and after
/// every read for the file an earlier build wrote. A mark that fails changes nothing else.
public final class FileAccountRegistry: AccountRegistry {
    public let fileURL: URL
    private let excludeFromBackup: AccountManager.ExcludeFromBackup

    /// - Parameter excludeFromBackup: keeps the file out of backups (tests: a recorder).
    public init(
        fileURL: URL,
        excludeFromBackup: @escaping AccountManager.ExcludeFromBackup = AccountManager.excludeFromBackupOnDisk
    ) {
        self.fileURL = fileURL
        self.excludeFromBackup = excludeFromBackup
    }

    /// The stored list; an empty one only when the file is known not to exist. A file that
    /// exists but cannot be read (still protected before the first unlock, damaged), or one
    /// whose existence cannot be checked, throws.
    public func load() throws -> AccountList {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return AccountList()
        }
        try? excludeFromBackup(fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(AccountList.self, from: data)
    }

    public func save(_ list: AccountList) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let data = try encoder.encode(list)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(iOS) || os(watchOS)
        try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: fileURL, options: .atomic)
        #endif
        try? excludeFromBackup(fileURL)
    }
}

/// An ``AccountRegistry`` in memory (tests, previews).
public final class InMemoryAccountRegistry: AccountRegistry {
    private let list: Mutex<AccountList>

    public init(_ list: AccountList = AccountList()) {
        self.list = Mutex(list)
    }

    public func load() throws -> AccountList { list.withLock { $0 } }

    public func save(_ list: AccountList) throws { self.list.withLock { $0 = list } }
}
