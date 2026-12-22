#if os(macOS)
import AppKit
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI
import Testing
@testable import OpenTodo

/// The list a Mac window shows again after a relaunch or a change of account (issue #54).
/// Both servers have a project "p"; a window opens it only for the account that stored it,
/// and only while that account still has it. Invented data only.
@MainActor
@Suite("Mac window restoration across accounts", .serialized)
struct MacWindowRestorationTests {
    private static let home = RouteOwner.account(AccountID(rawValue: "home"))
    private static let work = RouteOwner.account(AccountID(rawValue: "work"))

    /// A window's scene storage: what it holds, and every value the window wrote into it.
    @MainActor
    private final class Stored {
        private(set) var sidebar: String
        private(set) var written: [String] = []

        init(_ sidebar: String) { self.sidebar = sidebar }

        var binding: Binding<String> {
            Binding {
                self.sidebar
            } set: { value in
                self.sidebar = value
                self.written.append(value)
            }
        }
    }

    /// An AppKit window has no SwiftUI scene to persist these values.
    private struct WindowContent: View {
        let repository: FixtureRepository
        let owner: RouteOwner
        let stored: Stored
        @State private var inspector = true
        @State private var hidden = false

        var body: some View {
            MacShell(
                repository: repository, owner: owner, storedSidebar: stored.binding, showsInspector: $inspector,
                hidesSidebar: $hidden)
        }
    }

    /// One server's data: project "p", unless the account lost access to it, and "q".
    private func server(_ name: String, hasProject: Bool = true) -> FixtureRepository {
        FixtureRepository(
            projects: [Project(id: "q", name: "\(name) Work", position: 2)]
                + (hasProject ? [Project(id: "p", name: "\(name) Home", position: 1)] : []),
            tasks: [])
    }

    private func open(_ repository: FixtureRepository, _ owner: RouteOwner, _ stored: Stored) -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 1_100, height: 700), styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = NSHostingController(rootView: WindowContent(repository: repository, owner: owner, stored: stored))
        content.sceneBridgingOptions = []
        window.contentViewController = content
        window.orderBack(nil)
        return window
    }

    private func close(_ windows: [NSWindow]) {
        for window in windows {
            window.close()
            window.contentViewController = nil
        }
    }

    /// Compare the stored owner as well as the destination, independently of JSON key order.
    /// Calling restoring(_:for:) alone would accept Today even with a missing or wrong owner.
    private struct Selection: Decodable, Equatable {
        let version: Int
        let owner: RouteOwner
        let item: String

        static func read(_ value: String?) throws -> Self {
            let text = try #require(value)
            return try JSONDecoder().decode(Self.self, from: Data(text.utf8))
        }
    }

    /// Opens the window and returns the list it settled on, as stored: every restoration
    /// that opens a project, or gives one up, is written back.
    private func restored(_ sidebar: String, in repository: FixtureRepository, _ owner: RouteOwner) async throws
        -> Selection
    {
        let stored = Stored(sidebar)
        let window = open(repository, owner, stored)
        defer { close([window]) }
        await waitForWrite([stored])
        return try Selection.read(stored.written.last)
    }

    private func waitForWrite(_ stored: [Stored]) async {
        let deadline = ContinuousClock.now + .seconds(10)
        while stored.contains(where: \.written.isEmpty), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func expected(_ item: SidebarItem, _ owner: RouteOwner) -> Selection {
        Selection(version: 1, owner: owner, item: item.rawValue)
    }

    @Test("Two windows with the same project ID on two servers each open their own again")
    func twoWindows() async throws {
        let project = SidebarItem.project("p")
        let (first, second) = (Stored(project.stored(for: Self.home)), Stored(project.stored(for: Self.work)))
        let windows = [open(server("Home"), Self.home, first), open(server("Work"), Self.work, second)]
        defer { close(windows) }
        await waitForWrite([first, second])
        #expect(try Selection.read(first.written.last) == expected(project, Self.home))
        #expect(try Selection.read(second.written.last) == expected(project, Self.work))
    }

    @Test("Another account's or a removed account's project opens Today, though the ID exists here")
    func otherOwner() async throws {
        let stored = SidebarItem.project("p").stored(for: Self.home)
        for owner in [Self.work, .demo] {
            let actual = try await restored(stored, in: server("Work"), owner)
            #expect(actual == expected(.today, owner))
        }
    }

    @Test("A project stored before windows knew their account opens Today")
    func legacy() async throws {
        let actual = try await restored("project:p", in: server("Home"), Self.home)
        #expect(actual == expected(.today, Self.home))
    }

    @Test("A project this account lost access to opens Today and is not stored any more")
    func revoked() async throws {
        let stored = SidebarItem.project("p").stored(for: Self.home)
        let repository = server("Home", hasProject: false)
        let actual = try await restored(stored, in: repository, Self.home)
        #expect(actual == expected(.today, Self.home))
    }
}
#endif
