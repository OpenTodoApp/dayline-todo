import Foundation
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodo

/// Issue #81: how the app hands the account session's policies on. Each test has an
/// ``AppIntegrationPrivacy`` of its own with a stand-in session, connected the way
/// `AppAccounts.connect()` does it. Spotlight and Siri are the app's real bridges, on a search index in
/// memory; every other integration only notes what it was told. Nothing here reaches Core Spotlight,
/// the notification centre, the App Group or the Watch. The session's side:
/// `ReportedEncryptionIntegrationsTests`.
@MainActor
@Suite("The session's policies reach every integration (issue #81)")
struct AppIntegrationPrivacyTests {
    private nonisolated static let a = AccountID(rawValue: "account-a")
    private nonisolated static let b = AccountID(rawValue: "account-b")
    private nonisolated static let reported = Rules(.reported(a.rawValue), .reported(a))
    /// An encrypted account that is open and unlocked.
    private nonisolated static let encrypted = Rules(
        .unknown, NotificationPrivacy(account: a, exposure: .restricted, status: .unlocked, wasUnlocked: true))

    /// What the session says about its open account.
    struct Rules: Equatable {
        var integrations: IntegrationPrivacy
        var notifications: NotificationPrivacy

        static let ordinary = Rules(.legacy, .unencrypted)

        init(_ integrations: IntegrationPrivacy, _ notifications: NotificationPrivacy) {
            self.integrations = integrations
            self.notifications = notifications
        }
    }

    /// What was told to whom.
    enum Told: Equatable {
        case sealedShares
        case notifications(NotificationPrivacy)
        case widgetCount(NotificationPrivacy)
        case extensions(IntegrationPrivacy)
        case spotlight(IntegrationPrivacy)
        case intents(IntegrationPrivacy)
        /// The quick actions read the policy themselves; this is the one they found.
        case homeScreen(IntegrationPrivacy?)
        case watch(IntegrationPrivacy)
        /// The rest of the app, which the policies come before.
        case accountsChanged
        case repositoryWillFollow
        case repositoryChanged

        /// What is told with every change, whether the policy is a new one or not.
        static func every(_ notifications: NotificationPrivacy, count: NotificationPrivacy) -> [Told] {
            [.notifications(notifications), .widgetCount(count)]
        }

        /// What follows when the policy for the integrations is another one than before.
        static func new(_ privacy: IntegrationPrivacy, extensions: IntegrationPrivacy) -> [Told] {
            [
                .extensions(extensions), .spotlight(privacy), .intents(privacy), .homeScreen(privacy),
                .watch(privacy),
            ]
        }

        static func inOrder(_ parts: [Told]...) -> [Told] { parts.flatMap { $0 } }
    }

    /// The open account as ``AppIntegrationPrivacy`` sees it.
    @MainActor
    final class StandInSession: IntegrationPrivacySession {
        var rules = Rules.ordinary
        var integrationPrivacy: IntegrationPrivacy { rules.integrations }
        var notificationPrivacy: NotificationPrivacy { rules.notifications }
        var onEncryptedSessionStatusChange: (@MainActor () -> Void)?
        var onConnectedAccountsChange: (@MainActor () -> Void)?
        var onRepositoryChange: (@MainActor ((any Repository)?) -> Void)?

        func settleShareInbox() {}
        func sealedShareReader() -> SealedShareReader? { nil }

        /// The account list changed, the open account stays.
        func listChanges(to rules: Rules) {
            self.rules = rules
            onConnectedAccountsChange?()
        }
    }

    /// Core Spotlight's stand-in. A write can be held until the test lets it end.
    final class SearchIndex: SpotlightTaskIndex {
        private struct State {
            var titles: [TaskID: String] = [:]
            var purges = 0
            var holdsWrites = false
            var held: [CheckedContinuation<Void, Never>] = []
        }

        private let state = Mutex(State())

        var titles: [String] { state.withLock { $0.titles.values.sorted() } }
        var purges: Int { state.withLock { $0.purges } }
        var isHolding: Bool { state.withLock { !$0.held.isEmpty } }

        func holdWrites() { state.withLock { $0.holdsWrites = true } }

        func release() {
            let held = state.withLock { state in
                defer {
                    state.held = []
                    state.holdsWrites = false
                }
                return state.held
            }
            for write in held { write.resume() }
        }

        func index(_ items: [TaskSummary]) async throws {
            if state.withLock({ $0.holdsWrites }) {
                await withCheckedContinuation { write in state.withLock { $0.held.append(write) } }
            }
            state.withLock { state in
                for item in items { state.titles[item.id] = item.title }
            }
        }

        func remove(_ ids: [TaskID]) async throws {
            state.withLock { state in
                for id in ids { state.titles[id] = nil }
            }
        }

        func removeAll() async throws {
            state.withLock { state in
                state.titles = [:]
                state.purges += 1
            }
        }
    }

    /// The part of the app that follows the session.
    @MainActor
    final class StandInApp {
        let session = StandInSession()
        let index = SearchIndex()
        let spotlight: AppIntentBridge
        let intents = QuickAddIntentBridge()
        var told: [Told] = []
        /// Whose repository opens next.
        private var owner = RouteOwner.account(AppIntegrationPrivacyTests.a)
        private(set) var privacy: AppIntegrationPrivacy?

        init(startingWith rules: Rules = .ordinary) {
            spotlight = AppIntentBridge(spotlight: SpotlightTaskIndexer(index: index))
            session.rules = rules
            intents.isDeviceLocked = { false }
            intents.isScreenLocked = { false }
            let (spotlight, intents) = (self.spotlight, self.intents)
            let privacy = AppIntegrationPrivacy(
                AppIntegrationPrivacy.Integrations(
                    sealedShares: { [weak self] _ in self?.told.append(.sealedShares) },
                    notifications: { [weak self] in self?.told.append(.notifications($0)) },
                    widgetCount: { [weak self] in self?.told.append(.widgetCount($0)) },
                    extensions: { [weak self] in self?.told.append(.extensions($0)) },
                    spotlight: { [weak self] in
                        self?.told.append(.spotlight($0))
                        spotlight.applyPrivacy($0)
                    },
                    intents: { [weak self] in
                        self?.told.append(.intents($0))
                        intents.applyPrivacy($0)
                    },
                    homeScreen: { [weak self] in self?.told.append(.homeScreen(self?.privacy?.current)) },
                    watch: { [weak self] in self?.told.append(.watch($0)) }))
            self.privacy = privacy
            privacy.follow(
                session,
                accountsChanged: { [weak self] in self?.told.append(.accountsChanged) },
                repositoryWillFollow: { [weak self] in self?.told.append(.repositoryWillFollow) },
                repositoryChanged: { [weak self] in self?.follow($0) })
        }

        private func follow(_ repository: (any Repository)?) {
            told.append(.repositoryChanged)
            spotlight.follow(repository, owner: owner)
            intents.follow(repository, owner: owner)
        }

        /// `account` opens in place of the one that was open, as the session reports it.
        func open(_ account: AccountID, _ repository: any Repository, _ rules: Rules) {
            session.onRepositoryChange?(nil)
            owner = .account(account)
            session.rules = rules
            session.onRepositoryChange?(repository)
        }

        /// What was told since the last call.
        func takeTold() -> [Told] {
            defer { told = [] }
            return told
        }
    }

    private func repository(_ title: String) -> FixtureRepository {
        FixtureRepository(
            projects: [Project(id: "p", name: "\(title) project")],
            tasks: [TaskItem(id: "t", title: title, createdAt: Date())])
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(20)
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        return condition()
    }

    private func projects(offeredBy app: StandInApp) async -> [String] {
        await ProjectEntityQuery.suggestions(from: app.intents).map(\.name)
    }

    // MARK: - Who is told, and when

    @Test("A report goes to every integration before the app goes on; the shared folder keeps its own rule")
    func report() {
        let app = StandInApp()
        #expect(app.takeTold() == Told.inOrder([.sealedShares], Told.every(.unencrypted, count: .unencrypted)))

        app.session.listChanges(to: Self.reported)
        let withheld = Told.every(.reported(Self.a), count: .unencrypted)
        let policy = Told.new(Self.reported.integrations, extensions: .legacy)
        #expect(app.takeTold() == Told.inOrder(withheld, policy, [.accountsChanged]))

        // Something else about the accounts changed.
        app.session.listChanges(to: Self.reported)
        #expect(app.takeTold() == Told.inOrder(withheld, [.accountsChanged]))

        app.session.listChanges(to: .ordinary)
        let allowed = Told.every(.unencrypted, count: .unencrypted)
        let legacy = Told.new(.legacy, extensions: .legacy)
        #expect(app.takeTold() == Told.inOrder(allowed, legacy, [.accountsChanged]))
        #expect(app.privacy?.current == .legacy)
    }

    @Test("A launch with an account that was reported before tells it at once, without a repository")
    func launchAfterReport() async {
        let app = StandInApp(startingWith: Self.reported)
        let withheld = Told.every(.reported(Self.a), count: .unencrypted)
        let policy = Told.new(Self.reported.integrations, extensions: .legacy)
        #expect(app.takeTold() == Told.inOrder([.sealedShares], withheld, policy))
        #expect(await eventually { app.index.purges == 1 }, "What an earlier launch left goes, whether it opens or not")

        let ordinary = StandInApp()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(ordinary.index.purges == 0, "An ordinary account waits for its repository, as before")
    }

    @Test("The policies come before a new repository is followed, for the account that opens")
    func repositories() {
        let app = StandInApp(startingWith: Self.reported)
        _ = app.takeTold()
        app.open(Self.b, repository("Office"), .ordinary)
        let closing = Told.inOrder(
            [.repositoryWillFollow, .sealedShares], Told.every(.reported(Self.a), count: .unencrypted),
            [.repositoryChanged])
        let opening = Told.inOrder(
            [.repositoryWillFollow, .sealedShares], Told.every(.unencrypted, count: .unencrypted),
            Told.new(.legacy, extensions: .legacy), [.repositoryChanged])
        #expect(app.takeTold() == Told.inOrder(closing, opening))
    }

    @Test("A sign-in that confirms the encryption goes on with that account's rules, everywhere")
    func confirmed() {
        let app = StandInApp(startingWith: Self.reported)
        _ = app.takeTold()
        app.session.listChanges(to: Self.encrypted)
        let notifications = Told.every(Self.encrypted.notifications, count: Self.encrypted.notifications)
        let policy = Told.new(.unknown, extensions: .unknown)
        #expect(app.takeTold() == Told.inOrder(notifications, policy, [.accountsChanged]))
    }

    @Test(
        "For an ordinary and for an encrypted account the account list still decides nothing",
        arguments: [Rules.ordinary, AppIntegrationPrivacyTests.encrypted])
    func otherAccounts(rules: Rules) {
        let app = StandInApp(startingWith: rules)
        _ = app.takeTold()
        app.session.listChanges(to: rules)
        #expect(app.takeTold() == [.accountsChanged])
        // Its status does, as before.
        app.session.onEncryptedSessionStatusChange?()
        let notifications = Told.every(rules.notifications, count: rules.notifications)
        #expect(app.takeTold() == Told.inOrder([.sealedShares], notifications))
    }

    // MARK: - With the app's Spotlight and Siri

    @Test("From A to B and back, Spotlight and the pickers have B's only, and A's again once it is ordinary")
    func switchAndReturn() async {
        let app = StandInApp()
        let (home, office) = (repository("Private"), repository("Office"))
        app.open(Self.a, home, .ordinary)
        #expect(await eventually { app.index.titles == ["Private"] })
        #expect(await projects(offeredBy: app) == ["Private project"])

        app.session.listChanges(to: Self.reported)
        #expect(await projects(offeredBy: app).isEmpty)
        #expect(await eventually { app.index.titles.isEmpty })

        app.open(Self.b, office, .ordinary)
        #expect(await eventually { app.index.titles == ["Office"] })
        #expect(await projects(offeredBy: app) == ["Office project"])

        app.open(Self.a, home, Self.reported)
        #expect(await projects(offeredBy: app).isEmpty)
        #expect(await eventually { app.index.titles.isEmpty })

        app.session.listChanges(to: .ordinary)
        #expect(await eventually { app.index.titles == ["Private"] })
        #expect(await projects(offeredBy: app) == ["Private project"])
    }

    @Test("A title that is just on its way into Spotlight is taken out again, and a later change stays out")
    func lateWriter() async throws {
        let app = StandInApp()
        let home = repository("Private")
        app.index.holdWrites()
        app.open(Self.a, home, .ordinary)
        try #require(await eventually { app.index.isHolding })
        let purges = app.index.purges

        app.session.listChanges(to: Self.reported)
        app.index.release()
        #expect(await eventually { app.index.purges > purges && app.index.titles.isEmpty })
        let later = TaskItem(id: "later", title: "Private later", createdAt: Date())
        _ = try await home.perform(.create(id: .generate(), task: later))
        try? await Task.sleep(for: .milliseconds(100))
        #expect(app.index.titles.isEmpty)

        app.session.listChanges(to: .ordinary)
        #expect(await eventually { app.index.titles == ["Private", "Private later"] })
    }

    @Test("A picker that is just reading A's data shows nothing of it after the report")
    func latePicker() async {
        let app = StandInApp()
        app.open(Self.a, repository("Private"), .ordinary)
        let offered = await app.intents.visibleEntities { _ in
            app.session.listChanges(to: Self.reported)
            return ["Private project"]
        }
        #expect(offered.isEmpty)
    }
}
