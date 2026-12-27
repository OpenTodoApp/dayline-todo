#if DEBUG && canImport(CryptoKit) && canImport(CommonCrypto)
import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// Issue #81: what an encrypted account leaves on this device after an unlock, a switch to
/// another account and a sign-out (docs/account-data-privacy-1.1.md). Every text is a
/// sentinel made for one test, and the tests read back every file under the app's data
/// directory. Two invented servers with the same user ID, real SQLite files, a scripted
/// network and an in-memory credential store. The key record and recovery key are the
/// synthetic ones of the transport tests.
@MainActor
@Suite("What an encrypted account leaves behind (issue #81)")
struct EncryptedAccountPrivacyTests {
    /// The texts of one account, none of which occurs anywhere else.
    struct Sentinels {
        let title, notes, project, draft, entry, comment, picture: String

        init(_ account: String) {
            func text(_ kind: String) -> String {
                "sentinel\(account)\(kind)" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            }
            title = text("title")
            notes = text("notes")
            project = text("project")
            draft = text("draft")
            entry = text("entry")
            comment = text("comment")
            picture = text("picture")
        }

        var all: [String] { [title, notes, project, draft, entry, comment, picture] }
    }

    static let ordinaryServer = try! ServerAddress(parsing: "b.example.test")
    static let recoveryKey = "QCAY-FA4E-QWDI-PCEJ-RKFY-ZDMO-R6IJ-DEUT-SSKZ-NF4Y-TGNJ-XHE5-T2PQ-QLMG"

    let fixture = AccountFixture()
    let secret = Sentinels("secret")
    let plain = Sentinels("plain")

    /// As in the app: the account list here, each account's folder under `Accounts`.
    var root: URL { fixture.directory }

    init() {
        fixture.transport.on("/api/v1/health", Answer.health())
        answer(isEncrypted: true)
        fixture.transport.on(
            "/api/v1/encryption/keys",
            Answer.json(
                200,
                """
                {"keys":{"version":2,"kdf":1,"iterations":600000,"salt":"EBESExQVFhcYGRobHB0eHw",
                "wrappedByPassphrase":"jXCLEQv9tWytDNF5q8chmKuRFrlJooWCDwHCRApYsdC2hfTS2-wQDg",
                "wrappedByRecovery":"LCFihcp0aqAZBq7Cl9C3ZQbzk03iDPjbEPS6-nUmlKdywd1DzgriFw"}}
                """))
        fixture.transport.on(
            "/api/v1/sync",
            { request in
                let count = Self.operations(in: request).count
                return try Answer.json(
                    200, #"{"applied":\#(count),"cursor":5,"serverTime":100,"ops":[],"memberships":[]}"#)(request)
            })
    }

    /// What the first server says about its account from now on. No other server's is ever encrypted.
    func answer(isEncrypted: Bool) {
        fixture.transport.on(
            "/api/v1/me",
            { request in
                let encryption =
                    isEncrypted && request.url.host() == liveHost
                    ? #"{"enabled":true,"keyVersion":2}"# : #"{"enabled":false}"#
                return try Answer.json(200, #"{"user":{"id":"u"},"encryption":\#(encryption)}"#)(request)
            })
    }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }

    // MARK: - Accounts and sessions

    func manager() -> AccountManager {
        AccountManager(
            registry: LiveAccounts.registry(in: root), credentials: fixture.credentials, presenter: fixture.presenter,
            transport: fixture.transport, environment: testEnvironment,
            dataDirectory: root.appendingPathComponent("Accounts", isDirectory: true), allowsMultipleAccounts: true)
    }

    /// Stores both accounts and selects the encrypted one.
    func enrol() throws -> (sealed: AccountID, ordinary: AccountID) {
        var encrypted = signInResult(token: "ot_token-a", access: nil, userID: "u")
        encrypted.account.encryptionEnabled = true
        var other = signInResult(token: "ot_token-b", access: nil, userID: "u", server: Self.ordinaryServer)
        other.account.encryptionEnabled = false
        let manager = manager()
        let ordinary = try manager.add(other).account.id
        let sealed = try manager.add(encrypted).account.id
        try #require(manager.currentAccount?.id == sealed)
        return (sealed, ordinary)
    }

    /// A launch that opens each account as ``LiveAccounts`` does.
    func launch() async -> AccountSession {
        let credentials = fixture.credentials
        let session = AccountSession(
            manager: manager(),
            signInService: LiveSignInService(
                transport: fixture.transport, presenter: fixture.presenter, environment: testEnvironment),
            transport: PausableTransport(fixture.transport)
        ) { account, client, url in
            let url = try #require(url)
            guard account.account.encryptionEnabled == true else {
                return try OpenedRepository.live(databaseAt: url, client: client, userID: account.account.userID)
            }
            try EncryptedSessionStorage.prepareAccountFolder(forDatabaseAt: url)
            return try OpenedRepository.encrypted(
                databaseAt: url, account: account, client: client, credentials: credentials,
                prompt: SharedDisclosurePrompt())
        }
        await session.waitUntilOpened()
        return session
    }

    func unlock(_ session: AccountSession) async throws {
        let model = try #require(session.makeEncryptedUnlock())
        model.choose(.recoveryKey)
        model.recoveryKey = Self.recoveryKey
        await model.submit()
        try #require(model.phase == .unlocked)
        try #require(await eventually { session.encryptedSessionStatus == .unlocked })
    }

    func open(_ account: AccountID, in session: AccountSession) async throws {
        try await session.switchServer(to: account)
        await session.waitUntilOpened()
        try #require(session.account?.id == account)
        try #require(session.repository != nil)
    }

    func signOut(_ session: AccountSession) async throws {
        session.gate.requestSignOut(unsentChangeCount: 0)
        session.gate.confirmSignOut()
        try #require(await eventually { !session.isInTransition })
        try #require(session.account == nil)
    }

    // MARK: - Content

    /// Writes a project and a task into the open account.
    func write(_ texts: Sentinels, in session: AccountSession) async throws -> TaskID {
        let repository = try #require(session.repository)
        let project = ProjectID.generate()
        _ = try await repository.perform(
            StructureCommand(
                .createProject(project, name: texts.project, color: "#ef4444", parentID: nil, workspaceID: nil)))
        let task = TaskItem(
            id: .generate(), title: texts.title, notes: texts.notes, projectID: project, createdAt: Date())
        _ = try await repository.perform(.create(id: .generate(), task: task))
        return task.id
    }

    /// Types into Quick Add, Quick Entry and a comment field of the open account.
    func type(_ texts: Sentinels, in session: AccountSession) throws -> UnsentComment {
        let edits = try #require(session.taskEditDrafts)
        session.quickAddDraftStore?.save(QuickAddDraft(context: .inbox, title: texts.draft))
        session.quickEntryDraftStore?.save(QuickAddDraft(context: .inbox, title: texts.entry))
        session.quickAddDraftStore?.flush()
        session.quickEntryDraftStore?.flush()
        let editor = UnsentComment(comment: texts.comment)
        edits.register(editor)
        edits.recordAll()
        return editor
    }

    func search(_ text: String, in session: AccountSession) async throws -> [TaskID] {
        var results = try #require(session.repository).search(text).makeAsyncIterator()
        return try #require(await results.next()).map(\.id)
    }

    /// The files under the data directory that hold one of `texts`, in their name or their
    /// bytes (UTF-8, or UTF-16 as a property list stores it).
    func files(holding texts: [String]) throws -> [String] {
        let files = FileManager.default
        var failure: (any Error)?
        let everything = try #require(
            files.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) { _, error in
                failure = error
                return false
            })
        let needles = texts.flatMap { text in
            [String.Encoding.utf8, .utf16LittleEndian, .utf16BigEndian].compactMap { text.data(using: $0) }
        }
        var found: [String] = []
        for case let url as URL in everything {
            let path = String(url.path.dropFirst(root.path.count))
            let isFile = try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
            let bytes = isFile ? try Data(contentsOf: url) : Data()
            if texts.contains(where: path.contains) || needles.contains(where: { bytes.range(of: $0) != nil }) {
                found.append(path)
            }
        }
        if let failure { throw failure }
        return found.sorted()
    }

    nonisolated static func operations(in request: HTTPRequest) -> [Any] {
        guard let body = request.body, let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        else { return [] }
        return json["ops"] as? [Any] ?? []
    }

    // MARK: - Unlock, switch, sign-out

    @Test("Unlocked content reaches no file, no other account's search and no request, and goes at sign-out")
    func unlockSwitchSignOut() async throws {
        defer { cleanUp() }
        let (sealed, ordinary) = try enrol()
        let session = await launch()
        try #require(session.repository != nil)
        #expect(!session.contentExposure.showsAccountContent(at: session.encryptedSessionStatus))
        try await unlock(session)
        #expect(session.contentExposure == .restricted, "Also once it is unlocked")

        // Unlocked: the account finds its own text, and nothing readable is on disk.
        let task = try await write(secret, in: session)
        let editor = try type(secret, in: session)
        #expect(try await search(secret.title, in: session) == [task])
        #expect(try await search(secret.notes, in: session) == [task])
        #expect(session.quickAddDraftStore?.load()?.title == secret.draft)
        #expect(session.taskEditDrafts?.unsavedEditCount == 1)
        #expect(try files(holding: secret.all) == [])

        // What this account may not hand to other parts of the app.
        let stored = try #require(session.account)
        let favorites = ServerFavorites(
            store: ServerFavoritesFile(fileURL: root.appendingPathComponent("server-favorites.json")))
        favorites.reconcile(accounts: session.enrolledAccounts)
        favorites.toggle(account: stored, project: Project(id: "p", name: secret.project), workspace: nil)
        #expect(favorites.rows(for: session.enrolledAccounts).isEmpty)
        #expect(!session.canShowCombinedLists)

        // Sent, but only as ciphertext.
        await session.sync.refresh()
        let sent = fixture.transport.requests.filter { $0.url.host() == liveServer.url.host() }
        let bodies = sent.map { String(decoding: $0.body ?? Data(), as: UTF8.self) }
        #expect(bodies.contains { $0.contains(task.rawValue) && $0.contains("enc:v1:") })
        for text in bodies + sent.map(\.url.absoluteString) {
            #expect(!secret.all.contains(where: text.contains))
        }

        // Another account: its own text is found by the same means, the encrypted one's never.
        session.quickAddDraftStore?.save(nil)
        session.quickEntryDraftStore?.save(nil)
        editor.unfinishedEdit = nil
        try await open(ordinary, in: session)
        #expect(session.contentExposure == .allowed)
        let other = try await write(plain, in: session)
        let otherEditor = try type(plain, in: session)
        #expect(try await search(plain.title, in: session) == [other])
        #expect(try await search(secret.title, in: session) == [])
        #expect(try await search(secret.notes, in: session) == [])
        var combined: [CombinedServer] = []
        await session.followCombinedList(.search(secret.title), on: stored) { combined.append($0) }
        #expect(combined.map(\.isUnavailable) == [true])
        #expect(try files(holding: secret.all) == [])
        for text in [plain.title, plain.notes, plain.project, plain.draft, plain.entry, plain.comment] {
            #expect(try !files(holding: [text]).isEmpty, "The scan sees what an ordinary account stores")
        }
        withExtendedLifetime(otherEditor) {}

        // Back in the encrypted account, it is covered again until the next unlock.
        try await open(sealed, in: session)
        #expect(!session.contentExposure.showsAccountContent(at: session.encryptedSessionStatus))
        #expect(session.quickAddDraftStore?.load() == nil)

        try await signOut(session)
        let folder = try #require(manager().dataFolder(for: sealed))
        #expect(!FileManager.default.fileExists(atPath: folder.url.path))
        #expect(try fixture.credentials.accountsWithCredentials() == [ordinary])
        #expect(try files(holding: secret.all + [sealed.rawValue]) == [])
        #expect(try !files(holding: [plain.title]).isEmpty, "The other account keeps its data")
    }

    @Test("Text from before encryption: the database is sealed, drafts stay with their account until sign-out")
    func contentFromBeforeEncryption() async throws {
        defer { cleanUp() }
        let (sealed, ordinary) = try enrol()
        let folder = try #require(manager().dataFolder(for: sealed))
        let task = try await seedOrdinaryData(in: folder)
        #expect(try files(holding: [secret.title]).contains { $0.contains("store.sqlite") }, "Readable before")
        let drafts = try files(holding: [secret.draft, secret.entry, secret.comment])
        #expect(drafts.count == 5)

        let session = await launch()
        try #require(session.repository != nil)
        try await unlock(session)
        #expect(try await search(secret.title, in: session) == [task])
        #expect(try files(holding: [secret.title, secret.notes]) == [])
        // Neither offered nor deleted: the user never asked for that.
        #expect(session.quickAddDraftStore?.load() == nil)
        #expect(session.quickEntryDraftStore?.load() == nil)
        #expect(session.taskEditDrafts?.unsavedEditCount == 0)

        try await open(ordinary, in: session)
        #expect(session.quickAddDraftStore?.load() == nil)
        #expect(session.quickEntryDraftStore?.load() == nil)
        #expect(session.taskEditDrafts?.unsavedEditCount == 0)
        #expect(try files(holding: [secret.draft, secret.entry, secret.comment]) == drafts)

        try await open(sealed, in: session)
        try await signOut(session)
        #expect(try files(holding: secret.all) == [])
    }

    /// What an ordinary session of the account left in `folder`: a database, a picture, the
    /// drafts, and the copies the draft stores set aside.
    private func seedOrdinaryData(in folder: AccountDataFolder) async throws -> TaskID {
        let configuration = try #require(ServerConfiguration(baseURL: liveServer.url))
        let client = OpenTodoClient(
            server: configuration, transport: fixture.transport, auth: OpenTodoTokenAuth(token: .init(liveToken)),
            environment: testEnvironment)
        let ordinary = try LiveRepository.open(
            databaseAt: folder.database, client: client, options: LiveRepository.Options(autoSync: false),
            userID: "u")
        let task = TaskItem(id: .generate(), title: secret.title, notes: secret.notes, createdAt: Date())
        _ = try await ordinary.perform(.create(id: .generate(), task: task))
        try await ordinary.closeForUpgrade()

        let quickAdd = FileQuickAddDraftStore(url: folder.quickAddDraft)
        quickAdd.save(QuickAddDraft(context: .inbox, title: secret.draft))
        FileQuickAddDraftStore(url: folder.quickEntryDraft).save(QuickAddDraft(context: .inbox, title: secret.entry))
        let files = FileManager.default
        try files.copyItem(at: folder.quickAddDraft, to: quickAdd.earlierURL)
        let editor = UnsentComment(comment: secret.comment)
        let edits = TaskEditDraftStore(file: folder.taskEditDrafts)
        edits.register(editor)
        try #require(withExtendedLifetime(editor) { edits.recordAll() })
        try files.copyItem(
            at: folder.taskEditDrafts,
            to: folder.taskEditDrafts.deletingPathExtension().appendingPathExtension("unreadable-1.json"))
        try seedPicture(in: folder)
        return task.id
    }

    private func seedPicture(in folder: AccountDataFolder) throws {
        try FileManager.default.createDirectory(at: folder.avatars, withIntermediateDirectories: true)
        try Data(secret.picture.utf8).write(to: folder.avatars.appendingPathComponent("u.1.avatar"))
    }

    // MARK: - Files of earlier builds

    @Test("Pictures cached before encryption go when the sealed database opens, and stay when it does not")
    func picturesFromBeforeEncryption() async throws {
        defer { cleanUp() }
        let (sealed, ordinary) = try enrol()
        let folder = try #require(manager().dataFolder(for: sealed))
        _ = try await seedOrdinaryData(in: folder)
        #expect(try files(holding: [secret.picture]).count == 1)
        let session = await launch()
        try #require(session.repository != nil)
        #expect(try files(holding: [secret.picture]) == [])
        #expect(!FileManager.default.fileExists(atPath: folder.avatars.path))

        // Without its key the database does not open, and nothing in the folder is touched.
        try await open(ordinary, in: session)
        try fixture.credentials.removeCredential(.databaseKey, for: sealed)
        try seedPicture(in: folder)
        try await session.switchServer(to: sealed)
        await session.waitUntilOpened()
        #expect(session.databaseUnavailable != nil)
        #expect(try files(holding: [secret.picture]).count == 1)
    }

    enum Leaving: CaseIterable { case switching, signingOut }

    @Test("A draft kept outside any account goes to the encrypted account open first, never on to the next one")
    func unscopedDraftStaysWithTheFirstAccount() async throws {
        for leaving in Leaving.allCases {
            defer { cleanUp() }
            let (sealed, ordinary) = try enrol()
            let files = unscopedFiles()
            try seedUnscopedDrafts()
            let session = await launch()
            // As the app does: at launch, and whenever the open account changes.
            files.handOver(to: session)
            session.onRepositoryChange = { [weak session] _ in session.map { files.handOver(to: $0) } }
            #expect(session.quickAddDraftStore?.load() == nil, "Not offered in an encrypted account")
            let kept = try #require(manager().dataFolder(for: sealed))
            #expect(FileManager.default.fileExists(atPath: kept.quickAddDraft.path))
            #expect(FileManager.default.fileExists(atPath: kept.quickEntryDraft.path))

            if leaving == .signingOut { try await signOut(session) }
            try await open(ordinary, in: session)
            #expect(session.quickAddDraftStore?.load() == nil)
            #expect(session.quickEntryDraftStore?.load() == nil)
            let other = try #require(manager().dataFolder(for: ordinary))
            #expect(!FileManager.default.fileExists(atPath: other.quickAddDraft.path))
            #expect(!FileManager.default.fileExists(atPath: other.quickEntryDraft.path))
            if leaving == .switching {
                try await open(sealed, in: session)
                try await signOut(session)
            }
            #expect(try self.files(holding: [secret.draft, secret.entry]) == [])
        }
    }

    @Test("A draft kept outside any account opens in an ordinary account, and a separate store leaves it alone")
    func unscopedDraftOfAnOrdinaryAccount() async throws {
        defer { cleanUp() }
        let (_, ordinary) = try enrol()
        _ = try manager().select(ordinary)
        try seedUnscopedDrafts()
        let session = await launch()
        let before = try files(holding: [secret.draft, secret.entry])
        #expect(before.count == 2)
        unscopedFiles().handOver(to: session, isSeparateStore: true)
        #expect(try files(holding: [secret.draft, secret.entry]) == before)

        unscopedFiles().handOver(to: session)
        #expect(session.quickAddDraftStore?.load()?.title == secret.draft)
        #expect(session.quickEntryDraftStore?.load()?.title == secret.entry)
    }

    private func unscopedFiles() -> UnscopedAccountFiles {
        UnscopedAccountFiles(
            quickAddDraft: root.appendingPathComponent("QuickAdd/draft.json"),
            quickEntryDraft: root.appendingPathComponent("QuickAdd/quick-entry-draft.json"))
    }

    private func seedUnscopedDrafts() throws {
        let files = unscopedFiles()
        FileQuickAddDraftStore(url: files.quickAddDraft).save(QuickAddDraft(context: .inbox, title: secret.draft))
        FileQuickAddDraftStore(url: files.quickEntryDraft).save(QuickAddDraft(context: .inbox, title: secret.entry))
        try #require(try self.files(holding: [secret.draft, secret.entry]).count == 2)
    }

    // MARK: - Diagnostics

    @Test("Copy Diagnostics of an unlocked account with a failed sync holds none of its text or address")
    func diagnostics() async throws {
        defer { cleanUp() }
        _ = try enrol()
        let session = await launch()
        try await unlock(session)
        _ = try await write(secret, in: session)
        // A server that repeats the request's text in its error.
        let texts = secret.all.joined(separator: " ")
        fixture.transport.on(
            "/api/v1/sync", Answer.json(403, #"{"error":{"code":"\#(texts)","message":"\#(texts)"}}"#))
        await session.sync.refresh()
        let repository = try #require(session.repository)
        var statuses = repository.status().makeAsyncIterator()
        let status = await statuses.next()
        #expect(status?.lastError != nil)
        let account = try #require(session.account)
        let text = await SettingsModel(repository: repository, platform: .iPhone).diagnostics(
            app: .init(version: "1.1.0", build: "1", system: "iOS 26.1"), account: account.account,
            accountStatus: account.status.signInAgainReason, status: status)
        #expect(text.contains("Data: live account"))
        for value in secret.all + [liveHost, "ot_token-a", Self.recoveryKey, account.id.rawValue, "Alex Example"] {
            #expect(!text.localizedCaseInsensitiveContains(value))
        }
    }
}

/// A comment field with unsent text.
@MainActor
final class UnsentComment: TaskEditor {
    let editorID = UUID()
    let isEditorOpen = true
    let isSavingEdits = false
    var unfinishedEdit: TaskEditDraft?

    init(comment: String) {
        unfinishedEdit = TaskEditDraft(id: editorID, taskID: "t1", comment: comment)
    }

    func finishEdits(addsSubtask: Bool) async {}
}
#endif
