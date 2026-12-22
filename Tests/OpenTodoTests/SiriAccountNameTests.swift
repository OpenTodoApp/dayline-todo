import Foundation
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodo

/// Issue #60: while several accounts are signed in, Add Task says which one it uses, in the
/// project picker and in its answer. Both accounts have a project with the same ID and the
/// same name. The account's name follows the rules for the project's name: a locked device, an
/// encrypted, locked or unknown account and a switch while an intent waits say neither. Every
/// bridge is the test's own, never the app's. Invented data in memory only.
@Suite("Add Task says which account it uses (issue #60)")
@MainActor
struct SiriAccountNameTests {
    private static let due = Due.floating(CalendarDay(year: 2026, month: 12, day: 18), hour: 9, minute: 0)
    /// What must not be said when names are withheld.
    private static let names = ["Errands", "Private", "Work", "Alex", "example.com"]

    private let a: Account
    private let b: Account
    private let bridge = QuickAddIntentBridge()
    private let favorites = ServerFavorites(store: TransientSidebarStore())

    init() async throws {
        a = try Account("a")
        b = try Account("b")
        bridge.isDeviceLocked = { false }
        // Answers name nothing on an iPhone unless Dayline is in front.
        bridge.isInFront = { true }
        // Offline, a write stays in `pendingCommands()`, where the tests look for it.
        await a.base.setOffline(true)
        await b.base.setOffline(true)
        signIn([a, b])
        favorites.rename(a.stored, to: "Private")
        favorites.rename(b.stored, to: "Work")
    }

    // MARK: Named

    @Test("Complete Task shows the account with or without a project, never a server address")
    func completionChoices() async throws {
        let rows = [
            TaskSummary(id: "t1", title: "Lunch", projectName: "Errands"),
            TaskSummary(id: "t2", title: "Lunch"),
        ]
        func subtitles() async -> [String?] {
            let choices = await TaskEntityQuery.choices(from: bridge) { _ in rows }
            return choices.map { $0.displayRepresentation.subtitle.map(Self.text) }
        }
        open(a)
        #expect(await subtitles() == ["Private · Errands", "Private"])
        open(b)
        #expect(await subtitles() == ["Work · Errands", "Work"])
        favorites.rename(b.stored, to: "")
        #expect(await subtitles() == ["Alex · Errands", "Alex"])
        // Only when both use "Alex" does the sidebar append the server's address.
        favorites.rename(a.stored, to: "")
        #expect(await subtitles() == ["Errands", nil])
        signIn([b])
        #expect(await subtitles() == ["Errands", nil])
    }

    @Test("A switch or lock while loading Complete Task choices withholds every row")
    func completionChoiceInterrupted() async throws {
        let rows = [TaskSummary(id: "t1", title: "Lunch", projectName: "Errands")]
        open(a)
        let switched = await TaskEntityQuery.choices(from: bridge) { _ in
            open(b)
            return rows
        }
        #expect(switched.isEmpty)
        let locked = await TaskEntityQuery.choices(from: bridge) { _ in
            bridge.isDeviceLocked = { true }
            return rows
        }
        #expect(locked.isEmpty)
    }

    @Test("Projects of the same name: the picker and the answer say whose it is")
    func sameNameProjects() async throws {
        let when = try #require(ShortcutDue.text(for: Self.due))
        for (account, name) in [(a, "Private"), (b, "Work")] {
            open(account)
            let picked = await ProjectEntityQuery.suggestions(from: bridge)
            #expect(picked.map(\.name) == ["Errands"])
            #expect(picked.map(Self.subtitle) == [name])
            #expect(await ProjectEntityQuery.saved([account.project], from: bridge).map(Self.subtitle) == [name])

            let project = "Added “Buy milk” to Errands in the “\(name)” account"
            #expect(try await answer(to: account.project) == project + ".")
            #expect(try await answer(to: account.project, due: Self.due) == project + " for \(when).")
            let inbox = "Added “Buy milk” to the Inbox in the “\(name)” account"
            #expect(try await answer() == inbox + ".")
            #expect(try await answer(due: Self.due) == inbox + " for \(when).")
        }
        // Each account got its own four.
        for account in [a, b] { #expect(await account.base.pendingCommands().count == 4) }
    }

    @Test("With a single account nothing changes")
    func singleAccount() async throws {
        signIn([a])
        open(a)
        #expect(await ProjectEntityQuery.suggestions(from: bridge).map(Self.subtitle) == [nil])
        #expect(await ProjectEntityQuery.saved([a.project], from: bridge).map(Self.subtitle) == [nil])
        #expect(try await answer(to: a.project) == "Added “Buy milk” to Errands.")
        #expect(try await answer() == "Added “Buy milk” to the Inbox.")
    }

    @Test("A renamed account, and one that stays alone, count at once")
    func changedAccounts() async throws {
        open(a)
        favorites.rename(a.stored, to: "Family")
        #expect(try await answer() == "Added “Buy milk” to the Inbox in the “Family” account.")
        signIn([a])
        #expect(try await answer() == "Added “Buy milk” to the Inbox.")
    }

    /// Shortcuts keeps the picker's texts, syncs them through iCloud and shares them.
    @Test("The server's address tells two unnamed accounts apart in the answer, but is not kept with the project")
    func addressIsNotKept() async throws {
        favorites.rename(a.stored, to: "")
        favorites.rename(b.stored, to: "")
        open(a)
        #expect(await ProjectEntityQuery.suggestions(from: bridge).map(Self.subtitle) == [nil])
        #expect(await ProjectEntityQuery.saved([a.project], from: bridge).map(Self.subtitle) == [nil])
        #expect(try await answer() == "Added “Buy milk” to the Inbox in the “Alex · a.example.com” account.")
    }

    // MARK: Refused

    @Test("A shortcut saved for the project of the same name in A stores nothing in B and names neither")
    func staleProject() async throws {
        open(a)
        let picked = try #require(await ProjectEntityQuery.suggestions(from: bridge).first)
        open(b)
        let saved = try #require(await ProjectEntityQuery.saved([picked.id], from: bridge).first)
        #expect(saved.id == picked.id, "Not dropped: Add Task would run without a project")
        expectNoNames([saved])
        await #expect(throws: AddTaskIntentError.projectUnavailable) { try await add(to: saved.id) }
        let refusal = Self.text(AddTaskIntentError.projectUnavailable.localizedStringResource)
        #expect(Self.names.allSatisfy { !refusal.contains($0) })
        for account in [a, b] { #expect(await account.base.pendingCommands().isEmpty) }
    }

    // MARK: Withheld

    @Test("A locked device, and an encrypted, locked, unknown or other account's policy: no name anywhere")
    func withheld() async throws {
        let states: [(locked: Bool, privacy: IntegrationPrivacy)] = [
            (true, .legacy), (false, .unknown), (false, .locked("account-a")), (false, .unlocked("account-a")),
            (false, .unencrypted("account-b")),
        ]
        for state in states {
            bridge.isDeviceLocked = { false }
            bridge.applyPrivacy(.legacy)
            open(a)
            let inbox = try await add()
            let project = try await add(to: a.project)
            let target = inbox.target

            bridge.isDeviceLocked = { state.locked }
            bridge.applyPrivacy(state.privacy)
            #expect(bridge.accountName(of: target) == nil)
            #expect(await ProjectEntityQuery.suggestions(from: bridge).isEmpty)
            expectNoNames(await ProjectEntityQuery.saved([a.project], from: bridge))
            #expect(said(inbox) == "Added “Buy milk” to the Inbox.")
            #expect(said(project) == "Added “Buy milk”.")
        }
    }

    /// `QuickAddIntentBridge.mayNameProject(in:)`: right after locking, an iPhone still says its
    /// data is available.
    @Test("While Dayline is not in front of an iPhone, the answer names no account; the picker still does")
    func inBackground() async throws {
        bridge.isInFront = { false }
        open(a)
        #expect(try await answer(to: a.project) == "Added “Buy milk”.")
        #expect(try await answer() == "Added “Buy milk” to the Inbox.")
        #expect(await ProjectEntityQuery.suggestions(from: bridge).map(Self.subtitle) == ["Private"])
    }

    @Test("An encrypted account, or one not known to be unencrypted, is not named beside an ordinary one")
    func encryptedAccount() async throws {
        for encrypted: Bool? in [true, nil] {
            let account = try Account("a", encrypted: encrypted)
            signIn([account, b])
            open(account)
            #expect(await ProjectEntityQuery.suggestions(from: bridge).map(Self.subtitle) == [nil])
            #expect(try await answer() == "Added “Buy milk” to the Inbox.")
        }
    }

    // MARK: Changes while an intent waits

    @Test("B opens, the account locks or the device locks while A's projects are read: no name of either")
    func changeDuringLookup() async throws {
        let changes: [@MainActor () -> Void] = [
            { open(b) },
            { bridge.applyPrivacy(.locked("account-a")) },
            { bridge.isDeviceLocked = { true } },
        ]
        for change in changes {
            func openInterrupted() {
                bridge.isDeviceLocked = { false }
                bridge.applyPrivacy(.legacy)
                bridge.follow(InterruptedRepository(a.base, change), owner: a.owner)
            }
            openInterrupted()
            #expect(await ProjectEntityQuery.suggestions(from: bridge).isEmpty)
            openInterrupted()
            let saved = await ProjectEntityQuery.saved([a.project], from: bridge)
            #expect(saved.map(\.id) == [a.project])
            expectNoNames(saved)
        }
    }

    @Test("B opens while the account's data is awaited: nothing is stored, listed or named")
    func switchWhileWaiting() async throws {
        open(a)
        bridge.waitForAccount = { open(b) }
        #expect(await ProjectEntityQuery.suggestions(from: bridge).isEmpty)
        open(a)
        expectNoNames(await ProjectEntityQuery.saved([a.project], from: bridge))
        open(a)
        await #expect(throws: TaskIntentError.accountUnavailable) { try await add(to: a.project) }
        for account in [a, b] { #expect(await account.base.pendingCommands().isEmpty) }
    }

    @Test("Once B is open, the answer to a task added in A names neither account")
    func answerAfterSwitch() async throws {
        open(a)
        let inbox = try await add()
        let project = try await add(to: a.project)
        open(b)
        #expect(said(inbox) == "Added “Buy milk”.")
        #expect(said(project) == "Added “Buy milk”.")
    }

    // MARK: - Helpers

    /// An account of the same user, with the same project as the other's.
    private struct Account {
        let owner: RouteOwner
        let stored: StoredAccount
        let base = FixtureRepository(projects: [Project(id: "p1", name: "Errands")], tasks: [])
        let project: String

        init(_ name: String, encrypted: Bool? = false) throws {
            let id = AccountID(rawValue: "account-\(name)")
            owner = .account(id)
            stored = StoredAccount(
                id: id,
                account: SignedInAccount(
                    server: try ServerAddress(parsing: "https://\(name).example.com"), connectionMode: .tunnelOnly,
                    accountName: "Alex", userID: "user", encryptionEnabled: encrypted),
                signedInAt: Date(timeIntervalSince1970: 0))
            project = ProjectRef("p1", owner: owner).intentIdentifier
        }
    }

    /// The accounts signed in on the device, as `nameAccounts(of:)` reads them from the session.
    private func signIn(_ accounts: [Account]) {
        let stored = accounts.map(\.stored)
        favorites.reconcile(accounts: stored)
        bridge.accountNames = { [favorites] in IntentAccountName(of: $0, among: stored, in: favorites) }
    }

    private func open(_ account: Account) {
        bridge.follow(account.base, owner: account.owner)
    }

    @discardableResult
    private func add(to project: String? = nil, due: Due? = nil) async throws -> AddTaskIntent.Added {
        try await AddTaskIntent.add("Buy milk", to: project, due: due, through: bridge)
    }

    private func answer(to project: String? = nil, due: Due? = nil) async throws -> String {
        said(try await add(to: project, due: due))
    }

    private func said(_ added: AddTaskIntent.Added) -> String {
        Self.text(AddTaskIntent.answer(for: added, through: bridge))
    }

    /// What Shortcuts shows below the project.
    private nonisolated static func subtitle(_ project: ProjectEntity) -> String? {
        project.displayRepresentation.subtitle.map { text($0) }
    }

    private func expectNoNames(_ projects: [ProjectEntity], sourceLocation: SourceLocation = #_sourceLocation) {
        for project in projects {
            let shown = Self.text(project.displayRepresentation.title)
            #expect(Self.names.allSatisfy { !shown.contains($0) }, sourceLocation: sourceLocation)
            #expect(Self.subtitle(project) == nil, sourceLocation: sourceLocation)
        }
    }

    private nonisolated static func text(_ resource: LocalizedStringResource) -> String {
        var resource = resource
        resource.locale = Locale(identifier: "en_GB")
        return String(localized: resource)
    }
}
