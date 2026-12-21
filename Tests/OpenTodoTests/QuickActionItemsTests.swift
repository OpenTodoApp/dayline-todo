#if os(iOS)
import Foundation
import OpenTodoFeatures
import OpenTodoModel
import Testing
import UIKit
@testable import OpenTodo

/// The shortcut items the app writes for the menu of its icon (WP-24), as iOS gets them:
/// symbols that exist, the texts in English and German from the built app, and Today's
/// number only when there is one.
@MainActor
@Suite("Home Screen quick action items")
struct QuickActionItemsTests {
    @Test("An unattributed cached count never leaves a restricted session")
    func cachedCount() {
        #expect(AppQuickActions.canShowCount(.legacy))
        #expect(!AppQuickActions.canShowCount(.unknown))
        #expect(!AppQuickActions.canShowCount(.locked("example")))
        #expect(!AppQuickActions.canShowCount(.unlocked("example")))
        #expect(!AppQuickActions.canShowCount(.unencrypted("other")))
    }

    #if DEBUG
    @Test("The app switcher cover stays above sheets without taking keyboard focus")
    func privacyCover() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let cover = ScenePrivacyCover()
        defer { cover.hide() }
        cover.show(in: scene)
        let window = try #require(cover.window)
        #expect(window.windowScene === scene)
        #expect(window.isOpaque && !window.isHidden && !window.isKeyWindow)
        #expect(window.windowLevel > .alert)
        cover.show(in: scene)
        #expect(cover.window === window)
        cover.hide()
        #expect(cover.window == nil && window.isHidden)
    }
    #endif

    /// One language's texts of the built app.
    private static func bundle(_ language: String) throws -> Bundle {
        let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"), "\(language).lproj")
        return try #require(Bundle(path: path))
    }

    @Test("Every symbol is one of the system's", arguments: HomeScreenQuickAction.allCases)
    func symbols(action: HomeScreenQuickAction) {
        #expect(UIImage(systemName: action.symbolName) != nil, "\(action.symbolName)")
    }

    @Test("English and German titles", arguments: [
        (HomeScreenQuickAction.addTask, "Add Task", "Aufgabe hinzufügen"),
        (.today, "Today", "Heute"),
        (.upcoming, "Upcoming", "Demnächst"),
        (.feedback, "Report a Problem", "Problem melden"),
    ])
    func titles(action: HomeScreenQuickAction, english: String, german: String) throws {
        #expect(AppQuickActions.title(action, bundle: try Self.bundle("en")) == english)
        #expect(AppQuickActions.title(action, bundle: try Self.bundle("de")) == german)
    }

    @Test("Today's subtitle is the number of tasks, in English and German")
    func todaySubtitle() throws {
        let (english, german) = (try Self.bundle("en"), try Self.bundle("de"))
        func subtitle(_ count: Int?, _ bundle: Bundle) -> String? {
            AppQuickActions.subtitle(HomeScreenQuickAction.Item(action: .today, count: count), bundle: bundle)
        }
        #expect(subtitle(1, english) == "1 task")
        #expect(subtitle(3, english) == "3 tasks")
        #expect(subtitle(1, german) == "1 Aufgabe")
        #expect(subtitle(3, german) == "3 Aufgaben")
        #expect(subtitle(nil, english) == nil, "Signed out, in the demo or with nothing open")
    }

    @Test("The items iOS gets: their types map back, only Today shows a number")
    func shortcutItems() throws {
        let english = try Self.bundle("en")
        let items = HomeScreenQuickAction.items(todayCount: 2, showsFeedback: true)
            .map { AppQuickActions.shortcutItem($0, bundle: english) }
        #expect(items.map { HomeScreenQuickAction(type: $0.type) } == [.addTask, .today, .upcoming, .feedback])
        #expect(items.map(\.localizedSubtitle) == [nil, "2 tasks", nil, "Opens GitHub in your browser"])
        #expect(items.allSatisfy { $0.icon != nil })
    }

    @Test("An item the app didn't write does nothing")
    func unknownItem() {
        let item = UIApplicationShortcutItem(type: "com.example.other.today", localizedTitle: "Today")
        #expect(!AppQuickActions.shared.perform(item))
    }
}
#endif
