#if os(macOS)
import AppKit
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI
import Testing
@testable import OpenTodo

/// Links in two real Mac windows while the account changes under them (issue #54): only the
/// window used last opens one, and only in the account it names. Both servers have the projects
/// "p" and "q" with the tasks "t" and "u"; only the titles differ.
///
/// The links go through the app's `AppIntentBridge`, as a widget's do once the system has
/// delivered them. No URL is opened. The windows are invisible and never take the focus of the
/// Mac the tests run on. Invented data only.
@MainActor
@Suite("Links in two Mac windows across accounts", .serialized)
struct MacWindowLinkTests {
    fileprivate struct Account {
        let owner: RouteOwner
        let repository: FixtureRepository

        init(_ name: String) {
            owner = .account(AccountID(rawValue: name))
            let created = Date(timeIntervalSince1970: 0)
            repository = FixtureRepository(
                projects: [
                    Project(id: "p", name: "\(name) p", position: 1),
                    Project(id: "q", name: "\(name) q", position: 2),
                ],
                tasks: [
                    TaskItem(id: "t", title: "\(name) t", projectID: "p", createdAt: created),
                    TaskItem(id: "u", title: "\(name) u", projectID: "q", createdAt: created),
                ])
        }
    }

    /// The list a window keeps, with the account it belongs to. Restoring it for an account
    /// would hide a wrong owner.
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
        /// `nil` while no account is open: the window has no content then.
        fileprivate var account: Account?
        var isActive = false
        @ObservationIgnored let id = UUID()
        @ObservationIgnored private var stored: String
        @ObservationIgnored fileprivate private(set) var writes = 0
        /// The owners whose content is in the window now.
        @ObservationIgnored fileprivate var shown: Set<RouteOwner> = []

        fileprivate init(_ account: Account, showing item: SidebarItem) {
            self.account = account
            stored = item.stored(for: account.owner)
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

    /// The app's order of modifiers (`AccountWindow`, `RootView`): the content is made again for
    /// each account, and the window's host stays around it.
    private struct Root: View {
        let pane: Pane
        let windows: RequestWindows
        @State private var inspector = true
        @State private var hidden = false

        var body: some View {
            Group {
                if let account = pane.account {
                    MacShell(
                        repository: account.repository, owner: account.owner, storedSidebar: pane.store,
                        showsInspector: $inspector, hidesSidebar: $hidden
                    )
                    .onAppear { pane.shown.insert(account.owner) }
                    .onDisappear { pane.shown.remove(account.owner) }
                    .modifier(TracksRequestWindow(windows: windows))
                    .environment(\.repository, account.repository)
                    .environment(\.routeOwner, account.owner)
                    .id(ObjectIdentifier(account.repository))
                } else {
                    Color.clear
                }
            }
            // Wide enough for the inspector beside the sidebar and the list.
            .frame(width: 1_100, height: 700)
            .modifier(RequestWindowHost(windows: windows, window: pane.id))
            .environment(\.appearsActive, pane.isActive)
        }
    }

    // MARK: Hosting

    /// Not the app's own windows.
    private let windows = RequestWindows()

    private func open(_ pane: Pane) -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1_100, height: 700), styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = NSHostingController(rootView: Root(pane: pane, windows: windows))
        content.sceneBridgingOptions = []
        window.contentViewController = content
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        return window
    }

    /// Two windows, each on its stored project. The user worked in `back` first and is in
    /// `front` now. The test host's own window, which hears the same requests, takes none
    /// meanwhile, and no request is left waiting for it.
    private func withTwoWindows(
        _ front: Pane, _ back: Pane, _ body: (_ front: NSWindow, _ back: NSWindow) async throws -> Void
    ) async throws {
        let shared = RequestWindows.shared
        var hostWindows: [UUID] = []
        while let window = shared.order.front {
            hostWindows.append(window)
            shared.left(window)
        }
        let (frontWindow, backWindow) = (open(front), open(back))
        defer {
            _ = AppIntentBridge.shared.takeOpenRequest(for: .fixtures)
            for window in [frontWindow, backWindow] {
                window.close()
                window.contentViewController = nil
            }
            for window in hostWindows.reversed() { shared.activated(window) }
        }
        // A restored project is stored again once it is open.
        try #require(await eventually { front.writes > 0 && back.writes > 0 })
        back.isActive = true
        try #require(await eventually { windows.order.front == back.id })
        turn(from: back, to: front)
        try #require(await eventually { windows.order.front == front.id })
        try await body(frontWindow, backWindow)
    }

    private func turn(from left: Pane, to next: Pane) {
        left.isActive = false
        next.isActive = true
    }

    private func eventually(_ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(20)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    /// Long enough for a window to open a task it took, if it did.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(200))
    }

    private func link(_ task: TaskID, of account: Account) {
        AppIntentBridge.shared.request(.task(task), owner: account.owner)
    }

    /// Whether a task of `account` still waits for a window. Asks a copy, so it stays waiting.
    private func isLinkWaiting(for account: Account) -> Bool {
        var requests = AppIntentBridge.shared.openRequests
        return requests.take(for: account.owner) != nil
    }

    /// The titles in the window's inspector: the only text in these windows that can be edited.
    private func openTasks(in window: NSWindow) -> Set<String> {
        Set(window.contentView.map(Self.editableTexts) ?? []).subtracting([""])
    }

    private static func editableTexts(in view: NSView) -> [String] {
        var texts = view.subviews.flatMap { editableTexts(in: $0) }
        if let field = view as? NSTextField, field.isEditable { texts.append(field.stringValue) }
        if let field = view as? NSTextView, field.isEditable { texts.append(field.string) }
        return texts
    }

    // MARK: Links

    @Test("A link that comes between two accounts waits, and only the window used last opens its task")
    func linkBetweenAccounts() async throws {
        let (home, work) = (Account("Home"), Account("Work"))
        let (front, back) = (Pane(home, showing: .project("p")), Pane(home, showing: .project("q")))
        try await withTwoWindows(front, back) { frontWindow, backWindow in
            // Settings comes forward, and the account closes in both windows.
            front.isActive = false
            for pane in [front, back] { pane.account = nil }
            try #require(await eventually { front.shown.isEmpty && back.shown.isEmpty })
            link("t", of: work)

            // The window behind has its content first.
            back.account = work
            let today = Place(.today, of: work)
            try #require(await eventually { back.place == today })
            try await settle()
            #expect(isLinkWaiting(for: work), "The window behind leaves it")
            #expect(back.place == today)
            #expect(openTasks(in: backWindow).isEmpty)

            front.account = work
            let project = Place(.project("p"), of: work)
            #expect(try await eventually { front.place == project && openTasks(in: frontWindow) == ["Work t"] })
            #expect(!isLinkWaiting(for: work))
            try await settle()
            #expect(front.place == project)
            #expect(openTasks(in: frontWindow) == ["Work t"])
            #expect(back.place == today)
            #expect(openTasks(in: backWindow).isEmpty)
        }
    }

    @Test("A late link of the account that closed is dropped, though its task's ID exists here")
    func lateLink() async throws {
        let (home, work) = (Account("Home"), Account("Work"))
        let (front, back) = (Pane(home, showing: .project("p")), Pane(home, showing: .project("q")))
        try await withTwoWindows(front, back) { frontWindow, backWindow in
            for pane in [front, back] { pane.account = work }
            let today = Place(.today, of: work)
            try #require(await eventually { front.place == today && back.place == today })

            link("t", of: home)
            #expect(try await eventually { !isLinkWaiting(for: home) }, "It doesn't wait for a switch back")
            try await settle()
            #expect(front.place == today)
            #expect(back.place == today)
            #expect(openTasks(in: frontWindow).isEmpty)
            #expect(openTasks(in: backWindow).isEmpty)

            // The window still takes the open account's next link.
            link("u", of: work)
            let project = Place(.project("q"), of: work)
            #expect(try await eventually { front.place == project && openTasks(in: frontWindow) == ["Work u"] })
            #expect(back.place == today)
            #expect(openTasks(in: backWindow).isEmpty)
        }
    }

    @Test("Links follow the window in use, and a switch there and back opens neither task again")
    func openTasksCloseWithTheirAccount() async throws {
        let (home, work) = (Account("Home"), Account("Work"))
        let (front, back) = (Pane(home, showing: .project("p")), Pane(home, showing: .project("q")))
        try await withTwoWindows(front, back) { frontWindow, backWindow in
            link("t", of: home)
            try #require(await eventually { openTasks(in: frontWindow) == ["Home t"] })
            #expect(openTasks(in: backWindow).isEmpty)

            turn(from: front, to: back)
            try #require(await eventually { windows.order.front == back.id })
            link("u", of: home)
            try #require(await eventually { openTasks(in: backWindow) == ["Home u"] })
            #expect(openTasks(in: frontWindow) == ["Home t"])
            #expect(front.place == Place(.project("p"), of: home))
            #expect(back.place == Place(.project("q"), of: home))

            // Each window has a project and a task open that the next server has too.
            for pane in [front, back] { pane.account = work }
            let today = Place(.today, of: work)
            try #require(await eventually { front.place == today && back.place == today })
            #expect(
                try await eventually { openTasks(in: frontWindow).isEmpty && openTasks(in: backWindow).isEmpty })
            try await settle()
            #expect(front.place == today)
            #expect(back.place == today)

            for pane in [front, back] { pane.account = home }
            try #require(await eventually { front.shown == [home.owner] && back.shown == [home.owner] })
            try await settle()
            for (pane, window) in [(front, frontWindow), (back, backWindow)] {
                #expect(pane.place?.item == SidebarItem.today.rawValue)
                #expect(openTasks(in: window).isEmpty)
            }
        }
    }
}
#endif
