import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoExtensionBridge
import OpenTodoModel

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Where the live app keeps its account data, and the factory for its ``AccountSession``.
/// The app links only OpenTodoFeatures for this; the Keychain, the API client and the
/// repository are built here.
public enum LiveAccounts {
    /// `<Application Support>/OpenTodo`: the account list and one folder per account.
    /// Application Support, not Caches: the outbox must never be purged by the system.
    public static func defaultDirectory() throws -> URL {
        try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ).appendingPathComponent("OpenTodo", isDirectory: true)
    }

    /// The account list file in `directory`.
    public static func registry(in directory: URL) -> FileAccountRegistry {
        FileAccountRegistry(fileURL: directory.appendingPathComponent("accounts.json"))
    }

    /// The account list of a launch: the file in `directory`, or, when the directory could
    /// not be found, a registry that can be neither read nor written, so the launch treats
    /// the account store as unavailable instead of empty (security review S03).
    public static func registry(inAvailable directory: URL?) -> any AccountRegistry {
        guard let directory else { return UnavailableAccountRegistry() }
        return registry(in: directory)
    }

    /// Whether an account is stored, read from the account list only (no Keychain access,
    /// so launching on fixtures never touches the Keychain).
    public static func hasStoredAccount(in directory: URL? = try? defaultDirectory()) -> Bool {
        guard let directory, let list = try? registry(in: directory).load() else { return false }
        return !list.accounts.isEmpty
    }

    /// The live session: Keychain credentials (access group from the Info.plist key
    /// `OpenTodoKeychainAccessGroup`, see ``KeychainCredentialStore``), the account list
    /// and data in ``defaultDirectory()``, the network through `URLSessionTransport`
    /// (no redirects followed, no cookies), and the Access login through `presenter` (the
    /// app's web view) or, when the user picks it, the system browser (`browserLogin`, issue #115).
    @MainActor
    public static func makeSession(
        presenter: any AccessLoginPresenter, browserLogin: BrowserAccessLogin? = nil, defaultServer: String,
        bundle: Bundle = .main
    ) -> AccountSession {
        makeSession(
            presenter: presenter, browserLogin: browserLogin, defaultServer: defaultServer, bundle: bundle,
            opensEncryptedSessions: false)
    }

    #if DEBUG && canImport(CryptoKit) && canImport(CommonCrypto)
    /// Debug only (issue #81): ``makeSession(presenter:browserLogin:defaultServer:bundle:)``,
    /// and with `encryptedSessions` (``EncryptedSessionOptIn``) the signed-in account opens
    /// through an encrypted session on its own database
    /// (``OpenedRepository/encrypted(databaseAt:account:client:credentials:)``), and the
    /// session's ``AccountSession/contentExposure`` is ``AccountContentExposure/restricted``.
    @MainActor
    public static func makeSession(
        presenter: any AccessLoginPresenter, browserLogin: BrowserAccessLogin? = nil, defaultServer: String,
        bundle: Bundle = .main, encryptedSessions: Bool
    ) -> AccountSession {
        makeSession(
            presenter: presenter, browserLogin: browserLogin, defaultServer: defaultServer, bundle: bundle,
            opensEncryptedSessions: encryptedSessions)
    }
    #endif

    @MainActor
    private static func makeSession(
        presenter: any AccessLoginPresenter, browserLogin: BrowserAccessLogin?, defaultServer: String,
        bundle: Bundle, opensEncryptedSessions: Bool
    ) -> AccountSession {
        var directory = try? defaultDirectory()
        #if DEBUG && canImport(CryptoKit) && canImport(CommonCrypto)
        if opensEncryptedSessions {
            // A subsequent ordinary launch must never pick up decrypted registers or
            // upload this outbox without the account-bound transport.
            directory = directory?.appendingPathComponent("EncryptedSessions", isDirectory: true)
            // Private, protected and out of backups (EncryptedSessionStorage). A folder that
            // fails its checks leaves the launch without an account store, never with a
            // looser one.
            if let root = directory, (try? EncryptedSessionStorage.prepare(root: root)) == nil {
                directory = nil
            }
        }
        #endif
        let network = URLSessionTransport()
        let browserPresenter = browserLogin?.presenter
        #if canImport(Security)
        // What Labs left in the Keychain on devices that ran an earlier TestFlight build;
        // once per device, Release builds only (audit I-10).
        RetiredLabsCredentials.removeInReleaseBuild()
        let credentials: any CredentialStore
        #if DEBUG && canImport(CryptoKit) && canImport(CommonCrypto)
        if opensEncryptedSessions {
            // Orphan cleanup enumerates a whole service. Keep that namespace separate too.
            credentials = KeychainCredentialStore(
                accessGroup: bundle.object(forInfoDictionaryKey: "OpenTodoKeychainAccessGroup") as? String,
                service: "Dayline encrypted sessions (Debug)")
        } else {
            credentials = KeychainCredentialStore.app(bundle: bundle)
        }
        #else
        credentials = KeychainCredentialStore.app(bundle: bundle)
        #endif
        #else
        let credentials: any CredentialStore = InMemoryCredentialStore()
        #endif
        let shared = sharedContainer(of: bundle)
        let manager = AccountManager(
            registry: registry(inAvailable: directory), credentials: credentials, presenter: presenter,
            browserPresenter: browserPresenter,
            transport: network,
            dataDirectory: directory?.appendingPathComponent("Accounts", isDirectory: true),
            // Several accounts, one of them open at a time (issue #54). The Debug opt-in's
            // separate store keeps to one.
            allowsMultipleAccounts: !opensEncryptedSessions,
            launchSteps: .signposts,
            // Before any account opens: whether a confirmed sign-out went on (issue #81).
            retirement: { shared?.retirement(of: $0.rawValue) ?? .unknown })
        return AccountSession.openingInBackground(
            manager: manager,
            signInService: LiveSignInService(
                transport: network, presenter: presenter, browserPresenter: browserPresenter),
            transport: PausableTransport(network),
            defaultServer: defaultServer,
            contentExposure: opensEncryptedSessions ? .restricted : .allowed
        ) { account, client, databaseURL in
            guard let databaseURL else { throw AccountStorageError.registry }
            #if canImport(CryptoKit) && canImport(CommonCrypto)
            if opensEncryptedSessions || account.account.encryptionEnabled == true {
                // Every reopen checks the account folder again and tightens the store's
                // sidecars and drafts before SQLite touches them.
                try EncryptedSessionStorage.prepareAccountFolder(forDatabaseAt: databaseURL)
                return try await openEncryptedInBackground(
                    databaseAt: databaseURL, account: account, client: client, credentials: credentials)
            }
            #endif
            return try await openInBackground(databaseAt: databaseURL, client: client, userID: account.account.userID)
        }
    }

    /// The folder shared with the extensions, looked up as the app does (`AppGroup.container`);
    /// `nil` without an App Group. The app hands the session the same one
    /// (``AccountSession/extensionContainer``), but only once the account list was read.
    private static func sharedContainer(of bundle: Bundle) -> SharedContainer? {
        #if os(iOS) || os(macOS)
        let identifier = (bundle.object(forInfoDictionaryKey: "OpenTodoAppGroup") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // A Mac build without a team has only the ".<prefix>" part, which is no group.
        return identifier.hasPrefix(".") ? nil : SharedContainer.appGroup(identifier)
        #else
        return nil
        #endif
    }

    /// Opens and migrates the database on a thread of its own: SQLite blocks while it works,
    /// and the threads Swift's tasks share must stay free meanwhile. The user waits for it.
    static func openInBackground(
        databaseAt url: URL, client: OpenTodoClient, userID: String?
    ) async throws -> OpenedRepository {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(
                    with: Result {
                        try AccountLaunchSteps.openingDatabase {
                            try OpenedRepository.live(databaseAt: url, client: client, userID: userID)
                        }
                    })
            }
        }
    }

    /// The Access login in the system browser ("mode T", issue #115) over `browser`. Its own
    /// requests (the server's Access metadata, Cloudflare's relay) carry no credential and go
    /// over a transport of their own that keeps no cookies and follows no redirect.
    @MainActor
    public static func makeBrowserLogin(browser: any SystemBrowser) -> BrowserAccessLogin {
        BrowserAccessLogin(browser: browser, transport: URLSessionTransport())
    }

    /// The value of the configured host's `CF_Authorization` cookie among the login web
    /// view's cookies (``AccessLoginCookie``): exact host only, never the Access team
    /// domain's cookie of the same name, and never a token that has already expired at
    /// `now` (the cookie a session that ended left in the store).
    public static func accessToken(in cookies: [HTTPCookie], host: String, now: Date = Date()) -> Secret? {
        AccessLoginCookie.value(in: cookies, host: host, notExpiredAt: now).map(Secret.init)
    }
}
