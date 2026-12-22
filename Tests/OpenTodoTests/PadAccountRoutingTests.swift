#if os(iOS)
import SwiftUI
import Testing
import UIKit
@testable import OpenTodo

/// Two visible iPad windows can both be active. A later account read in the back one
/// must not take the next request away from the one the user last worked in (#54).
@MainActor
struct PadAccountRoutingTests {
    @Observable
    @MainActor
    final class Pane {
        let id = UUID()
        var account = "A"
        var phase = ScenePhase.active
        var focused = false
        var takes: [String: Bool] = [:]
    }

    private struct Probe: View {
        let pane: Pane
        let account: String
        @Environment(\.takesRequests) private var takesRequests

        var body: some View {
            Color.clear.onChange(of: takesRequests, initial: true) { pane.takes[account] = takesRequests }
        }
    }

    private struct Root: View {
        let pane: Pane
        let windows: RequestWindows

        var body: some View {
            Probe(pane: pane, account: pane.account)
                .modifier(TracksRequestWindow(windows: windows))
                .id(pane.account)
                .modifier(RequestWindowHost(windows: windows, window: pane.id))
                .environment(\.scenePhase, pane.phase)
                .environment(\.appearsActive, pane.focused)
        }
    }

    private func eventually(_ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @Test("Switching accounts in two active scenes keeps keyboard focus order and background exclusion")
    func accountChange() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let windows = RequestWindows()
        let (front, back) = (Pane(), Pane())
        let hosts = [front, back].map { pane in
            let host = UIWindow(windowScene: scene)
            host.rootViewController = UIHostingController(rootView: Root(pane: pane, windows: windows))
            host.isHidden = false
            return host
        }
        defer {
            for host in hosts {
                host.isHidden = true
                host.rootViewController = nil
            }
        }
        try #require(await eventually { front.takes["A"] != nil && back.takes["A"] != nil })
        front.focused = true
        try #require(await eventually { front.takes["A"] == true && back.takes["A"] == false })
        front.account = "B"
        try #require(await eventually { front.takes["B"] == true })
        back.account = "B"
        try #require(await eventually { back.takes["B"] != nil })
        #expect(windows.order.front == front.id)
        #expect(back.takes["B"] == false)
        #expect(front.takes["B"] == true)

        front.phase = .background
        #expect(try await eventually { back.takes["B"] == true && front.takes["B"] == false })
        back.phase = .inactive
        #expect(try await eventually { back.takes["B"] == false })
    }

    @Test("The keyboard window takes the next link whichever scene resumes last", arguments: [true, false])
    func resumeTogether(focusedFirst: Bool) {
        let windows = RequestWindows()
        let front = UUID()
        let back = UUID()
        let content = UUID()
        let other = UUID()
        windows.appeared(content, in: front)
        windows.appeared(other, in: back)
        for id in focusedFirst ? [front, back] : [back, front] {
            windows.becameActive(id, focused: id == front)
        }
        #expect(windows.takesRequests(content, in: front))
        #expect(!windows.takesRequests(other, in: back))
        windows.focusChanged(in: back, focused: true)
        windows.focusChanged(in: front, focused: false)
        windows.becameActive(front, focused: false)
        #expect(windows.takesRequests(other, in: back))
        windows.left(back)
        #expect(windows.takesRequests(content, in: front))
        windows.becameActive(back, focused: false)
        windows.left(back)
        #expect(windows.order.front == front)
    }
}
#endif
