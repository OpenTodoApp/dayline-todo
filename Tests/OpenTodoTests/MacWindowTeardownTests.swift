#if os(macOS)
import AppKit
import OpenTodoFeatures
import OpenTodoRepository
import SwiftUI
import Testing
@testable import OpenTodo

/// A closed Mac window lets go of its account's data (audit VM-1, the rest from WP-07): the
/// window's task lists hold the repository and with it the database, so a window that stays
/// in memory after it closed keeps them open, also after an account change. Invented data only.
@MainActor
@Suite("A closed Mac window lets go of its data", .serialized)
struct MacWindowTeardownTests {
    /// An AppKit window has no SwiftUI scene to persist these values.
    private struct WindowContent: View {
        let repository: FixtureRepository
        @State private var sidebar = SidebarItem.today.rawValue
        @State private var inspector = true
        @State private var hidden = false

        var body: some View {
            MacShell(
                repository: repository, storedSidebar: $sidebar,
                showsInspector: $inspector, hidesSidebar: $hidden)
        }
    }

    /// The search field's binding was made of closures and outlived the window's views, so it
    /// kept the whole shell.
    ///
    /// The window leaves its toolbar to AppKit (`sceneBridgingOptions`): the test host never
    /// drains the autorelease pool that holds a closed `NSWindow`, and a window kept that way
    /// keeps its toolbar items and their actions too. A real window takes them with it.
    @Test("The repository goes with the window, the inspector shown")
    func closedWindowReleasesItsRepository() async throws {
        weak var repository: FixtureRepository?
        do {
            let fixtures = FixtureScenario.sample.makeRepository(language: .english)
            repository = fixtures
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 1_100, height: 700),
                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let content = NSHostingController(rootView: WindowContent(repository: fixtures))
            content.sceneBridgingOptions = []
            window.contentViewController = content
            // Exercise the key window's focus and resignation path. An inactive window
            // shown with orderFrontRegardless can leave its hosting views in the test
            // host's autorelease pool even after the controller has gone away.
            window.makeKeyAndOrderFront(nil)
            // Long enough for the lists to load and the inspector to appear.
            try await Task.sleep(for: .milliseconds(800))
            window.close()
            window.contentViewController = nil
        }
        // The window's tasks end once their cancellation has run on the main actor.
        let deadline = ContinuousClock.now + .seconds(5)
        while repository != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(repository == nil)
    }
}
#endif
