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

    /// The encryption was turned on in the web app, and the user signs in to the first server again.
    private func signInEncrypted(_ session: AccountSession) async throws {
        harness.answer(isEncrypted: true)
        try await session.addServer(signIn(encrypted: true))
        await session.waitUntilOpened()
    }

    /// Two ordinary accounts, the first one open, with what its extensions saved. Its sync runs from the
    /// launch on, so its server must not speak of encryption yet: nothing is saved for it after that.
    private func ordinary() async throws -> (
        session: AccountSession, first: AccountID, second: AccountID, share: ExtensionCommand,
        completion: ExtensionCommand
    ) {
        var other = signInResult(
            token: "ot_token-b", access: nil, userID: "u", server: EncryptedAccountPrivacyTests.ordinaryServer)
        other.account.encryptionEnabled = false
        harness.answer(isEncrypted: false)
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
        var sealedShares: SealedShareReader?
        if session.contentExposure == .restricted {
            let reader: SealedShareReader = try #require(session.sealedShareReader())
            sealedShares = reader
        }
        return ExtensionCommandIntake(
            container: container, accountID: account.rawValue, repository: try #require(session.repository),
            ledgerFile: try #require(harness.manager().dataFolder(for: account)).extensionCommandLedger,
            sealedShares: sealedShares)
    }

    /// - Parameter isReportedFirst: the open account's own sync hears of the encryption before the new sign-in.
    @Test(
        "Another account can be opened and added at once; on return and after a restart the user decides",
        arguments: [false, true])
    func recovery(isReportedFirst: Bool) async throws {
        defer { harness.cleanUp() }
        let (session, first, second, share, completion) = try await ordinary()
        let ids: Set<CommandID> = [share.id, completion.id]
        await #expect(throws: ServerChangeError.extensionSavesWaiting) { try await session.switchServer(to: second) }

        if isReportedFirst {
            harness.answer(isEncrypted: true)
            await session.sync.refresh()
            try #require(await eventually { session.accountsWithheldFromExtensions == [first.rawValue] })
            let late = SharedTodayState(account: SharedAccount(id: first.rawValue), today: .none)
            #expect(throws: SharedContainerError.contentWithheld) { try container.writeState(late) }
            #expect(container.queuedCommandIDs(for: first.rawValue) == ids)
            await #expect(throws: ServerChangeError.extensionSavesWaiting) {
                try await session.switchServer(to: second)
            }
        }

        try await signInEncrypted(session)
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

    @Test("A task Siri left for the account while it was closed, encrypted since: it keeps its due date")
    func taskFromSiri() async throws {
        defer { harness.cleanUp() }
        let (session, first, second, _, _) = try await ordinary()
        #expect(await (try intake(session)).takeIn().stored.count == 2)
        try await harness.open(second, in: session)
        // As ``AccountSession/store(_:in:for:mayWrite:)`` leaves it without an answer of the server.
        let due = Due.floating(CalendarDay(year: 2030, month: 3, day: 8), hour: 9)
        let said = ExtensionCommand(
            accountID: first.rawValue, action: .create(taskID: .generate(), title: harness.secret.entry, notes: nil),
            issuedAt: Date(), source: .share, destination: .init(workspaceID: "ws-work"), due: due)
        try container.enqueue(said)

        try await signInEncrypted(session)
        try #require(session.account?.id == first)
        try await unlock(session)
        let intake = try intake(session)
        #expect(await intake.takeIn() == ExtensionIntakeReport(), "Nothing goes in by itself")
        let saves = try #require(await intake.earlierSaves)
        #expect(saves.shares == [said])
        #expect(saves.workspaces == [], "The workspace is gone, and the account has none now")
        let draft = SharedTaskDraft(title: harness.secret.title, notes: harness.secret.notes)
        session.workspaceCheckLimit = .seconds(600)
        #expect(await session.hasCurrentWorkspaces(try #require(session.account)), "Asked with the key at hand")
        #expect(await intake.addEarlierShare(said, with: draft) == .kept, "No Inbox is picked for the user")
        #expect(container.queuedCommands() == [said])
        #expect(await intake.addEarlierShare(said, with: draft, destination: .init()) == .added)
        let task = try #require(try await session.repository?.currentTask(said.taskID))
        #expect(task.title == harness.secret.title)
        #expect(task.due == due)
        #expect(container.queuedCommands().isEmpty)
        let texts = [harness.secret.entry, harness.secret.title, harness.secret.notes]
        #expect(try harness.files(holding: texts) == [])

        try await harness.open(second, in: session)
        for text in texts { #expect(try await harness.search(text, in: session).isEmpty) }
    }

    @Test("A lock while the entries are on screen: neither adding nor discarding goes through")
    func locked() async throws {
        defer { harness.cleanUp() }
        let (session, first, second, share, completion) = try await ordinary()
        try await signInEncrypted(session)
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
        let folder = container.url.appendingPathComponent("widget-changes", isDirectory: true)
        try FileManager.default.removeItem(at: folder)
        try Data().write(to: folder)
        await #expect(throws: ServerChangeError.extensionSavesWaiting) { try await session.switchServer(to: second) }
        try await signInEncrypted(session)
        try await harness.open(second, in: session)
        #expect(container.queuedCommandIDs(for: first.rawValue) == nil, "Still unknown, and sign-out says so")
        #expect(container.queuedCommands() == [share])
    }
}
#endif
