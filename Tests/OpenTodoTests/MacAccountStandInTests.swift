#if os(macOS)
import AppKit
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI
import Testing
@testable import OpenTodo

/// What a Mac window's content does while it only stands in for an account whose data is not
/// open yet (issue #54): it takes no request, stores nothing and counts nothing. `AppAccounts`
/// has nobody's empty repository then, and SwiftUI builds the window's content on it.
///
/// Hosts the real shell, with a store of its own in place of scene storage. Every server has the
/// projects "p" and "q" and the task "t" in "p"; only the names differ. The windows are invisible
/// and never take the focus of the Mac the tests run on. Invented data only.
@MainActor
@Suite("What stands in for an account in a Mac window", .serialized)
struct MacAccountStandInTests {
    /// Whose data a window shows.
    fileprivate struct Account {
        let owner: RouteOwner
        let repository: any Repository

        /// Each call is another repository, as after the account was closed and opened again.
        static func server(_ name: String, owner: RouteOwner? = nil) -> Self {
            let created = Date(timeIntervalSince1970: 0)
            return Self(
                owner: owner ?? .account(AccountID(rawValue: name)),
                repository: FixtureRepository(
                    projects: [
                        Project(id: "p", name: "\(name) p", position: 1),
                        Project(id: "q", name: "\(name) q", position: 2),
                    ],
                    tasks: [TaskItem(id: "t", title: "\(name) t", projectID: "p", createdAt: created)]))
        }

        /// What `AppAccounts` shows between two accounts.
        static func standIn() -> Self {
            Self(owner: .demo, repository: FixtureRepository(projects: [], tasks: []))
        }
    }

    /// The list a window keeps, with its owner: restoring it for an account would hide a wrong one.
    fileprivate struct Place: Decodable, Equatable {
        let owner: RouteOwner
        let item: String

        init(_ item: SidebarItem, of account: Account) {
            owner = account.owner
            self.item = item.rawValue
        }
    }

    /// One window: whose content it shows, whether the user works in it, and what it keeps.
    @Observable
    @MainActor
    final class Pane {
        fileprivate var account: Account
        var isActive = false
        @ObservationIgnored let id = UUID()
        @ObservationIgnored let gate: SignInGateModel
        @ObservationIgnored let accounts: AppAccounts?
        @ObservationIgnored private(set) var stored: String
        @ObservationIgnored private(set) var writes = 0
        /// The owners whose content is in the window now.
        @ObservationIgnored fileprivate var shown: Set<RouteOwner> = []

        fileprivate init(_ account: Account, stored: String, gate: SignInGateModel, accounts: AppAccounts? = nil) {
            self.account = account
            self.stored = stored
            self.gate = gate
            self.accounts = accounts
        }

        fileprivate var store: Binding<String> {
            Binding {
                self.stored
            } set: { value in
                self.stored = value
                self.writes += 1
            }
        }

        fileprivate var place: Place? { try? JSONDecoder().decode(Place.self, from: Data(stored.utf8)) }
    }

    /// The app's order of modifiers around a window's content (`RootView`, `AccountWindow`).
    private struct Root: View {
        let pane: Pane
        let windows: RequestWindows
        @State private var inspector = true
        @State private var hidden = false

        var body: some View {
            let account = pane.account
            MacShell(
                repository: account.repository, owner: account.owner, storedSidebar: pane.store,
                showsInspector: $inspector, hidesSidebar: $hidden
            )
            .onAppear { pane.shown.insert(account.owner) }
            .onDisappear { pane.shown.remove(account.owner) }
            .modifier(TracksRequestWindow(windows: windows))
            .environment(\.repository, account.repository)
            .environment(\.routeOwner, account.owner)
            .id(ObjectIdentifier(account.repository as AnyObject))
            .environment(pane.gate)
            .environment(\.serverAccounts, pane.accounts)
            .frame(width: 1_100, height: 700)
            .modifier(RequestWindowHost(windows: windows, window: pane.id))
            .environment(\.appearsActive, pane.isActive)
        }
    }

    // MARK: Hosting

    /// An account is signed in all along, also while another one opens.
    private let signedIn = SignInGateModel.fake(scenario: .accessLogin, account: .placeholder)
    private let signedOut = SignInGateModel.fake(scenario: .accessLogin, account: nil)
    /// Not the app's own windows.
    private let windows = RequestWindows()

    private func makePane(_ account: Account, showing item: SidebarItem) -> Pane {
        Pane(account, stored: item.stored(for: account.owner), gate: signedIn)
    }

    private func open(_ pane: Pane, bridging: NSHostingSceneBridgingOptions) -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1_100, height: 700), styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = NSHostingController(rootView: Root(pane: pane, windows: windows))
        content.sceneBridgingOptions = bridging
        window.contentViewController = content
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        return window
    }

    /// Opens a window for each pane. The test host's own window, which hears the same requests,
    /// takes none meanwhile, and no request is left waiting for it.
    private func withWindows(
        _ panes: [Pane], bridging: NSHostingSceneBridgingOptions = [],
        _ body: (_ windows: [NSWindow]) async throws -> Void
    ) async throws {
        let shared = RequestWindows.shared
        var hostWindows: [UUID] = []
        while let window = shared.order.front {
            hostWindows.append(window)
            shared.left(window)
        }
        let opened = panes.map { open($0, bridging: bridging) }
        defer {
            _ = AppIntentBridge.shared.takeOpenRequest(for: .fixtures)
            _ = AppReminders.shared.router.take(for: .fixtures)
            for window in opened {
                window.close()
                window.contentViewController = nil
            }
            for window in hostWindows.reversed() { shared.activated(window) }
        }
        try #require(await eventually { panes.allSatisfy { $0.shown == [$0.account.owner] } })
        try await body(opened)
    }

    /// Two windows, each on its own project of the same account. The user works in `front`.
    private func withTwoWindows(_ body: (_ front: Pane, _ back: Pane) async throws -> Void) async throws {
        let home = Account.server("Home")
        let (front, back) = (makePane(home, showing: .project("p")), makePane(home, showing: .project("q")))
        try await withWindows([front, back]) { _ in
            // A restored project is stored again once it is open.
            try #require(await eventually { front.writes > 0 && back.writes > 0 })
            try await use(back)
            back.isActive = false
            try await use(front)
            try await body(front, back)
        }
    }

    private func use(_ pane: Pane) async throws {
        pane.isActive = true
        try #require(await eventually { windows.order.front == pane.id })
    }

    /// The account closes in every window, and nothing covers what stands in for the next one.
    private func standIn(in panes: [Pane]) async throws {
        for pane in panes { pane.account = .standIn() }
        try #require(await eventually { panes.allSatisfy { $0.shown == [.demo] } })
    }

    private func eventually(_ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(20)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    /// Long enough for a window to take a request, store its list or count its tasks, if it did.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(300))
    }

    // MARK: Requests

    /// What something outside the windows asks them to show.
    enum Waiting: CaseIterable {
        /// A task of the account that is opening: a widget's link or a Spotlight result.
        case link
        /// Open Inbox, which names no account.
        case list
        /// A tapped reminder of one of its tasks. Not next to `link`, which opens the same project.
        case reminder

        @MainActor
        fileprivate func ask(for account: Account) {
            switch self {
            case .link: AppIntentBridge.shared.request(.task("t"), owner: account.owner)
            case .reminder: AppReminders.shared.router.open(TaskRef("t", owner: account.owner))
            case .list: AppIntentBridge.shared.request(.inbox)
            }
        }

        /// Whether no window has taken it yet. Asks a copy, so it stays waiting.
        @MainActor
        fileprivate func isWaiting(for account: Account) -> Bool {
            if self == .reminder { return AppReminders.shared.router.pending != nil }
            var requests = AppIntentBridge.shared.openRequests
            return requests.take(for: account.owner) != nil
        }

        fileprivate var destination: SidebarItem { self == .list ? .inbox : .project("p") }
    }

    @Test(
        "A request waits for the account that is opening, and only the window used last takes it",
        arguments: Waiting.allCases)
    func requestWhileOpening(_ request: Waiting) async throws {
        try await withTwoWindows { front, back in
            try await standIn(in: [front, back])
            let next = Account.server("Work")
            request.ask(for: next)
            try await settle()
            #expect(request.isWaiting(for: next), "What stands in leaves it")

            // The window behind has its content first.
            back.account = next
            let today = Place(.today, of: next)
            try #require(await eventually { back.place == today })
            try await settle()
            #expect(request.isWaiting(for: next), "The window behind leaves it")

            front.account = next
            let asked = Place(request.destination, of: next)
            #expect(try await eventually { front.place == asked })
            #expect(!request.isWaiting(for: next))
            try await settle()
            #expect(front.place == asked)
            #expect(back.place == today)
        }
    }

    // MARK: The window's place

    @Test("Each window keeps its project while its account is closed and opened again")
    func sameAccountOpensAgain() async throws {
        try await withTwoWindows { front, back in
            let home = front.account
            let writes = [front.writes, back.writes]
            try await standIn(in: [front, back])
            try await settle()
            #expect([front.writes, back.writes] == writes, "What stands in stores nothing")

            let again = Account.server("Home")
            for pane in [front, back] { pane.account = again }
            try #require(await eventually { front.writes > writes[0] && back.writes > writes[1] })
            #expect(front.place == Place(.project("p"), of: home))
            #expect(back.place == Place(.project("q"), of: home))
        }
    }

    @Test("A new window that opens while nobody's data shows still has no list of its own")
    func newWindow() async throws {
        let pane = Pane(.standIn(), stored: "", gate: signedIn)
        try await withWindows([pane]) { _ in
            try await settle()
            #expect(pane.stored.isEmpty, "Else the account's start page is skipped")

            let home = Account.server("Home")
            pane.account = home
            #expect(try await eventually { pane.place?.owner == home.owner })
        }
    }

    @Test("Content of an account that is not the open one stores nothing over the open one's place")
    func closedAccount() async throws {
        let accounts = AppAccounts.make(.fixtures)
        let next = SidebarItem.project("p").stored(for: Account.server("Work").owner)
        let closed = Pane(.server("Home"), stored: next, gate: signedIn, accounts: accounts)
        let open = Pane(
            Account(owner: .fixtures, repository: accounts.repository), stored: next, gate: signedIn,
            accounts: accounts)
        try await withWindows([closed, open]) { _ in
            #expect(try await eventually { open.place == Place(.today, of: open.account) })
            try await settle()
            #expect(closed.writes == 0)
            #expect(closed.stored == next)
        }
    }

    // MARK: The title

    @Test("The title names no list of the account that closed, and no tasks are counted for the next")
    func title() async throws {
        let pane = makePane(.server("Home"), showing: .project("p"))
        try await withWindows([pane], bridging: .title) { windows in
            let window = windows[0]
            try #require(await eventually { window.title == "Home p" && !window.subtitle.isEmpty })
            try await standIn(in: [pane])
            #expect(try await eventually { window.title != "Home p" && window.subtitle.isEmpty })
            // Once the empty lists have loaded.
            try await settle()
            #expect(window.title != "Home p")
            #expect(window.subtitle.isEmpty)
        }
    }

    // MARK: The demo and the fixtures

    @Test(
        "The real demo and the fixtures take requests and keep their list",
        arguments: [RouteOwner.demo, .fixtures])
    func ownData(_ owner: RouteOwner) async throws {
        let sample = Account.server("Sample", owner: owner)
        // The demo shows while signed out; the fixtures have a signed-in account's gate.
        let pane = Pane(
            sample, stored: SidebarItem.project("q").stored(for: Account.server("Home").owner),
            gate: owner == .demo ? signedOut : signedIn)
        try await withWindows([pane]) { _ in
            #expect(try await eventually { pane.place == Place(.today, of: sample) })
            try await use(pane)
            for request in Waiting.allCases {
                request.ask(for: sample)
                #expect(try await eventually { pane.place == Place(request.destination, of: sample) })
                #expect(!request.isWaiting(for: sample))
            }
        }
    }

    @Test("Only nobody's data stands in for an account, and only while one is signed in")
    func rule() {
        #expect(RouteOwner.demo.standsInForAccount(of: signedIn))
        // The demo, which people see before they sign in.
        #expect(!RouteOwner.demo.standsInForAccount(of: signedOut))
        #expect(!RouteOwner.demo.standsInForAccount(of: nil))
        #expect(!RouteOwner.fixtures.standsInForAccount(of: signedIn))
        #expect(!Account.server("Home").owner.standsInForAccount(of: signedIn))
    }
}
#endif
