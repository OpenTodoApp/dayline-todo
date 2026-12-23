#if DEBUG && canImport(CryptoKit) && canImport(CommonCrypto)
import Foundation
import OpenTodoCredentials
import OpenTodoExtensionBridge
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// Issues #60 and #81: an ordinary account with a share and a widget completion in the queue signs
/// in again after its encryption was turned on. The entries used to keep it open until the user
/// signed out. The accounts, databases and files are those of ``EncryptedAccountPrivacyTests``.
@MainActor
@Suite("Waiting saves of an account that turned out to be encrypted (issues #60, #81)")
struct EarlierSavesSessionTests {
    private let harness = EncryptedAccountPrivacyTests()
    private let container: SharedContainer

    init() {
        container = SharedContainer(url: harness.root.appendingPathComponent("Group", isDirectory: true))
    }

    private func launch() async -> AccountSession {
        let session = await harness.launch()
        session.extensionContainer = container
        session.settleShareInbox()
        return session
    }

    /// The sign-in to the first server, without and with encryption.
    private func signIn(encrypted: Bool) -> SignInResult {
        var result = signInResult(token: "ot_token-a", access: nil, userID: "u")
        result.account.encryptionEnabled = encrypted
        return result
    }

    /// Two ordinary accounts, the first one open, with what its extensions saved.
    private func ordinary() async throws -> (
        session: AccountSession, first: AccountID, second: AccountID, share: ExtensionCommand,
        completion: ExtensionCommand
    ) {
        var other = signInResult(
            token: "ot_token-b", access: nil, userID: "u", server: EncryptedAccountPrivacyTests.ordinaryServer)
        other.account.encryptionEnabled = false
        let accounts = harness.manager()
        let second = try accounts.add(other).account.id
        let first = try accounts.add(signIn(encrypted: false)).account.id
        let session = await launch()
        try #require(session.account?.id == first)
        let task = TaskItem(id: .generate(), title: harness.secret.project, createdAt: Date())
        _ = try await #require(session.repository).perform(.create(id: .generate(), task: task))

        let owner = SharedAccount(id: first.rawValue)
        try container.writeState(SharedTodayState(account: owner, today: .none))
        let result = try container.queueSharedTask(
            SharedTaskDraft(title: harness.secret.title, notes: harness.secret.notes), at: Date(), shownFor: owner)
        guard case let .queued(share) = result else {
            Issue.record("Not queued: \(result)")
            throw CancellationError()
        }
        let completion = ExtensionCommand(
            accountID: first.rawValue, action: .complete(task.id), issuedAt: Date(), source: .widget)
        try container.enqueue(completion)
        return (session, first, second, share, completion)
    }

    private func unlock(_ session: AccountSession) async throws {
        try await harness.unlock(session)
        session.settleShareInbox()
    }

    /// The intake of the open account, as the app makes it.
    private func intake(_ session: AccountSession) throws -> ExtensionCommandIntake {
        let account = try #require(session.account).id
        return ExtensionCommandIntake(
            container: container, accountID: account.rawValue, repository: try #require(session.repository),
            ledgerFile: try #require(harness.manager().dataFolder(for: account)).extensionCommandLedger,
            sealedShares: session.contentExposure == .restricted ? try #require(session.sealedShareReader()) : nil)
    }

    @Test("Another account can be opened and added at once; on return and after a restart the user decides")
    func recovery() async throws {
        defer { harness.cleanUp() }
        let (session, first, second, share, completion) = try await ordinary()
        let ids: Set<CommandID> = [share.id, completion.id]
        await #expect(throws: ServerChangeError.extensionSavesWaiting) { try await session.switchServer(to: second) }

        try await session.addServer(signIn(encrypted: true))
        await session.waitUntilOpened()
        try #require(session.account?.id == first)
        try #require(session.contentExposure == .restricted && session.repository != nil)
        #expect(session.sealedShareReader() == nil, "Locked: nothing could list the entries")

        // Without an unlock and without signing out.
        try await harness.open(second, in: session)
        #expect(container.queuedCommandIDs(for: first.rawValue) == ids)
        #expect(await (try intake(session)).takeIn() == ExtensionIntakeReport(), "Not the other account's")
        #expect(container.queuedCommandIDs(for: first.rawValue) == ids)

        // The next launch, and one more server.
        try await harness.open(first, in: session)
        let next = await launch()
        try #require(next.account?.id == first)
        var third = signInResult(
            token: "ot_token-c", access: nil, userID: "u", server: try ServerAddress(parsing: "c.example.test"))
        third.account.encryptionEnabled = false
        try await next.addServer(third)
        await next.waitUntilOpened()
        try #require(next.account?.id != first)
        #expect(container.queuedCommandIDs(for: first.rawValue) == ids)

        try await harness.open(first, in: next)
        try await unlock(next)
        let intake = try intake(next)
        #expect(await intake.takeIn() == ExtensionIntakeReport(), "Nothing goes in by itself")
        let saves = try #require(await intake.earlierSaves)
        #expect(saves.shares == [share])
        #expect(saves.widgetChanges.map(\.task) == [.open(title: harness.secret.project)])
        #expect(try await harness.search(harness.secret.title, in: next).isEmpty)
        next.gate.requestSignOut(unsentChangeCount: 0)
        #expect(next.gate.signOutRequest?.extensionSaves?.waiting == ids)
        next.gate.cancelSignOut()

        let draft = SharedTaskDraft(title: harness.secret.title, notes: harness.secret.notes)
        #expect(await intake.addEarlierShare(share, with: draft) == .added)
        #expect(try await harness.search(harness.secret.title, in: next) == [share.taskID])
        #expect(try harness.files(holding: [harness.secret.title, harness.secret.notes]) == [])
        #expect(container.queuedCommandIDs(for: first.rawValue) == [completion.id])
        next.gate.requestSignOut(unsentChangeCount: 0)
        #expect(next.gate.signOutRequest?.extensionSaves?.waiting == [completion.id])
        next.gate.cancelSignOut()
        guard case let .complete(task) = completion.action else { return }
        #expect(await intake.discardEarlierSaves([completion]))
        #expect(try await next.repository?.currentTask(task)?.isCompleted == false)
        #expect(container.queuedCommandIDs(for: first.rawValue) == [])

        // The account that closed keeps nothing open.
        try await harness.open(second, in: next)
        #expect(await intake.addEarlierShare(share, with: draft) == .kept)
        #expect(try await harness.search(harness.secret.title, in: next).isEmpty)
    }

    @Test("A lock while the entries are on screen: neither adding nor discarding goes through")
    func locked() async throws {
        defer { harness.cleanUp() }
        let (session, first, second, share, completion) = try await ordinary()
        try await session.addServer(signIn(encrypted: true))
        await session.waitUntilOpened()
        try await unlock(session)
        let intake = try intake(session)
        await intake.takeIn()
        try #require(await intake.earlierSaves?.shares == [share])

        // Closed and opened again: the key is gone until the next unlock.
        try await harness.open(second, in: session)
        try await harness.open(first, in: session)
        #expect(session.sealedShareReader() == nil)
        #expect(await intake.addEarlierShare(share, with: SharedTaskDraft(title: "Late", notes: nil)) == .kept)
        #expect(await !intake.discardEarlierSaves([share, completion]))
        #expect(container.queuedCommandIDs(for: first.rawValue) == [share.id, completion.id])
    }

    @Test("A queue that can't be read holds back an ordinary account only")
    func unreadableQueue() async throws {
        defer { harness.cleanUp() }
        let (session, first, second, share, _) = try await ordinary()
        let folder = container.url.appendingPathComponent("completions", isDirectory: true)
        try FileManager.default.removeItem(at: folder)
        try Data().write(to: folder)
        await #expect(throws: ServerChangeError.extensionSavesWaiting) { try await session.switchServer(to: second) }
        try await session.addServer(signIn(encrypted: true))
        await session.waitUntilOpened()
        try await harness.open(second, in: session)
        #expect(container.queuedCommandIDs(for: first.rawValue) == nil, "Still unknown, and sign-out says so")
        #expect(container.queuedCommands() == [share])
    }
}
#endif
