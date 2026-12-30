import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoSync
import Testing
@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// Copy Diagnostics (WP-42): versions, sync state and error codes, and never a token,
/// `CF_Authorization`, a cookie, the server's address, account details or task text.
@Suite("Settings diagnostics")
@MainActor
struct SettingsDiagnosticsTests {
    // Invented, but shaped like the real thing. `.example.net` is reserved.
    static let hostname = "todo.mueller-family.example.net"
    static let apiToken = "otd_pat_7f3a9c51e2b84d06a1c5f0e9b3d27a64"
    static let accessJWT =
        "eyJhbGciOiJSUzI1NiIsImtpZCI6ImFiYzEyMyJ9.eyJhdWQiOlsiYWJjIl0sImVtYWlsIjoibWlhQGV4YW1wbGUubmV0In0.c2lnbmF0dXJl"
    static let cookie = "CF_Authorization=\(accessJWT); Path=/; Secure; HttpOnly"
    static let serviceSecret = "9c1e4f7a2b8d3e6f0a5c9b2d7e1f4a8c3b6d9e2f5a8c1b4d7e0f3a6c9b2d5e8f"
    static let accountName = "Mia Müller"
    static let userID = "usr_4b1c9e2f"
    static let tokenName = "Mia's iPhone token"
    static let taskTitle = "Call Dr. Weber about the biopsy results"
    static let taskNotes = "Ask about the second opinion; PIN for the portal is 4471"
    static let projectName = "Divorce paperwork"

    static let app = SettingsDiagnostics.AppInfo(version: "0.1.0", build: "42", system: "iOS 26.1")

    static var account: SignedInAccount {
        get throws {
            SignedInAccount(
                server: try ServerAddress(parsing: "https://\(hostname)"),
                connectionMode: .accessLogin,
                accountName: accountName,
                tokenName: tokenName,
                serverVersion: "1.15.0",
                userID: userID)
        }
    }

    /// Everything that must never be copied.
    static let forbidden = [
        hostname, "mueller-family", apiToken, accessJWT, "CF_Authorization", "eyJ", serviceSecret, accountName,
        userID, tokenName, taskTitle, "biopsy", taskNotes, "4471", projectName, "task-7c2e", "cookie",
    ]

    static func expectNothingForbidden(in text: String, sourceLocation: SourceLocation = #_sourceLocation) {
        for value in forbidden {
            #expect(!text.localizedCaseInsensitiveContains(value), "\(value) leaked", sourceLocation: sourceLocation)
        }
    }

    @Test("Nothing secret or personal appears, whatever the inputs hold")
    func nothingSecret() throws {
        let task = TaskItem(
            id: "task-7c2e", title: Self.taskTitle, notes: Self.taskNotes, createdAt: Date(timeIntervalSince1970: 0))
        var attempted = task
        attempted.title = Self.projectName
        let rejected = RejectedChange(
            taskID: task.id, reason: "forbidden", fields: ["title"], current: task, attempted: attempted,
            reminderFields: ["radius_m"])
        let diagnostics = SettingsDiagnostics(
            app: Self.app,
            account: try Self.account,
            accountStatus: .accessExpired,
            status: RepositoryStatus(
                isOffline: false, pendingChangeCount: 3, failedChangeCount: 1,
                lastSyncedAt: Date(timeIntervalSince1970: 1_765_000_000),
                lastError: .tunnelUnavailable(cfRay: "8f3a2b1c4d5e6f70-FRA")),
            syncDiagnostics: [
                .skippedValue(entity: .task("task-7c2e"), field: "title"),
                .unsendableOp(entity: .project(ProjectID(rawValue: "project-\(Self.projectName)")), field: "name"),
                .refusedRequest(statusCode: 403, code: "insufficient_scope"),
            ],
            rejectedChanges: [rejected],
            isLive: true, quickAddParseFailures: [.decode: 2, .offline: 1],
            generatedAt: Date(timeIntervalSince1970: 1_765_000_100))
        let text = diagnostics.text

        Self.expectNothingForbidden(in: text)
        #expect(text.contains("App: 0.1.0 (42)"))
        #expect(text.contains("System: iOS 26.1"))
        #expect(text.contains("Server version: 1.15.0"))
        #expect(text.contains("Connection: accessLogin"))
        #expect(text.contains("Account: accessExpired"))
        #expect(text.contains("Unsent changes: 3"))
        #expect(text.contains("Failed changes: 1"))
        #expect(text.contains("Last error: tunnelUnavailable (cf-ray 8f3a2b1c4d5e6f70-FRA)"))
        #expect(text.contains("Quick Add parse failures: offline=1, Access gate=0, rate-limited=0, decode=2, server error=0"))
        #expect(text.contains("Refused changes: 1"))
        #expect(text.contains("- forbidden: title, reminder.radius_m"))
        #expect(text.contains("- skipped value: task.title"))
        #expect(text.contains("- unsendable change: project.name"))
        #expect(text.contains("- refused request: HTTP 403 insufficient_scope"))
    }

    @Test("Unconfirmed encryption is named as such, not as a rejected token (issue #81)")
    func encryptionUnconfirmed() throws {
        let text = SettingsDiagnostics(
            app: Self.app, account: try Self.account, accountStatus: .encryptionUnconfirmed, status: nil, isLive: true,
            generatedAt: Date(timeIntervalSince1970: 0)
        ).text
        Self.expectNothingForbidden(in: text)
        #expect(text.contains("Account: encryptionUnconfirmed\n"))
    }

    @Test("Values from the server are reduced to short codes")
    func serverValuesAreCodes() throws {
        var account = try Self.account
        account.serverVersion = "1.15.0 https://\(Self.hostname)/?token=\(Self.apiToken)"
        let text = SettingsDiagnostics(
            app: Self.app, account: account,
            status: RepositoryStatus(
                lastError: .contract(serverVersion: "\(Self.hostname)", minimumVersion: "1.15.0")),
            syncDiagnostics: [.refusedRequest(statusCode: 400, code: OpenTodoErrorCode(rawValue: Self.cookie))],
            isLive: true, generatedAt: Date(timeIntervalSince1970: 0)
        ).text
        Self.expectNothingForbidden(in: text)
        #expect(text.contains("Server version: ?"))
        #expect(text.contains("Last error: contract (server ?, minimum 1.15.0)"))
        #expect(text.contains("refused request: HTTP 400 ?"))
        // Only values shaped like a version, Ray ID, error code or name pass.
        #expect(SettingsDiagnostics.code("1.15.0", as: .version) == "1.15.0")
        #expect(SettingsDiagnostics.code("v1.16.0-rc.1", as: .version) == "v1.16.0-rc.1")
        #expect(SettingsDiagnostics.code("1.example.net", as: .version) == "?")
        #expect(SettingsDiagnostics.code(Self.hostname, as: .version) == "?")
        #expect(SettingsDiagnostics.code("8f3a2b1c4d5e6f70-FRA", as: .rayID) == "8f3a2b1c4d5e6f70-FRA")
        #expect(SettingsDiagnostics.code("insufficient_scope", as: .errorCode) == "insufficient_scope")
        #expect(SettingsDiagnostics.code(Self.cookie, as: .errorCode) == "?")
        #expect(SettingsDiagnostics.code("projectId", as: .name) == "projectId")
        #expect(SettingsDiagnostics.code("a/b:c@d e", as: .name) == "?")
        #expect(SettingsDiagnostics.code(String(repeating: "x", count: 41), as: .name) == "?")
        #expect(SettingsDiagnostics.code(Self.accessJWT, as: .name) == "?")
        // Values from this device.
        #expect(SettingsDiagnostics.code("macOS 26.1 (Build 25B78)") == "macOS 26.1 (Build 25B78)")
        #expect(SettingsDiagnostics.code("") == "?")
        #expect(SettingsDiagnostics.code("a/b") == "?")
    }

    @Test("Without an account or status it says so")
    func signedOut() {
        let text = SettingsDiagnostics(
            app: Self.app, account: nil, status: nil, isLive: false, generatedAt: Date(timeIntervalSince1970: 0)
        ).text
        #expect(text.contains("Account: not signed in"))
        #expect(text.contains("Sync status: not loaded"))
        #expect(text.contains("Data: sample data"))
        #expect(text.contains("Recent sync diagnostics: none"))
        #expect(!text.contains("Live updates"), "No stream without an account")
    }

    @Test("Sign-in: the account list, the Keychain's status and why the status last changed (issue #387)")
    func signInLines() {
        func text(_ signIn: SettingsDiagnostics.SignIn?) -> String {
            SettingsDiagnostics(
                app: Self.app, account: nil, status: nil, isLive: true, signIn: signIn,
                generatedAt: Date(timeIntervalSince1970: 0)
            ).text
        }
        let locked = text(
            SettingsDiagnostics.SignIn(
                storageNotice: .credentialsUnavailable, isStoreAvailable: false,
                keychainError: .keychain(status: -25308),
                statusChange: AccountStatusChange(
                    .sync, errorCode: "unauthorized", at: Date(timeIntervalSince1970: 0))))
        #expect(locked.contains("Account list: not readable\n"))
        #expect(locked.contains("Keychain: OSStatus -25308\n"))
        #expect(locked.contains("Storage notice: credentialsUnavailable\n"))
        #expect(locked.contains("Last status change: sync, unauthorized at 1970-01-01T00:00:00Z\n"))

        let fine = text(SettingsDiagnostics.SignIn())
        #expect(fine.contains("Account list: readable\n"))
        #expect(fine.contains("Keychain: ok\n"))
        #expect(fine.contains("Storage notice: none\n"))
        #expect(fine.contains("Last status change: not recorded\n"))

        #expect(text(SettingsDiagnostics.SignIn(keychainError: .unreadable)).contains("Keychain: unreadable item\n"))
        #expect(!text(nil).contains("Keychain"), "Nothing about the sign-in without a session")
    }

    @Test("Live updates: connected or not, when the account has a stream (issue #159)")
    func liveUpdates() {
        func text(_ connected: Bool) -> String {
            SettingsDiagnostics(
                app: Self.app, account: nil, status: RepositoryStatus(), isLive: true, liveUpdatesConnected: connected,
                generatedAt: Date(timeIntervalSince1970: 0)
            ).text
        }
        #expect(text(true).contains("Live updates: connected\n"))
        #expect(text(false).contains("Live updates: not connected\n"))
    }

    @Test("Every error has a code without its free text")
    func errorCodes() {
        #expect(SettingsDiagnostics.code(.offline) == "offline")
        #expect(SettingsDiagnostics.code(.server(statusCode: 503)) == "server (HTTP 503)")
        #expect(SettingsDiagnostics.code(.rateLimited(retryAfter: 30)) == "rateLimited (retry after 30 s)")
        #expect(SettingsDiagnostics.code(.rateLimited(retryAfter: 1.75)) == "rateLimited (retry after 1 s)")
        for digits in [20, 400] {
            let delay = RetryAfter.parse(String(repeating: "9", count: digits), now: Date())
            #expect(SettingsDiagnostics.code(.rateLimited(retryAfter: delay)) == "rateLimited")
        }
        #expect(SettingsDiagnostics.code(.accessDenied(cfRay: nil)) == "accessDenied")
        #expect(
            SettingsDiagnostics.code(.contract(serverVersion: "1.9.0", minimumVersion: "1.15.0"))
                == "contract (server 1.9.0, minimum 1.15.0)")
    }

    @Test("Only the 20 most recent sync diagnostics are listed")
    func recentOnly() {
        let many = (0..<30).map { SyncDiagnostic.refusedRequest(statusCode: 400 + $0, code: "invalid") }
        let text = SettingsDiagnostics(
            app: Self.app, account: nil, status: nil, syncDiagnostics: many, isLive: true,
            generatedAt: Date(timeIntervalSince1970: 0)
        ).text
        #expect(text.contains("Recent sync diagnostics: 20"))
        #expect(!text.contains("HTTP 409 "))
        #expect(text.contains("HTTP 410 "))
        #expect(text.contains("HTTP 429 "))
    }

    @Test("End to end: a live account with a real-looking token and cookie copies nothing secret")
    func liveAccountEndToEnd() async throws {
        let transport = ScriptedTransport()
        // The engine reads the server's version before its first exchange (issue #31).
        transport.on("/api/v1/health", Answer.health())
        transport.on("/api/v1/sync", Answer.openTodoError(403, "insufficient_scope"))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
            "SettingsDiagnosticsTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = try #require(ServerConfiguration(baseURL: URL(string: "https://\(Self.hostname)")!))
        let client = OpenTodoClient(
            server: server, transport: transport,
            auth: ComposedAuth(
                OpenTodoTokenAuth(token: OpenTodoAPI.Secret(Self.apiToken)),
                CloudflareAccessAuth(.accessToken(OpenTodoAPI.Secret(Self.accessJWT)))),
            retryPolicy: RetryPolicy(maximumAttempts: 1), environment: testEnvironment)
        let repository = try LiveRepository.open(
            databaseAt: folder.appendingPathComponent("db.sqlite"), client: client,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }))
        try await repository.perform(
            .create(
                id: .generate(),
                task: TaskItem(
                    id: "task-7c2e", title: Self.taskTitle, notes: Self.taskNotes,
                    createdAt: Date(timeIntervalSince1970: 1_765_000_000))))

        let model = SettingsModel(repository: repository, platform: .iPhone)
        #expect(model.canSyncNow)
        await model.syncNow()
        #expect(!model.isSyncing)
        #expect(!transport.requests(to: "/api/v1/sync").isEmpty, "Sync Now sent the outbox")
        let sent = try #require(transport.requests(to: "/api/v1/sync").first)
        #expect(sent.headers["authorization"]?.contains(Self.apiToken) == true, "The request carried the token")

        let status = try await repository.statusSnapshot()
        let text = await model.diagnostics(
            app: Self.app, account: try Self.account, accountStatus: nil, status: status)
        Self.expectNothingForbidden(in: text)
        #expect(text.contains("Data: live account"))
        #expect(text.contains("refused request: HTTP 403 insufficient_scope"), "\(text)")
        #expect(await model.unsentChangeCount(status: nil) == status.pendingChangeCount)
    }
}
