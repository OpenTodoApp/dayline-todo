#if os(iOS)
import SwiftUI
import Testing
import UIKit
@testable import OpenTodo

/// An open menu in a row of a list while the list is updated (issue #60). Without the row's own
/// host, iOS makes the menu again and it is back at its first item. Invented data only.
@Suite("A list's row with an open menu", .serialized)
@MainActor
struct SteadyMenuRowTests {
    @Test("The list's updates leave the open menu where it was scrolled to")
    func keepsPlace() async throws {
        let list = try await MenuListWindow()
        defer { list.close() }
        let menu = try await list.openMenu()
        let end = menu.contentSize.height - menu.bounds.height
        try #require(end > 100, "The menu does not scroll")
        menu.setContentOffset(CGPoint(x: 0, y: end), animated: false)
        try await list.settle()
        let place = menu.contentOffset
        try #require(place.y > 100, "The menu did not scroll")

        for update in 1...3 {
            let drawn = list.log.otherRow
            list.model.updates = update
            try await list.wait("The list was not updated") { list.log.otherRow > drawn }
            try await list.settle()
            #expect(list.openMenuList?.contentOffset == place, "Update \(update) moved the open menu")
        }
    }

    @Test("What the list passes on reaches the row once the menu is closed")
    func catchesUp() async throws {
        let list = try await MenuListWindow()
        defer { list.close() }
        _ = try await list.openMenu()
        #expect(list.log.menuRow.values.allSatisfy { $0 == 0 })
        list.model.updates = 7
        try await list.wait("The list was not updated") { list.log.otherRow == 7 }
        try await list.settle()
        #expect(list.log.menuRow.values.contains(0), "The open menu was updated")

        try await list.closeMenu()
        try await list.wait("The row never caught up") {
            list.log.menuRow.values.allSatisfy { $0 == 7 }
        }
    }

    @Test("The row has the height that it has without a host")
    func height() async throws {
        let list = try await MenuListWindow()
        defer { list.close() }
        let heights = list.rowHeights
        try #require(heights.count >= 2)
        #expect(heights[0] == heights[1])
    }
}

extension EnvironmentValues {
    /// Something that the list passes on to its rows.
    @Entry fileprivate var listUpdates = 0
}

@Observable
@MainActor
private final class MenuListModel {
    var updates = 0
}

/// What the rows showed last.
@MainActor
private final class MenuListLog {
    /// The row with the host has a hidden copy, which gives it its height.
    var menuRow: [UUID: Int] = [:]
    var otherRow = 0
}

private struct MenuList: View {
    let model: MenuListModel
    let log: MenuListLog

    var body: some View {
        List {
            SteadyMenuRow { MenuRow { log.menuRow[$0] = $1 } }
            MenuRow { log.otherRow = $1 }
        }
        .listStyle(.insetGrouped)
        .environment(\.listUpdates, model.updates)
    }
}

private struct MenuRow: View {
    @Environment(\.listUpdates) private var updates
    @State private var id = UUID()
    let onDraw: (UUID, Int) -> Void

    var body: some View {
        let _ = onDraw(id, updates)
        Menu {
            ForEach(0..<4, id: \.self) { server in
                Section(String("Server \(server)")) {
                    ForEach(0..<3, id: \.self) { item in
                        let name = Text(verbatim: "Workspace \(item) on Server \(server)")
                        Button {
                        } label: {
                            // As in the switcher. Without an image this list leaves the menu alone.
                            if server == 0, item == 0 {
                                Label { name } icon: { Image(systemName: "checkmark") }
                            } else {
                                name
                            }
                            Text(verbatim: "1 in Inbox · 0 today")
                        }
                    }
                }
            }
        } label: {
            Label(String("Server"), systemImage: "server.rack").frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The list in a real window.
@MainActor
private final class MenuListWindow {
    let model = MenuListModel()
    let log = MenuListLog()
    private let window: UIWindow
    private var opened: UIButton?

    init() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        window.rootViewController = UIHostingController(rootView: MenuList(model: model, log: log))
        window.makeKeyAndVisible()
        try await wait("The list never showed its menus") { menuButton != nil && rowHeights.count >= 2 }
    }

    func close() {
        opened?.contextMenuInteraction?.dismissMenu()
        window.isHidden = true
        window.rootViewController = nil
    }

    /// Opens the first row's menu and gives the view that scrolls its items.
    func openMenu() async throws -> UIScrollView {
        let button = try #require(menuButton)
        button.performPrimaryAction()
        opened = button
        try await wait("The menu never opened") { (openMenuList?.contentSize.height ?? 0) > 0 }
        try await settle()
        return try #require(openMenuList)
    }

    func closeMenu() async throws {
        try #require(opened?.contextMenuInteraction).dismissMenu()
        try await wait("The menu never closed") { window.rootViewController?.presentedViewController == nil }
    }

    /// The menu's items follow an update with a later turn of the run loop.
    func settle() async throws { try await Task.sleep(for: .milliseconds(600)) }

    func wait(_ problem: Comment, until isReady: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            window.layoutIfNeeded()
            if isReady() { return }
            try await Task.sleep(for: .milliseconds(32))
        } while ContinuousClock.now < deadline
        Issue.record(problem)
        throw CancellationError()
    }

    /// UIKit shows the menu over the root's view, in the same window.
    var openMenuList: UIScrollView? {
        guard let root = window.rootViewController, root.presentedViewController != nil else { return nil }
        return Self.views(of: UIScrollView.self, in: window).first { !$0.isDescendant(of: root.view) }
    }

    var rowHeights: [CGFloat] {
        Self.views(of: UICollectionViewCell.self, in: window)
            .sorted { $0.frame.minY < $1.frame.minY }
            .map(\.frame.height)
    }

    /// The first row's button: the one that a touch reaches, not that of the hidden copy.
    private var menuButton: UIButton? {
        Self.views(of: UIButton.self, in: window)
            .filter { button in
                let center = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: window)
                return button.showsMenuAsPrimaryAction
                    && window.hitTest(center, with: nil)?.isDescendant(of: button) == true
            }
            .min { $0.convert($0.bounds, to: window).minY < $1.convert($1.bounds, to: window).minY }
    }

    private static func views<Kind: UIView>(of kind: Kind.Type, in view: UIView) -> [Kind] {
        (view as? Kind).map { [$0] } ?? view.subviews.flatMap { views(of: kind, in: $0) }
    }
}
#endif
