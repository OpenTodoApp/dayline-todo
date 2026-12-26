import Foundation
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodo

/// Issue #60: Add Task without a project follows Default for New Tasks, whichever account is
/// open. Without a usable default it asks, or says what to set, and stores nothing meanwhile.
/// Two accounts with the same workspace IDs. What the account session answers is made up here
/// (`AccountSessionIntentCaptureTests` has the session). Every bridge is the test's own, never
/// the app's. Invented data in memory only.
@Suite("Add Task follows Default for New Tasks (issue #60)")
@MainActor
struct SiriCaptureDefaultTests {
    /// What the account session and the device say at the moment.
    @MainActor
    private final class State {
        var preference = IntentCaptureDefault.ask
        /// `nil` as with a single account and no default.
        var options: IntentCaptureOptions?
        /// The default each read of the Inboxes was for.
        var readFor: [IntentCaptureDefault] = []
        var fails = false
        /// The Inbox whose server says at the write that it is gone.
        var gone: WorkspaceRef?
        /// B's server does not answer: its task waits on this device and is not in B's data.
        var unconfirmed = false
        /// The titles that wait.
        var waiting: [String] = []
        /// Runs once the Inboxes were read, before the intent goes on.
        var afterReading: (@MainActor () -> Void)?
        var reads = 0
        var deviceLocked = false
        var screenLocked = false
        var inFront = true
        var sessionUnlocked = true
        /// The account that its server has reported as encrypted by now.
        var reported: RouteOwner?
    }

    private let a: Account
    private let b: Account
    private let state = State()
    private let bridge = QuickAddIntentBridge()
    private let favorites = ServerFavorites(store: TransientSidebarStore())

    init() async throws {
        a = try Account("a")
        b = try Account("b")
        // Offline, a write stays in `pendingCommands()`, where the tests look for it.
        await a.base.setOffline(true)
        await b.base.setOffline(true)
        let (state, accounts) = (self.state, [a, b])
        bridge.isDeviceLocked = { state.deviceLocked }
        bridge.isScreenLocked = { state.screenLocked }
        bridge.isInFront = { state.inFront }
        bridge.isReportedAccount = { $0 == state.reported }
        let stored = accounts.map(\.stored)
        favorites.reconcile(accounts: stored)
        favorites.rename(a.stored, to: "Private")
        favorites.rename(b.stored, to: "Work")
        bridge.accountNames = { [favorites] in IntentAccountName(of: $0, among: stored, in: favorites) }
        bridge.capture = IntentCapture(
            options: { _, preference in
                state.reads += 1
                state.readFor.append(preference)
                if state.fails { throw IntentCaptureUnavailable() }
                state.afterReading?()
                return state.options
            },
            preference: { state.preference },
            store: { draft, inbox, target, mayWrite in
                if inbox.id == state.gone { throw IntentCaptureUnavailable(isInboxGone: true) }
                guard !state.fails, mayWrite(), let account = accounts.first(where: { $0.owner == inbox.id.owner })
                else { throw IntentCaptureUnavailable() }
                let isOpen = account.owner == target?.owner
                if state.unconfirmed, !isOpen {
                    state.waiting.append(draft.trimmedTitle)
                    return IntentCaptureReceipt(
                        target: IntentTarget(repository: account.base, owner: account.owner), isWaiting: true)
                }
                var task = TaskItem(draft: draft, id: .generate(), createdAt: Date())
                task.workspaceID = inbox.id.value
                try await account.base.perform(.create(id: .generate(), task: task))
                if isOpen, let target { return IntentCaptureReceipt(target: target) }
                return IntentCaptureReceipt(target: IntentTarget(repository: account.base, owner: account.owner))
            })
        bridge.follow(a.base, owner: a.owner)
        state.options = offer(a.inboxes + b.inboxes)
    }

    // MARK: The default

    @Test("The default in the other account gets the task; the open account gets nothing and is not asked to sync")
    func defaultInClosedAccount() async throws {
        state.preference = .inbox(b.second.id)
        let added = try await add()
        #expect(added.target.owner == b.owner)
        #expect(!added.target.isSame(as: bridge.intentTarget))
        #expect(await created(in: b) == ["w2"])
        #expect(await created(in: a).isEmpty)
        #expect(bridge.intentTarget?.owner == a.owner, "No account was switched")
        #expect(said(added) == "Added “Buy milk” to the Inbox in the “Work” account.")
    }

    @Test("The other account is named only on an unlocked device with Dayline in front")
    func answerNamesNothing() async throws {
        state.preference = .inbox(b.first.id)
        let changes: [@MainActor (State) -> Void] = [
            { $0.inFront = false }, { $0.deviceLocked = true }, { $0.screenLocked = true },
        ]
        for change in changes {
            (state.inFront, state.deviceLocked, state.screenLocked) = (true, false, false)
            change(state)
            // Adding needs no unlocked device, as before. "To the Inbox" would mean the open one.
            #expect(said(try await add()) == "Added “Buy milk”.")
        }
        #expect(await created(in: b) == ["w1", "w1", "w1"])
        #expect(await created(in: a).isEmpty)
    }

    @Test("A task whose Inbox is not confirmed yet waits: the answer calls it neither added nor by its name")
    func waitingTask() async throws {
        let text = "The task is waiting on this device until Dayline can check the Inbox."
        state.unconfirmed = true
        state.preference = .inbox(b.second.id)
        // With a due date, in front and unlocked, where a stored task's answer says the most.
        let due = Due.floating(CalendarDay(year: 2030, month: 3, day: 8), hour: 9)
        let added = try await AddTaskIntent.add("Buy milk", to: nil, due: due, through: bridge)
        #expect(added.isWaiting && added.draft.due == due)
        #expect(added.target.owner == b.owner, "So that account is asked to sync, as before")
        #expect(said(added) == text)
        state.deviceLocked = true
        #expect(said(try await add()) == text)
        closeAll()
        #expect(said(try await add()) == text, "Also while no account is open")
        #expect(state.waiting == ["Buy milk", "Buy milk", "Buy milk"])
        await expectNothingWritten()

        // Once the server answers, the task is added as before.
        (state.unconfirmed, state.deviceLocked) = (false, false)
        let stored = try await add()
        #expect(!stored.isWaiting)
        #expect(said(stored) == "Added “Buy milk” to the Inbox in the “Work” account.")
        #expect(await created(in: b) == ["w2"])
    }

    @Test("The default in the open account is that exact workspace, and the answer stays as it was")
    func defaultInOpenAccount() async throws {
        state.preference = .inbox(a.second.id)
        let added = try await add()
        #expect(added.target.isSame(as: bridge.intentTarget), "So it syncs as before")
        #expect(await created(in: a) == ["w2"])
        #expect(said(added) == "Added “Buy milk” to the Inbox in the “Private” account.")
        #expect(await created(in: b).isEmpty)
    }

    @Test("A project counts, not the default")
    func explicitProject() async throws {
        state.preference = .inbox(b.first.id)
        let added = try await add(to: ProjectRef("p1", owner: a.owner).intentIdentifier)
        #expect(added.draft.projectID == "p1")
        #expect(added.target.owner == a.owner)
        #expect(state.reads == 0)
        await #expect(throws: AddTaskIntentError.projectUnavailable) {
            try await add(to: ProjectRef("p1", owner: b.owner).intentIdentifier)
        }
        #expect(await created(in: b).isEmpty)
        #expect(await created(in: a).count == 1)
    }

    @Test("With a single account and no default the task goes to the open account as before")
    func singleAccount() async throws {
        state.options = nil
        #expect(try await add().target.isSame(as: bridge.intentTarget))
        // The device may be locked, as before.
        state.deviceLocked = true
        #expect(try await add().target.owner == a.owner)
        #expect(await created(in: a) == [nil, nil])
        #expect(await created(in: b).isEmpty)
    }

    @Test("With one account left, a lost default asks, and where nobody can be asked Settings is named")
    func lostDefault() async throws {
        state.options = IntentCaptureOptions(
            openOwner: a.owner, destinations: [.inbox(a.first)], isPartial: false, isSingleAccount: true)
        for preference in [IntentCaptureDefault.lost, .unreadable, .inbox(b.first.id)] {
            state.preference = preference
            state.deviceLocked = false
            await #expect(throws: AddTaskIntentError.noDestinationChosen) { try await add { _ in nil } }
            state.deviceLocked = true
            await #expect(throws: AddTaskIntentError.defaultRequired) {
                try await add { _ in
                    Issue.record("Workspaces were shown on a locked device")
                    return nil
                }
            }
        }
        await expectNothingWritten()
        #expect(
            text(AddTaskIntentError.defaultRequired.localizedStringResource)
                == "The task needs a destination. Set Default for New Tasks in Dayline’s settings, or pick a project.")
        state.deviceLocked = false
        let added = try await add { page in page.rows.first.map { .destination($0.destination) } }
        #expect(added.target.isSame(as: bridge.intentTarget))
        #expect(await created(in: a) == ["w1"])
    }

    @Test("A default that changes while the Inboxes are read counts, not the one before")
    func changedDefault() async throws {
        state.preference = .inbox(a.first.id)
        state.afterReading = { [state, b] in state.preference = .inbox(b.second.id) }
        #expect(try await add().target.owner == b.owner)
        #expect(state.readFor == [.inbox(a.first.id), .inbox(b.second.id)])
        #expect(await created(in: b) == ["w2"])
        #expect(await created(in: a).isEmpty)
    }

    @Test("A default that its server says is gone at the write is asked about, and stores nothing before")
    func goneAtTheWrite() async throws {
        state.preference = .inbox(b.second.id)
        state.gone = b.second.id
        await #expect(throws: AddTaskIntentError.noDestinationChosen) {
            loseSecond(open: true)
            return try await add { _ in nil }
        }
        state.deviceLocked = true
        await #expect(throws: AddTaskIntentError.destinationRequired) {
            loseSecond(open: true)
            return try await add()
        }
        await expectNothingWritten()
        state.deviceLocked = false
        for isOpen in [true, false] {
            if !isOpen { closeAll() }
            loseSecond(open: isOpen)
            var offered: [String] = []
            let added = try await add { page in
                offered += page.rows.map(\.label)
                return page.rows.first { $0.label == "Work · First" }.map { .destination($0.destination) }
            }
            #expect(offered == (isOpen ? ["Private · First", "Private · Second"] : []) + ["Work · First"])
            #expect(added.target.owner == b.owner)
        }
        #expect(await created(in: b) == ["w1", "w1"])
        #expect(await created(in: a).isEmpty)
    }

    // MARK: No account open

    @Test("While no account is open, the default in one that is signed in still gets the task, also locked")
    func nobodyOpenDefault() async throws {
        closeAll()
        state.preference = .inbox(b.second.id)
        state.deviceLocked = true
        let added = try await add()
        #expect(added.target.owner == b.owner && added.isInClosedAccount)
        #expect(said(added) == "Added “Buy milk”.")
        #expect(await created(in: b) == ["w2"])
        #expect(await created(in: a).isEmpty)
        #expect(bridge.intentTarget == nil, "Nothing was opened")
    }

    @Test("Without a usable default and with no account open, the user picks, or hears that nobody is signed in")
    func nobodyOpenQuestion() async throws {
        closeAll()
        for preference in [IntentCaptureDefault.ask, .lost, .unreadable, .inbox(a.first.id)] {
            state.preference = preference
            state.deviceLocked = false
            await #expect(throws: AddTaskIntentError.noDestinationChosen) { try await add { _ in nil } }
            await #expect(throws: TaskIntentError.signedOut) { try await add() }
            state.deviceLocked = true
            await #expect(throws: TaskIntentError.signedOut) {
                try await add { _ in
                    Issue.record("Accounts were shown on a locked device")
                    return nil
                }
            }
        }
        await expectNothingWritten()
        state.deviceLocked = false
        let added = try await add { page in
            page.rows.first { $0.label == "Work · Second" }.map { .destination($0.destination) }
        }
        #expect(added.target.owner == b.owner)
        #expect(await created(in: b) == ["w2"])
    }

    @Test("A project, or an account whose data can't be opened, is never replaced by another account's Inbox")
    func nobodyOpenRefusals() async throws {
        closeAll()
        state.preference = .inbox(b.first.id)
        await #expect(throws: TaskIntentError.signedOut) {
            try await add(to: ProjectRef("p1", owner: b.owner).intentIdentifier)
        }
        // Chosen, but its database can't be opened: only the exact default counts.
        bridge.isAccountDataPending = { true }
        state.preference = .ask
        await #expect(throws: TaskIntentError.accountUnavailable) {
            try await add { _ in
                Issue.record("Another account was offered")
                return nil
            }
        }
        // An account opens while the Inboxes are read.
        bridge.isAccountDataPending = nil
        state.preference = .inbox(b.first.id)
        state.afterReading = { open(a) }
        await #expect(throws: AddTaskIntentError.notSaved) { try await add() }
        await expectNothingWritten()
    }

    // MARK: The question

    @Test("Without a default the user picks among all accounts, by account and workspace")
    func picks() async throws {
        var offered: [String] = []
        let added = try await add { page in
            offered += page.rows.map(\.label)
            return page.rows.first { $0.label == "Work · Second" }.map { .destination($0.destination) }
        }
        #expect(offered == ["Private · First", "Private · Second", "Work · First", "Work · Second"])
        #expect(added.target.owner == b.owner)
        #expect(await created(in: b) == ["w2"])
        #expect(await created(in: a).isEmpty)
    }

    @Test("A default that can't be used is asked about, also when only the open account is left")
    func missingDefault() async throws {
        state.options = offer([a.first], partial: true)
        for preference in [IntentCaptureDefault.inbox(b.first.id), .inbox(a.second.id), .unreadable] {
            state.preference = preference
            var questions = 0
            await #expect(throws: AddTaskIntentError.noDestinationChosen) {
                try await add { _ in
                    questions += 1
                    return nil
                }
            }
            #expect(questions == 1)
        }
        await expectNothingWritten()
    }

    @Test("Where nobody can be asked it says what to set, and names no account", arguments: [0, 1, 2, 3])
    func noQuestion(reason: Int) async throws {
        state.deviceLocked = reason == 1
        state.screenLocked = reason == 2
        state.inFront = reason != 3
        let ask: AddTaskIntent.InboxQuestion = { _ in
            Issue.record("Accounts were shown")
            return nil
        }
        await #expect(throws: AddTaskIntentError.destinationRequired) { try await add(ask: reason == 0 ? nil : ask) }
        await expectNothingWritten()
        #expect(
            text(AddTaskIntentError.destinationRequired.localizedStringResource)
                == "The task needs a destination. Set Default for New Tasks in Combined Lists, or pick a project.")
    }

    @Test("More leads to the next page, and the end of the last one stores nothing")
    func pages() async throws {
        let many = (0..<9).map { IntentInbox(id: WorkspaceRef(WorkspaceID("m\($0)"), owner: b.owner), workspace: nil) }
        state.options = offer(many)
        let added = try await add { page in
            if page.hasMore { return .more }
            return page.rows.first.map { .destination($0.destination) }
        }
        #expect(added.target.owner == b.owner)
        #expect(await created(in: b) == ["m8"])
        await #expect(throws: AddTaskIntentError.noDestinationChosen) { try await add { _ in .more } }
        #expect(await created(in: b).count == 1)
    }

    @Test("A task without a title is refused before anything is read or asked")
    func emptyTitle() async {
        await #expect(throws: AddTaskIntentError.emptyTitle) {
            try await AddTaskIntent.add(" ", to: nil, due: nil, through: bridge) { _ in nil }
        }
        #expect(state.reads == 0)
    }

    // MARK: Access changes

    @Test("Another account opens or the open one closes while the Inboxes are read or asked for: nothing is stored")
    func openAccountChanges() async {
        for destination in [a.first, b.first] {
            state.preference = .inbox(destination.id)
            state.afterReading = { open(b) }
            open(a)
            await #expect(throws: AddTaskIntentError.notSaved) { try await add() }

            state.preference = .ask
            state.afterReading = nil
            open(a)
            await #expect(throws: AddTaskIntentError.notSaved) {
                try await add { _ in
                    bridge.follow(nil)
                    return .destination(.inbox(destination))
                }
            }
        }
        await expectNothingWritten()
    }

    @Test("Inboxes that can't be read, or are gone at the write, store nothing anywhere else")
    func unavailable() async {
        state.preference = .inbox(b.first.id)
        state.fails = true
        await #expect(throws: AddTaskIntentError.notSaved) { try await add() }
        state.fails = false
        state.afterReading = { [state] in state.fails = true }
        await #expect(throws: AddTaskIntentError.notSaved) { try await add() }
        (state.fails, state.afterReading, state.preference) = (false, nil, .ask)
        state.options = offer([], partial: true)
        await #expect(throws: AddTaskIntentError.notSaved) { try await add { _ in nil } }
        await expectNothingWritten()
    }

    @Test("An account reported as encrypted while the question is open or the task is stored is not named after that")
    func reportedMeanwhile() async throws {
        let many = (0..<9).map { IntentInbox(id: WorkspaceRef(WorkspaceID("m\($0)"), owner: b.owner), workspace: nil) }
        state.options = offer(many)
        var pages = 0
        await #expect(throws: AddTaskIntentError.notSaved) {
            try await add { [state, b] _ in
                pages += 1
                state.reported = b.owner
                return .more
            }
        }
        #expect(pages == 1)
        await expectNothingWritten()

        state.reported = nil
        state.preference = .inbox(b.first.id)
        state.options = offer(a.inboxes + b.inboxes)
        let added = try await add()
        #expect(said(added) == "Added “Buy milk” to the Inbox in the “Work” account.")
        state.reported = b.owner
        #expect(said(added) == "Task added.")
        #expect(await created(in: b) == ["w1"], "It stays stored")
        state.preference = .inbox(a.first.id)
        #expect(said(try await add()) == "Added “Buy milk” to the Inbox in the “Private” account.")
    }

    // MARK: A protected account is open

    @Test("An open encrypted account is offered without its name and keeps its own checks")
    func protectedAccountPicked() async throws {
        openProtected()
        var offered: [String] = []
        let added = try await add { page in
            offered += page.rows.map(\.label)
            return .destination(.openProtectedAccount)
        }
        let unnamed = String(localized: "The account open in Dayline", table: "QuickAdd")
        #expect(offered == [unnamed, "Work · First", "Work · Second"])
        #expect(added.target.owner == a.owner)
        #expect(said(added) == "Task added.")
        #expect(await created(in: a) == [nil])

        // It locks while the question is on screen.
        await #expect(throws: TaskIntentError.accountUnavailable) {
            try await add { [state] _ in
                state.sessionUnlocked = false
                return .destination(.openProtectedAccount)
            }
        }
        #expect(await created(in: a).count == 1)
        #expect(await created(in: b).isEmpty)
    }

    @Test("While the open encrypted account is locked, no other account is offered in its place")
    func protectedAccountLocked() async {
        openProtected()
        state.sessionUnlocked = false
        await #expect(throws: TaskIntentError.accountUnavailable) {
            try await add { _ in
                Issue.record("Another account was offered")
                return nil
            }
        }
        await expectNothingWritten()
    }

    @Test("The default in an ordinary account works while an encrypted one is open, locked or not")
    func defaultBesideProtectedAccount() async throws {
        openProtected()
        state.preference = .inbox(b.first.id)
        for unlocked in [true, false] {
            state.sessionUnlocked = unlocked
            #expect(try await add().target.owner == b.owner)
        }
        #expect(await created(in: b) == ["w1", "w1"])
        #expect(await created(in: a).isEmpty)
    }

    @Test("An encrypted account that is the only destination is used as before")
    func onlyProtectedAccount() async throws {
        openProtected()
        state.options = IntentCaptureOptions(
            openOwner: a.owner, destinations: [.openProtectedAccount], isPartial: false)
        let added = try await add()
        #expect(said(added) == "Task added.")
        state.deviceLocked = true
        await #expect(throws: TaskIntentError.accountUnavailable) { try await add() }
        #expect(await created(in: a).count == 1)
    }

    // MARK: - Helpers

    /// An ordinary account with the same project and workspaces as the other's.
    private struct Account {
        let owner: RouteOwner
        let stored: StoredAccount
        let base: FixtureRepository
        let first: IntentInbox
        let second: IntentInbox
        var inboxes: [IntentInbox] { [first, second] }

        init(_ name: String) throws {
            let id = AccountID(rawValue: "account-\(name)")
            let workspaces = [
                Workspace(id: "w1", name: "First", isDefault: true), Workspace(id: "w2", name: "Second"),
            ]
            owner = .account(id)
            stored = StoredAccount(
                id: id,
                account: SignedInAccount(
                    server: try ServerAddress(parsing: "https://\(name).example.com"), connectionMode: .tunnelOnly,
                    accountName: "Alex", userID: "user", encryptionEnabled: false),
                signedInAt: Date(timeIntervalSince1970: 0))
            base = FixtureRepository(
                projects: [Project(id: "p1", name: "Errands")], tasks: [], workspaces: workspaces)
            first = IntentInbox(id: WorkspaceRef("w1", owner: owner), workspace: workspaces[0])
            second = IntentInbox(id: WorkspaceRef("w2", owner: owner), workspace: workspaces[1])
        }
    }

    private func offer(_ inboxes: [IntentInbox], partial: Bool = false) -> IntentCaptureOptions {
        IntentCaptureOptions(
            openOwner: a.owner, destinations: inboxes.map(IntentDestination.inbox), isPartial: partial)
    }

    /// B's second workspace is still there when the Inboxes are read first, as on this device, and
    /// gone from then on, as its server says.
    private func loseSecond(open isOpen: Bool) {
        let inboxes = (isOpen ? a.inboxes : []) + [b.first]
        let openOwner = isOpen ? a.owner : nil
        state.options = IntentCaptureOptions(
            openOwner: openOwner, destinations: (inboxes + [b.second]).map(IntentDestination.inbox), isPartial: false)
        let before = state.reads
        state.afterReading = { [state] in
            guard state.reads > before + 1 else { return }
            state.options = IntentCaptureOptions(
                openOwner: openOwner, destinations: inboxes.map(IntentDestination.inbox), isPartial: false)
        }
    }

    /// The open account signed out; B is still signed in.
    private func closeAll() {
        bridge.follow(nil)
        state.options = IntentCaptureOptions(
            openOwner: nil, destinations: b.inboxes.map(IntentDestination.inbox), isPartial: false)
    }

    private func open(_ account: Account) {
        bridge.follow(account.base, owner: account.owner)
    }

    /// A is encrypted: the policy stays unknown and only the session says that it is unlocked.
    private func openProtected() {
        let state = self.state
        bridge.applyPrivacy(.unknown)
        bridge.isSessionUnlocked = { _ in state.sessionUnlocked }
        state.options = IntentCaptureOptions(
            openOwner: a.owner, destinations: [.openProtectedAccount] + b.inboxes.map(IntentDestination.inbox),
            isPartial: false)
    }

    @discardableResult
    private func add(
        to project: String? = nil, ask: AddTaskIntent.InboxQuestion? = nil
    ) async throws -> AddTaskIntent.Added {
        try await AddTaskIntent.add("Buy milk", to: project, due: nil, through: bridge, ask: ask)
    }

    /// The workspaces of the tasks created in `account`, in order.
    private func created(in account: Account) async -> [WorkspaceID?] {
        await account.base.pendingCommands().compactMap { command -> WorkspaceID?? in
            if case let .create(_, task) = command { .some(task.workspaceID) } else { nil }
        }
    }

    private func expectNothingWritten(sourceLocation: SourceLocation = #_sourceLocation) async {
        for account in [a, b] {
            #expect(await account.base.pendingCommands().isEmpty, sourceLocation: sourceLocation)
        }
    }

    private func said(_ added: AddTaskIntent.Added) -> String {
        text(AddTaskIntent.answer(for: added, through: bridge))
    }

    private func text(_ resource: LocalizedStringResource) -> String {
        var resource = resource
        resource.locale = Locale(identifier: "en_GB")
        return String(localized: resource)
    }
}
