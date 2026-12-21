import Foundation
import OpenTodoFeatures
import OpenTodoModel
import Testing
@testable import OpenTodo

/// Which window takes what something outside the windows asks to show (audit F-5): the
/// window the user worked in last, and on the Mac a new one when none is on screen.
/// Invented task IDs only.
@MainActor
struct RequestWindowRoutingTests {
    @Test func outsideATrackedWindowNothingIsPassedOn() {
        #expect(!PassRequestsOn()())
        #expect(PassRequestsOn() == PassRequestsOn())
    }

    @Test func theWindowUsedLastTakesRequests() {
        let windows = RequestWindows()
        let (first, second) = (UUID(), UUID())
        windows.activated(first)
        windows.activated(second)
        #expect(windows.order.front == second)
        windows.activated(first)
        #expect(windows.order.front == first)
        windows.left(first)
        #expect(windows.order.front == second)
    }

    @Test func passingOnFallsBackToTheWindowUsedBefore() {
        let windows = RequestWindows()
        let (first, second) = (UUID(), UUID())
        windows.activated(first)
        windows.activated(second)
        #expect(windows.passOn(from: second))
        #expect(windows.order.front == first)
        #expect(!windows.passOn(from: first))
        #expect(windows.order.front == nil)
    }

    #if os(macOS)
    /// The opener with a pretend screen: `onScreen` says whether a window is on it, and
    /// `opened` counts the windows it asked for.
    private final class Screen {
        var onScreen = false
        var opened = 0
    }

    private func makeOpener(
        _ screen: Screen, router: ReminderTaskRouter, intents: AppIntentBridge
    ) -> MacRequestWindowOpener {
        let opener = MacRequestWindowOpener(router: router, intents: intents, hasWindowOnScreen: { screen.onScreen })
        opener.start { screen.opened += 1 }
        return opener
    }

    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(50))
    }

    @Test func openTodayWithoutAWindowOpensOne() async throws {
        let (screen, router, intents) = (Screen(), ReminderTaskRouter(), AppIntentBridge())
        let opener = makeOpener(screen, router: router, intents: intents)
        intents.request(.today)
        try await settle()
        #expect(screen.opened == 1)
        // The window appears and takes the request.
        screen.onScreen = true
        opener.start { screen.opened += 1 }
        _ = intents.takeOpenRequest(for: .fixtures)
        try await settle()
        #expect(screen.opened == 1)
    }

    @Test func tappedReminderWithoutAWindowOpensOne() async throws {
        let (screen, router, intents) = (Screen(), ReminderTaskRouter(), AppIntentBridge())
        let opener = makeOpener(screen, router: router, intents: intents)
        router.open(TaskRef("task", owner: .fixtures))
        try await settle()
        // A second request before the window is on screen asks for no second window.
        intents.request(.inbox)
        try await settle()
        #expect(screen.opened == 1)
        withExtendedLifetime(opener) {}
    }

    @Test func withAWindowOnScreenNothingOpens() async throws {
        let (screen, router, intents) = (Screen(), ReminderTaskRouter(), AppIntentBridge())
        screen.onScreen = true
        let opener = makeOpener(screen, router: router, intents: intents)
        router.open(TaskRef("task", owner: .fixtures))
        intents.request(.today)
        try await settle()
        #expect(screen.opened == 0)
        withExtendedLifetime(opener) {}
    }
    #endif
}
