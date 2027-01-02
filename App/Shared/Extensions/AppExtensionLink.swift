import CoreFoundation
import Foundation
import OpenTodoExtensionBridge
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import WidgetKit

/// The app's side of the App Group folder it shares with the widget extension (WP-51;
/// docs/architecture.md, "Widgets and extensions"). One for the app's lifetime.
///
/// - **Today state:** while a live account is open, its Today list is written to the
///   folder (``SharedTodayPublisher``) and the widgets reload when it changed. Like the
///   Watch's, it leaves out the tasks assigned to others while the lists do
///   (``SharedTodayFeed``). Sign-out writes the signed-out state and removes the account's
///   commands; the sign-out question counted them and its confirmation retired the account
///   in the folder already (``ExtensionSaves``, audit 1). Another account's commands stay.
///   A write that fails is tried again when the app becomes active and after a background
///   run, the sign-out's (``SharedTodayCleanup``) until the next account's list takes its
///   place; meanwhile the widgets show nothing of the retired account (audit 6).
/// - **Lists for the widgets (issue #128):** beside a Today list with titles, and only then, the
///   account's Inbox and projects go to the folder for the widgets that are set to one of them
///   (``WidgetListsPublisher``). They leave it with that Today list.
/// - **Queue:** a completion queued by a widget, or a task saved from the share sheet, is
///   taken into the account's repository (``ExtensionCommandIntake``), which sends it like
///   any other change. Taken in when the account opens, when a scene becomes active, at
///   every background run and on the way to the background (issue #377), and at once when an extension tells the running app (a Darwin
///   notification).
/// - **Open requests:** the New Task control asks the app to open Quick Add, through the
///   folder or, when its intent runs in the app's process, directly
///   (`AppGroup.openRequested`). Quick Add opens once a scene is active and the
///   account's data is open, exactly once; a request waits while the data is still opening
///   (the control launched the app) and is dropped while signed out (``QuickAddOpenRequests``,
///   audit R4).
///
/// - **Privacy (issue #81):** ``applyPrivacy(_:)`` takes the account session's
///   ``IntegrationPrivacy``. While it withholds the open account's lists (locked, unknown,
///   or encrypted without an export grant) the folder holds ``SharedTodayState/withheld``
///   instead of the list: no titles, no account, so the widgets and the share sheet queue
///   nothing as plain text. While it refuses writes, the queue is not taken in and stays for
///   later. A change of either is applied at once: the previous publisher stops before the
///   withheld state replaces its list. ``IntegrationPrivacy/legacy`` (the default) keeps the
///   1.0 behavior.
/// - **The number of an encrypted account (issue #81):** a withheld widget may say how many
///   tasks Today holds, under the same rule as the app icon's badge
///   (``applyCountPrivacy(_:)``, ``NotificationPrivacy``): only while the session is
///   unlocked. The list is counted in the app and never written. Tapping the widget or its
///   "+" opens Today or Quick Add in the app, where the request waits for the unlock.
///
/// - **Shares for an encrypted account (issue #81):** once such an account was unlocked, the
///   share sheet seals a new task to a public key the session published
///   (``AccountSession/settleShareInbox()``), and it waits in the folder, also while the account
///   is locked and across restarts. ``applyShareInbox(_:)`` says when it can be opened: the
///   intake then takes in this account's sealed shares and nothing else, and it closes at once
///   when the account is locked or no longer the open one. What the extensions saved as plain
///   text before the app learned of the encryption is offered in Settings › Account & Server
///   meanwhile (``ShareReview``): the user adds or discards it, and it never goes in by itself.
///
/// - **Shares for a picked Inbox (issue #60):** with several accounts the share sheet offers
///   their Inboxes and starts with "Default for New Tasks" (``ShareCapture``, from
///   ``connect(session:views:)``). A share for the open account is taken in like any other; one
///   for another account goes into that account's database without opening the account. When the
///   open account's lists leave the folder, its Inboxes leave the share sheet first.
///
/// Only ever started for a live account (`AppLaunchMode.sharesDataWithExtensions`):
/// fixture data and the fake sign-in never read or write the shared folder, so demo tasks
/// never reach the widgets of a device that has a live account.
@MainActor
final class AppExtensionLink {
    static let shared = AppExtensionLink()

    let shareReview = ShareReview()

    /// Set by the first ``follow(_:account:ledger:)``; `nil` before, and when the build has
    /// no App Group.
    private var container: SharedContainer?
    private var isFollowing = false
    private var publisher: SharedTodayPublisher?
    /// Only beside a ``publisher`` that writes the list with its titles (issue #128).
    private var listsPublisher: WidgetListsPublisher?
    /// The widgets' state while no account's list is published (sign-out, no repository).
    private var cleanup: SharedTodayCleanup?
    private var publishing: Task<Void, Never>?
    private var publishingLists: Task<Void, Never>?
    /// The latest change of account, in order: the previous publisher stops before the
    /// folder is reset and before the next account's Today list is written.
    private var transition: Task<Void, Never>?
    /// The account the folder follows now (``SharedAccount/id``): its sign-out removes its
    /// commands only.
    private var followedAccount: String?
    private var intake: ExtensionCommandIntake?
    /// The latest intake, also once closed: the next one waits until it is done.
    private var lastIntake: ExtensionCommandIntake?
    /// The IDs of the accounts signed in on this device, the open one or not (issue #54).
    /// While one is enrolled, no change of account retires it or removes its queued saves.
    /// Read by ``follow(_:account:ledger:)`` when no account is given. Empty (the default):
    /// no account means signed out, as with a single account.
    var enrolledAccounts: @MainActor () -> Set<String> = { [] }
    /// The repository the publisher follows, for ``publishNow()``.
    private var repository: (any Repository)?
    private var isObserving = false
    /// The New Task control's requests (audit R4).
    private let quickAddRequests = QuickAddOpenRequests(open: { QuickAddIntentBridge.shared.requestQuickAdd() })
    /// What the extensions may show and change (issue #81); the 1.0 behavior until the
    /// account session connects a policy (`AppIntegrationPrivacy`).
    private(set) var privacy = IntegrationPrivacy.legacy
    /// Whether a withheld widget may show Today's number, as the app icon's badge does. Until
    /// the account session connects a policy, none is shown for a withheld account:
    /// ``NotificationPrivacy/unencrypted`` never says ``NotificationPrivacy/Access/contentFree``.
    private(set) var countPrivacy = NotificationPrivacy.unencrypted
    /// The accounts whose lists stay in the app although ``privacy`` still is the one of an ordinary
    /// account (``AccountSession/accountsWithheldFromExtensions``): encrypted elsewhere, and not
    /// signed in to again yet.
    private var withheldAccounts: Set<String> = []
    /// What opens the sealed shares of the open encrypted account while it is verified and
    /// unlocked (issue #81); `nil` in every other state.
    private var sealedShares: SealedShareReader?
    /// ``intake`` takes in sealed shares, so it lasts only as long as ``sealedShares``.
    private var isTakingInSealedShares = false
    /// The share sheet's destinations with several accounts (issue #60); `nil` until connected,
    /// and without an App Group: shares then go to the open account, as before.
    private var shareCapture: ShareCapture?
    /// The last ``follow(_:account:ledger:)``, followed again when ``privacy`` changes what
    /// it allows for that account.
    private var followed: (repository: (any Repository)?, account: String?, ledger: URL?)?

    private init() {}

    /// The account session's privacy policy for the extensions (issue #81). Withholding the
    /// list replaces it in the folder with ``SharedTodayState/withheld`` and reloads the
    /// widgets; refusing writes leaves the queue untouched until writes are allowed again.
    func applyPrivacy(_ privacy: IntegrationPrivacy) {
        let previous = self.privacy
        self.privacy = privacy
        guard let followed, let account = followed.account, followed.repository != nil,
            previous.showsLists(for: account) != privacy.showsLists(for: account)
                || previous.allowsWrites(for: account) != privacy.allowsWrites(for: account)
        else { return }
        follow(followed.repository, account: account, ledger: followed.ledger)
    }

    /// The accounts that are encrypted, or were reported as such (issue #128). When it changes for
    /// the open one, its publishers stop, or start again after a sign-in, and the widgets read the
    /// folder again. Taking in what the extensions saved goes on: ``privacy`` decides that. Call it
    /// before ``follow(_:account:ledger:)`` and whenever the accounts change.
    /// - Parameter listLeft: a list left the folder (``AccountSession/takeWidgetReload()``). Following
    ///   the open account again reloads the widgets. Without that, as while its database is still
    ///   being opened or can't be used, they are asked here.
    func applyWithheldAccounts(_ accounts: Set<String>, listLeft: Bool) {
        let previous = withheldAccounts
        withheldAccounts = accounts
        guard let followed, let account = followed.account, followed.repository != nil,
            privacy.showsLists(for: account), previous.contains(account) != accounts.contains(account)
        else {
            // Not within the app's `init()`, which this can be called from.
            if listLeft { Task { @MainActor in AppExtensionLink.reloadWidgets() } }
            // The folder may have refused the open account's list until now, although nothing here
            // withheld it (``SharedContainer/withholdRecorded(_:)``). Nothing when no write failed.
            if let publisher { Task { await publisher.retryPending() } }
            return
        }
        follow(followed.repository, account: account, ledger: followed.ledger)
    }

    /// The account session's policy for the app icon's count, which Today's number in a
    /// withheld widget follows (issue #81). Call it whenever the notifications' policy is
    /// applied, before ``applyPrivacy(_:)``. It never makes the widgets show a list, and an
    /// account whose lists they show is not followed again.
    func applyCountPrivacy(_ countPrivacy: NotificationPrivacy) {
        let previous = self.countPrivacy
        self.countPrivacy = countPrivacy
        guard let followed, let account = followed.account, followed.repository != nil,
            !privacy.showsLists(for: account),
            previous.access(forAccountID: account) != countPrivacy.access(forAccountID: account)
        else { return }
        follow(followed.repository, account: account, ledger: followed.ledger)
    }

    /// Whether, and with what, the open account's sealed shares can be opened now
    /// (``AccountSession/sealedShareReader()``, issue #81). Call it before the other policies are
    /// applied and before ``follow(_:account:ledger:)``: a locked account's intake stops first.
    func applyShareInbox(_ sealedShares: SealedShareReader?) {
        self.sealedShares = sealedShares
        guard let followed, let account = followed.account, let repository = followed.repository,
            let sealedShares, sealedShares.accountID == account
        else {
            guard isTakingInSealedShares else { return }
            closeIntake()
            return
        }
        // Unlocked while it stays open. Already taking in: the same session goes on.
        guard intake == nil else { return }
        openIntake(repository, account: account, ledger: followed.ledger)
    }

    /// Lets the share sheet offer the Inboxes of every unencrypted account and start with the
    /// user's "Default for New Tasks" (issue #60). Once, from `AppAccounts.connect()`, on a live
    /// account only.
    func connect(session: AccountSession, views: ServerViewStore) {
        guard shareCapture == nil, let container = AppGroup.container else { return }
        let capture = ShareCapture(
            container: container, session: session, views: views,
            name: { ServerFavorites.shared.displayName(for: $0) },
            // With background time on iPhone. A switch never waits for it.
            send: { AppIntentBridge.shared.syncAfterWrite(to: $0) },
            // Not within the app's `init()`, which this can be called from.
            reloadWidgets: { Task { @MainActor in AppExtensionLink.reloadWidgets() } })
        shareCapture = capture
        capture.start()
    }

    /// Lets the New Task control's intent hand its request over directly when the system runs
    /// it in the app's process (audit R4). From the app's `init()` on a live account
    /// (`AppAccounts.connect()`), before the account's database is open and before
    /// ``follow(_:account:ledger:)``: the request then waits for the account's data.
    func receiveControlRequests() {
        AppGroup.openRequested = { [quickAddRequests] request in quickAddRequests.deliver(request) }
    }

    /// The open account's repository (`AppAccounts`, live mode only).
    ///
    /// - Parameters:
    ///   - repository: the open account's repository; `nil` while none is open.
    ///   - account: the signed-in account's ID; `nil` once signed out, which resets the folder
    ///     (signed-out state, the account's commands removed and the account retired; every
    ///     command when no account was followed, a launch while signed out, or none is left,
    ///     ``ShareCapture/clearAfterLastSignOut()``). While the
    ///     account has no open repository (an account switch, a database that could not be
    ///     opened) the widgets show the signed-out state and the queue is kept. A command of
    ///     another account is removed by the next account's intake only once that account is
    ///     retired (``ExtensionCommandIntake``, audit 4): an enrolled one's wait for its
    ///     return, also when `account` is `nil` meanwhile (``enrolledAccounts``). The previous
    ///     account's intake is closed at once and takes in nothing more.
    ///     A signed-out state that could not be written stays to be written (audit 6).
    ///   - ledger: where the IDs of the commands taken in are kept
    ///     (`AccountDataFolder.extensionCommandLedger`).
    func follow(_ repository: (any Repository)?, account: String?, ledger: URL?) {
        // Also without an App Group: the control's intent may hand its request over directly.
        defer {
            quickAddRequests.accountChanged(account == nil ? .signedOut : repository == nil ? .opening : .open)
        }
        if !isFollowing {
            isFollowing = true
            container = AppGroup.container
            quickAddRequests.use(container)
            // The shared folder holds the account's Today list: out of backups, like the
            // account's data (security review S07).
            container?.keepOutOfBackups(AccountManager.excludeFromBackupOnDisk)
            container?.protectExistingFiles()
            cleanup = container.map {
                SharedTodayCleanup(container: $0, reload: { AppExtensionLink.reloadWidgets() })
            }
            observeQueue()
        }
        followed = (repository, account, ledger)
        publishing?.cancel()
        publishing = nil
        publishingLists?.cancel()
        publishingLists = nil
        // Before anything else: a late pass of the previous account writes nothing more.
        closeIntake()
        self.repository = nil
        guard let container, let cleanup else { return }
        let (previous, previousLists) = (publisher, listsPublisher)
        (publisher, listsPublisher) = (nil, nil)
        let before = transition
        let retiring = followedAccount
        followedAccount = account
        guard let account, let repository else {
            let step = closingStep(account: account, retiring: retiring)
            transition = Task {
                await before?.value
                await previous?.stop()
                await previousLists?.stop()
                // Reloads the widgets also when the write failed: they read the folder
                // again, and show nothing of a retired account (audit 6).
                cleanup.run(step)
                if case .signOut = step { shareCapture?.clearAfterLastSignOut() }
            }
            return
        }
        openIntake(repository, account: account, ledger: ledger)
        let showsLists = privacy.showsLists(for: account) && !withheldAccounts.contains(account)
        // Before the withheld state: from here on nothing is queued for it as plain text.
        if !showsLists { try? container.withdrawShareChoices(of: account) }
        let countAccess = countPrivacy.access(forAccountID: account)
        guard showsLists || countAccess == .contentFree else {
            // The account's list leaves the folder once its publisher stopped; nothing of it
            // is written again until the policy allows it (issue #81). Until the server has
            // answered, the widget keeps the number it has, as the app icon does.
            let step: SharedTodayCleanup.Step = countAccess == .waiting ? .wait(account: account) : .withhold
            transition = Task {
                await before?.value
                await previous?.stop()
                await previousLists?.stop()
                cleanup.run(step)
            }
            return
        }
        let live = repository as? LiveRepository
        let lists =
            showsLists
            ? WidgetListsPublisher(
                container: container, account: SharedAccount(id: account), repository: repository,
                dayStartMinutes: { live?.dayStartMinutes },
                // As the workspace switcher names it, in the app's language.
                workspaceName: { WorkspaceText.plainName(of: $0) },
                shown: { await TodayWidgetConfiguration.shownLists() },
                onChange: { Task { @MainActor in AppExtensionLink.reloadWidgets() } })
            : nil
        let next = SharedTodayPublisher(
            container: container, account: SharedAccount(id: account), disclosure: showsLists ? .list : .count,
            dayStartMinutes: { live?.dayStartMinutes },
            onChange: {
                Task { @MainActor in AppExtensionLink.reloadWidgets() }
                // The folder takes the lists only once it shows this account's Today.
                if let lists { Task { await lists.todayWritten() } }
            })
        publisher = next
        listsPublisher = lists
        self.repository = repository
        let today = SharedTodayFeed.updates(of: repository)
        let started = Task {
            await before?.value
            await previous?.stop()
            await previousLists?.stop()
            // From here on the account's own list replaces the folder's state: a sign-out
            // cleanup that is still open is never written over it (audit 6).
            guard !showsLists else { return cleanup.handOver() }
            // Only the number will be written, so a list from before the encryption goes now,
            // also when nothing can be counted. A failure stays open and is tried again.
            cleanup.run(.wait(account: account))
        }
        transition = started
        publishing = Task {
            await started.value
            await next.run(today: today)
        }
        if let lists {
            publishingLists = Task(priority: .utility) {
                await started.value
                await lists.run()
            }
        }
        // A New Task request that waited for the account's database opens Quick Add now (the
        // deferred `accountChanged`).
    }

    /// Starts taking in what waits for `account`. Issue #81: queued commands only while the
    /// account accepts writes, and an encrypted account's sealed shares only while it is unlocked;
    /// otherwise they stay queued for later.
    private func openIntake(_ repository: any Repository, account: String, ledger: URL?) {
        guard let container else { return }
        let sealed = privacy.allowsWrites(for: account) ? nil : sealedShares
        guard privacy.allowsWrites(for: account) || sealed?.accountID == account else { return }
        let next = ExtensionCommandIntake(
            container: container, accountID: account, repository: repository, ledgerFile: ledger,
            sealedShares: sealed, after: lastIntake, and: shareCapture?.lastIntake,
            letGo: { [shareReview] in shareReview.letGo(of: $0) },
            checkWorkspaces: { [weak capture = shareCapture] in await capture?.checkWorkspaces(of: account) ?? false })
        intake = next
        lastIntake = next
        isTakingInSealedShares = sealed != nil
        Task { await takeIn() }
    }

    private func closeIntake() {
        intake?.close()
        intake = nil
        isTakingInSealedShares = false
        shareReview.show(nil)
    }

    /// What becomes of the folder while no repository is open: `retiring` signed out, or the
    /// widgets show nothing and every queued save stays. An enrolled account is never
    /// retired, for its ID could then never queue anything again; and a sign-out without a
    /// known account removes every command, so only once none is enrolled.
    private func closingStep(account: String?, retiring: String?) -> SharedTodayCleanup.Step {
        guard account == nil else { return .hide }
        let enrolled = enrolledAccounts()
        if let retiring { return enrolled.contains(retiring) ? .hide : .signOut(retiring: retiring) }
        return enrolled.isEmpty ? .signOut(retiring: nil) : .hide
    }

    /// The app's scene phase (`AppAccounts`). Becoming active writes the widgets' state again
    /// when its last write failed, and takes in the queue and a waiting New Task request. Leaving
    /// the screen writes the lists for the widgets when a change of them still waits.
    func scenePhaseChanged(isActive: Bool) {
        quickAddRequests.sceneChanged(isActive: isActive)
        guard isActive else {
            // Write Today first. The folder accepts lists only for the owner it shows.
            guard publisher != nil || listsPublisher != nil else { return }
            #if os(iOS)
            Self.flushWidgets(
                system: AppBackgroundSync.backgroundTime(named: "Update widgets"),
                today: { [publisher] in await publisher?.publishPending() },
                lists: { [listsPublisher] in await listsPublisher?.publishPending() })
            #else
            Task { [publisher, listsPublisher] in
                await publisher?.publishPending()
                await listsPublisher?.publishPending()
            }
            #endif
            return
        }
        retryWidgetState()
        shareCapture?.refresh()
        Task { await takeIn() }
    }

    #if os(iOS)
    /// Ask for time before leaving the main actor. Both publishers can hold the shared
    /// folder's lock, even when there are no edits for the sync flush to send.
    @discardableResult
    static func flushWidgets(
        system: BackgroundFlush.System,
        today: @escaping @MainActor @Sendable () async -> Void,
        lists: @escaping @MainActor @Sendable () async -> Void
    ) -> BackgroundFlush {
        let flush = BackgroundFlush(
            system: system, mayRun: { true }, prepare: today, hasPendingChanges: { true },
            flush: lists, cancel: {})
        flush.start()
        return flush
    }
    #endif

    /// A write of the widgets' Today state that failed is tried again (audit 6): the open
    /// account's latest list, or the signed-out state while no account's list is published.
    /// Nothing, and no reload, when no write failed.
    private func retryWidgetState() {
        cleanup?.retryPending()
        if let publisher {
            Task { await publisher.retryPending() }
        }
    }

    /// Takes the queued commands into the open account's repository and sends what was
    /// stored, then the shares saved for other accounts into theirs (issue #60). Returns once
    /// they are stored.
    ///
    /// - Parameter sendsChanges: `false` when the caller runs a sync right after (a
    ///   background run, the flush on the way to the background; issue #377).
    func takeIn(sendsChanges: Bool = true) async {
        await takeInForOpenAccount(sendsChanges: sendsChanges)
        // Also ends a run that is on its way, so no other account's database is in use when the
        // session opens it (`prepareForServerChange`).
        await shareCapture?.takeIn(after: lastIntake)
    }

    private func takeInForOpenAccount(sendsChanges: Bool) async {
        guard let intake else { return }
        let report = await intake.takeIn()
        let draft = await intake.shareForReview
        let workspaces = await intake.workspacesForReview
        let earlier = await intake.earlierSaves
        guard self.intake === intake else { return }
        shareReview.show(
            draft, workspaces: workspaces, sealedReport: isTakingInSealedShares ? report : nil, earlier: earlier)
        if report.hasChanges, sendsChanges {
            AppIntentBridge.shared.syncAfterWrite()
        }
    }

    /// Settings may be open in more than one window. Only the intake that presented
    /// this share can replace its file, and only while it belongs to the live account.
    /// - Parameter destination: the Inbox the user picked instead of one that is gone.
    func reviseShare(
        _ original: ExtensionCommand, with draft: SharedTaskDraft, destination: ExtensionCommand.Destination? = nil
    ) async -> Bool {
        guard let intake, followedAccount == original.accountID,
            (try? await intake.reviseShare(original, with: draft, destination: destination)) == true,
            self.intake === intake
        else { return false }
        shareReview.show(nil)
        await takeIn()
        return true
    }

    /// Adds a share that was saved before the account was encrypted, because the user asked for it
    /// (issue #81). The intake checks the account, its lock and the file again.
    func addEarlierShare(
        _ original: ExtensionCommand, with draft: SharedTaskDraft, destination: ExtensionCommand.Destination? = nil
    ) async -> EarlierShareResult {
        guard let intake, isTakingInSealedShares, followedAccount == original.accountID else { return .kept }
        let result = await intake.addEarlierShare(original, with: draft, destination: destination)
        // The user reads why first. Nothing in the list changed.
        if self.intake === intake, !result.needsAttention {
            if result == .added { AppIntentBridge.shared.syncAfterWrite() }
            await takeIn()
        }
        return result
    }

    /// Deletes what was saved before the account was encrypted, after the user confirmed it.
    /// - Returns: `false` when something of it still waits.
    func discardEarlierSaves(_ commands: [ExtensionCommand]) async -> Bool {
        guard let intake, isTakingInSealedShares else { return false }
        let areGone = await intake.discardEarlierSaves(commands)
        if self.intake === intake { await takeIn() }
        return areGone
    }

    /// After a background sync (issue #377): writes the open account's Today list as it is
    /// now, without the publisher's usual wait (the app may be suspended before it). The
    /// publisher compares it with the stored state and reloads the Today widget (its
    /// `onChange`) only when what the widget shows changed, which saves WidgetKit's reload
    /// budget. While no account is open, only a signed-out state whose write failed when the
    /// account closed is written again (audit 6).
    func publishNow() async {
        guard let publisher, let repository else {
            cleanup?.retryPending()
            return
        }
        let listsPublisher = listsPublisher
        guard let ahead = await SharedTodayFeed.current(of: repository) else { return }
        await publisher.publishNow(ahead)
        await listsPublisher?.publishNow()
    }

    /// Shows what a tapped widget asks for (`onOpenURL`); `false` for any other URL.
    ///
    /// A task is opened for the account the widget drew it for (issue #60), and so is the list a
    /// widget is set to (issue #128): only a window of that account shows it; when another account
    /// is open by now the app just comes to the front. A task link without an account (a widget entry of an earlier
    /// build) opens Today: its ID is never looked up (``OpenRequest/widget(_:)``).
    @discardableResult
    static func open(_ url: URL) -> Bool {
        guard let link = ExtensionLink(url: url) else { return false }
        if let (request, owner) = OpenRequest.widget(link) {
            AppIntentBridge.shared.request(request, owner: owner)
        } else {
            QuickAddIntentBridge.shared.requestQuickAdd()
        }
        return true
    }

    /// Today's open tasks as the Today widget counts them now, for the app icon's quick
    /// actions (WP-24, ``HomeScreenQuickAction/todayCount(in:now:calendar:)``): `nil` while
    /// signed out, with nothing open, and before the link started, which it never does on
    /// fixture data. The shared folder is read off the main actor, and only the widget's
    /// completions, never a share (audit R7).
    func todayCount(now: Date = Date()) async -> Int? {
        guard let container else { return nil }
        return await HomeScreenQuickAction.todayCount(in: container, now: now, calendar: .autoupdatingCurrent)
    }

    /// After the widgets' Today state changed (a new list, sign-out, another account).
    private static func reloadWidgets() {
        WidgetCenter.shared.reloadTimelines(ofKind: TodayWidgetConfiguration.kind)
        #if os(iOS)
        // Today's number in the app icon's menu is the widget's (WP-24).
        AppQuickActions.shared.update()
        #endif
    }

    /// Listens for the "queue changed" notification of a widget or the New Task control
    /// while the app runs. Never removed: the link lives as long as the app.
    private func observeQueue() {
        guard !isObserving, container != nil else { return }
        isObserving = true
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(),
            { _, _, _, _, _ in
                Task { @MainActor in
                    await AppExtensionLink.shared.queueChanged()
                }
            },
            AppGroup.queueChangedNotificationName as CFString, nil, .deliverImmediately)
    }

    private func queueChanged() async {
        // The control's intent may run after the app became active (it opens the app first).
        quickAddRequests.check()
        await takeIn()
    }
}
