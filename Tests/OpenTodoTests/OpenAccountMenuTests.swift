#if os(iOS) && targetEnvironment(simulator)
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI
import Testing
import UIKit
@testable import OpenTodo

/// The open account menu of the regular-width layout, scrolled to its end at the largest text size
/// (issue #57). iOS starts it over at its first item when its control is updated. Invented data only.
@Suite("The open account menu keeps its place", .serialized)
@MainActor
struct OpenAccountMenuTests {
    enum Control: CaseIterable {
        /// The sidebar's header, pinned above the lists.
        case header
        /// The same as the first row of the lists, in a short window.
        case headerInShortWindow
        /// The button in the list's bar, as on iPhone.
        case bar
    }

    /// iOS tells every app to read its preferences again now and then, without a new value. A new
    /// count updates the sidebar and the bar.
    @Test("When the preferences are read again and when a count changes", arguments: Control.allCases)
    func keepsPlace(_ control: Control) async throws {
        let shell = try await ShellWindow(control)
        defer { shell.close() }
        let menu = try await shell.openMenu()
        let end = menu.contentSize.height + menu.adjustedContentInset.bottom - menu.bounds.height
        try #require(end > 100, "The menu does not scroll")
        menu.setContentOffset(CGPoint(x: 0, y: end), animated: false)
        try await shell.settle()
        let place = menu.contentOffset
        try #require(place.y > 100, "The menu did not scroll")

        for _ in 1...2 {
            shell.readPreferencesAgain()
            try await shell.settle()
            #expect(shell.openMenuList?.contentOffset == place, "The preferences moved the open menu")
        }
        try await shell.addTask()
        try await shell.settle()
        #expect(shell.openMenuList?.contentOffset == place, "The new count moved the open menu")
    }
}

/// The regular-width layout with two servers, in a real window.
@MainActor
private final class ShellWindow {
    private let window: UIWindow
    private let lists: TaskLists
    private let accounts: AppAccounts
    private let updates: Task<Void, Never>
    private let control: OpenAccountMenuTests.Control
    private var opened: UIControl?

    init(_ control: OpenAccountMenuTests.Control) async throws {
        self.control = control
        let workspaces = [
            Workspace(id: "default", name: "Personal", isDefault: true), Workspace(id: "team", name: "Team"),
        ]
        let session = try SwitchingFixture.session(
            of: ["Alpha", "Beta"].map {
                .init($0, repository: FixtureRepository(projects: [], tasks: [], workspaces: workspaces))
            })
        await session.waitUntilOpened()
        accounts = AppAccounts.make(fixtures: session)
        let lists = TaskLists(repository: accounts.repository)
        self.lists = lists
        updates = Task { await lists.run() }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1024, height: control == .headerInShortWindow ? 600 : 1000)
        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        window.traitOverrides.horizontalSizeClass = .regular
        window.rootViewController = UIHostingController(
            rootView: Shell(lists: lists, showsSidebar: control != .bar)
                .environment(\.serverAccounts, accounts)
                .environment(\.serverNavigation, ServerNavigation())
                .environment(\.shellSheets, ShellSheets())
                .appAccent())
        window.makeKeyAndVisible()
        try await wait("The account control never showed") { lists.workspaces.isVisible && menuButton != nil }
        try await settle()
    }

    func close() {
        updates.cancel()
        opened?.contextMenuInteraction?.dismissMenu()
        window.isHidden = true
        window.rootViewController = nil
    }

    /// Opens the account menu and gives the view that scrolls its items.
    func openMenu() async throws -> UIScrollView {
        let button = try #require(menuButton)
        #expect(isInside(UICollectionViewCell.self, button) == (control == .headerInShortWindow))
        button.performPrimaryAction()
        opened = button
        try await wait("The menu never opened") { (openMenuList?.contentSize.height ?? 0) > 0 }
        try await settle()
        return try #require(openMenuList)
    }

    /// The system's own message to all apps.
    func readPreferencesAgain() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName("com.apple.CFPreferences._domainsChangedExternally" as CFString), nil, nil, true)
    }

    func addTask() async throws {
        let count = lists.counts.badge(for: .inbox)
        _ = try await accounts.repository.create(TaskDraft(title: "Water the beds"))
        try await wait("The task was not counted") { lists.counts.badge(for: .inbox) > count }
    }

    /// The menu's items follow an update with a later turn of the run loop.
    func settle() async throws { try await Task.sleep(for: .milliseconds(600)) }

    /// UIKit shows the menu over the root's view, in the same window.
    var openMenuList: UIScrollView? {
        guard let root = window.rootViewController, root.presentedViewController != nil else { return nil }
        return Self.views(of: UIScrollView.self, in: window).first { !$0.isDescendant(of: root.view) }
    }

    /// The account control: the first menu of the sidebar, or the one in the list's bar.
    private var menuButton: UIControl? {
        Self.views(of: UIControl.self, in: window)
            .filter { button in
                // Not the hidden copy that gives the header its height.
                let center = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: window)
                return button.showsMenuAsPrimaryAction && isInside(UINavigationBar.self, button) == (control == .bar)
                    && window.hitTest(center, with: nil)?.isDescendant(of: button) == true
            }
            .min { $0.convert($0.bounds, to: window).minY < $1.convert($1.bounds, to: window).minY }
    }

    private func isInside(_ kind: UIView.Type, _ view: UIView) -> Bool {
        sequence(first: view, next: \.superview).contains { $0.isKind(of: kind) }
    }

    private func wait(_ problem: Comment, until isReady: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        repeat {
            window.layoutIfNeeded()
            if isReady() { return }
            try await Task.sleep(for: .milliseconds(32))
        } while ContinuousClock.now < deadline
        Issue.record(problem)
        throw CancellationError()
    }

    private static func views<Kind: UIView>(of kind: Kind.Type, in view: UIView) -> [Kind] {
        (view as? Kind).map { [$0] } ?? view.subviews.flatMap { views(of: kind, in: $0) }
    }

    private struct Shell: View {
        let lists: TaskLists
        let showsSidebar: Bool
        @State private var navigation = NavigationState(selection: .today)

        var body: some View {
            WideSidebarLayout(
                lists: lists, navigation: $navigation, account: .placeholder, accessory: nil,
                prefersSidebar: .constant(showsSidebar), onOpenTask: { _ in }
            ) {}
            .keepsAccountMenuContent(for: lists.workspaces)
        }
    }
}
#endif
