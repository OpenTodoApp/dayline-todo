import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import OpenTodoWatchBridge
import Testing
@testable import OpenTodoFeatures

/// Issues #81 and #60: the open ordinary account hears from its server that it is encrypted now. From
/// then until a new sign-in settles it, Spotlight, Siri and Shortcuts, the Watch and the notifications
/// may have nothing of its content, while the account itself goes on as it was. What the shared folder
/// does then: ``ReportedEncryptionTests``. How the app hands the rules on: `AppIntegrationPrivacyTests`.
/// Accounts, servers and answers are invented; the databases are real SQLite stores. No system service
/// is asked anything.
@MainActor
@Suite("Integrations of an account whose encryption was turned on elsewhere (issues #81, #60)", .timeLimit(.minutes(2)))
struct ReportedEncryptionIntegrationsTests {
    typealias Servers = AccountSessionServersTests

    private static let title = "Private task"
    private static let personal = Workspace(id: "personal", name: "Private home", isDefault: true)
    private static let side = Workspace(id: "side", name: "Private club")
    /// The value of `encryption` in `GET /api/v1/me`.
    private nonisolated static let on = #"{"enabled":true,"keyVersion":1}"#
    private nonisolated static let off = #"{"enabled":false}"#

    private let setup = AccountLifecycleSetup()

    /// What the app's integrations go by.
    private struct Rules: Equatable {
        var integrations = IntegrationPrivacy.legacy
        var notifications = NotificationPrivacy.unencrypted

        static let ordinary = Rules()

        static func reported(_ id: AccountID) -> Rules {
            Rules(integrations: .reported(id.rawValue), notifications: .reported(id))
        }

        @MainActor
        static func of(_ session: AccountSession) -> Rules {
            Rules(integrations: session.integrationPrivacy, notifications: session.notificationPrivacy)
        }
    }

    // MARK: - The accounts

    /// What A's server says from now on; `nil` leaves the field out. B's is never encrypted.
    private func answer(_ encryption: String?) {
        let field = encryption.map { #","encryption":\#($0)"# } ?? ""
        let profile = Answer.json(
            200, #"{"user":{"id":"user-1"},"auth":{"method":"token","scope":"full"}\#(field)}"#)
        setup.fixture.transport.on(
            "/api/v1/me",
            { request in
                try (request.url.host() == liveHost ? profile : AccountLifecycleSetup.ordinaryProfile)(request)
            })
    }

    /// A sign-in that was told that the account is not encrypted.
    private static func ordinary(_ result: SignInResult) -> SignInResult {
        var result = result
        result.account.encryptionEnabled = false
        return result
    }

    /// A, signed in without encryption and open, with two workspaces and a task it has not sent.
    private func open() async throws -> (session: AccountSession, id: AccountID) {
        setup.fixture.transport.on("/api/v1/health", Answer.health())
        setup.fixture.transport.on("/api/v1/sync", AccountLifecycleSetup.syncAnswer)
        answer(Self.off)
        let accounts = setup.manager()
        let id = accounts.store(Self.ordinary(Servers.resultA())).account.id
        let directory = try JSONEncoder().encode([Self.personal, Self.side])
        let store = try LiveRepository.openStore(at: try #require(accounts.databaseURL(for: id)))
        try await store.write { tx in try tx.setSyncMetadata(directory, for: "workspaces") }
        try store.closeForUpgrade()

        let session = setup.launch()
        try await setup.createTask(Self.title, in: session)
        try #require(Rules.of(session) == .ordinary)
        return (session, id)
    }

    /// The encryption is turned on in the web app, and the open account's next sync hears of it.
    private func report(to session: AccountSession) async throws {
        answer(Self.on)
        let live = try setup.live(session)
        _ = await live.syncEngine.sync()
        try #require(await eventually { session.gate.signInAgainReason == .tokenRejected })
    }

    /// "Sign in again" up to the server's answer to the new token.
    private func signInAgain(_ session: AccountSession) async throws -> SignInModel {
        await session.gate.signInAgain()
        let flow = try #require(session.gate.signIn)
        flow.serverText = liveHost
        await flow.submitServer()
        flow.apiToken = "ot_again"
        await flow.submitAPIToken()
        try #require(flow.step == .done)
        return flow
    }

    private func addB(to session: AccountSession) async throws -> AccountID {
        try await session.addServer(Self.ordinary(Servers.resultB()))
        await session.waitUntilOpened()
        return try #require(session.account?.id)
    }

    private func openAgain(_ id: AccountID, in session: AccountSession) async throws {
        try await session.switchServer(to: id)
        await session.waitUntilOpened()
        try #require(session.account?.id == id)
    }

    /// A after a new sign-in whose server did not say whether it is encrypted, and B, which is open.
    /// A is active again, and still nobody knows.
    private func closedWithoutAnswer() async throws -> (session: AccountSession, a: AccountID, b: AccountID) {
        let (session, a) = try await open()
        try await report(to: session)
        let live = try setup.live(session)
        answer(nil)
        try await signInAgain(session).finish()
        await live.waitUntilIdle()
        let b = try await addB(to: session)
        let stored = try #require(session.enrolledAccounts.first { $0.id == a })
        try #require(stored.status == .active)
        try #require(stored.encryptionReported == true)
        return (session, a, b)
    }

    private func target(_ session: AccountSession) throws -> IntentTarget {
        IntentTarget(
            repository: try #require(session.repository), owner: .account(try #require(session.account?.id)))
    }

    private func ref(_ workspace: Workspace, _ account: AccountID) -> WorkspaceRef {
        WorkspaceRef(workspace.id, owner: .account(account))
    }

    // MARK: - When the rules change

    @Test("The app is told once the content is withheld, and the account goes on as it was")
    func report() async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open()
        let live = try setup.live(session)
        let detail = try await setup.leaveDrafts("Draft", in: session)
        defer { detail.cancel() }
        try setup.saveFromWidget("widget-save", for: a)
        var told: [Rules] = []
        session.onConnectedAccountsChange = { [weak session] in
            if let session { told.append(.of(session)) }
        }

        try await report(to: session)
        #expect(!told.isEmpty)
        #expect(told.allSatisfy { $0 == .reported(a) })
        #expect(Rules.of(session) == .reported(a))

        #expect(session.contentExposure == .allowed, "Drafts, outbox and database are an ordinary account's")
        #expect(Servers.same(session.repository, live))
        #expect(try await live.unsentChangeCount() == 1)
        #expect(session.quickAddDraftStore?.load()?.title == "Draft add")
        #expect(session.quickEntryDraftStore?.load()?.title == "Draft entry")
        #expect(session.taskEditDrafts?.unsavedEditCount == 1)
        #expect(setup.container.queuedCommandIDs(for: a.rawValue) == ["widget-save"])
        #expect(try setup.token(of: a) == "ot_token-a")
    }

    @Test("A restart without a network and another account in between change nothing, and that one keeps its own")
    func restartAndSwitch() async throws {
        defer { setup.cleanUp() }
        let (first, a) = try await open()
        try await report(to: first)
        setup.fixture.transport.on("/api/v1/me", { _ in throw URLError(.notConnectedToInternet) })

        let session = setup.launch()
        #expect(Rules.of(session) == .reported(a), "Before any answer")
        #expect(session.isReportedEncrypted(.account(a)))
        var followed: [Rules] = []
        session.onRepositoryChange = { [weak session] repository in
            if repository != nil, let session { followed.append(.of(session)) }
        }
        let b = try await addB(to: session)
        #expect(Rules.of(session) == .ordinary)
        #expect(session.isReportedEncrypted(.account(a)), "For an answer that comes after the switch")
        #expect(!session.isReportedEncrypted(.account(b)))
        #expect(!session.isReportedEncrypted(.demo))
        #expect(session.notificationPrivacy.access(for: b) == .full)
        #expect(session.connectedReminderAccounts == [b], "A's notifications go: its token was rejected")
        #expect(await session.connectedReminderSources().isEmpty)
        try await setup.createTask("Task of B", in: session)

        try await openAgain(a, in: session)
        #expect(followed == [.ordinary, .reported(a)], "Each time before the app follows the repository")
        #expect(Rules.of(session) == .reported(a))
        #expect(try await setup.live(session).unsentChangeCount() == 1)
        #expect(try await setup.live(session).currentTask(AccountLifecycleSetup.task)?.title == Self.title)
        #expect(Rules.of(setup.launch()) == .reported(a), "Restarted once more")

        try await openAgain(b, in: session)
        #expect(Rules.of(session) == .ordinary)
        #expect(try await setup.live(session).unsentChangeCount() == 1)
        #expect(try await setup.live(session).currentTask(AccountLifecycleSetup.task)?.title == "Task of B")
        #expect(try setup.token(of: b) == "ot_token-b")
    }

    // MARK: - When it is settled

    @Test("A sign-in that is told that it is not encrypted brings everything back, and a new report counts again")
    func signedInOrdinary() async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open()
        let live = try setup.live(session)
        try await report(to: session)
        answer(Self.off)
        let flow = try await signInAgain(session)
        #expect(Rules.of(session) == .reported(a), "Before it is finished")

        var told: [Rules] = []
        session.onConnectedAccountsChange = { [weak session] in
            if let session { told.append(.of(session)) }
        }
        flow.finish()
        #expect(told.last == .ordinary, "The repository stays, so nothing else tells the app")
        #expect(!session.isReportedEncrypted(.account(a)))
        #expect(Rules.of(session) == .ordinary)
        #expect(Servers.same(session.repository, live))
        try #require(await eventually { !setup.network.requests(to: "/api/v1/sync").isEmpty })
        await live.waitUntilIdle()
        #expect(try await live.unsentChangeCount() == 0, "What waited was sent")

        try await report(to: session)
        #expect(Rules.of(session) == .reported(a))
    }

    @Test("A sign-in that confirms it goes on with the encrypted account's rules, without an ordinary moment")
    func signedInEncrypted() async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open()
        try await report(to: session)
        let flow = try await signInAgain(session)
        var told: [Rules] = []
        session.onConnectedAccountsChange = { [weak session] in
            if let session { told.append(.of(session)) }
        }
        session.onRepositoryChange = { [weak session] _ in
            if let session { told.append(.of(session)) }
        }
        flow.finish()
        await session.waitUntilOpened()
        #expect(session.contentExposure == .restricted)
        #expect(session.integrationPrivacy == .unknown)
        #expect(session.notificationPrivacy.access(for: a) < .full)
        #expect(!told.isEmpty)
        #expect(told.allSatisfy { $0.integrations != .legacy && $0.notifications.access(for: a) < .full })
        #expect(try await setup.live(session).unsentChangeCount() == 1)
    }

    @Test("A sign-in that is not told settles nothing; the first \"not encrypted\" to the account's client does")
    func signedInWithoutAnswer() async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open()
        let live = try setup.live(session)
        try await report(to: session)
        answer(nil)
        try await signInAgain(session).finish()
        await live.waitUntilIdle()
        #expect(session.account?.status == .active)
        #expect(Rules.of(session) == .reported(a))

        answer(Self.off)
        _ = await live.syncEngine.sync()
        #expect(await eventually { Rules.of(session) == .ordinary })
    }

    @Test("A sign-out shows nothing again, although the account leaves the list before its repository closes")
    func signOut() async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open()
        try await report(to: session)
        var told: [Rules] = []
        let record: @MainActor () -> Void = { [weak session] in
            if let session, session.account != nil { told.append(.of(session)) }
        }
        session.onConnectedAccountsChange = record
        session.onRepositoryChange = { _ in record() }
        try await setup.signOut(session, unsent: 1)
        #expect(told.count >= 2, "The list, then the repository")
        #expect(told.allSatisfy { $0 == .reported(a) })
        #expect(Rules.of(session) == .ordinary, "Nobody is open")
        #expect(!setup.folderExists(a))
    }

    // MARK: - Siri and Shortcuts

    @Test("Add Task still finds the Inbox that is the default, exactly and without its name; else the one shown")
    func openDestinations() async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open()
        try await report(to: session)
        let target = try self.target(session)
        for workspace in [Self.personal, Self.side] {
            let chosen = IntentCaptureDefault.inbox(ref(workspace, a))
            let options = try #require(try await session.intentDestinations(for: target, preference: chosen))
            let inbox = IntentInbox(id: ref(workspace, a), workspace: nil)
            #expect(options.destinations == [.inbox(inbox)])
            #expect(options.route(for: chosen) == .store(.inbox(inbox)))
        }
        let side = IntentInbox(id: ref(Self.side, a), workspace: nil)
        let receipt = try await session.store(TaskDraft(title: "Said to Siri"), in: side, for: target) { true }
        #expect(!receipt.isWaiting)
        #expect(receipt.target.isSame(as: target))
        #expect(try await setup.live(session).unsentChangeCount() == 2, "It waits with the others")

        let gone = Workspace(id: "gone", name: "Gone")
        for preference in [IntentCaptureDefault.lost, .inbox(ref(gone, a))] {
            let options = try #require(try await session.intentDestinations(for: target, preference: preference))
            #expect(options.destinations == [.openProtectedAccount])
        }
    }

    @Test("While another account is open it gets no new task and has no name there; the open one is as before")
    func closedDestinations() async throws {
        defer { setup.cleanUp() }
        let (session, a, b) = try await closedWithoutAnswer()
        let target = try self.target(session)
        let options = try #require(try await session.intentDestinations(for: target))
        #expect(options.isPartial, "It is missing, not gone")
        let owners = options.destinations.map { destination -> RouteOwner? in
            if case let .inbox(inbox) = destination { inbox.id.owner } else { nil }
        }
        #expect(owners == [.account(b)])
        let side = IntentInbox(id: ref(Self.side, a), workspace: nil)
        await #expect(throws: IntentCaptureUnavailable.self) {
            try await session.store(TaskDraft(title: "Too late"), in: side, for: target) { true }
        }

        let favorites = ServerFavorites(store: TransientSidebarStore())
        favorites.reconcile(accounts: session.enrolledAccounts)
        #expect(IntentAccountName(of: .account(a), among: session.enrolledAccounts, in: favorites) == nil)
        #expect(IntentAccountName(of: .account(b), among: session.enrolledAccounts, in: favorites) != nil)
        try await openAgain(a, in: session)
        #expect(try await setup.live(session).unsentChangeCount() == 1, "Nothing was added")
    }

    // MARK: - Notifications

    @Test("While another account is open its reminders count as locked, and once it is open as unlocked ones")
    func closedReminders() async throws {
        defer { setup.cleanUp() }
        let (session, a, b) = try await closedWithoutAnswer()
        #expect(session.connectedReminderAccounts == [a, b])
        #expect(session.lockedReminderAccounts == [a])
        #expect(ReminderCoordinator.snoozeHolders(in: session, disclosesOpenAccount: true) == [a, b])
        try await openAgain(a, in: session)
        #expect(session.lockedReminderAccounts.isEmpty)
        #expect(Rules.of(session) == .reported(a))
    }

    /// The coordinator, told about A's notifications as `AppReminders` tells it, with invented
    /// reminders and a notification centre in memory.
    @MainActor
    private final class Reminders {
        static let snoozedTo = reminderNow.adding(minutes: 60)

        let center = FakeNotificationCenter()
        private let coordinator: ReminderCoordinator
        private let session: AccountSession
        private let account: AccountID
        private var access: NotificationPrivacy.Access?

        init(_ session: AccountSession, _ account: AccountID) {
            self.session = session
            self.account = account
            let settings = ReminderSettingsModel(
                store: InMemoryReminderPreferencesStore(ReminderPreferences(isEnabled: true, showsTitles: true)),
                center: center)
            coordinator = ReminderCoordinator(
                scheduler: ReminderScheduler(center: center, now: { reminderNow }), settings: settings)
        }

        static func request(_ id: String, _ title: String, of account: AccountID) -> ReminderNotificationRequest {
            ReminderNotificationRequest(
                reminderID: ReminderID(id), taskID: TaskID(id), fireAt: reminderNow.adding(minutes: -1), title: title,
                accountID: account)
        }

        func followPolicy() async {
            let access = session.notificationPrivacy.access(for: account)
            if access != self.access {
                self.access = access
                let kept = access == .full ? nil : account
                let snapshot = ReminderSnapshot(
                    tasks: [reminderTask("next", title: "Private call"), reminderTask("fired", title: "Private visit")],
                    reminders: [
                        timeReminder("next", task: "next", fireAt: reminderNow.adding(minutes: 10)),
                        timeReminder("fired", task: "fired", fireAt: reminderNow.adding(minutes: -1)),
                    ])
                coordinator.setHidesTitles(kept != nil, keepingContentFreeOf: kept)
                coordinator.follow(
                    FakeReminderSource(snapshot), account: account,
                    holdingSnoozesOf: ReminderCoordinator.snoozeHolders(in: session, disclosesOpenAccount: kept == nil),
                    heldIn: HeldSnoozeFiles(session: session), keepingContentFreeOf: kept)
            }
            await coordinator.waitUntilIdle()
        }
    }

    @Test("Its reminders and snoozes stay due without their titles, and get them back from an ordinary sign-in")
    func openReminders() async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open()
        let reminders = Reminders(session, a)
        let center = reminders.center
        await reminders.followPolicy()
        try #require(center.pendingRequests.map(\.title) == ["Private call"])
        await center.addSnooze(
            SnoozedReminderRequest(
                reminder: Reminders.request("fired", "Private visit", of: a), fireAt: Reminders.snoozedTo))
        center.deliver(Reminders.request("older", "Private older", of: a))

        try await report(to: session)
        await reminders.followPolicy()
        #expect(center.delivered.isEmpty, "It named a task")
        #expect(center.pendingRequests.map { $0.isContentFree(of: a) } == [true])
        #expect(center.snoozes.map(\.fireAt) == [Reminders.snoozedTo], "Not lost with its title")
        #expect(center.snoozes.map { $0.reminder.isContentFree(of: a) } == [true])

        answer(Self.off)
        try await signInAgain(session).finish()
        await reminders.followPolicy()
        #expect(center.pendingRequests.map(\.title) == ["Private call"])
        #expect(center.snoozes.map(\.fireAt) == [Reminders.snoozedTo])
    }

    // MARK: - The Watch

    /// A's Watch link, told as `PhoneWatchLink` tells it.
    @MainActor
    private final class PhoneLink {
        let transport = WatchFollowsAccountTests.RecordingTransport()
        let performed = WatchFollowsAccountTests.Performed()
        private let link: PhoneWatchAccountLink
        private var showsLists: Bool?

        init() { link = PhoneWatchAccountLink(transport: transport, timing: .immediate) }

        func followPolicy(of session: AccountSession, _ account: AccountID) throws {
            let key = account.rawValue
            let shows = session.integrationPrivacy.showsLists(for: key)
            guard shows != showsLists else { return }
            showsLists = shows
            guard shows else { return link.withhold(accountKey: key) }
            let repository = try #require(session.repository)
            let ledger = try #require(session.dataFolder?.watchCommandLedger)
            let performed = self.performed
            let port = PhoneWatchBridge.Port(
                perform: { command, _ in
                    performed.record(command.id, for: key)
                    return try await repository.perform(command)
                },
                progress: { _, _ in nil })
            link.open(
                PhoneWatchAccountLink.Account(key: key, storage: FileWatchBridgeStorage(fileURL: ledger), port: port),
                feeds: PhoneWatchAccountLink.Feeds(
                    today: repository.todayAhead(days: TodayAhead.sharedDays),
                    completedToday: repository.completedToday(), statusChanges: AsyncStream { _ in }))
        }

        func deliverLatest(to watch: WatchTodayStore) throws {
            let latest = try #require(transport.snapshots.last)
            #expect(watch.receive(.snapshot(latest)))
        }

        func receive(from watch: WatchTodayStore) async throws {
            guard let delivery = watch.delivery(isPhoneReachable: true, force: true) else { return }
            await link.receive(try WatchEnvelope.commands(delivery.commands))
        }
    }

    @Test("The Watch loses Today, keeps the change it made, and the iPhone takes that in once it is ordinary again")
    func watch() async throws {
        defer { setup.cleanUp() }
        let (session, a) = try await open()
        let phone = PhoneLink()
        try phone.followPolicy(of: session, a)
        try #require(await eventually { phone.transport.snapshots.last?.accountKey == a.rawValue })
        let watch = WatchTodayStore.inMemory()
        try phone.deliverLatest(to: watch)
        try #require(watch.addFromDictation("From the Watch"))

        try await report(to: session)
        try phone.followPolicy(of: session, a)
        let withheld = try #require(phone.transport.snapshots.last)
        #expect(withheld.isWithheld)
        #expect(withheld.phoneAccount == .account(a.rawValue))
        #expect(withheld.items.isEmpty && withheld.ahead == nil)
        try phone.deliverLatest(to: watch)
        #expect(watch.content().isPhoneWithheld)
        // The task list changes while its bridge is closed.
        try await setup.live(session).create(
            TaskDraft(title: "Private later"), taskID: "later", commandID: "later", at: testNow)
        try await phone.receive(from: watch)
        #expect(await staysTrue { phone.transport.snapshots.last?.isWithheld == true })
        #expect(phone.performed.all.isEmpty)
        #expect(phone.transport.acks.isEmpty)

        answer(Self.off)
        try await signInAgain(session).finish()
        try phone.followPolicy(of: session, a)
        try #require(await eventually { phone.transport.snapshots.last?.isWithheld == false })
        try await phone.receive(from: watch)
        try await phone.receive(from: watch)
        #expect(phone.performed.ids(for: a.rawValue).count == 1)
        #expect(phone.transport.acks.count >= 1)
    }
}
