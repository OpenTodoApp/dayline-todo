#if os(macOS)
import AppKit
import OpenTodoCredentials
import OpenTodoExtensionBridge
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI
import Testing
@testable import OpenTodo

/// Requests from outside the windows while the account changes under them (issue #54): the
/// window in front stays the one that takes them, and a task is only ever opened in the
/// account it was asked for in. Both servers have a task "t". Invented data only.
@MainActor
@Suite("Mac routing across accounts", .serialized)
struct MacAccountChangeRoutingTests {
    private let home = RouteOwner.account(AccountID(rawValue: "home"))
    private let work = RouteOwner.account(AccountID(rawValue: "work"))

    /// Not the app's own windows, which the test host may have open.
    private let windows = RequestWindows()

    // MARK: The window in front

    /// What a window shows and whether it is active; what its content was told.
    @Observable
    @MainActor
    final class Scene {
        var account: String?
        var isActive: Bool
        /// Whether each account's content takes requests.
        var takes: [String: Bool] = [:]

        init(account: String, isActive: Bool) {
            self.account = account
            self.isActive = isActive
        }
    }

    private struct Probe: View {
        let account: String
        let scene: Scene
        @Environment(\.takesRequests) private var takesRequests

        var body: some View {
            Color.clear.onChange(of: takesRequests, initial: true) { scene.takes[account] = takesRequests }
        }
    }

    /// The app's order of modifiers: the content is rebuilt for each account, the window's
    /// host stays around it. Without an account the content is gone, as while its database
    /// opens or the sign-in shows.
    private struct Root: View {
        let scene: Scene
        let windows: RequestWindows
        @State private var id = UUID()

        var body: some View {
            Group {
                if let account = scene.account {
                    Probe(account: account, scene: scene)
                        .modifier(TracksRequestWindow(windows: windows))
                        .id(account)
                } else {
                    Color.clear
                }
            }
            .modifier(RequestWindowHost(windows: windows, window: id))
            .environment(\.appearsActive, scene.isActive)
        }
    }

    /// A window that never takes the focus of the computer the tests run on.
    private func open(_ scene: Scene) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Root(scene: scene, windows: windows))
        window.orderBack(nil)
        return window
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @Test("The window used last takes requests after the account was switched in Settings")
    func switchWhileNoWindowIsActive() async {
        let back = Scene(account: "home", isActive: true)
        let front = Scene(account: "home", isActive: false)
        let opened = [open(back), open(front)]
        defer {
            for window in opened { window.close() }
        }
        #expect(await eventually { back.takes["home"] == true && front.takes["home"] == false })
        back.isActive = false
        front.isActive = true
        #expect(await eventually { back.takes["home"] == false && front.takes["home"] == true })

        // Settings comes forward, and the account changes in every window. For a moment
        // there is no content at all.
        front.isActive = false
        for scene in [front, back] { scene.account = nil }
        try? await Task.sleep(for: .milliseconds(100))
        for scene in [front, back] { scene.account = "work" }
        #expect(await eventually { front.takes["work"] == true && back.takes["work"] == false })

        // And back again, the content of the first time long gone.
        for scene in [front, back] { scene.account = "home" }
        front.takes = [:]
        back.takes = [:]
        #expect(await eventually { front.takes["home"] == true && back.takes["home"] == false })
    }

    @Test("Of two contents in one window only the later one takes requests, whichever leaves first")
    func contentThatFadesOut() {
        let (window, other) = (UUID(), UUID())
        let (old, new) = (UUID(), UUID())
        windows.activated(window)
        windows.appeared(old, in: window)
        #expect(windows.takesRequests(old, in: window))
        windows.appeared(new, in: window)
        #expect(!windows.takesRequests(old, in: window))
        #expect(windows.takesRequests(new, in: window))
        windows.disappeared(old, in: window)
        #expect(windows.takesRequests(new, in: window))

        // Not in a window behind, and not once its own window closed.
        windows.activated(other)
        #expect(!windows.takesRequests(new, in: window))
        windows.left(other)
        #expect(windows.takesRequests(new, in: window))
        windows.left(window)
        #expect(!windows.takesRequests(new, in: window))
    }

    /// A pretend screen: whether a window is on it, and how many were asked for.
    @MainActor
    private final class Screen {
        var hasWindow = false
        var opened = 0
    }

    @Test("After a window showed only the sign-in, a later request opens a window again")
    func windowWithoutContent() async {
        let (intents, screen) = (AppIntentBridge(), Screen())
        let opener = MacRequestWindowOpener(
            router: ReminderTaskRouter(), intents: intents, hasWindowOnScreen: { screen.hasWindow })
        opener.start { screen.opened += 1 }
        intents.request(.task("t"), owner: home)
        #expect(await eventually { screen.opened == 1 })
        // It appears with the sign-in: the account was removed. It is closed again.
        screen.hasWindow = true
        opener.start { screen.opened += 1 }
        screen.hasWindow = false
        intents.request(.today)
        #expect(await eventually { screen.opened == 2 })
        // The removed account's request is gone: only the latest one waits.
        #expect(intents.takeOpenRequest(for: work) == .today)
    }

    // MARK: Opening a task

    /// Tasks whose reads end when the test says so.
    @MainActor
    private final class Reads {
        private var waiting: [TaskID: CheckedContinuation<TaskItem?, Never>] = [:]
        var shown: [String] = []

        private func read(_ id: TaskID) async -> TaskItem? {
            await withCheckedContinuation { waiting[id] = $0 }
        }

        func finish(_ id: TaskID, _ title: String?) {
            waiting.removeValue(forKey: id)?.resume(
                returning: title.map { TaskItem(id: id, title: $0, createdAt: Date(timeIntervalSince1970: 0)) })
        }

        /// Asks `opening` for `id` and waits until it is being read.
        func ask(
            _ opening: MacTaskOpening, for id: TaskID, isCurrent: @escaping @MainActor () -> Bool = { true }
        ) async {
            opening.open {
                await self.read(id)
            } isCurrent: {
                isCurrent()
            } show: { task in
                self.shown.append(task?.title ?? "not available")
            }
            while waiting[id] == nil { await Task.yield() }
        }
    }

    /// Long enough for a read that ended to be shown, if it were.
    private func settle() async {
        try? await Task.sleep(for: .milliseconds(50))
    }

    @Test("The latest task wins, also when the one asked for before is read later")
    func latestTaskWins() async {
        let (opening, reads) = (MacTaskOpening(), Reads())
        await reads.ask(opening, for: "t")
        await reads.ask(opening, for: "u")
        reads.finish("u", "Second")
        #expect(await eventually { reads.shown == ["Second"] })
        reads.finish("t", "First")
        await settle()
        #expect(reads.shown == ["Second"])
    }

    @Test("A list chosen meanwhile stays: the task read later is not shown")
    func cancelled() async {
        let (opening, reads) = (MacTaskOpening(), Reads())
        await reads.ask(opening, for: "t")
        opening.cancel()
        reads.finish("t", "Late")
        await settle()
        #expect(reads.shown.isEmpty)
    }

    @Test("The account changed while the task was read: nothing is shown or stored for the next one")
    func accountChangedMeanwhile() async {
        let (opening, reads) = (MacTaskOpening(), Reads())
        let window = Scene(account: "home", isActive: true)
        await reads.ask(opening, for: "t") { window.account == "home" }
        window.account = "work"
        reads.finish("t", "Home's task")
        await settle()
        #expect(reads.shown.isEmpty)
    }

    @Test("A task this account lost access to is shown as not available, once")
    func revokedTask() async {
        let (opening, reads) = (MacTaskOpening(), Reads())
        await reads.ask(opening, for: "t")
        reads.finish("t", nil)
        #expect(await eventually { reads.shown == ["not available"] })
    }

    // MARK: Links

    /// What a window of `owner` shows for a link of a widget, new or old.
    private func shown(_ link: String, by owner: RouteOwner) throws -> OpenRequest? {
        let url = try #require(URL(string: "\(ExtensionLink.scheme)://\(link)"))
        let (request, target) = try #require(ExtensionLink(url: url).flatMap(OpenRequest.widget))
        let bridge = AppIntentBridge()
        bridge.request(request, owner: target)
        let shown = bridge.takeOpenRequest(for: owner)
        #expect(bridge.takeOpenRequest(for: home) == nil, "Taken or dropped, it never waits for another account")
        return shown
    }

    @Test("A widget's task opens only in its own account, also when the ID exists in the open one")
    func ownedLink() throws {
        #expect(try shown("task/t?account=home", by: home) == .task("t"))
        for owner in [work, .demo, .fixtures] {
            #expect(try shown("task/t?account=home", by: owner) == nil)
        }
        // An account named like the demo is not the demo.
        #expect(try shown("task/t?account=demo", by: .demo) == nil)
    }

    @Test("A link that doesn't say whose task it is opens Today, never the task")
    func legacyLink() throws {
        for link in ["task/t", "task/t?account=", "task/t?account=home&account=work"] {
            #expect(try shown(link, by: home) == .today)
            #expect(try shown(link, by: work) == .today)
        }
    }

    @Test("A Spotlight result names its account; one stored without it is not looked up")
    func spotlight() throws {
        let ref = TaskRef("t", owner: home)
        #expect(TaskRef(spotlightIdentifier: ref.spotlightIdentifier) == ref)
        #expect(TaskRef(spotlightIdentifier: "t") == nil)
    }

    @Test("A reminder tapped for an account that is gone is dropped, not kept for its return")
    func reminder() {
        let router = ReminderTaskRouter()
        router.open(TaskRef("t", owner: home))
        #expect(router.take(for: work) == nil)
        #expect(router.take(for: home) == nil)
        router.open(TaskRef("t", owner: home))
        #expect(router.take(for: home) == "t")
    }
}
#endif
