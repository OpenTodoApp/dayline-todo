import Foundation
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoRepository
import SwiftUI
#if os(iOS)
import OpenTodoWatchBridge
#elseif os(macOS)
import AppKit
#endif

extension AppLaunchMode {
    /// The mode for this launch (``AppLaunchMode/resolve(arguments:fixtureScenario:allowsTestModes:)``):
    /// live by default; fixture data and the fake sign-in only in Debug builds, when a UI
    /// test or a developer asks for them with `--fixtures`, `-OpenTodoFixtureScenario
    /// <name>`, `--show-sign-in` or `--sign-in-scenario=<name>`.
    static var current: AppLaunchMode {
        #if DEBUG
        let allowsTestModes = true
        #else
        let allowsTestModes = false
        #endif
        return resolve(
            arguments: ProcessInfo.processInfo.arguments,
            fixtureScenario: UserDefaults.standard.string(forKey: "OpenTodoFixtureScenario"),
            allowsTestModes: allowsTestModes)
    }
}

/// The app's accounts, sign-in gate, repository and sync triggers for the launch mode.
@Observable
@MainActor
final class AppAccounts {
    let mode: AppLaunchMode
    private(set) var undoScope = RepositoryUndoScope()
    let gate: SignInGateModel
    /// The Access login sheet's controller (live mode only).
    let accessLogin: AccessLoginController?
    /// The Access login in the system browser (live mode only, issue #115).
    let browserLogin: BrowserAccessLogin?
    /// The live account wiring (live mode only).
    let session: AccountSession?
    /// The first-run onboarding and the demo data (issue #193).
    let onboarding: OnboardingModel
    private let fixtureRepository: any Repository
    @ObservationIgnored private var networkPath: NetworkPathObserver?
    /// A missing network path affects every server. A single rejected login does not.
    private(set) var isOffline = false
    /// The sign-in to a further server is open in a sheet of its own, which also shows the
    /// Cloudflare login it may need (``SwiftUI/View/addServerSheet(isPresented:)``).
    var isAddingServer = false
    /// Whether anybody can see the app: the scene phase, and on the Mac whether a window
    /// has a visible part (issue #414). The foreground sync poll follows it.
    @ObservationIgnored private var visibility = AppVisibility()
    /// The demo data's repository, made when the demo is first shown (live mode).
    @ObservationIgnored private var demoStore: FixtureRepository?
    /// The windows' view of ``contentRepository``, filtered by the chosen workspace (issue
    /// #196); kept while the repository and the account stay, so ``repositoryID`` does too.
    @ObservationIgnored private var scopedStore: WorkspaceScopedRepository?
    /// The files kept outside any account before issue #123 (``adoptUnscopedFiles()``).
    @ObservationIgnored private lazy var unscopedFiles: UnscopedAccountFiles = {
        #if os(iOS)
        let ledger = Self.unscopedWatchCommandLedger
        #else
        let ledger: URL? = nil
        #endif
        return UnscopedAccountFiles(
            quickAddDraft: AppQuickAddDraft.unscopedFile, quickEntryDraft: AppQuickAddDraft.unscopedQuickEntryFile,
            watchCommandLedger: ledger)
    }()
    /// Where fixture and demo data keep the chosen workspace: in memory, for this launch.
    private let transientWorkspaceChoices = InMemoryWorkspaceChoiceStore()
    /// Where fixture and demo data keep unsaved task edits: in memory, for this launch.
    private let transientTaskEditDrafts = TaskEditDraftStore()

    private init(
        mode: AppLaunchMode, gate: SignInGateModel, accessLogin: AccessLoginController?,
        browserLogin: BrowserAccessLogin? = nil, session: AccountSession?, onboarding: OnboardingModel,
        fixtureRepository: any Repository
    ) {
        self.mode = mode
        self.gate = gate
        self.accessLogin = accessLogin
        self.browserLogin = browserLogin
        self.session = session
        self.onboarding = onboarding
        self.fixtureRepository = fixtureRepository
    }

    /// The repository the content shows: ``contentRepository`` seen through the chosen
    /// workspace (issue #196). With fewer than two workspaces it shows everything.
    var repository: any Repository {
        scoped(contentRepository)
    }

    /// Scene restoration and system window titles live outside the account database.
    /// An outgoing view cannot use the next account's disclosure policy.
    func sceneExposure(for lists: TaskLists) -> AccountContentExposure {
        guard repository as AnyObject === lists.repository as AnyObject else { return .restricted }
        return session?.contentExposure ?? .allowed
    }

    /// The live account's repository, the demo data while signed out (issue #193), or the
    /// fixtures.
    private var contentRepository: any Repository {
        if let live = session?.repository { return live }
        if mode == .live, onboarding.usesDemoData { return demoRepository }
        return fixtureRepository
    }

    /// `base` filtered by the workspace chosen on this device for the open account: the
    /// same object while `base` and the account stay.
    private func scoped(_ base: any Repository) -> WorkspaceScopedRepository {
        let account = workspaceAccountKey
        if let scopedStore, scopedStore.base as AnyObject === base as AnyObject,
            scopedStore.selection.account == account
        {
            return scopedStore
        }
        // A live account's choice is kept on this device (UserDefaults, under the account's
        // random local ID); the fixtures' and the demo's only for this launch.
        let store: any WorkspaceChoiceStore =
            mode == .live && session?.account != nil
            ? UserDefaultsWorkspaceChoiceStore() : transientWorkspaceChoices
        let scoped = WorkspaceScopedRepository(
            base: base, selection: WorkspaceSelection(account: account, store: store))
        scopedStore = scoped
        return scoped
    }

    /// The key the chosen workspace is remembered under: the live account's random local
    /// ID (never its server or name), else the demo's or the fixtures'.
    private var workspaceAccountKey: String {
        if let account = session?.account { return String(describing: account.id) }
        if mode == .live { return "demo" }
        return "fixtures"
    }

    /// The demo data: blog and everyday tasks in the UI language, in memory only. Nothing
    /// outside the windows follows it (``accountRepository`` stays `nil`): no reminders,
    /// no Watch, and App Intents say to open the app, so nothing captured there goes into
    /// data that is gone when the app quits.
    private var demoRepository: FixtureRepository {
        if let demoStore { return demoStore }
        let repository = FixtureScenario.demo.makeRepository()
        demoStore = repository
        return repository
    }

    /// Changes whenever ``repository`` is another object, so the content is rebuilt on it.
    var repositoryID: ObjectIdentifier { ObjectIdentifier(repository as AnyObject) }

    /// The repository that holds the user's data: the signed-in account's on live data
    /// (`nil` while signed out: the placeholder the content shows then must never take in
    /// a task), the fixtures otherwise.
    private var accountRepository: (any Repository)? {
        if let session { return session.repository }
        // The fake sign-in (UI tests) is signed out until its flow completes, like the
        // live app: nothing may take in a task then (Quick Entry's signed-out panel).
        if mode == .fakeSignIn, gate.account == nil { return nil }
        return fixtureRepository
    }

    /// Who writes comments (issue #159): the live account's server ID, `nil` until the
    /// server reported it (comments are then read only) and while signed out; the sample
    /// account's invented ID on fixture and demo data.
    var commentAccountID: String? {
        if let session {
            guard let userID = session.account?.account.userID, !userID.isEmpty else { return nil }
            return userID
        }
        return Fixtures.sampleAccountID
    }

    /// Unsaved title, notes, subtask and comment text: the live account's, which changes
    /// with ``repository``, else the fixtures' or the demo's.
    var taskEditDrafts: TaskEditDraftStore {
        session?.taskEditDrafts ?? transientTaskEditDrafts
    }

    /// The live account's sync triggers; `nil` on fixture data.
    var sync: SyncScheduler? { session?.sync }

    /// The live account's live-updates stream (issue #159); `nil` on fixture data.
    var liveUpdates: LiveUpdates? { session?.live }

    /// Pull to refresh and ⌘R: `nil` while there is nothing to sync (fixture data unless a UI
    /// test asks for ``SyncRefreshAction/fixture``, signed out).
    var refresh: SyncRefreshAction? {
        #if DEBUG
        if mode == .fixtures { return SyncRefreshAction.fixture }
        #endif
        guard let sync, sync.isAttached else { return nil }
        return SyncRefreshAction(sync: sync)
    }

    /// Connects what lives outside the windows, once, from the app's `init()` (so it also
    /// runs when the system launches the app in the background for an App Intent or a
    /// Watch command): App Intents, Quick Add's draft and the Watch link follow the account
    /// (issue #123), and the network path reaches the sync triggers.
    func connect() {
        #if os(macOS)
        QuickEntryController.shared.accounts = self
        #endif
        updateWatchAccounts()
        session?.prepareForServerChange = { [weak self] in
            guard let self else { return false }
            if self.mode.sharesDataWithExtensions { await AppExtensionLink.shared.takeIn(sendsChanges: false) }
            AppQuickAddDraft.flush()
            return !Task.isCancelled
        }
        // Read at handoff time. A temporary gap between repositories is not a
        // sign-out, and must not retire another server's extension queue.
        if let session, mode.sharesDataWithExtensions {
            AppExtensionLink.shared.enrolledAccounts = { [weak session] in
                Set(session?.enrolledAccounts.map { $0.id.rawValue } ?? [])
            }
            AppExtensionLink.shared.applyWithheldAccounts(
                session.accountsWithheldFromExtensions, listLeft: session.takeWidgetReload())
            AppExtensionLink.shared.connect(session: session, views: serverViews)
        }
        // Before anything follows the account, now and with every change of it (issue #81).
        if let session { connectPrivacy(of: session) }
        // Reminder notifications and the background refresh (issue #156). The signposts in
        // here say where the launch's time goes (issue #414, `LaunchSignpost`).
        AppReminders.shared.responses.connectedSession = session
        LaunchSignpost.interval("LaunchReminders") { AppReminders.shared.connect(session: session) }
        session?.onAccountConfirmedUnencrypted = { [weak self] in self?.followFavorites() }
        if let session {
            // The account's database opens in the background: an App Intent or a
            // notification's button the system started the app for waits for it.
            QuickAddIntentBridge.shared.waitForAccount = { [weak session] in await session?.waitUntilOpened() }
            QuickAddIntentBridge.shared.isAccountDataPending = { [weak session] in
                session?.isAccountDataPending ?? false
            }
            // The New Task control can launch the app and run in its process while the database
            // is still opening (audit R4).
            if mode.sharesDataWithExtensions { AppExtensionLink.shared.receiveControlRequests() }
        } else {
            // Fixture data and the fake sign-in: the gate is the only thing that changes.
            gate.onSignedIn = { [weak self] _ in
                self?.onboarding.accountChanged(isSignedIn: true)
                self?.repositoryDidChange()
            }
            gate.onSignedOut = { [weak self] _ in
                self?.onboarding.accountChanged(isSignedIn: false)
                self?.repositoryDidChange()
            }
        }
        AppTaskEdits.shared.connect { [weak self] in self?.taskEditDrafts }
        // Siri: a change made in the background is sent before the app is suspended (WP-50).
        AppIntentBridge.shared.sync = sync
        if let session {
            AppIntentBridge.shared.sendInactive = { [weak session] in await session?.sendInactiveCapture($0) }
        }
        LaunchSignpost.interval("LaunchFollowAccount") { repositoryDidChange() }
        if let sync {
            let live = liveUpdates
            let observer = NetworkPathObserver()
            observer.start { [weak self, weak sync, weak live] isSatisfied in
                self?.isOffline = !isSatisfied
                sync?.networkPathChanged(isSatisfied: isSatisfied)
                live?.networkPathChanged(isSatisfied: isSatisfied)
            }
            networkPath = observer
        }
        #if os(macOS)
        // The Mac keeps the live-updates stream open while the app runs (issue #159), also
        // when its last window is closed: the app keeps running then (issue #377).
        liveUpdates?.setEnabled(true)
        // A window that is completely covered, on another Space or behind a sleeping
        // display keeps its scene active: the 30 s poll would go on for nobody. AppKit
        // reports it as the app's occlusion state; the poll then stops like without an
        // active window (the 5 min background poll and the stream go on), and a window
        // that shows again syncs at once (issue #414). Never removed: this object lives as
        // long as the app. The state is read when the notification comes, not here: the
        // app object is not set up yet while the app's `init()` runs.
        if sync != nil {
            _ = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeOcclusionStateNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.coveredChanged(!NSApplication.shared.occlusionState.contains(.visible))
                }
            }
        }
        #endif
        // After the background tasks were registered (`AppReminders.connect` above): the
        // next background runs, the flush on the way to the background, and on the Mac the
        // poll and the sync on wake (issue #377).
        LaunchSignpost.interval("LaunchBackgroundSync") { AppBackgroundSync.shared.connect(session: session) }
    }

    /// Lets the policies of `session`'s open account go ahead of what the app does with a change of
    /// the accounts (``AppIntegrationPrivacy``).
    private func connectPrivacy(of session: AccountSession) {
        AppIntegrationPrivacy.shared.follow(
            session,
            accountsChanged: { [weak session, mode] in
                if let session, mode.sharesDataWithExtensions {
                    AppExtensionLink.shared.applyWithheldAccounts(
                        session.accountsWithheldFromExtensions, listLeft: session.takeWidgetReload())
                }
                AppReminders.shared.connectedAccountsChanged()
            },
            repositoryWillFollow: { [weak self] in
                self?.updateWatchAccounts()
                // The rows' note previews are the previous account's, decrypted ones included.
                NotesPreview.forgetCached()
            },
            repositoryChanged: { [weak self] repository in
                self?.undoScope.invalidate()
                self?.undoScope = RepositoryUndoScope()
                self?.onboarding.accountChanged(isSignedIn: repository != nil)
                self?.repositoryDidChange()
                // After a sign-in the next background run is asked for again (issue #377).
                if repository != nil { AppBackgroundSync.shared.accountOpened() }
            })
    }

    /// Whether any scene of the app is active (`.foreground` and the poll).
    func scenePhaseChanged(_ phase: ScenePhase) {
        // What the launch could not read (the account list or the Keychain before the first
        // unlock) is read again, and a stored "token rejected" is checked once (issue #387).
        if phase == .active { recoverSignIn() }
        visibility.isSceneActive = phase == .active
        sync?.setSceneActive(visibility.isInFront)
        #if os(iOS)
        // The iPhone keeps the live-updates stream only in the foreground (issue #159): it
        // opens when the app becomes active and closes when it goes to the background, not
        // for a moment of inactivity (Control Center, the app switcher's first frame).
        switch phase {
        case .active: liveUpdates?.setEnabled(true)
        case .background: liveUpdates?.setEnabled(false)
        default: break
        }
        #endif
        AppReminders.shared.scenePhaseChanged(phase)
        // Unsaved text in the task details goes to disk when the app leaves the foreground
        // and is saved on the way to the background, before the pending changes are sent.
        // The Mac saves it when it quits: its windows stay open in the background.
        if phase != .active { AppTaskEdits.shared.record() }
        #if os(iOS)
        if phase == .background { AppTaskEdits.shared.enteredBackground() }
        #endif
        // Going to the background: the next background runs are asked for and the pending
        // changes are sent (issue #377).
        AppBackgroundSync.shared.scenePhaseChanged(phase)
        // Calendar access or calendars may have changed in the system Settings (issue #322).
        AppCalendarEvents.scenePhaseChanged(phase)
        // Leaving the foreground (the app switcher, another app, the Mac's Quit): the unwritten
        // drafts of Quick Add and Quick Entry go to disk now, before the system can end the
        // app (WP-61, issue #253).
        if phase != .active { AppQuickAddDraft.flush() }
        // The extensions' queue and the New Task control's request (WP-51); live data only.
        if mode.sharesDataWithExtensions {
            // The key for sealed shares may not have been in reach before (issue #81).
            if phase == .active { session?.settleShareInbox() }
            AppExtensionLink.shared.scenePhaseChanged(isActive: phase == .active)
        }
    }

    #if os(macOS)
    /// The Mac's windows are all covered (or none is open), or one shows again: the
    /// foreground sync poll stops and starts with it (``AppVisibility``, issue #414).
    private func coveredChanged(_ isCovered: Bool) {
        guard isCovered != visibility.isCovered else { return }
        visibility.isCovered = isCovered
        sync?.setSceneActive(visibility.isInFront)
    }
    #endif

    /// The account list and the Keychain are read again when the launch could not read
    /// them, and a stored "token rejected" is checked with the server (issue #387,
    /// `AccountSession.recoverSignIn()`): whenever the app becomes active, and when the
    /// device is unlocked for the first time after a restart while the app already runs in
    /// the background (`OpenTodoApp`). Nothing happens when nothing was wrong.
    func recoverSignIn() {
        guard let session else { return }
        Task { await session.recoverSignIn() }
    }

    /// Before issue #123 the draft and the Watch command ledger were kept outside any
    /// account: they go to the open account, or away while signed out. Once per launch, and
    /// not before it is known which of the two it is (``AccountSession/isAccountDataPending``).
    private func adoptUnscopedFiles() {
        guard mode == .live, let session else { return }
        #if DEBUG
        let isSeparateStore = EncryptedSessionOptIn.isRequested(arguments: ProcessInfo.processInfo.arguments)
        #else
        let isSeparateStore = false
        #endif
        unscopedFiles.handOver(to: session, isSeparateStore: isSeparateStore)
    }

    let workspaceDirectory = ServerWorkspaceDirectory()
    let serverViews = ServerViewStore(
        fileURL: AppLaunchMode.current == .live && NSClassFromString("XCTestCase") == nil
            ? (try? LiveAccounts.defaultDirectory())?.appendingPathComponent("server-views.json") : nil)

    /// A window from the previous login can still be closing, even after a switch back.
    func remember(_ snapshot: WorkspaceSwitcherModel.PickerSnapshot, from lists: TaskLists) {
        guard let session, let current = session.account, session.contentExposure == .allowed,
            lists.owner == .account(current.id), let scopedStore,
            lists.repository as AnyObject === scopedStore, let base = session.repository,
            scopedStore.base as AnyObject === base as AnyObject
        else { return }
        workspaceDirectory.update(account: current, workspaces: snapshot.workspaces, counts: snapshot.counts)
    }

    @ObservationIgnored private var favoriteObservation: Task<Void, Never>?

    private func followFavorites() {
        favoriteObservation?.cancel()
        favoriteObservation = nil
        guard let session, !session.isWaitingForAccountStore else { return }
        #if DEBUG
        guard !EncryptedSessionOptIn.isRequested(arguments: ProcessInfo.processInfo.arguments) else { return }
        #endif
        let favorites = ServerFavorites.shared
        guard session.integrationAccounts != nil else { return }
        workspaceDirectory.reconcile(accounts: session.enrolledAccounts)
        serverViews.reconcile(accounts: session.enrolledAccounts)
        SidebarPreferences.shared.reconcile(accounts: session.enrolledAccounts)
        favorites.reconcile(accounts: session.enrolledAccounts)
        guard let account = session.account, session.contentExposure == .allowed,
            favorites.allowsFavorites(account), session.enrolledAccounts.count > 1,
            let base = session.repository
        else { return }
        let scopes = scoped(base).scopes()
        favoriteObservation = Task { [weak session] in
            for await scope in scopes {
                guard !Task.isCancelled, session?.account?.id == account.id else { return }
                favorites.update(account: account, projects: scope.allProjects, workspaces: scope.workspaces)
            }
        }
    }

    private func updateWatchAccounts() {
        #if os(iOS)
        if let session {
            guard let accounts = session.integrationAccounts else { return }
            PhoneWatchLink.shared.accountsChanged(enrolled: accounts.enrolled, selected: accounts.selected)
        } else {
            let open = accountRepository != nil
            PhoneWatchLink.shared.accountsChanged(enrolled: open ? ["fixtures"] : [], selected: open ? "fixtures" : nil)
        }
        #endif
    }

    private func repositoryDidChange() {
        updateWatchAccounts()
        followFavorites()
        let repository = accountRepository
        // The account list could not be read at this launch (before the first unlock after a
        // restart; issues #387 and #412): nobody signed out, so nothing of the stored account
        // is taken away. Its reminder notifications and Spotlight entries stay, the widgets
        // keep their state, what the widgets and the share sheet queued stays queued, and the
        // Watch keeps its copy and its changes. All of them follow the account again when the
        // list is read and the account opens (`recoverSignIn()`). Only capture is told that
        // there is no repository to capture into right now.
        //
        // The same holds while the signed-in account's database is still being opened, as at
        // every launch, and while it cannot be used (issue #28):
        // the account is still signed in and its data is still on this device, so nothing
        // that follows it is taken away. It follows the account again when the database
        // opens (by itself, or by Retry), or is told that the account is gone when it signs out.
        if session?.isAccountDataPending == true {
            QuickAddIntentBridge.shared.follow(nil)
            AppQuickAddDraft.use(windows: quickAddDraftStore, quickEntry: quickEntryDraftStore)
            // The other accounts' reminders do not wait for this one's database (issue #60).
            AppReminders.shared.connectedAccountsChanged()
            return
        }
        // Before anything below reads the account's draft or ledger.
        adoptUnscopedFiles()
        // Quick Add, Quick Entry and the task intents see what the windows see: a new task
        // without a project goes into the chosen workspace's Inbox (issue #196). What runs
        // without a window (Spotlight, reminders, the Watch) keeps the whole account.
        // With the owner (issue #60): what a shortcut stored for one account is never looked
        // up in another's data.
        QuickAddIntentBridge.shared.follow(repository.map { scoped($0) }, owner: RouteOwner(self))
        // Spotlight holds a live account's open tasks only, never fixture or demo data: the
        // index gets the live session's repository and nothing else, and is cleared otherwise,
        // as at sign-out (WP-50, issues #185 and #400). The intents above still use the
        // fixtures, for demos and UI tests; none of them puts a task into Spotlight.
        AppIntentBridge.shared.follow(mode.indexesSpotlight ? session?.repository : nil, owner: RouteOwner(self))
        AppQuickAddDraft.use(windows: quickAddDraftStore, quickEntry: quickEntryDraftStore)
        // Only a live account's reminders become notifications, never fixture data; another
        // account or none removes the previous account's notifications first.
        AppReminders.shared.follow(session == nil ? nil : repository, session: session)
        // Dates that builds before #82 stored in another calendar: repaired once per live
        // account, after its first sync (finding A-1).
        AppStoredDateRepair.shared.follow(session?.repository)
        // The widgets show and complete the live account's tasks only (WP-51): fixture data
        // and the fake sign-in never touch the App Group folder.
        // At sign-out the gate has no account any more while the session still names it.
        if let session, mode.sharesDataWithExtensions {
            AppExtensionLink.shared.follow(
                session.repository, account: gate.account == nil ? nil : session.account?.id.rawValue,
                ledger: session.dataFolder?.extensionCommandLedger)
        }
        #if os(iOS)
        if let repository, let ledger = watchCommandLedger {
            // The account's random local ID is its opaque key on the wire (issue #149).
            let accountKey = session?.account.map { String(describing: $0.id) } ?? "fixtures"
            PhoneWatchLink.shared.start(repository: repository, ledger: ledger, accountKey: accountKey)
        } else {
            // A switch keeps pending Watch commands under their original account.
            PhoneWatchLink.shared.stop()
        }
        #endif
    }

    /// Quick Add's draft: the live account's (in its data folder; in memory while no
    /// account is open, so nothing is kept for nobody), the fixtures' file otherwise.
    private var quickAddDraftStore: any QuickAddDraftStore {
        guard let session else { return FileQuickAddDraftStore.fixtures }
        return session.quickAddDraftStore ?? InMemoryQuickAddDraftStore()
    }

    /// The Mac's Quick Entry draft: the live account's (in its data folder; in memory while
    /// no account is open), the fixtures' own file otherwise.
    private var quickEntryDraftStore: any QuickAddDraftStore {
        guard let session else { return FileQuickAddDraftStore.quickEntryFixtures }
        return session.quickEntryDraftStore ?? InMemoryQuickAddDraftStore()
    }

    #if os(iOS)
    /// Where the Watch link keeps its ledger of Watch commands: in the live account's data
    /// folder, deleted with it at sign-out; on fixture data a file of its own.
    private var watchCommandLedger: URL? {
        guard let session else {
            return try? FileWatchBridgeStorage.applicationSupport(named: "fixtures-phone-ledger.json").fileURL
        }
        return session.dataFolder?.watchCommandLedger
    }

    /// Where the ledger was kept before issue #123, outside any account.
    private static var unscopedWatchCommandLedger: URL? {
        try? FileWatchBridgeStorage.applicationSupport(named: "phone-ledger.json").fileURL
    }
    #endif

    #if DEBUG && (os(macOS) || (os(iOS) && targetEnvironment(simulator)))
    /// The accounts of a ``SwitchingFixture`` session.
    static func make(fixtures session: AccountSession) -> AppAccounts {
        AppAccounts(
            mode: .fixtures, gate: session.gate, accessLogin: nil, session: session,
            onboarding: OnboardingLaunchOptions.current.makeModel(mode: .fixtures, hasStoredAccount: true),
            fixtureRepository: FixtureRepository(projects: [], tasks: []))
    }
    #endif

    static func make(_ mode: AppLaunchMode = .current) -> AppAccounts {
        switch mode {
        case .fakeSignIn, .fixtures:
            #if DEBUG
            #if os(macOS) || (os(iOS) && targetEnvironment(simulator))
            if mode == .fixtures, SwitchingFixture.requested, let session = try? SwitchingFixture.session() {
                return make(fixtures: session)
            }
            #endif
            return AppAccounts(
                mode: mode, gate: .forApp(), accessLogin: nil, session: nil,
                onboarding: OnboardingLaunchOptions.current.makeModel(mode: mode, hasStoredAccount: false),
                fixtureRepository: FixtureScenario.current.makeRepository())
            #else
            // ``AppLaunchMode/current`` is always live in a Release build, which contains no
            // fake sign-in (audit I-14).
            return make(.live)
            #endif
        case .live:
            // The browser login below is always there to hand over to (TF-1).
            let accessLogin = AccessLoginController(offersBrowser: true)
            let browserLogin = LiveAccounts.makeBrowserLogin(browser: WebAuthenticationBrowser())
            // The web view login never waits forever: after the limit its sheet closes and
            // the sign-in shows "timed out" with Retry (``TimeLimitedAccessLogin``).
            let webLogin = TimeLimitedAccessLogin(
                accessLogin.presenter, cancel: { await accessLogin.finish(.cancelled) })
            #if DEBUG
            // Encrypted account sessions (issue #81) only when the launch asks for them.
            let session = LiveAccounts.makeSession(
                presenter: webLogin, browserLogin: browserLogin,
                defaultServer: SignInLaunchOptions.defaultServer,
                encryptedSessions: EncryptedSessionOptIn.isRequested(arguments: ProcessInfo.processInfo.arguments))
            #else
            let session = LiveAccounts.makeSession(
                presenter: webLogin, browserLogin: browserLogin,
                defaultServer: SignInLaunchOptions.defaultServer)
            #endif
            // The sign-out and account-switch questions count what the Share extension and
            // the widgets saved for the account and the app has not taken in (audit 1).
            session.extensionContainer = AppGroup.container
            // Shown only while the live repository is not open (it never holds data).
            let empty = FixtureRepository(projects: [], tasks: [])
            let onboarding = OnboardingLaunchOptions.current.makeModel(
                mode: mode, hasStoredAccount: session.gate.account != nil)
            return AppAccounts(
                mode: mode, gate: session.gate, accessLogin: accessLogin, browserLogin: browserLogin, session: session,
                onboarding: onboarding, fixtureRepository: empty)
        }
    }
}
