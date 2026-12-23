import Foundation
import OpenTodoCredentials
import OpenTodoExtensionBridge
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoRepository
import OpenTodoWatchBridge
import Testing
@testable import OpenTodoFeatures

private let personal = Workspace(id: "ws-personal", name: "Personal", isDefault: true)
private let work = Workspace(id: "ws-work", name: "Work")

/// Issue #60: the share sheet's destinations across accounts, and a share for an account that is not
/// open. Two invented accounts on their own SQLite files, with the same user and workspace IDs; no
/// network. The other half of the way: `ShareTargetsTests`, `ShareDestinationIntakeTests`.
@MainActor
@Suite("Share sheet: Default for New Tasks across accounts")
struct ShareCaptureTests {
    private let fixture = AccountFixture()
    private let views = ServerViewStore(fileURL: nil)

    private var container: SharedContainer {
        SharedContainer(url: fixture.directory.appendingPathComponent("Group", isDirectory: true))
    }

    private func cleanUp() { try? FileManager.default.removeItem(at: fixture.directory) }

    private func manager() -> AccountManager {
        AccountManager(
            registry: fixture.registry, credentials: fixture.credentials, presenter: fixture.presenter,
            transport: fixture.transport, environment: testEnvironment, dataDirectory: fixture.directory,
            allowsMultipleAccounts: true)
    }

    /// A launch on the accounts' own databases, which never sync here.
    private func launch() async -> AccountSession {
        let session = AccountSession(
            manager: manager(),
            signInService: LiveSignInService(
                transport: fixture.transport, presenter: fixture.presenter, environment: testEnvironment),
            transport: PausableTransport(fixture.transport)
        ) { account, client, url in
            let user = account.account.userID
            return OpenedRepository(
                repository: try LiveRepository.open(
                    databaseAt: try #require(url), client: client.requiringOrdinaryAccount(userID: user),
                    options: LiveRepository.Options(autoSync: false), userID: user.map { UserID($0) }))
        }
        session.extensionContainer = container
        await session.waitUntilOpened()
        return session
    }

    /// What the last sync left in the database of an account that is not open; `nil` for none yet.
    private func synced(_ workspaces: [Workspace], at date: Date? = testNow, on account: AccountID) async throws {
        let store = try LiveRepository.openStore(at: try #require(manager().databaseURL(for: account)))
        let directory = try JSONEncoder().encode(workspaces)
        try await store.write { tx in
            try tx.setSyncMetadata(directory, for: "workspaces")
            var checkpoint = try tx.syncCheckpoint()
            checkpoint.lastSyncedAt = date
            try tx.setSyncCheckpoint(checkpoint)
        }
        try store.closeForUpgrade()
    }

    /// A and B are stored and have synced once, and A is open.
    private func two(
        encryptedA: Bool = false
    ) async throws -> (session: AccountSession, capture: ShareCapture, a: AccountID, b: AccountID) {
        var first = signInResult(token: "ot_token-a", access: nil)
        first.account.encryptionEnabled = encryptedA
        var second = signInResult(
            token: "ot_token-b", access: nil, server: try ServerAddress(parsing: "b.example.test"))
        second.account.encryptionEnabled = false
        let accounts = manager()
        let a = try accounts.add(first).account.id
        let b = try accounts.add(second).account.id
        let session = await launch()
        try #require(session.account?.id == b)
        try await synced([personal, work], on: b)
        try await session.switchServer(to: a)
        await session.waitUntilOpened()
        try #require(session.repository != nil)
        views.reconcile(accounts: session.enrolledAccounts)
        let capture = ShareCapture(container: container, session: session, views: views) { account in
            account.id == a ? "Home" : "Office"
        }
        try container.writeState(
            SharedTodayState(
                account: SharedAccount(id: a.rawValue), today: TodaySnapshot(generatedAt: testNow, items: [])))
        return (session, capture, a, b)
    }

    private func choice(_ workspace: Workspace, on account: AccountID) -> ShareChoice {
        ShareChoice(
            target: ShareTarget(accountID: account.rawValue, workspaceID: workspace.id), accountName: "Office",
            workspaceName: workspace.name, isUntouchedPersonal: workspace.isDefault)
    }

    private func share(_ title: String, to choice: ShareChoice) throws -> ExtensionCommand {
        let result = try container.queueSharedTask(
            SharedTaskDraft(title: title, notes: nil), to: .inbox(choice), at: testNow)
        guard case let .queued(command) = result else {
            Issue.record("Not queued: \(result)")
            throw CancellationError()
        }
        return command
    }

    /// Reads a task from the database of an account that is not open.
    private func stored(_ id: TaskID, on account: AccountID) async throws -> TaskItem? {
        let store = try LiveRepository.openStore(at: try #require(manager().databaseURL(for: account)))
        let task = try await store.read { try $0.task(id) }
        try store.closeForUpgrade()
        return task
    }

    @Test("The default in another account's workspace is offered first, next to every other Inbox")
    func offered() async throws {
        defer { cleanUp() }
        let (session, capture, a, b) = try await two()
        await capture.publish()
        let home = ShareChoice(target: ShareTarget(accountID: a.rawValue), accountName: "Home")
        let options = [home, choice(personal, on: b), choice(work, on: b)].map(ShareOption.inbox)
        #expect(container.shareOpening() == .choose(ShareOffer(options: options, preselected: nil)))

        views.setCaptureDefault(WorkspaceRef(work.id, owner: .account(b)))
        await capture.publish()
        #expect(container.shareOpening() == .choose(ShareOffer(options: options, preselected: options[2])))
        #expect(session.account?.id == a)

        // The workspace is gone: the user has to pick, and nothing takes its place.
        try await synced([personal], on: b)
        await capture.publish()
        #expect(container.shareOpening() == .choose(ShareOffer(options: Array(options[..<2]), preselected: nil)))
    }

    @Test("An account whose workspaces are not known yet leaves the only other one unpicked")
    func partial() async throws {
        defer { cleanUp() }
        let (_, capture, a, b) = try await two()
        try await synced([personal, work], at: nil, on: b)
        await capture.publish()
        let home = ShareChoice(target: ShareTarget(accountID: a.rawValue), accountName: "Home")
        #expect(container.shareOpening() == .choose(ShareOffer(options: [.inbox(home)], preselected: nil)))
    }

    @Test("An open encrypted account is never named in the shared folder")
    func encrypted() async throws {
        defer { cleanUp() }
        let (_, capture, _, b) = try await two(encryptedA: true)
        try container.writeState(.withheld)
        await capture.publish()
        #expect(
            container.shareOpening()
                == .choose(
                    ShareOffer(
                        options: [.inbox(choice(personal, on: b)), .inbox(choice(work, on: b))], preselected: nil)))
        for file in try #require(FileManager.default.subpaths(atPath: container.url.path)) {
            let data = (try? Data(contentsOf: container.url.appendingPathComponent(file))) ?? Data()
            #expect(!String(decoding: data, as: UTF8.self).contains("Home"), "\(file)")
        }
    }

    @Test("A single account has no destinations to pick from")
    func singleAccount() async throws {
        defer { cleanUp() }
        _ = try manager().add(signInResult(access: nil))
        let session = await launch()
        try container.publishShareChoices(ShareChoices(choices: [], mustChoose: true))
        await ShareCapture(container: container, session: session, views: views) { _ in "Home" }.publish()
        let id = try #require(session.account?.id.rawValue)
        try container.writeState(
            SharedTodayState(account: SharedAccount(id: id), today: TodaySnapshot(generatedAt: testNow, items: [])))
        #expect(container.shareOpening() == .single(.inbox(SharedAccount(id: id))))
    }

    @Test("A share for another account is stored in its workspace while it stays closed, and waits to be sent")
    func takenIn() async throws {
        defer { cleanUp() }
        let (session, capture, a, b) = try await two()
        await capture.publish()
        let command = try share("For work", to: choice(work, on: b))
        // Saved before there was a choice: it waits for the account's return.
        let old = ExtensionCommand(
            accountID: b.rawValue, action: .create(taskID: .generate(), title: "Old", notes: nil), issuedAt: testNow,
            source: .share)
        try container.enqueue(old)

        await capture.takeIn(after: nil)
        #expect(session.account?.id == a)
        #expect(container.queuedCommands() == [old])
        #expect(try await stored(command.taskID, on: b)?.workspaceID == work.id)
        #expect(try await session.repository?.currentTask(command.taskID) == nil)
        #expect(fixture.transport.requests.isEmpty)

        // Delivered again: still one task.
        try container.enqueue(command)
        await capture.takeIn(after: nil)
        #expect(container.queuedCommands() == [old])

        try await session.switchServer(to: b)
        await session.waitUntilOpened()
        let live = try #require(session.repository as? LiveRepository)
        #expect(try await live.currentTask(command.taskID)?.title == "For work")
        #expect(try await live.unsentChangeCount() == 1)
    }

    @Test("While another account opens nothing is stored for it from outside; its own intake takes the share in")
    func switching() async throws {
        defer { cleanUp() }
        let (session, capture, _, b) = try await two()
        await capture.publish()
        let command = try share("For work", to: choice(work, on: b))
        let container = container
        session.prepareForServerChange = {
            await capture.takeIn(after: nil)
            return container.queuedCommands() == [command]
        }
        try await session.switchServer(to: b)
        await session.waitUntilOpened()
        // The open account is not another account.
        await capture.takeIn(after: nil)
        #expect(container.queuedCommands() == [command])
        let intake = ExtensionCommandIntake(
            container: container, accountID: b.rawValue, repository: try #require(session.repository),
            ledgerFile: session.dataFolder?.extensionCommandLedger, and: capture.lastIntake)
        #expect(await intake.takeIn().stored == [command.id])
        #expect(try await session.repository?.currentTask(command.taskID)?.workspaceID == work.id)
    }

    @Test("A workspace that is gone before the share is taken in: it waits for the account, in no other Inbox")
    func goneWorkspace() async throws {
        defer { cleanUp() }
        let (session, capture, _, b) = try await two()
        await capture.publish()
        let command = try share("For work", to: choice(work, on: b))
        try await synced([personal], on: b)
        await capture.takeIn(after: nil)
        #expect(container.queuedCommands() == [command])
        #expect(try await stored(command.taskID, on: b) == nil)
        #expect(try await session.repository?.currentTask(command.taskID) == nil)
    }

    @Test("A database of another user gets nothing")
    func anotherUser() async throws {
        defer { cleanUp() }
        let (_, capture, _, b) = try await two()
        await capture.publish()
        let command = try share("For work", to: choice(work, on: b))
        let store = try LiveRepository.openStore(at: try #require(manager().databaseURL(for: b)))
        try await store.write { try $0.setSyncMetadata(Data("someone-else".utf8), for: "account_user_id") }
        try store.closeForUpgrade()
        await capture.takeIn(after: nil)
        #expect(container.queuedCommands() == [command])
        #expect(try await stored(command.taskID, on: b) == nil)
    }

    @Test("The default is published again when it changes")
    func followsTheDefault() async throws {
        defer { cleanUp() }
        let (_, capture, _, b) = try await two()
        capture.start()
        views.setCaptureDefault(WorkspaceRef(work.id, owner: .account(b)))
        let preselected = ShareOption.inbox(choice(work, on: b))
        #expect(
            await eventually {
                guard case let .choose(offer) = container.shareOpening() else { return false }
                return offer.preselected == preselected
            })
        withExtendedLifetime(capture) {}
    }
}
