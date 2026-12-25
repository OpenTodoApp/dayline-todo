import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoExtensionBridge
import OpenTodoModel
import OpenTodoRepository
import OpenTodoWatchBridge
import Testing
@testable import OpenTodoFeatures

/// Issues #81 and #128: an account that signed in without encryption gets it turned on in the web
/// app. As soon as a `GET /api/v1/me` of this device says so, nothing of the account may stay for a
/// widget, its settings or the share sheet, although the new sign-in is still to come. Checked in the
/// shared folder and the session, without WidgetKit. The folder's own rules: `WithheldAccountsTests`.
/// Accounts, servers, answers and files are invented; the databases are real SQLite stores.
@MainActor
@Suite("An account whose encryption was turned on elsewhere (issues #81, #128)", .timeLimit(.minutes(2)))
struct ReportedEncryptionTests {
    typealias Servers = AccountSessionServersTests

    /// Every title and name of A that ``publish(_:_:)`` puts into the folder has this word.
    private static let secret = "Private"
    /// The task that A has not sent yet.
    private static let unsent = "Unsent"

    private let setup = AccountLifecycleSetup()

    // MARK: - What the server says

    /// `GET /api/v1/me` with this value of `encryption`; `nil` leaves the field out.
    private nonisolated static func profile(
        _ encryption: String?, id: String = "user-1"
    ) -> ScriptedTransport.Handler {
        let field = encryption.map { #","encryption":\#($0)"# } ?? ""
        return Answer.json(200, #"{"user":{"id":"\#(id)"},"auth":{"method":"token","scope":"full"}\#(field)}"#)
    }

    private nonisolated static let turnedOn = profile(#"{"enabled":true,"keyVersion":1}"#)
    private nonisolated static let ordinary = AccountLifecycleSetup.ordinaryProfile

    /// What A's server says from now on. B's always says that its account is not encrypted.
    private func answer(_ profile: @escaping ScriptedTransport.Handler) {
        setup.fixture.transport.on(
            "/api/v1/me",
            { request in
                let handler = request.url.host() == liveHost ? profile : AccountLifecycleSetup.ordinaryProfile
                return try handler(request)
            })
    }

    private func requests(_ path: String) -> Int { setup.network.requests(to: path).count }

    // MARK: - The account and the folder

    /// A sign-in that was told that the account is not encrypted.
    private static func result(_ result: SignInResult) -> SignInResult {
        var result = result
        result.account.encryptionEnabled = false
        return result
    }

    private static func item(_ word: String) -> TodaySnapshot.Item {
        TodaySnapshot.Item(id: "t1", title: "\(word) appointment", due: nil, isOverdue: false)
    }

    private static func today(of account: AccountID, _ word: String) -> SharedTodayState {
        SharedTodayState(
            account: SharedAccount(id: account.rawValue),
            today: TodaySnapshot(generatedAt: testNow, items: [item(word)]))
    }

    private static func lists(of account: AccountID, _ word: String) -> SharedWidgetLists {
        SharedWidgetLists(
            account: SharedAccount(id: account.rawValue), generatedAt: testNow,
            day: CalendarDay(testNow, in: .autoupdatingCurrent),
            lists: [
                .init(place: .inbox(nil), items: [item(word)]),
                .init(place: .project("garden", namesake: nil), name: "\(word) project", items: [item(word)]),
            ])
    }

    private static func ahead(_ word: String) -> TodayAhead {
        TodayAhead(tasks: [
            TaskItem(
                id: "t1", title: "\(word) appointment",
                due: .allDay(CalendarDay(testNow, in: .autoupdatingCurrent)), createdAt: testNow)
        ])
    }

    /// What the app writes for the widgets of the open account.
    private func publish(_ account: AccountID, _ word: String) throws {
        try setup.container.writeState(Self.today(of: account, word))
        try setup.container.writeWidgetLists(Self.lists(of: account, word))
    }

    private func showsLists(of account: AccountID, _ word: String) -> Bool {
        setup.container.readState() == Self.today(of: account, word)
            && setup.container.widgetListsRead() == .lists(Self.lists(of: account, word))
    }

    /// A, signed in without encryption and open, with a task it has not sent and its lists in the
    /// folder.
    /// - Parameters:
    ///   - isKnown: `false` for an account whose entry doesn't say that it is not encrypted, as from 1.0.
    ///   - credentials: instead of the readable ones.
    private func open(
        access: Bool = false, isKnown: Bool = true, credentials: (any CredentialStore)? = nil
    ) async throws -> (session: AccountSession, id: AccountID) {
        setup.fixture.transport.on("/api/v1/health", Answer.health())
        setup.fixture.transport.on("/api/v1/sync", AccountLifecycleSetup.syncAnswer)
        answer(Self.ordinary)
        let signIn = access ? signInResult(token: "ot_token-a") : Servers.resultA()
        let id = setup.manager().store(isKnown ? Self.result(signIn) : signIn).account.id
        let session = setup.launch(credentials: credentials)
        try await setup.createTask(Self.unsent, in: session)
        try publish(id, Self.secret)
        try #require(showsLists(of: id, Self.secret))
        return (session, id)
    }

    private func exchange(_ session: AccountSession) async throws {
        let live = try setup.live(session)
        _ = await live.syncEngine.sync()
    }

    /// The encryption is turned on in the web app, and the open account's next sync hears of it.
    private func report(to session: AccountSession) async throws {
        answer(Self.turnedOn)
        try await exchange(session)
        try #require(await eventually { session.gate.signInAgainReason == .tokenRejected })
    }

    /// "Sign in again" up to the server's answer to the new token.
    private func signInAgain(_ session: AccountSession) async throws -> SignInModel {
        await session.gate.signInAgain()
        let flow = try #require(session.gate.signIn)
        try await enterToken(in: flow)
        return flow
    }

    /// A sign-in for a further server, which turns out to be A's, up to the server's answer.
    private func addServerFlow(_ session: AccountSession) async throws -> SignInModel {
        let flow = session.makeServerSignInModel()
        try await enterToken(in: flow)
        return flow
    }

    private func enterToken(in flow: SignInModel) async throws {
        flow.serverText = liveHost
        await flow.submitServer()
        flow.apiToken = "ot_again"
        await flow.submitAPIToken()
        try #require(flow.step == .done)
    }

    /// The user finishes `flow`. Returns once its account and token are stored.
    private func finish(_ flow: SignInModel, for account: AccountID) async throws {
        flow.finish()
        try #require(await eventually { (try? setup.token(of: account)) == "ot_again" })
    }

    private func disconnect() {
        setup.fixture.transport.on("/api/v1/me", { _ in throw URLError(.notConnectedToInternet) })
    }

    /// What tells the app about A's encryption without A's own client.
    enum Question: CaseIterable, Sendable {
        case tokenCheck
        case accessLogin
        case closedSignIn
    }

    /// A on the account list only, with its lists in the folder and in need of what `question` is for.
    /// Its encryption has just been turned on.
    private func store(for question: Question, isKnown: Bool = true) throws -> AccountID {
        setup.fixture.transport.on("/api/v1/health", Answer.health())
        setup.fixture.transport.on("/api/v1/sync", AccountLifecycleSetup.syncAnswer)
        answer(Self.turnedOn)
        let signIn = question == .accessLogin ? signInResult(token: "ot_token-a") : Servers.resultA()
        let accounts = setup.manager()
        let id = accounts.store(isKnown ? Self.result(signIn) : signIn).account.id
        switch question {
        case .tokenCheck: accounts.markNeedsSignIn(id, because: .expired)
        case .accessLogin: accounts.markNeedsSignIn(id, because: .accessExpired)
        case .closedSignIn: break
        }
        try publish(id, Self.secret)
        try #require(showsLists(of: id, Self.secret))
        return id
    }

    private func ask(_ question: Question, in session: AccountSession) async throws {
        switch question {
        case .tokenCheck:
            await session.recoverSignIn()
        case .accessLogin:
            await session.gate.signInAgain()
        case .closedSignIn:
            session.gate.markNeedsSignIn(.tokenRejected)
            _ = try await signInAgain(session)
            session.gate.cancelSignInAgain()
        }
    }

    private func makeCapture(
        _ session: AccountSession, reloadWidgets: @escaping @MainActor () -> Void = {}
    ) -> ShareCapture {
        ShareCapture(
            container: setup.container, session: session, views: ServerViewStore(fileURL: nil),
            name: { _ in Self.secret }, reloadWidgets: reloadWidgets)
    }

    private func files(naming word: String) throws -> [String] {
        try #require(FileManager.default.subpaths(atPath: setup.container.url.path)).filter { file in
            let data = (try? Data(contentsOf: setup.container.url.appendingPathComponent(file))) ?? Data()
            return String(decoding: data, as: UTF8.self).contains(word)
        }
    }

    // MARK: - What must hold

    /// Nothing in the folder names the account's tasks, projects or destinations, no widget can be set
    /// to one of its lists, and a write that comes late is refused.
    private func expectNothingInFolder(of id: AccountID, _ moment: Comment) throws {
        let container = setup.container
        #expect(container.readState()?.account?.id != id.rawValue, moment)
        if case let .lists(lists) = container.widgetListsRead() {
            #expect(lists.account.id != id.rawValue, moment)
        }
        let offered = WidgetListChoice.groups(in: container).flatMap(\.choices).map(\.id.account)
        #expect(!offered.contains(id.rawValue), moment)
        #expect(throws: SharedContainerError.contentWithheld, moment) {
            try container.writeState(Self.today(of: id, Self.secret))
        }
        #expect(throws: SharedContainerError.contentWithheld, moment) {
            try container.writeWidgetLists(Self.lists(of: id, Self.secret))
        }
        for word in [Self.secret, Self.unsent] { #expect(try files(naming: word).isEmpty, moment) }
    }

    /// The same, and the session tells the app that only this account is withheld.
    private func expectWithheld(_ id: AccountID, in session: AccountSession, _ moment: Comment) throws {
        #expect(session.accountsWithheldFromExtensions == [id.rawValue], moment)
        try expectNothingInFolder(of: id, moment)
    }

    /// The report changes nothing about the open ordinary account but that it needs a sign-in.
    private func expectKept(_ id: AccountID, in session: AccountSession, _ live: LiveRepository) async throws {
        #expect(session.account?.id == id)
        #expect(Servers.same(session.repository, live))
        #expect(session.contentExposure == .allowed)
        #expect(session.account?.status == .tokenRejected)
        #expect(session.account?.account.encryptionEnabled == false, "Its database is still the ordinary one")
        #expect(session.gate.signInAgainReason == .tokenRejected)
        let stored = try #require(setup.registry.stored[id])
        #expect(stored.encryptionReported == true)
        #expect(stored.account.encryptionEnabled == false)
        #expect(stored.status == .tokenRejected)
        #expect(try setup.token(of: id) == "ot_token-a")
        #expect(try await live.unsentChangeCount() == 1)
        #expect(try await live.currentTask(AccountLifecycleSetup.task)?.title == Self.unsent)
    }

    // MARK: - Where it is read

    @Test("A sync that hears of it takes every list out before the app is told, and loses, sends and converts nothing")
    func sync() async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open()
        let live = try setup.live(session)
        let detail = try await setup.leaveDrafts("Draft", in: session)
        defer { detail.cancel() }
        try setup.saveFromWidget("widget-save", for: a)
        var told = 0
        session.onConnectedAccountsChange = { [weak session, container = setup.container] in
            guard session?.accountsWithheldFromExtensions == [a.rawValue] else { return }
            told += 1
            #expect(container.readState() == .withholding(SharedWithheldAccount(id: a.rawValue)))
            #expect(container.widgetListsRead() == .missing)
        }

        try await report(to: session)
        #expect(told > 0)
        try expectWithheld(a, in: session, "Without a new sign-in")
        try await expectKept(a, in: session, live)
        #expect(requests("/api/v1/sync") == 0)
        #expect(session.quickAddDraftStore?.load()?.title == "Draft add")
        #expect(session.quickEntryDraftStore?.load()?.title == "Draft entry")
        #expect(session.taskEditDrafts?.unsavedEditCount == 1)
        #expect(setup.container.queuedCommandIDs(for: a.rawValue) == ["widget-save"])
    }

    @Test("A request that is no sync tells it as well")
    func placeSearch() async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open()
        let live = try setup.live(session)
        answer(Self.turnedOn)
        _ = try? await live.searchPlaces("Invented Street", language: "en")
        #expect(await eventually { session.gate.signInAgainReason == .tokenRejected })
        try expectWithheld(a, in: session, "After a place search")
        try await expectKept(a, in: session, live)
        #expect(!setup.network.requests.contains { $0.url.path != "/api/v1/me" }, "The query was not sent either")
    }

    @Test("A rejected token alone withholds nothing; its check at a launch does once it hears of the encryption")
    func tokenCheck() async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open()
        setup.fixture.transport.on("/api/v1/sync", Answer.openTodoError(401, "unauthorized"))
        try await exchange(session)
        try #require(await eventually { session.gate.signInAgainReason == .tokenRejected })
        #expect(session.accountsWithheldFromExtensions.isEmpty)
        #expect(setup.registry.stored[a]?.encryptionReported == nil)
        #expect(showsLists(of: a, Self.secret))

        answer(Self.turnedOn)
        let next = setup.launch()
        await next.recoverSignIn()
        try expectWithheld(a, in: next, "After the check")
        try await expectKept(a, in: next, setup.live(next))

        // Only a sign-in opens the account the right way, so the server is not asked again.
        let asked = requests("/api/v1/me")
        answer(Self.ordinary)
        await next.recoverSignIn()
        let third = setup.launch()
        await third.recoverSignIn()
        #expect(requests("/api/v1/me") == asked)
        #expect(third.gate.signInAgainReason == .tokenRejected)
        try expectWithheld(a, in: third, "The server says something else later")
    }

    @Test("A rejected token that works again keeps its lists")
    func healedToken() async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open()
        setup.fixture.transport.on("/api/v1/sync", Answer.openTodoError(401, "unauthorized"))
        try await exchange(session)
        try #require(await eventually { session.gate.signInAgainReason == .tokenRejected })
        setup.fixture.transport.on("/api/v1/sync", AccountLifecycleSetup.syncAnswer)

        let next = setup.launch()
        await next.recoverSignIn()
        #expect(await eventually { next.gate.signInAgainReason == nil })
        #expect(next.account?.status == .active)
        #expect(next.accountsWithheldFromExtensions.isEmpty)
        #expect(showsLists(of: a, Self.secret))
    }

    @Test("An Access login that hears of it is not enough: the complete sign-in opens")
    func accessLogin() async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open(access: true)
        let live = try setup.live(session)
        setup.fixture.transport.on("/api/v1/sync", Answer.accessGate)
        _ = await live.syncEngine.sync()
        try #require(await eventually { session.gate.signInAgainReason == .accessExpired })
        #expect(showsLists(of: a, Self.secret), "An ended Access session says nothing about it")
        #expect(session.accountsWithheldFromExtensions.isEmpty)

        answer(Self.turnedOn)
        await session.gate.signInAgain()
        #expect(session.gate.isRenewingSignIn)
        #expect(session.gate.signIn != nil)
        try expectWithheld(a, in: session, "After the Access login")
        try await expectKept(a, in: session, live)
    }

    @Test("A sign-in that hears of it counts although the user closes it, and another user's never does")
    func closedSignIn() async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open()
        let live = try setup.live(session)
        session.gate.markNeedsSignIn(.tokenRejected)
        answer(Self.profile(#"{"enabled":true,"keyVersion":1}"#, id: "user-2"))
        let foreign = try await signInAgain(session)
        #expect(foreign.showsEncryptionNotice)
        session.gate.cancelSignInAgain()
        #expect(session.accountsWithheldFromExtensions.isEmpty)
        #expect(showsLists(of: a, Self.secret))

        answer(Self.turnedOn)
        let flow = try await signInAgain(session)
        #expect(flow.showsEncryptionNotice)
        try expectWithheld(a, in: session, "Before it is finished")
        session.gate.cancelSignInAgain()
        try expectWithheld(a, in: session, "It never was")
        try await expectKept(a, in: session, live)
    }

    @Test("An account that is not open is withheld by its own exchange, and the open one keeps its lists")
    func inactiveAccount() async throws {
        defer { setup.cleanUp() }
        setup.fixture.transport.on("/api/v1/health", Answer.health())
        setup.fixture.transport.on("/api/v1/sync", AccountLifecycleSetup.syncAnswer)
        answer(Self.turnedOn)
        let accounts = setup.manager()
        let a = try accounts.add(Self.result(Servers.resultA())).account.id
        let b = try accounts.add(Self.result(Servers.resultB())).account.id
        // As the app opens them, with a sync of their own.
        let session = AccountSession(
            manager: setup.manager(),
            signInService: LiveSignInService(
                transport: setup.network, presenter: setup.fixture.presenter, environment: testEnvironment),
            transport: PausableTransport(setup.network)
        ) { account, client, url in
            try OpenedRepository.live(databaseAt: try #require(url), client: client, userID: account.account.userID)
        }
        session.extensionContainer = setup.container
        try #require(session.account?.id == b)
        try publish(b, "Office")

        await session.refreshConnectedReminders()
        #expect(await eventually { session.accountsWithheldFromExtensions == [a.rawValue] })
        #expect(session.account?.id == b)
        #expect(session.account?.status == .active)
        #expect(session.gate.signInAgainReason == nil)
        try expectWithheld(a, in: session, "While it is closed")
        #expect(showsLists(of: b, "Office"))
        #expect(!session.takeWidgetReload(), "No widget showed anything of it")

        try await session.switchServer(to: a)
        await session.waitUntilOpened()
        #expect(session.gate.signInAgainReason == .tokenRejected)
        try expectWithheld(a, in: session, "Open now")
    }

    @Test(
        "The widgets are asked exactly once to reload, also while the account's database opens or can't be used",
        arguments: Question.allCases, [true, false])
    func reloadWithoutRepository(question: Question, isOpening: Bool) async throws {
        defer { setup.cleanUp() }
        let a = try store(for: question)
        let opening = WriteGate()
        if !isOpening { await opening.open() }
        let session = AccountSession.openingInBackground(
            manager: setup.manager(),
            signInService: LiveSignInService(
                transport: setup.network, presenter: setup.fixture.presenter, environment: testEnvironment),
            transport: PausableTransport(setup.network)
        ) { _, _, _ in
            await opening.pass()
            throw DatabaseUnavailable(.openFailed)
        }
        session.extensionContainer = setup.container
        var reloads = 0
        // As the app does while it follows no repository: then nothing else reloads the widgets.
        session.onConnectedAccountsChange = { [weak session] in
            if session?.takeWidgetReload() == true { reloads += 1 }
        }
        let capture = makeCapture(session, reloadWidgets: { reloads += 1 })
        capture.start()
        #expect(reloads == 0)
        #expect(showsLists(of: a, Self.secret))

        try await ask(question, in: session)
        #expect(session.repository == nil)
        if isOpening { #expect(session.isOpeningDatabase) }
        try expectWithheld(a, in: session, "Nothing is open")
        #expect(reloads == 1)

        // Told again, and everything that tries to clear the folder again.
        try await ask(.closedSignIn, in: session)
        capture.refresh()
        await opening.open()
        await session.waitUntilOpened()
        #expect(session.databaseUnavailable != nil)
        #expect(await staysTrue { reloads == 1 })
        try expectWithheld(a, in: session, "Its database can't be used")
        withExtendedLifetime(capture) {}
    }

    // MARK: - It stays

    @Test("A restart without a network, another account and the way back leave the lists out")
    func restartAndSwitch() async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open()
        try await report(to: session)
        let asked = requests("/api/v1/me")
        setup.fixture.transport.on("/api/v1/me", { _ in throw URLError(.notConnectedToInternet) })

        let next = setup.launch()
        #expect(next.gate.signInAgainReason == .tokenRejected)
        await next.recoverSignIn()
        #expect(requests("/api/v1/me") == asked)
        try expectWithheld(a, in: next, "Restarted")

        try await next.addServer(Self.result(Servers.resultB()))
        await next.waitUntilOpened()
        let b = try #require(next.account?.id)
        try #require(b != a)
        try expectWithheld(a, in: next, "Another account is open")
        try publish(b, "Office")
        try expectWithheld(a, in: next, "The other account's lists are there")
        #expect(showsLists(of: b, "Office"))

        try await next.switchServer(to: a)
        await next.waitUntilOpened()
        try expectWithheld(a, in: next, "Open again")
        try await expectKept(a, in: next, setup.live(next))
        try setup.container.writeState(.signedOut)
        try expectWithheld(a, in: next, "The folder shows nobody")
        try expectWithheld(a, in: setup.launch(), "Restarted once more")
    }

    @Test("Publishers that still run write nothing more, also once the folder shows another account")
    func latePublishers() async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open()
        let owner = SharedAccount(id: a.rawValue)
        let today = SharedTodayPublisher(
            container: setup.container, account: owner, timing: .immediate, now: { testNow }, onChange: {})
        let lists = WidgetListsPublisher(
            container: setup.container, account: owner, repository: try setup.live(session), now: { testNow },
            shown: { [] }, onChange: {})
        await today.todayChanged(Self.ahead(Self.secret))
        await lists.publishNow()
        try #require(try files(naming: Self.unsent) == ["widget-lists.json"])

        try await report(to: session)
        await today.todayChanged(Self.ahead("\(Self.secret) evening"))
        #expect(await today.hasFailedWrite)
        await lists.publishNow()
        try expectWithheld(a, in: session, "Not stopped yet")

        let b = AccountID(rawValue: "account-b")
        try publish(b, "Office")
        #expect(await today.retryPending() == .failed)
        await lists.publishNow()
        await lists.todayWritten()
        try expectWithheld(a, in: session, "Another account's Today is there")
        #expect(showsLists(of: b, "Office"))
    }

    @Test("The share sheet loses the account's Inbox with its name, and saves nothing for it as plain text")
    func shareSheet() async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open()
        let home = ShareChoice(target: ShareTarget(accountID: a.rawValue), accountName: "\(Self.secret) account")
        let office = ShareChoice(target: ShareTarget(accountID: "account-b"), accountName: "Office")
        try setup.container.publishShareChoices(ShareChoices(choices: [home, office]))
        try #require(try files(naming: home.accountName) == ["share-destinations.json"])

        try await report(to: session)
        try expectWithheld(a, in: session, "With its destinations")
        // One that was on its way.
        try setup.container.publishShareChoices(ShareChoices(choices: [home, office]))
        try expectWithheld(a, in: session, "Published late")
        #expect(try files(naming: "Office") == ["share-destinations.json"])
        let share = SharedTaskDraft(title: "\(Self.secret) share", notes: nil)
        let owner = SharedAccount(id: a.rawValue)
        #expect(try setup.container.queueSharedTask(share, at: testNow, shownFor: owner) == .appOnly)
        #expect(setup.container.queuedCommands().isEmpty)
    }

    @Test(
        "A share that waits for the account stays as it is, whether it is open or not, and goes in after the sign-in",
        arguments: [true, false])
    func waitingShare(isOpen: Bool) async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open()
        if !isOpen {
            try await session.addServer(Self.result(Servers.resultB()))
            await session.waitUntilOpened()
            try #require(session.account?.id != a)
        }
        let share = ExtensionCommand(
            id: "share-save", accountID: a.rawValue,
            action: .create(taskID: "shared-task", title: "Shared page", notes: "Shared notes"), issuedAt: testNow,
            source: .share)
        try setup.container.enqueue(share)

        answer(Self.turnedOn)
        _ = try await addServerFlow(session)
        try expectWithheld(a, in: session, "Reported")
        #expect(setup.container.queuedCommands() == [share])
        await makeCapture(session).takeIn(after: nil)
        #expect(setup.container.queuedCommands() == [share], "Nobody but the account takes it in")
        let next = setup.launch()
        await makeCapture(next).takeIn(after: nil)
        try expectWithheld(a, in: next, "Restarted")
        #expect(setup.container.queuedCommands() == [share])

        answer(Self.ordinary)
        try await finish(addServerFlow(next), for: a)
        await next.waitUntilOpened()
        #expect(next.account?.id == a)
        #expect(next.accountsWithheldFromExtensions.isEmpty)
        #expect(setup.container.queuedCommands() == [share])
        let live = try setup.live(next)
        await ExtensionCommandIntake(
            container: setup.container, accountID: a.rawValue, repository: live, ledgerFile: nil
        ).takeIn()
        #expect(try await live.currentTask("shared-task")?.title == "Shared page")
        #expect(setup.container.queuedCommands().isEmpty)
    }

    @Test("A folder that can't be written now is cleared once it can, and the widgets reload once")
    func lockedFolder() async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open()
        // Nobody can take the folder's lock.
        let lock = setup.container.url.appendingPathComponent("queue.lock")
        try FileManager.default.removeItem(at: lock)
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        try await report(to: session)
        #expect(session.accountsWithheldFromExtensions == [a.rawValue], "The app stops its publishers all the same")
        try #require(showsLists(of: a, Self.secret))

        try FileManager.default.removeItem(at: lock)
        var reloads = 0
        let capture = makeCapture(session, reloadWidgets: { reloads += 1 })
        capture.start()
        #expect(reloads == 1)
        try expectWithheld(a, in: session, "The app became active")
        capture.refresh()
        #expect(reloads == 1)
    }

    @Test(
        "The app ended before the account list could be written: the folder keeps the lists out until the server answers again",
        arguments: [true, false])
    func unwrittenList(isEncrypted: Bool) async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open()
        setup.registry.failSave(true)
        try await report(to: session)
        try expectWithheld(a, in: session, "In this launch")
        #expect(setup.registry.stored[a]?.encryptionReported == nil)
        setup.registry.failSave(false)

        let next = setup.launch()
        let capture = makeCapture(next)
        capture.start()
        #expect(next.accountsWithheldFromExtensions.isEmpty, "The list is from before")
        try expectNothingInFolder(of: a, "Restarted")
        answer(isEncrypted ? Self.turnedOn : Self.ordinary)
        try await exchange(next)
        if isEncrypted {
            #expect(await eventually { next.accountsWithheldFromExtensions == [a.rawValue] })
            capture.refresh()
            try expectWithheld(a, in: next, "It still is")
        } else {
            #expect(await eventually { !setup.container.isWithheldUntilSignIn(a.rawValue) })
            try publish(a, Self.secret)
            #expect(showsLists(of: a, Self.secret))
        }
    }

    // MARK: - Back from 1.0

    /// What 1.0 leaves of A after it was online (issue #61): an entry without the fields that 1.0 doesn't
    /// know, and `today.json` with A's titles. It keeps `withheld-accounts.json`.
    private func useRelease10(for id: AccountID, writing today: Data? = nil) throws {
        var list = setup.registry.stored
        list[id]?.account.encryptionEnabled = nil
        list[id]?.encryptionReported = nil
        list[id]?.status = .active
        try setup.registry.save(list)
        try today?.write(to: todayFile)
    }

    private var todayFile: URL { setup.container.url.appendingPathComponent("today.json") }

    @Test(
        "Titles that 1.0 wrote for a reported account go at the next launch, and the widgets reload once",
        arguments: [true, false])
    func titlesFromRelease10(isEncrypted: Bool) async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open()
        try setup.saveFromWidget("widget-save", for: a)
        let titles = try Data(contentsOf: todayFile)
        try await report(to: session)
        try expectWithheld(a, in: session, "Before the return to 1.0")
        try useRelease10(for: a, writing: titles)
        try #require(try files(naming: Self.secret) == ["today.json"])
        disconnect()
        let asked = requests("/api/v1/me")

        let next = setup.launch()
        var reloads = 0
        let capture = makeCapture(next, reloadWidgets: { reloads += 1 })
        capture.start()
        try expectNothingInFolder(of: a, "Launched without a server")
        #expect(reloads == 1)
        await next.waitUntilOpened()
        for _ in 1...3 { capture.refresh() }
        #expect(reloads == 1)
        // Only the folder knows of the report. The entry, the token, the task and the save stay.
        #expect(requests("/api/v1/me") == asked)
        #expect(next.accountsWithheldFromExtensions.isEmpty)
        #expect(next.account?.id == a)
        #expect(next.gate.signInAgainReason == nil)
        #expect(setup.registry.stored[a]?.encryptionReported == nil)
        #expect(try setup.token(of: a) == "ot_token-a")
        let live = try setup.live(next)
        #expect(try await live.unsentChangeCount() == 1)
        #expect(try await live.currentTask(AccountLifecycleSetup.task)?.title == Self.unsent)
        #expect(setup.container.queuedCommandIDs(for: a.rawValue) == ["widget-save"])

        answer(isEncrypted ? Self.turnedOn : Self.ordinary)
        try await exchange(next)
        if isEncrypted {
            #expect(await eventually { next.accountsWithheldFromExtensions == [a.rawValue] })
            try expectWithheld(a, in: next, "The server says it again")
        } else {
            #expect(await eventually { next.account?.account.encryptionEnabled == false })
            #expect(!setup.container.isWithheldUntilSignIn(a.rawValue))
            try publish(a, Self.secret)
        }
        capture.refresh()
        #expect(showsLists(of: a, Self.secret) == !isEncrypted)
        #expect(reloads == 1)
    }

    @Test(
        "They stay for an account that was not reported, also while the folder's record can't be read",
        arguments: [true, false])
    func unreportedTitles(isReadable: Bool) async throws {
        defer { setup.cleanUp() }
        let (_, a) = try await open(isKnown: false)
        try useRelease10(for: a)
        disconnect()
        let record = setup.container.url.appendingPathComponent("withheld-accounts.json")
        if !isReadable { try FileManager.default.createDirectory(at: record, withIntermediateDirectories: false) }

        let next = setup.launch()
        var reloads = 0
        let capture = makeCapture(next, reloadWidgets: { reloads += 1 })
        capture.start()
        #expect(showsLists(of: a, Self.secret) == isReadable)
        if !isReadable { try FileManager.default.removeItem(at: record) }
        capture.refresh()
        #expect(showsLists(of: a, Self.secret))
        #expect(reloads == 0)
    }

    @Test("Another account that is open keeps its lists while the folder has the closed one on record")
    func otherAccountAfterRelease10() async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open()
        try await report(to: session)
        let b = try await setup.addB(to: session)
        try useRelease10(for: a)
        try publish(b, "Office")
        disconnect()

        let next = setup.launch()
        try #require(next.account?.id == b)
        var reloads = 0
        let capture = makeCapture(next, reloadWidgets: { reloads += 1 })
        capture.start()
        try expectNothingInFolder(of: a, "Closed")
        #expect(showsLists(of: b, "Office"))
        #expect(!setup.container.isWithheldUntilSignIn(b.rawValue))
        #expect(reloads == 0)
    }

    // MARK: - The new sign-in

    @Test("After the sign-in that confirms it the widgets get Today's number and nothing else; what waits stays")
    func signedInEncrypted() async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open()
        try setup.saveFromWidget("widget-save", for: a)
        try await report(to: session)
        let flow = try await signInAgain(session)
        flow.finish()
        await session.waitUntilOpened()
        #expect(session.account?.id == a)
        #expect(session.account?.account.encryptionEnabled == true)
        #expect(session.account?.encryptionReported == nil)
        #expect(session.contentExposure == .restricted)
        try expectWithheld(a, in: session, "Signed in")

        // As the app publishes for an encrypted account.
        let number = SharedTodayPublisher(
            container: setup.container, account: SharedAccount(id: a.rawValue), disclosure: .count,
            timing: .immediate, now: { testNow }, onChange: {})
        await number.todayChanged(Self.ahead(Self.secret))
        #expect(setup.container.readState()?.withheldAccount?.today?.openCount(at: testNow) == 1)
        try expectWithheld(a, in: session, "Only the number")
        #expect(setup.container.readState()?.withheldAccount?.today?.openCount(at: testNow) == 1)

        // The database is an ordinary one here; `EarlierSavesSessionTests` opens it sealed.
        #expect(try await setup.live(session).unsentChangeCount() == 1)
        #expect(requests("/api/v1/sync") == 0)
        #expect(setup.container.queuedCommandIDs(for: a.rawValue) == ["widget-save"])
        try expectWithheld(a, in: setup.launch(), "Restarted")
    }

    @Test("A sign-in without encryption brings the lists back and sends what waited, and a new report counts again")
    func signedInOrdinary() async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open()
        let live = try setup.live(session)
        try await report(to: session)
        answer(Self.ordinary)
        let flow = try await signInAgain(session)
        try expectWithheld(a, in: session, "Before it is finished")

        flow.finish()
        #expect(session.gate.signInAgainReason == nil)
        #expect(session.account?.status == .active)
        #expect(Servers.same(session.repository, live))
        #expect(session.accountsWithheldFromExtensions.isEmpty)
        #expect(setup.registry.stored[a]?.encryptionReported == nil)
        #expect(!setup.container.isWithheldUntilSignIn(a.rawValue))
        try publish(a, Self.secret)
        #expect(showsLists(of: a, Self.secret))
        #expect(await eventually { requests("/api/v1/sync") > 0 })
        await live.waitUntilIdle()
        #expect(try await live.unsentChangeCount() == 0)

        try await report(to: session)
        try expectWithheld(a, in: session, "Turned on again")
    }

    @Test(
        "After a sign-in that was not told, only an explicit answer to this account's own client decides",
        arguments: [true, false])
    func signedInWithoutAnswer(isEncrypted: Bool) async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open()
        let live = try setup.live(session)
        try await report(to: session)
        answer(Self.profile(nil))
        let flow = try await signInAgain(session)
        flow.finish()
        #expect(session.account?.status == .active)
        #expect(setup.registry.stored[a]?.encryptionReported == true)
        try expectWithheld(a, in: session, "Signed in, and nothing said")
        await live.waitUntilIdle()
        _ = await live.syncEngine.sync()
        #expect(requests("/api/v1/sync") == 0)
        #expect(await staysTrue { session.accountsWithheldFromExtensions == [a.rawValue] })

        answer(isEncrypted ? Self.turnedOn : Self.ordinary)
        _ = await live.syncEngine.sync()
        if isEncrypted {
            #expect(await eventually { session.gate.signInAgainReason == .tokenRejected })
            try expectWithheld(a, in: session, "Reported again")
        } else {
            #expect(await eventually { session.accountsWithheldFromExtensions.isEmpty })
            #expect(session.account?.account.encryptionEnabled == false)
            #expect(!setup.container.isWithheldUntilSignIn(a.rawValue))
            try publish(a, Self.secret)
            #expect(showsLists(of: a, Self.secret))
        }
    }

    @Test(
        "A sign-in that was told \"not encrypted\" before the latest report brings nothing back when it is finished",
        arguments: [true, false])
    func outdatedSignIn(isFurtherServer: Bool) async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open()
        try setup.saveFromWidget("widget-save", for: a)
        let flow: SignInModel
        if isFurtherServer {
            flow = try await addServerFlow(session)
            try await report(to: session)
        } else {
            try await report(to: session)
            answer(Self.ordinary)
            flow = try await signInAgain(session)
            // Turned on once more, which another sign-in hears.
            answer(Self.turnedOn)
            _ = try await addServerFlow(session)
        }
        #expect(flow.result?.account.encryptionEnabled == false)
        disconnect()

        try await finish(flow, for: a)
        #expect(session.account?.id == a)
        #expect(session.account?.status == .active)
        #expect(session.account?.account.encryptionEnabled == false, "Its database is still the ordinary one")
        #expect(setup.registry.stored[a]?.encryptionReported == true)
        #expect(setup.container.queuedCommandIDs(for: a.rawValue) == ["widget-save"])
        try expectWithheld(a, in: session, "Finished offline")
        try expectWithheld(a, in: setup.launch(), "Restarted offline")

        // As after a sign-in that was not told.
        let live = try setup.live(session)
        await live.waitUntilIdle()
        answer(Self.ordinary)
        _ = await live.syncEngine.sync()
        #expect(await eventually { session.accountsWithheldFromExtensions.isEmpty })
        try publish(a, Self.secret)
        #expect(showsLists(of: a, Self.secret))
    }

    @Test(
        "Nor when the report still waits for its turn while the user finishes the sign-in",
        arguments: [true, false])
    func waitingReport(isFurtherServer: Bool) async throws {
        defer { setup.cleanUp() }
        let (_, a) = try await open()
        var check: OrdinaryAccountCheck?
        let session = setup.launch(onOpen: { check = $0 })
        session.gate.markNeedsSignIn(.tokenRejected)
        let flow = try await isFurtherServer ? addServerFlow(session) : signInAgain(session)
        // The account's client hears of it, and the session does not get to it.
        try #require(check).onEncryptionReport { _ in }
        answer(Self.turnedOn)
        _ = try? await setup.live(session).searchPlaces("Invented Street", language: "en")
        try #require(session.accountsWithheldFromExtensions.isEmpty)
        disconnect()

        try await finish(flow, for: a)
        #expect(session.account?.status == .active)
        #expect(session.gate.signInAgainReason == nil)
        #expect(setup.registry.stored[a]?.encryptionReported == true)
        try expectWithheld(a, in: session, "Finished offline")
    }

    #if canImport(CryptoKit) && canImport(CommonCrypto)
    // MARK: - An entry from 1.0 while the Keychain can't be read

    @Test(
        "While the Keychain can't say whether an entry from 1.0 lost its encryption, the report takes its lists out",
        arguments: Question.allCases)
    func unreadableKey(question: Question) async throws {
        defer { setup.cleanUp() }
        let a = try store(for: question, isKnown: false)
        try setup.saveFromWidget("widget-save", for: a)
        let device = LostEncryptionSettingTests.LockedDeviceStore(setup.fixture.credentials)
        let session = setup.launch(credentials: device)
        let live = try setup.live(session)

        try await ask(question, in: session)
        try expectWithheld(a, in: session, "The key can't be read")
        #expect(session.takeWidgetReload())
        #expect(session.account?.id == a)
        #expect(Servers.same(session.repository, live))
        #expect(setup.container.queuedCommandIDs(for: a.rawValue) == ["widget-save"])
        let stored = try #require(setup.registry.stored[a])
        #expect(stored.encryptionReported == true)
        #expect(stored.account.encryptionEnabled == nil, "How its database is opened stays undecided")
        disconnect()
        try expectWithheld(a, in: setup.launch(), "Restarted offline")
    }

    @Test(
        "The entry keeps its status, and what it needs is decided once the key can be read",
        arguments: [true, false])
    func unreadableKeyEntry(isAccessLogin: Bool) async throws {
        defer { setup.cleanUp() }
        let a = try store(for: isAccessLogin ? .accessLogin : .tokenCheck, isKnown: false)
        let before = try #require(setup.registry.stored[a])
        let device = LostEncryptionSettingTests.LockedDeviceStore(setup.fixture.credentials)
        let manager = setup.manager(credentials: device)
        if isAccessLogin {
            #expect(try await manager.reauthenticateAccess(a), "The login itself counts as before")
        } else {
            #expect(await manager.recheckRejectedToken(a) == .undecided)
        }
        let stored = try #require(setup.registry.stored[a])
        #expect(stored.encryptionReported == true)
        #expect(stored.account == before.account)
        #expect(stored.status == (isAccessLogin ? .active : .tokenRejected))

        // It has no key, so it never was encrypted here: from now on as for any reported account.
        device.unlock()
        manager.markNeedsSignIn(a, because: .expired)
        let asked = requests("/api/v1/me")
        answer(Self.ordinary)
        #expect(await manager.recheckRejectedToken(a) == .rejected)
        #expect(requests("/api/v1/me") == asked)
        #expect(setup.registry.stored[a]?.encryptionReported == true)
    }

    @Test("\"Not encrypted\" that the account's own client heard before the report doesn't bring the lists back")
    func outdatedConfirmation() async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open(
            isKnown: false, credentials: LostEncryptionSettingTests.LockedDeviceStore(setup.fixture.credentials))
        let live = try setup.live(session)
        // Its profile was checked, and the exchange itself still runs.
        setup.network.hold("/api/v1/sync")
        let run = Task { _ = await live.syncEngine.sync() }
        try #require(await eventually { setup.network.isHolding })
        answer(Self.turnedOn)
        try await ask(.closedSignIn, in: session)
        try expectWithheld(a, in: session, "Reported")

        disconnect()
        setup.network.release(with: AccountLifecycleSetup.syncAnswer)
        await run.value
        await live.waitUntilIdle()
        #expect(await staysTrue { session.accountsWithheldFromExtensions == [a.rawValue] })
        #expect(setup.registry.stored[a]?.encryptionReported == true)
        try expectWithheld(a, in: session, "The exchange ended")
    }
    #endif

    // MARK: - What says nothing about it

    @Test(
        "A profile that does not say it explicitly withholds nothing",
        arguments: [nil, "null", "{}", #"{"enabled":1}"#, #"{"enabled":"true"}"#, #"{"keyVersion":1}"#] as [String?])
    func unclearAnswer(encryption: String?) async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open()
        answer(Self.profile(encryption))
        try await exchange(session)
        #expect(requests("/api/v1/me") > 0)
        #expect(await staysTrue { session.accountsWithheldFromExtensions.isEmpty })
        #expect(setup.registry.stored[a]?.encryptionReported == nil)
        #expect(!setup.container.isWithheldUntilSignIn(a.rawValue))
        #expect(showsLists(of: a, Self.secret))
    }

    @Test("Another user's encryption says nothing about the stored account")
    func otherUser() async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open()
        answer(Self.profile(#"{"enabled":true,"keyVersion":1}"#, id: "user-2"))
        try await exchange(session)
        #expect(await eventually { session.gate.signInAgainReason == .tokenRejected })
        let next = setup.launch()
        await next.recoverSignIn()
        for session in [session, next] { #expect(session.accountsWithheldFromExtensions.isEmpty) }
        #expect(setup.registry.stored[a]?.encryptionReported == nil)
        #expect(showsLists(of: a, Self.secret))
    }

    @Test("A sync's answer from before a new sign-in says nothing about the account now")
    func staleSync() async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open()
        let live = try setup.live(session)
        setup.network.hold("/api/v1/me")
        let run = Task { _ = await live.syncEngine.sync() }
        try #require(await eventually { setup.network.isHolding })

        try await session.addServer(Self.result(Servers.resultA(token: "ot_new-a")))
        setup.network.release(with: Self.turnedOn)
        await run.value
        await live.waitUntilIdle()
        #expect(await staysTrue { session.gate.signInAgainReason == nil })
        #expect(session.accountsWithheldFromExtensions.isEmpty)
        #expect(setup.registry.stored[a]?.encryptionReported == nil)
        #expect(!setup.container.isWithheldUntilSignIn(a.rawValue))
        #expect(showsLists(of: a, Self.secret))
    }

    @Test("Nor does the late answer to a token check or an Access login", arguments: [true, false])
    func staleCheck(isAccessLogin: Bool) async throws {
        defer { setup.cleanUp() }
        let manager = setup.manager()
        let access = isAccessLogin ? accessJWT(exp: 1_765_086_400) : nil
        let id = manager.store(Self.result(signInResult(token: "ot_old", access: access))).account.id
        manager.markNeedsSignIn(id, because: isAccessLogin ? .accessExpired : .expired)
        setup.network.hold("/api/v1/me")
        let check = Task { () -> Bool in
            if isAccessLogin { return (try? await manager.reauthenticateAccess(id)) == false }
            return await manager.recheckRejectedToken(id) == .undecided
        }
        try #require(await eventually { setup.network.isHolding })

        try manager.renew(id, with: Self.result(signInResult(token: "ot_new", access: access)))
        setup.network.release(with: Self.turnedOn)
        #expect(await check.value)
        #expect(manager.currentAccount?.status == .active)
        #expect(manager.currentAccount?.encryptionReported == nil)
        #expect(setup.registry.stored[id]?.encryptionReported == nil)
    }

    @Test("An earlier build's account list has no report, and a report is one more field that lasts")
    func storedList() throws {
        defer { setup.cleanUp() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        var list = try decoder.decode(AccountList.self, from: Data(SignInKeptTests.listFromBuild1345.utf8))
        let id = try #require(list.currentID)
        #expect(list[id]?.encryptionReported == nil)
        #expect(list[id]?.isWithheldFromExtensions == false)
        let earlier = String(decoding: try JSONEncoder().encode(list), as: UTF8.self)
        #expect(!earlier.contains("encryptionReported"))
        list[id]?.encryptionReported = true
        let read = try JSONDecoder().decode(AccountList.self, from: JSONEncoder().encode(list))
        #expect(read == list)
        #expect(read[id]?.isWithheldFromExtensions == true)
    }
}
