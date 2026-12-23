#if os(iOS)
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI
import Testing
import UIKit
@testable import OpenTodo

/// What two iPad windows restore and open while the account changes under them (issue #54):
/// each window its own place, and a link only in the window in front and in the account it
/// names. Both servers have a project "p" and tasks "t" and "u". Invented data only.
@MainActor
@Suite("iPad windows across accounts", .serialized)
struct PadWindowAccountTests {
    /// Whose data a window shows.
    fileprivate struct Account {
        let owner: RouteOwner
        let repository: any Repository

        /// Each call is another repository, as after the account was closed and opened again.
        static func home() -> Self { Self(owner: .account(AccountID(rawValue: "home")), repository: server("Home")) }
        static func work() -> Self { Self(owner: .account(AccountID(rawValue: "work")), repository: server("Work")) }
        /// What `AppAccounts` shows between two accounts: nobody's empty repository.
        static func standIn() -> Self { Self(owner: .demo, repository: FixtureRepository()) }

        private static func server(_ name: String) -> FixtureRepository {
            FixtureRepository(
                projects: [Project(id: "p", name: "\(name) project")],
                tasks: ["t", "u"].map { id in
                    TaskItem(
                        id: id, title: "\(name) \(id.rawValue)", projectID: "p",
                        createdAt: Date(timeIntervalSince1970: 0))
                })
        }
    }

    /// One window: what the system tells it, and what it keeps for the next launch.
    @Observable
    @MainActor
    final class Pane {
        fileprivate var account: Account
        var isOpen = true
        var phase = ScenePhase.active
        var focused = false
        @ObservationIgnored let id = UUID()
        @ObservationIgnored fileprivate(set) var stored: Data
        @ObservationIgnored fileprivate(set) var writes = 0
        /// The owners whose content has appeared, in order.
        @ObservationIgnored fileprivate var appeared: [RouteOwner] = []

        fileprivate init(_ account: Account, stored: Data = Data()) {
            self.account = account
            self.stored = stored
        }

        fileprivate var store: Binding<Data> {
            Binding {
                self.stored
            } set: { data in
                self.stored = data
                self.writes += 1
            }
        }

        /// What is stored, with its owner: decoding it for an owner would hide a wrong one.
        fileprivate var place: Place? { try? JSONDecoder().decode(Place.self, from: stored) }
    }

    fileprivate struct Place: Decodable {
        let owner: RouteOwner
        let state: NavigationState
    }

    /// The app's order of modifiers around a window's content (`AccountWindow`).
    private struct Root<Content: View>: View {
        let pane: Pane
        let windows: RequestWindows
        let gate: SignInGateModel
        let content: Content

        var body: some View {
            if pane.isOpen {
                let owner = pane.account.owner
                content
                    .onAppear { pane.appeared.append(owner) }
                    .modifier(TracksRequestWindow(windows: windows))
                    .environment(\.repository, pane.account.repository)
                    .environment(\.routeOwner, owner)
                    .id(ObjectIdentifier(pane.account.repository as AnyObject))
                    .environment(gate)
                    .modifier(RequestWindowHost(windows: windows, window: pane.id))
                    .environment(\.scenePhase, pane.phase)
                    .environment(\.appearsActive, pane.focused)
            }
        }
    }

    /// The shell on the pane's store instead of the scene's.
    private struct Shell: View {
        let pane: Pane
        @Environment(\.repository) private var repository
        @Environment(\.routeOwner) private var owner

        var body: some View {
            PhoneShell(repository: repository, owner: owner, navigationStore: pane.store)
        }
    }

    // MARK: Hosting

    /// An account is signed in all along, also while another one opens.
    private let gate = SignInGateModel.forApp()
    /// Not the app's own windows.
    private let windows = RequestWindows()

    private func host(_ content: some View) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: content)
        window.isHidden = false
        return window
    }

    private func open(_ pane: Pane) throws -> UIWindow {
        try host(Root(pane: pane, windows: windows, gate: gate, content: Shell(pane: pane)))
    }

    private func close(_ hosts: [UIWindow]) {
        for host in hosts {
            host.isHidden = true
            host.rootViewController = nil
        }
    }

    private func eventually(_ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    /// Long enough for a window to take a request or to write its place, if it did.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(200))
    }

    /// Runs `body` while the test host's own window, which listens to the same requests, takes
    /// none, and leaves no request waiting for it.
    private func withoutHostWindow(_ body: () async throws -> Void) async throws {
        let shared = RequestWindows.shared
        var hostWindows: [UUID] = []
        while let front = shared.order.front {
            hostWindows.append(front)
            shared.left(front)
        }
        defer {
            _ = AppIntentBridge.shared.takeOpenRequest(for: .fixtures)
            for window in hostWindows.reversed() { shared.activated(window) }
        }
        try await settle()
        try await body()
    }

    private func place(_ selection: Destination, _ path: [ListRoute], of account: Account) throws -> Data {
        let state = NavigationState(selection: selection, paths: [selection: path], searchQuery: "Invented")
        return try #require(state.encoded(for: account.owner))
    }

    /// Two windows of the same account, the first one in use.
    private func openTwo(_ front: Pane, _ back: Pane) async throws -> [UIWindow] {
        let hosts = [try open(front), try open(back)]
        try #require(await eventually { front.writes > 0 && back.writes > 0 })
        front.focused = true
        try #require(await eventually { windows.order.front == front.id })
        return hosts
    }

    // MARK: Restoring

    @Test("Two windows each open their own place again")
    func ownPlaces() async throws {
        let home = Account.home()
        let first = Pane(home, stored: try place(.projects, [.project("p"), .task("t")], of: home))
        let second = Pane(home, stored: try place(.today, [.task("u")], of: home))
        let hosts = try await openTwo(first, second)
        defer { close(hosts) }
        #expect(first.place?.owner == home.owner)
        #expect(first.place?.state.selection == .projects)
        #expect(first.place?.state.path(for: .projects) == [.project("p"), .task("t")])
        #expect(second.place?.owner == home.owner)
        #expect(second.place?.state.selection == .today)
        #expect(second.place?.state.openTask == "u")
    }

    @Test("An immediately available workspace keeps the restored Inbox and drops the other workspace’s task")
    func workspaceAtLaunch() async throws {
        let home = Account(
            owner: .account(AccountID(rawValue: "home")),
            repository: WorkspaceScopedRepository(
                base: FixtureScenario.workspaces.makeRepository(language: .english),
                selection: WorkspaceSelection(account: "home", store: InMemoryWorkspaceChoiceStore())))
        var previous = NavigationState(selection: .inbox).entering("fixture-en-workspace-team")
        previous.setPath([.task("fixture-en-plan-offsite")], for: .inbox)
        let pane = Pane(home, stored: try #require(previous.encoded(for: home.owner)))
        let host = try open(pane)
        defer { close([host]) }
        try #require(await eventually { pane.place?.state.workspace == "fixture-en-workspace-personal" })
        try await settle()
        #expect(pane.place?.owner == home.owner)
        #expect(pane.place?.state.selection == .inbox)
        #expect(pane.place?.state.path(for: .inbox) == [])
        #expect(pane.place?.state.openTask == nil)
    }

    @Test("Another account opens only the lists, though it has the same project and task")
    func otherAccount() async throws {
        let (home, work) = (Account.home(), Account.work())
        let first = Pane(work, stored: try place(.projects, [.project("p"), .task("t")], of: home))
        let second = Pane(work, stored: try place(.today, [.task("u")], of: home))
        let hosts = try await openTwo(first, second)
        defer { close(hosts) }
        for pane in [first, second] {
            let place = try #require(pane.place)
            #expect(place.owner == work.owner)
            #expect(place.state.paths.isEmpty)
            #expect(place.state.searchQuery.isEmpty)
        }
        #expect(first.place?.state.selection == .projects)
    }

    @Test("A window keeps its place while its account is closed and opened again")
    func sameAccountOpensAgain() async throws {
        let home = Account.home()
        let first = Pane(home, stored: try place(.projects, [.project("p"), .task("t")], of: home))
        let second = Pane(home, stored: try place(.today, [.task("u")], of: home))
        let hosts = try await openTwo(first, second)
        defer { close(hosts) }
        let writes = [first.writes, second.writes]
        for pane in [first, second] { pane.account = .standIn() }
        try #require(await eventually { [first, second].allSatisfy { $0.appeared.last == .demo } })
        try await settle()
        #expect([first.writes, second.writes] == writes, "What stands in stores nothing")

        for pane in [first, second] { pane.account = .home() }
        try #require(await eventually { first.writes > writes[0] && second.writes > writes[1] })
        #expect(first.place?.owner == home.owner)
        #expect(first.place?.state.path(for: .projects) == [.project("p"), .task("t")])
        #expect(second.place?.state.openTask == "u")
    }

    @Test("Content of an account that is no longer open stores nothing over the next account's place")
    func closedAccount() async throws {
        let accounts = AppAccounts.make(.fixtures)
        let (home, work) = (Account.home(), Account.work())
        let next = try place(.today, [.task("u")], of: work)
        let closed = Pane(home, stored: next)
        let open = Pane(home, stored: next)
        let hosts = [
            try host(
                Root(pane: closed, windows: windows, gate: gate, content: Shell(pane: closed))
                    .environment(\.serverAccounts, accounts)),
            try host(
                PhoneShell(repository: accounts.repository, navigationStore: open.store)
                    .environment(\.repository, accounts.repository)
                    .environment(\.serverAccounts, accounts)),
        ]
        defer { close(hosts) }
        try #require(await eventually { !closed.appeared.isEmpty && open.writes > 0 })
        try await settle()
        #expect(closed.writes == 0)
        #expect(closed.stored == next)
        #expect(open.place?.owner == .fixtures)
    }

    // MARK: Links

    @Test("A link that comes while its account opens waits, and only the window in front opens it")
    func linkWhileOpening() async throws {
        try await withoutHostWindow {
            let (front, back) = (Pane(.home()), Pane(.home()))
            let hosts = try await openTwo(front, back)
            defer { close(hosts) }
            for pane in [back, front] { pane.account = .standIn() }
            try #require(await eventually { [front, back].allSatisfy { $0.appeared.last == .demo } })
            let work = Account.work()
            AppIntentBridge.shared.request(.task("t"), owner: work.owner)
            try await settle()

            // The window behind is the first one ready.
            back.account = work
            try #require(await eventually { back.place?.owner == work.owner })
            #expect(back.place?.state.openTask == nil)
            front.account = work
            try #require(await eventually { front.place?.state.openTask == "t" })
            // The first split-view layout must not undo the link after accepting it.
            try await settle()
            #expect(front.place?.state.openTask == "t")
            #expect(front.place?.owner == work.owner)
            #expect(back.place?.owner == work.owner)
            #expect(back.place?.state.openTask == nil)
        }
    }

    @Test("A late link of the previous account opens nothing, though the task's ID exists here")
    func linkOfPreviousAccount() async throws {
        try await withoutHostWindow {
            let (home, work) = (Account.home(), Account.work())
            let (front, back) = (Pane(home), Pane(home))
            let hosts = try await openTwo(front, back)
            defer { close(hosts) }
            for pane in [front, back] { pane.account = work }
            try #require(await eventually { [front, back].allSatisfy { $0.place?.owner == work.owner } })
            AppIntentBridge.shared.request(.task("t"), owner: home.owner)
            try await settle()
            #expect(front.place?.state.openTask == nil)
            #expect(back.place?.state.openTask == nil)
            #expect(AppIntentBridge.shared.takeOpenRequest(for: home.owner) == nil, "It doesn't wait for a switch back")

            // The window still takes the next one.
            AppIntentBridge.shared.request(.task("u"), owner: work.owner)
            #expect(try await eventually { front.place?.state.openTask == "u" })
            #expect(back.place?.state.openTask == nil)
        }
    }

    @Test("Links follow the window in use while windows go to the background, come back and close")
    func windowsComeAndGo() async throws {
        try await withoutHostWindow {
            let work = Account.work()
            let (front, back) = (Pane(work), Pane(work))
            let hosts = try await openTwo(front, back)
            defer { close(hosts) }
            @MainActor func link(_ id: TaskID) { AppIntentBridge.shared.request(.task(id), owner: work.owner) }

            front.phase = .background
            link("t")
            #expect(try await eventually { back.place?.state.openTask == "t" })
            #expect(front.place?.state.openTask == nil)

            front.phase = .active
            try #require(await eventually { windows.order.front == front.id })
            link("u")
            #expect(try await eventually { front.place?.state.openTask == "u" })
            #expect(back.place?.state.openTask == "t")

            front.isOpen = false
            try #require(await eventually { windows.order.front == back.id })
            link("u")
            #expect(try await eventually { back.place?.state.openTask == "u" })
        }
    }

    @Test("A task's own window leaves a link for the account that is opening")
    func taskWindowWhileOpening() async throws {
        try await withoutHostWindow {
            let (home, work) = (Account.home(), Account.work())
            let pane = Pane(home)
            let content = TaskWindow(ref: TaskRef("t", owner: home.owner))
            let window = try host(Root(pane: pane, windows: windows, gate: gate, content: content))
            defer { close([window]) }
            try #require(await eventually { windows.order.front == pane.id })
            pane.account = .standIn()
            try #require(await eventually { pane.appeared.last == .demo })
            AppIntentBridge.shared.request(.task("t"), owner: work.owner)
            try await settle()
            #expect(AppIntentBridge.shared.takeOpenRequest(for: work.owner) == .task("t"))
        }
    }

    // MARK: The rule

    @Test("Only nobody's data stands in for an account, and only while one is signed in")
    func standIn() {
        #expect(RouteOwner.demo.standsInForAccount(of: gate))
        // The demo, which people see before they sign in.
        #expect(!RouteOwner.demo.standsInForAccount(of: nil))
        #expect(!RouteOwner.fixtures.standsInForAccount(of: gate))
        #expect(!Account.home().owner.standsInForAccount(of: gate))
    }
}
#endif
