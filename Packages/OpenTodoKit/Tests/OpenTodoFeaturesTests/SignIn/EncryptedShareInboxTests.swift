#if DEBUG && canImport(CryptoKit) && canImport(CommonCrypto)
import Foundation
import OpenTodoCredentials
import OpenTodoExtensionBridge
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// Issue #81: Save to Inbox from the share sheet for an encrypted account, from the unlock that
/// makes the address to the task in the account's database (docs/encrypted-share-inbox-1.1.md).
/// The accounts, databases and files are those of ``EncryptedAccountPrivacyTests``, with the
/// shared folder below the same root, so its scan of every file covers that too.
@MainActor
@Suite("Sharing into an encrypted account (issue #81)")
struct EncryptedShareInboxTests {
    private let harness = EncryptedAccountPrivacyTests()
    private let container: SharedContainer

    init() throws {
        container = SharedContainer(url: harness.root.appendingPathComponent("Group", isDirectory: true))
        // What the app shows its extensions while an encrypted account is open.
        try container.writeState(.withheld)
    }

    private var texts: [String] { [harness.secret.title, harness.secret.notes] }

    /// A launch, with the shared folder as the app sets it.
    private func launch() async -> AccountSession {
        let session = await harness.launch()
        session.extensionContainer = container
        session.settleShareInbox()
        return session
    }

    private func unlock(_ session: AccountSession) async throws {
        try await harness.unlock(session)
        session.settleShareInbox()
    }

    /// What the share sheet does.
    private func share(_ title: String, notes: String? = nil) throws -> ExtensionCommand {
        let result = try container.queueSharedTask(
            SharedTaskDraft(title: title, notes: notes), at: Date(), sealedOnly: true)
        guard case let .queued(command) = result else {
            Issue.record("Not queued: \(result)")
            throw CancellationError()
        }
        return command
    }

    private func waiting(for account: AccountID) -> [CommandID] {
        container.sealedShares(for: account.rawValue).map(\.id)
    }

    /// What the app does once the account is unlocked.
    private func takeIn(_ session: AccountSession) async throws -> ExtensionIntakeReport {
        let account = try #require(session.account).id
        let reader: SealedShareReader = try #require(session.sealedShareReader())
        let intake = ExtensionCommandIntake(
            container: container, accountID: account.rawValue, repository: try #require(session.repository),
            ledgerFile: try #require(harness.manager().dataFolder(for: account)).extensionCommandLedger,
            sealedShares: reader)
        return await intake.takeIn()
    }

    /// Whether the intake that stores into `repository` could open shares now.
    private func opens(_ reader: SealedShareReader, into repository: any Repository) -> Bool {
        let opener = reader.opener(repository)
        return reader.isUnlocked(repository) && opener != nil
    }

    @Test("Only the unlocked account gets an address; shares wait through a restart and are stored once")
    func shareAndRestart() async throws {
        defer { harness.cleanUp() }
        let (sealed, ordinary) = try harness.enrol()
        let first = await launch()
        #expect(first.shareInboxAccess == .keep(sealed))
        #expect(first.sealedShareReader() == nil)
        #expect(container.shareDestination() == .appOnly, "Never verified: only the copy")
        #expect(try harness.fixture.credentials.credential(.shareInboxKey, for: sealed) == nil)

        try await unlock(first)
        #expect(first.shareInboxAccess == .open(sealed))
        #expect(container.shareDestination() == .sealedInbox(SharedAccount(id: sealed.rawValue)))
        let earlier = try share(harness.secret.title, notes: harness.secret.notes)
        #expect(try harness.files(holding: texts) == [])

        // The app ends before it took the share in, and starts again.
        try await harness.open(ordinary, in: first)
        _ = try harness.manager().select(sealed)
        let session = await launch()
        try #require(session.account?.id == sealed)
        #expect(session.sealedShareReader() == nil)
        #expect(waiting(for: sealed) == [earlier.id])
        // Still locked, and the share sheet can already save the next one.
        let later = try share("\(harness.secret.title) later")
        #expect(Set(waiting(for: sealed)) == [earlier.id, later.id])
        #expect(try harness.files(holding: texts) == [])

        try await unlock(session)
        let report = try await takeIn(session)
        #expect(report.stored == [earlier.id, later.id])
        #expect(waiting(for: sealed).isEmpty)
        let task = try #require(try await session.repository?.currentTask(earlier.taskID))
        #expect(task.title == harness.secret.title)
        #expect(task.notes == harness.secret.notes)
        #expect(task.isInInbox)
        #expect(try await takeIn(session) == ExtensionIntakeReport())
        #expect(try harness.files(holding: texts) == [], "Not in the database, the ledger or the shared folder")
    }

    @Test("Another server opens while a share waits: nothing is opened there, and it is stored on return")
    func serverSwitch() async throws {
        defer { harness.cleanUp() }
        let (sealed, ordinary) = try harness.enrol()
        let session = await launch()
        try await unlock(session)
        let address = try #require(container.shareInbox())
        let command = try share(harness.secret.title)
        let reader = try #require(session.sealedShareReader())
        let closing = try #require(session.repository)
        #expect(opens(reader, into: closing))

        try await harness.open(ordinary, in: session)
        #expect(!opens(reader, into: closing))
        let other = try #require(session.repository)
        #expect(!opens(reader, into: other), "Never into the other account's database")
        #expect(session.shareInboxAccess == .unavailable)
        #expect(session.sealedShareReader() == nil)
        session.settleShareInbox()
        #expect(container.shareDestination() == .appOnly, "No address stays for an account that is not open")
        #expect(try harness.fixture.credentials.credential(.shareInboxKey, for: ordinary) == nil)
        #expect(waiting(for: sealed) == [command.id])

        try await harness.open(sealed, in: session)
        session.settleShareInbox()
        #expect(container.shareDestination() == .appOnly, "Not before it is unlocked again")
        try await unlock(session)
        #expect(container.shareInbox() == address, "The same key, so what waits can be opened")
        #expect(!opens(reader, into: closing), "Nothing goes into the database that was closed")
        #expect(try await takeIn(session).stored == [command.id])
        #expect(try await harness.search(harness.secret.title, in: session) == [command.taskID])
    }

    @Test("Signing out counts a waiting share, asks again for a new one, and removes shares, address and key")
    func signOut() async throws {
        defer { harness.cleanUp() }
        let (sealed, ordinary) = try harness.enrol()
        let session = await launch()
        try await unlock(session)
        let command = try share(harness.secret.title)
        let reader = try #require(session.sealedShareReader())
        let repository = try #require(session.repository)

        session.gate.requestSignOut(unsentChangeCount: 0)
        #expect(session.gate.signOutRequest?.unsentChangeCount == 1)
        #expect(session.gate.signOutRequest?.extensionSaves?.waiting == [command.id])
        // Shared while the question shows: it said one, so it asks again and nothing is lost.
        let second = try share("Second")
        session.gate.confirmSignOut()
        #expect(session.account?.id == sealed)
        #expect(session.gate.signOutRequest?.unsentChangeCount == 2)
        #expect(Set(waiting(for: sealed)) == [command.id, second.id])

        session.gate.confirmSignOut()
        try #require(await eventually { !session.isInTransition })
        try #require(session.account == nil)
        #expect(waiting(for: sealed).isEmpty)
        #expect(!opens(reader, into: repository))
        #expect(container.shareInbox() == nil)
        #expect(container.shareDestination() == .signedOut)
        #expect(try harness.fixture.credentials.accountsWithCredentials() == [ordinary])
        #expect(throws: SharedContainerError.accountSignedOut) {
            try container.publishShareInbox(ShareInboxKey().address(for: sealed.rawValue))
        }
    }

    @Test("Without a usable key the share sheet offers the copy, and works again once the Keychain does")
    func keychainFailure() async throws {
        defer { harness.cleanUp() }
        let (sealed, _) = try harness.enrol()
        let credentials = harness.fixture.credentials
        let session = await launch()
        try await harness.unlock(session)
        // Such as a build without the Keychain entitlement.
        credentials.setFailure(.keychain(status: -34018))
        session.settleShareInbox()
        #expect(container.shareDestination() == .appOnly)
        credentials.setFailure(nil)
        session.settleShareInbox()
        let address = try #require(container.shareInbox())
        let command = try share(harness.secret.title)
        let reader = try #require(session.sealedShareReader())
        let repository = try #require(session.repository)
        #expect(opens(reader, into: repository))

        // A locked device: the key is safe, so shares are still accepted, but none is opened.
        credentials.setFailure(.keychain(status: -25308))
        session.settleShareInbox()
        #expect(container.shareInbox() == address)
        #expect(!opens(reader, into: repository))
        // Any other error: no more shares are sealed to a key that may be gone.
        credentials.setFailure(.keychain(status: -34018))
        session.settleShareInbox()
        #expect(container.shareDestination() == .appOnly)
        #expect(!opens(reader, into: repository))
        #expect(waiting(for: sealed) == [command.id])

        credentials.setFailure(nil)
        session.settleShareInbox()
        #expect(container.shareInbox() == address)
        #expect(try await takeIn(session).stored == [command.id])
    }

    /// An unlocked account with an address, and the next launch, which can't read the account
    /// list. The list's file and what it held.
    private func launchWithoutAccountList() async throws -> (
        session: AccountSession, sealed: AccountID, address: ShareInboxAddress, file: URL, list: Data
    ) {
        let (sealed, ordinary) = try harness.enrol()
        let first = await launch()
        try await unlock(first)
        let address = try #require(container.shareInbox())
        // The app ends, with this account selected.
        try await harness.open(ordinary, in: first)
        _ = try harness.manager().select(sealed)
        let file = LiveAccounts.registry(in: harness.root).fileURL
        let list = try Data(contentsOf: file)
        try Data("not the list".utf8).write(to: file)
        let session = await launch()
        #expect(session.isWaitingForAccountStore)
        #expect(session.shareInboxAccess == .unavailable)
        return (session, sealed, address, file, list)
    }

    @Test("A launch that can't read the account list keeps the address: shares go on waiting for the account")
    func unreadableAccountList() async throws {
        defer { harness.cleanUp() }
        let (session, sealed, address, file, list) = try await launchWithoutAccountList()
        #expect(container.shareInbox() == address)
        let command = try share(harness.secret.title)
        #expect(waiting(for: sealed) == [command.id])

        // An account that signs in meanwhile is in memory only: no key is stored for it.
        let manager = harness.manager()
        let memory = manager.store(signInResult(token: "ot_memory", access: nil, userID: "u")).account
        #expect(manager.shareInboxKeys(for: memory.id) == nil)

        try list.write(to: file)
        await session.recoverSignIn()
        await session.waitUntilOpened()
        try #require(session.account?.id == sealed)
        try await unlock(session)
        #expect(container.shareInbox() == address, "The same key")
        #expect(try await takeIn(session).stored == [command.id])
    }

    @Test("The address that was kept goes when the account list names nobody after all")
    func emptyAccountList() async throws {
        defer { harness.cleanUp() }
        let (session, _, address, file, _) = try await launchWithoutAccountList()
        #expect(container.shareInbox() == address)
        try FileManager.default.removeItem(at: file)
        await session.recoverSignIn()
        #expect(!session.isWaitingForAccountStore)
        #expect(session.account == nil)
        #expect(container.shareInbox() == nil)
    }

    @Test("One key for each account, and an item that can't be read is never replaced")
    func keyStore() throws {
        let credentials = InMemoryCredentialStore()
        let account = AccountID(rawValue: "account-1")
        let store = ShareInboxKeyStore(credentials: credentials, account: account)
        #expect(try store.stored()?.rawRepresentation == nil)
        #expect(credentials.itemCount == 0, "Looking makes none")
        let key = try store.storedOrNew()
        #expect(try store.storedOrNew().rawRepresentation == key.rawRepresentation)
        #expect(try store.stored()?.rawRepresentation == key.rawRepresentation)
        let other = ShareInboxKeyStore(credentials: credentials, account: AccountID(rawValue: "account-2"))
        #expect(try other.storedOrNew().rawRepresentation != key.rawRepresentation)
        #expect(!"\(key)\(String(reflecting: key))".contains(key.rawRepresentation.base64EncodedString()))

        let damaged = StoredCredential(value: "not a key")
        try credentials.setCredential(damaged, .shareInboxKey, for: account)
        #expect(throws: CredentialStoreError.unreadable) { _ = try store.storedOrNew() }
        #expect(try credentials.credential(.shareInboxKey, for: account)?.value == damaged.value)

        credentials.setFailure(.keychain(status: -25308))
        #expect(throws: CredentialStoreError.keychain(status: -25308)) { _ = try other.storedOrNew() }
    }
}
#endif
