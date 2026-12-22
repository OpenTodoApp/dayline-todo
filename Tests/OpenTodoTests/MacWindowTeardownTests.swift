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

    @MainActor private final class Probe {
        weak var repository: FixtureRepository?
        weak var hostingView: NSView?
        // The closed AppKit window can outlive its content. Keep it alive explicitly
        // so an action retained by the window cannot accidentally escape this check.
        var window: NSWindow?
        var ran = false
    }

    /// The inactive test app can keep its outer autorelease pool for the entire suite.
    /// Give the window its own pool, including the time AppKit is displaying its content.
    /// Run from a run loop callback, outside the main dispatch queue, so the view's main
    /// actor tasks can run while the window is open.
    @Test("The repository goes with the window, the inspector shown")
    func closedWindowReleasesItsRepository() async throws {
        let probe = Probe()
        await withCheckedContinuation { finished in
            RunLoop.main.perform {
                MainActor.assumeIsolated {
                    showAndCloseWindow(probe)
                    finished.resume()
                }
            }
        }
        #expect(probe.ran, "The window must run its view tasks before it closes")
        // The window's tasks end once their cancellation has run on the main actor.
        let deadline = ContinuousClock.now + .seconds(5)
        while probe.repository != nil || probe.hostingView != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(probe.hostingView == nil)
        #expect(probe.repository == nil)
    }

    private func showAndCloseWindow(_ probe: Probe) {
        autoreleasepool {
            let fixtures = FixtureScenario.sample.makeRepository(language: .english)
            probe.repository = fixtures
            let window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 1_100, height: 700),
                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            probe.window = window
            let content = NSHostingController(
                rootView: WindowContent(repository: fixtures).task { [weak probe] in
                    await Task.yield()
                    probe?.ran = true
                })
            content.sceneBridgingOptions = []
            probe.hostingView = content.view
            window.contentViewController = content
            window.makeKeyAndOrderFront(nil)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.8))
            window.close()
            window.contentViewController = nil
        }
    }
}
#endif
