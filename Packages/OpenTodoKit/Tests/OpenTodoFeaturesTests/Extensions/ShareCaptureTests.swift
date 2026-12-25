import Foundation
import OpenTodoAPI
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

    /// Next to the accounts' data, as in the app: a launch removes every folder in there that
    /// belongs to no account.
    private var container: SharedContainer { SharedContainer(url: fixture.directory.appendingPathExtension("group")) }

    private func cleanUp() {
        for folder in [fixture.directory, container.url] { try? FileManager.default.removeItem(at: folder) }
    }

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
            transport: PausableTransport(fixture.transport), openRepository: Self.open)
        session.extensionContainer = container
        await session.waitUntilOpened()
        return session
    }

    /// A launch where the database of an encrypted account hangs at `opening` and then can't be
    /// opened. Returns while the current account's is still being opened.
    private func launch(opening: WriteGate) -> AccountSession {
        let session = AccountSession.openingInBackground(
            manager: manager(),
            signInService: LiveSignInService(
                transport: fixture.transport, presenter: fixture.presenter, environment: testEnvironment),
            transport: PausableTransport(fixture.transport)
        ) { account, client, url in
            guard account.account.encryptionEnabled != true else {
                await opening.pass()
                throw DatabaseUnavailable(.openFailed)
            }
            return try Self.open(account, client, url)
        }
        session.extensionContainer = container
        return session
    }

    private nonisolated static func open(
        _ account: StoredAccount, _ client: OpenTodoClient, _ url: URL?
    ) throws -> OpenedRepository {
        let user = account.account.userID
        return OpenedRepository(
            repository: try LiveRepository.open(
                databaseAt: try #require(url), client: client.requiringOrdinaryAccount(userID: user),
                options: LiveRepository.Options(autoSync: false), userID: user.map { UserID($0) }))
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
    /// - Parameter opening: where the database of an account that turns out to be encrypted hangs.
    private func two(
        encryptedA: Bool = false, opening: WriteGate? = nil
    ) async throws -> (session: AccountSession, capture: ShareCapture, a: AccountID, b: AccountID) {
        var first = signInResult(token: "ot_token-a", access: nil)
        first.account.encryptionEnabled = encryptedA
        var second = signInResult(
            token: "ot_token-b", access: nil, server: try ServerAddress(parsing: "b.example.test"))
        second.account.encryptionEnabled = false
        let accounts = manager()
        let a = try accounts.add(first).account.id
        let b = try accounts.add(second).account.id
        let session = if let opening { launch(opening: opening) } else { await launch() }
        await session.waitUntilOpened()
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
        #expect(try files(naming: "Home").isEmpty)
    }

    /// The files in the shared folder that contain `name`.
    private func files(naming name: String) throws -> [String] {
        try #require(FileManager.default.subpaths(atPath: container.url.path)).filter { file in
            let data = (try? Data(contentsOf: container.url.appendingPathComponent(file))) ?? Data()
            return String(decoding: data, as: UTF8.self).contains(name)
        }
    }

    // MARK: - An account that turns out to be encrypted

    /// The next sign-in of an account whose encryption was turned on in the web app.
    private func encryptedSignIn(ofFirst isFirst: Bool) throws -> SignInResult {
        var result =
            isFirst
            ? signInResult(token: "ot_again", access: nil)
            : signInResult(token: "ot_again", access: nil, server: try ServerAddress(parsing: "b.example.test"))
        result.account.encryptionEnabled = true
        return result
    }

    /// What a share sheet that was open all along gets for the destination it still shows.
    private func isRefused(_ choice: ShareChoice) throws -> Bool {
        try container.queueSharedTask(
            SharedTaskDraft(title: "Private", notes: nil), to: .inbox(choice), at: testNow) == .destinationUnavailable
    }

    @Test("The open account turns out to be encrypted: its Inbox goes at once, though its database hangs or fails")
    func encryptedWhileOpening() async throws {
        defer { cleanUp() }
        let opening = WriteGate()
        let (session, capture, a, b) = try await two(opening: opening)
        views.setCaptureDefault(WorkspaceRef(work.id, owner: .account(b)))
        await capture.publish()
        let home = ShareChoice(target: ShareTarget(accountID: a.rawValue), accountName: "Home")
        // Saved before the change: it stays as it is.
        let before = try share("Before", to: home)
        let rest = [choice(personal, on: b), choice(work, on: b)].map(ShareOption.inbox)

        func expectOnlyOffice(_ moment: Comment) throws {
            #expect(
                container.shareOpening() == .choose(ShareOffer(options: rest, preselected: rest[1])), moment)
            #expect(try isRefused(home), moment)
            #expect(try files(naming: "Home").isEmpty, moment)
            #expect(container.queuedCommands().filter { $0.accountID == a.rawValue } == [before], moment)
        }

        try await session.addServer(encryptedSignIn(ofFirst: true))
        try #require(session.isOpeningDatabase && session.repository == nil)
        try expectOnlyOffice("Nothing was published since")
        await opening.reached()
        await capture.publish()
        try expectOnlyOffice("Its database hangs")
        let other = try share("For work", to: choice(work, on: b))

        await opening.open()
        await session.waitUntilOpened()
        try #require(session.databaseUnavailable != nil)
        await capture.publish()
        try expectOnlyOffice("Its database can't be opened")
        #expect(container.queuedCommands().contains(other))
    }

    @Test("An account that is not open turns out to be encrypted: the one that was open stays offered")
    func encryptedInactive() async throws {
        defer { cleanUp() }
        let opening = WriteGate()
        let (session, capture, a, b) = try await two(opening: opening)
        await capture.publish()
        let home = ShareChoice(target: ShareTarget(accountID: a.rawValue), accountName: "Home")
        let before = try share("Before", to: choice(work, on: b))

        try await session.addServer(encryptedSignIn(ofFirst: false))
        try #require(session.account?.id == b && session.isOpeningDatabase)
        for _ in 0..<2 {
            #expect(container.shareOpening() == .choose(ShareOffer(options: [.inbox(home)], preselected: nil)))
            #expect(try isRefused(choice(personal, on: b)))
            #expect(try isRefused(choice(work, on: b)))
            #expect(try files(naming: "Office").isEmpty)
            #expect(container.queuedCommands() == [before])
            #expect(container.shareDestination() == .inbox(SharedAccount(id: a.rawValue)), "Its own list stays")
            await opening.reached()
            await capture.publish()
        }
        let other = try share("At home", to: home)
        #expect(Set(container.queuedCommands()) == [before, other])
        await opening.open()
        await session.waitUntilOpened()
    }

    @Test("A launch takes the Inbox of an encrypted account away that the last one left, before its database opens")
    func encryptedBeforeLaunch() async throws {
        defer { cleanUp() }
        let (_, capture, a, b) = try await two()
        await capture.publish()
        let home = ShareChoice(target: ShareTarget(accountID: a.rawValue), accountName: "Home")
        // The app ended right after it stored the sign-in.
        _ = try manager().enrol(encryptedSignIn(ofFirst: true))

        let opening = WriteGate()
        let session = launch(opening: opening)
        try #require(session.account?.id == a && session.isOpeningDatabase)
        let next = ShareCapture(container: container, session: session, views: views) { _ in "Office" }
        next.start()
        #expect(try isRefused(home))
        #expect(try files(naming: "Home").isEmpty)
        let rest = [choice(personal, on: b), choice(work, on: b)].map(ShareOption.inbox)
        #expect(container.shareOpening() == .choose(ShareOffer(options: rest, preselected: nil)))
        await opening.open()
        await session.waitUntilOpened()
        withExtendedLifetime(next) {}
    }

    @Test("When the folder can't be written, the Inbox of an encrypted account goes with the next refresh")
    func encryptedRetry() async throws {
        defer { cleanUp() }
        let opening = WriteGate()
        let (session, capture, a, _) = try await two(opening: opening)
        await capture.publish()
        let home = ShareChoice(target: ShareTarget(accountID: a.rawValue), accountName: "Home")
        // Nobody can take the folder's lock, the share sheet included.
        let lock = container.url.appendingPathComponent("queue.lock")
        try FileManager.default.removeItem(at: lock)
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        try await session.addServer(encryptedSignIn(ofFirst: true))
        try #require(try files(naming: "Home") == ["share-destinations.json"])
        let account = SharedAccount(id: a.rawValue)
        try #require(container.shareDestination() == .inbox(account))

        try FileManager.default.removeItem(at: lock)
        capture.refresh()
        #expect(try files(naming: "Home").isEmpty)
        #expect(try isRefused(home))
        #expect(try save("Private", shownFor: account) == .appOnly)
        await opening.open()
        await session.waitUntilOpened()
    }

    @Test("A publication that is on its way does not bring an encrypted account back", arguments: [true, false])
    func encryptedWhilePublishing(isOpenAccount: Bool) async throws {
        defer { cleanUp() }
        let opening = WriteGate()
        let (session, capture, a, b) = try await two(opening: opening)
        await capture.publish()
        let result = try encryptedSignIn(ofFirst: isOpenAccount)
        var signIn: Task<Void, any Error>?
        let late = ShareCapture(container: container, session: session, views: views) { account in
            // Named once its Inboxes are read. The other account's are read next.
            if signIn == nil { signIn = Task { try await session.addServer(result) } }
            return account.id == a ? "Home" : "Office"
        }
        await late.publish()
        try await #require(signIn).value
        #expect(session.isOpeningDatabase)
        #expect(try files(naming: isOpenAccount ? "Home" : "Office").isEmpty)
        guard case let .choose(offer) = container.shareOpening() else {
            Issue.record("The other account stays offered")
            return
        }
        #expect(
            offer.options.allSatisfy { option in
                guard case let .inbox(choice) = option else { return false }
                return choice.target.accountID == (isOpenAccount ? b : a).rawValue
            })
        await opening.open()
        await session.waitUntilOpened()
    }

    // MARK: - An encrypted account without a choice of destinations

    /// A is the only account and open, and its Today list is in the folder, which the share sheet
    /// takes the account from.
    private func one(
        opening: WriteGate
    ) async throws -> (session: AccountSession, today: SharedTodayPublisher, a: SharedAccount) {
        var result = signInResult(token: "ot_token-a", access: nil)
        result.account.encryptionEnabled = false
        let a = SharedAccount(id: try manager().add(result).account.id.rawValue)
        let session = launch(opening: opening)
        await session.waitUntilOpened()
        try #require(session.repository != nil)
        let today = SharedTodayPublisher(
            container: container, account: a, timing: .immediate, now: { testNow }, onChange: {})
        await today.todayChanged(Self.dentist)
        try #require(container.shareOpening() == .single(.inbox(a)))
        try #require(try files(naming: "Dentist") == ["today.json"])
        return (session, today, a)
    }

    private static let dentist = TodayAhead(tasks: [
        TaskItem(
            id: "t1", title: "Dentist", due: .allDay(CalendarDay(testNow, in: .autoupdatingCurrent)),
            createdAt: testNow)
    ])

    /// What a share sheet without a choice gets, opened for `account` before.
    private func save(_ title: String, shownFor account: SharedAccount) throws -> ShareSaveResult {
        try container.queueSharedTask(SharedTaskDraft(title: title, notes: nil), at: testNow, shownFor: account)
    }

    /// Nothing of `account` is in the folder as plain text but `waiting`, and nothing more gets there.
    private func expectWithheld(
        _ account: SharedAccount, waiting: [ExtensionCommand] = [], _ moment: Comment
    ) throws {
        #expect(container.shareOpening() == .single(.appOnly), moment)
        #expect(try save("Private", shownFor: account) == .appOnly, moment)
        for name in ["Private", "Dentist"] { #expect(try files(naming: name).isEmpty, moment) }
        #expect(container.queuedCommands() == waiting, moment)
    }

    @Test(
        "The only account turns out to be encrypted: nothing more is saved for it as plain text, though its database hangs or fails",
        arguments: [true, false])
    func onlyAccountEncryptedWhileOpening(signsInAgain: Bool) async throws {
        defer { cleanUp() }
        let opening = WriteGate()
        let (session, today, a) = try await one(opening: opening)
        guard case let .queued(before) = try save("Before", shownFor: a) else {
            Issue.record("Not queued")
            return
        }

        let result = try encryptedSignIn(ofFirst: true)
        if signsInAgain { session.gate.onSignedIn?(result) } else { try await session.addServer(result) }
        try #require(session.isOpeningDatabase && session.repository == nil)
        try expectWithheld(a, waiting: [before], "At once")
        // The app stops it a moment later.
        await today.todayChanged(Self.dentist)
        try expectWithheld(a, waiting: [before], "Its list was on the way")
        await opening.reached()
        try expectWithheld(a, waiting: [before], "Its database hangs")
        await opening.open()
        await session.waitUntilOpened()
        try #require(session.databaseUnavailable != nil)
        try expectWithheld(a, waiting: [before], "Its database can't be opened")
    }

    @Test("A launch takes the list of the only account away once it is encrypted, before its database opens")
    func onlyAccountEncryptedBeforeLaunch() async throws {
        defer { cleanUp() }
        let (_, _, a) = try await one(opening: WriteGate())
        // The app ended right after it stored the sign-in.
        _ = try manager().enrol(encryptedSignIn(ofFirst: true))

        let opening = WriteGate()
        let session = launch(opening: opening)
        try #require(session.isOpeningDatabase)
        var reloads = 0
        let capture = ShareCapture(
            container: container, session: session, views: views, name: { _ in "Home" },
            reloadWidgets: { reloads += 1 })
        capture.start()
        try expectWithheld(a, "Its database hangs")
        await opening.open()
        await session.waitUntilOpened()
        capture.refresh()
        try expectWithheld(a, "Its database can't be opened")
        #expect(reloads == 1, "The widgets drop the titles, once")
        withExtendedLifetime(capture) {}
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

    /// One stored account, "Home", with two workspaces, open.
    private func one() async throws -> (session: AccountSession, capture: ShareCapture, account: AccountID) {
        var home = signInResult(token: "ot_token-a", access: nil)
        home.account.encryptionEnabled = false
        let id = try manager().add(home).account.id
        try await synced([personal, work], on: id)
        let session = await launch()
        views.reconcile(accounts: session.enrolledAccounts)
        let capture = ShareCapture(container: container, session: session, views: views) { _ in "Home" }
        try container.writeState(
            SharedTodayState(
                account: SharedAccount(id: id.rawValue), today: TodaySnapshot(generatedAt: testNow, items: [])))
        return (session, capture, id)
    }

    @Test("A single account with a default in another of its workspaces starts there")
    func singleAccountDefault() async throws {
        defer { cleanUp() }
        let (_, capture, id) = try await one()
        await capture.publish()
        #expect(container.shareOpening() == .single(.inbox(SharedAccount(id: id.rawValue))))
        views.setCaptureDefault(WorkspaceRef(work.id, owner: .account(id)))
        await capture.publish()
        guard case let .choose(offer) = container.shareOpening(), case let .inbox(picked)? = offer.preselected else {
            Issue.record("The default must be preselected")
            return
        }
        #expect(offer.options.count == 2)
        #expect(picked.target == ShareTarget(accountID: id.rawValue, workspaceID: work.id))
        // Ask Every Time again: as before.
        views.setCaptureDefault(nil)
        await capture.publish()
        #expect(container.shareOpening() == .single(.inbox(SharedAccount(id: id.rawValue))))
    }

    @Test("A default that was lost with its account preselects nothing in the one that is left")
    func singleAccountLostDefault() async throws {
        defer { cleanUp() }
        let (session, capture, id) = try await one()
        var gone = signInResult(
            token: "ot_token-b", access: nil, server: try ServerAddress(parsing: "b.example.test"))
        gone.account.encryptionEnabled = false
        let other = AccountFixture()
        defer { try? FileManager.default.removeItem(at: other.directory) }
        let stored = other.manager().store(gone).account
        views.reconcile(accounts: session.enrolledAccounts + [stored])
        views.setCaptureDefault(WorkspaceRef(nil, owner: .account(stored.id)))
        views.reconcile(accounts: session.enrolledAccounts)
        try #require(views.lostCaptureDefault)
        await capture.publish()
        guard case let .choose(both) = container.shareOpening() else {
            Issue.record("The user has to pick")
            return
        }
        #expect(both.options.count == 2)
        #expect(both.preselected == nil)
        // Still with a single Inbox: it is offered, not taken.
        try await synced([personal], on: id)
        await capture.publish()
        guard case let .choose(offer) = container.shareOpening() else {
            Issue.record("The user has to pick")
            return
        }
        #expect(offer.options.count == 1)
        #expect(offer.preselected == nil)
        #expect(session.account?.id == id)
    }

    @Test("While the setting can't be read, a single account's Inbox is not taken either")
    func unreadableDefault() async throws {
        defer { cleanUp() }
        let (session, _, _) = try await one()
        let file = fixture.directory.appendingPathComponent("server-views.json")
        try Data("damaged".utf8).write(to: file)
        let views = ServerViewStore(fileURL: file)
        await ShareCapture(container: container, session: session, views: views) { _ in "Home" }.publish()
        guard case let .choose(offer) = container.shareOpening() else {
            Issue.record("The user has to pick")
            return
        }
        #expect(offer.options.count == 2)
        #expect(offer.preselected == nil)
    }

    @Test("After the open account signed out, the others stay offered and take their shares")
    func nobodyOpen() async throws {
        defer { cleanUp() }
        let (session, capture, a, b) = try await two()
        views.setCaptureDefault(WorkspaceRef(work.id, owner: .account(b)))
        session.gate.requestSignOut(unsentChangeCount: 0)
        session.gate.confirmSignOut()
        try #require(await eventually { !session.isInTransition && session.account == nil })
        try container.writeState(.signedOut)
        views.reconcile(accounts: session.enrolledAccounts)
        await capture.publish()
        let options = [choice(personal, on: b), choice(work, on: b)].map(ShareOption.inbox)
        #expect(container.shareOpening() == .choose(ShareOffer(options: options, preselected: options[1])))

        let command = try share("For work", to: choice(work, on: b))
        await capture.takeIn(after: nil)
        #expect(container.queuedCommands().isEmpty)
        #expect(session.account == nil)
        #expect(try await stored(command.taskID, on: b)?.workspaceID == work.id)
        #expect(session.enrolledAccounts.map(\.id) == [b] && a != b)
    }

    @Test("What was taken in is sent once, by the account that got it, and the intake does not wait for that")
    func sent() async throws {
        defer { cleanUp() }
        let (session, _, a, b) = try await two()
        var targets: [IntentTarget] = []
        let capture = ShareCapture(
            container: container, session: session, views: views, name: { $0.id == a ? "Home" : "Office" },
            send: { targets.append($0) })
        await capture.publish()
        await capture.takeIn(after: nil)
        #expect(targets.isEmpty)
        let command = try share("For work", to: choice(work, on: b))
        await capture.takeIn(after: nil)
        #expect(targets.map(\.owner) == [.account(b)])
        #expect(try await targets.first?.repository.currentTask(command.taskID)?.title == "For work")
        // Nothing new: nothing to send.
        await capture.takeIn(after: nil)
        #expect(targets.count == 1)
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

    // MARK: - A return to 1.0 (issue #61)

    /// A share and a widget's completion of `task`, where 1.0 and earlier builds of 1.1 queued them.
    private func leave(for account: String, completing task: TaskID, at date: Date) throws -> [ExtensionCommand] {
        let share = ExtensionCommand(
            accountID: account, action: .create(taskID: .generate(), title: "Shared", notes: nil), issuedAt: date,
            source: .share)
        let completion = ExtensionCommand(
            accountID: account, action: .complete(task), issuedAt: date.addingTimeInterval(1), source: .widget)
        for (command, name) in [(share, "queue"), (completion, "completions")] {
            let folder = container.url.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try ExtensionCoder.encode(command).write(
                to: folder.appendingPathComponent("\(command.id.rawValue).json"))
        }
        return [share, completion]
    }

    /// The most 1.0 can delete: it knows no other folder of the queue.
    private func clearEarlierFolders() throws {
        for name in ["queue", "completions"] {
            let folder = container.url.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
        }
    }

    private func intake(_ session: AccountSession) throws -> ExtensionCommandIntake {
        ExtensionCommandIntake(
            container: container, accountID: try #require(session.account).id.rawValue,
            repository: try #require(session.repository), ledgerFile: session.dataFolder?.extensionCommandLedger)
    }

    @Test("One run brings what waits for the open and the other account out of 1.0's reach; each arrives once")
    func returnToEarlierVersion() async throws {
        defer { cleanUp() }
        let (session, capture, a, b) = try await two()
        let task = TaskItem(id: .generate(), title: "In both accounts", createdAt: testNow)
        try await session.repository?.perform(.create(id: .generate(), task: task))
        let own = try leave(for: a.rawValue, completing: task.id, at: testNow)
        let other = try leave(for: b.rawValue, completing: task.id, at: testNow.addingTimeInterval(10))
        // Made by signing in on 1.0: this app has no such account and takes nothing in for it.
        let foreign = try leave(for: "made-by-1.0", completing: task.id, at: testNow.addingTimeInterval(20))

        await capture.takeIn(after: nil)
        #expect(container.queuedCommands() == own + other + foreign, "Moved, not taken in")
        try clearEarlierFolders()
        #expect(container.queuedCommands() == own + other)

        #expect(try await intake(session).takeIn().stored == own.map(\.id))
        #expect(try await session.repository?.currentTask(task.id)?.isCompleted == true)
        #expect(try await intake(session).takeIn() == ExtensionIntakeReport(), "A second launch")
        #expect(container.queuedCommands() == other)

        try await session.switchServer(to: b)
        await session.waitUntilOpened()
        try await session.repository?.perform(.create(id: .generate(), task: task))
        #expect(try await intake(session).takeIn().stored == other.map(\.id))
        #expect(try await session.repository?.currentTask(own[0].taskID) == nil)
        #expect(try await session.repository?.currentTask(other[0].taskID)?.title == "Shared")
        #expect(container.queuedCommands().isEmpty)
    }

    @Test("While the account list can't be read nothing is moved, and nothing of a signed-out account removed")
    func unreadableAccountList() async throws {
        defer { cleanUp() }
        let registry = FlakyRegistry()
        func manager() -> AccountManager {
            AccountManager(
                registry: registry, credentials: fixture.credentials, presenter: fixture.presenter,
                transport: fixture.transport, environment: testEnvironment, dataDirectory: fixture.directory,
                allowsMultipleAccounts: true)
        }
        var result = signInResult(token: "ot_token-a", access: nil)
        result.account.encryptionEnabled = false
        let a = try manager().add(result).account.id
        try #require(try container.retire("signed-out") { _ in true })
        registry.failLoad(true)
        let session = AccountSession(
            manager: manager(),
            signInService: LiveSignInService(
                transport: fixture.transport, presenter: fixture.presenter, environment: testEnvironment),
            transport: PausableTransport(fixture.transport), openRepository: Self.open)
        session.extensionContainer = container
        try #require(session.integrationAccounts == nil)
        let capture = ShareCapture(container: container, session: session, views: views) { _ in "Home" }
        let own = try leave(for: a.rawValue, completing: "t1", at: testNow)
        let gone = try leave(for: "signed-out", completing: "t1", at: testNow.addingTimeInterval(10))
        let before = Set(try #require(FileManager.default.subpaths(atPath: container.url.path)))

        await capture.takeIn(after: nil)
        capture.clearAfterLastSignOut()
        #expect(Set(try #require(FileManager.default.subpaths(atPath: container.url.path))) == before)
        #expect(container.queuedCommands() == own + gone)

        registry.failLoad(false)
        await session.retryStorage()
        await session.waitUntilOpened()
        try #require(session.integrationAccounts?.enrolled == [a.rawValue])
        await capture.takeIn(after: nil)
        try clearEarlierFolders()
        #expect(container.queuedCommands() == own)
    }

    @Test("What an account made on 1.0 left goes with the last sign-out, not while another account stays")
    func lastSignOut() async throws {
        defer { cleanUp() }
        let (session, capture, _, b) = try await two()
        let foreign = try leave(for: "made-by-1.0", completing: "t1", at: testNow)
        let own = try leave(for: b.rawValue, completing: "t1", at: testNow.addingTimeInterval(10))
        /// As the app does it once the account closed.
        func signOut() async throws {
            session.gate.requestSignOut(unsentChangeCount: 0)
            session.gate.confirmSignOut()
            try #require(await eventually { !session.isInTransition && session.account == nil })
            capture.clearAfterLastSignOut()
        }

        try await signOut()
        #expect(container.queuedCommands() == foreign + own, "B is still on this device")

        try await session.switchServer(to: b)
        await session.waitUntilOpened()
        try await signOut()
        #expect(session.enrolledAccounts.isEmpty)
        #expect(container.queuedCommands().isEmpty)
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
