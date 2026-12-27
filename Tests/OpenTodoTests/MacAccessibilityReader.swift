#if os(macOS)
import AppKit
import SwiftUI

/// What VoiceOver, Voice Control and XCUITest get from a SwiftUI view, and how it looks, read
/// from a window that never comes on screen. So a test covers the real view, not the texts it
/// is made of, and takes no focus from the Mac it runs on.
@MainActor
final class MacAccessibilityReader {
    struct Element: Equatable {
        let identifier: String
        let isEnabled: Bool
        let role: String
        /// The label; of a menu button, whose label is its title, the title.
        let label: String
        let value: String
        /// Its list row in ``bitmap()``, in points from the top left corner; `nil` outside a list.
        let row: CGRect?
        /// Where it is itself, in the same points.
        let frame: CGRect
    }

    let window: NSWindow
    private let content: NSViewController

    /// - Parameter hasToolbar: As a main window of the app: the view reaches up under the title bar and
    ///   fills its toolbar. Otherwise it has a plain window below the title bar, and no toolbar.
    init(size: CGSize, hasToolbar: Bool = false, _ view: some View) {
        // Without it SwiftUI builds no accessibility elements. It is what a client of the
        // accessibility API sets on the app it reads.
        _ = NSApplication.shared.perform(
            NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
        window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: hasToolbar
                ? [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView] : [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        let content = NSHostingController(
            rootView: view.frame(width: hasToolbar ? nil : size.width, height: hasToolbar ? nil : size.height))
        content.sceneBridgingOptions = hasToolbar ? .all : []
        if hasToolbar {
            window.toolbarStyle = .unified
            content.sizingOptions = []
        }
        self.content = content
        window.contentViewController = content
        window.setContentSize(size)
    }

    func close() {
        window.contentViewController = nil
        window.close()
    }

    /// Every element with an identifier, from top to bottom as the view lists them.
    var elements: [Element] {
        content.view.layoutSubtreeIfNeeded()
        var found: [Element] = []
        visit(content.view) { object, row in
            let identifier = string("accessibilityIdentifier", of: object)
            guard !identifier.isEmpty else { return }
            let label = string("accessibilityLabel", of: object)
            found.append(
                Element(
                    identifier: identifier,
                    isEnabled: isEnabled(object),
                    role: string("accessibilityRole", of: object),
                    label: label.isEmpty ? string("accessibilityTitle", of: object) : label,
                    value: string("accessibilityValue", of: object), row: row, frame: frame(ofElement: object)))
        }
        return found
    }

    func element(_ identifier: String) -> Element? { elements.first { $0.identifier == identifier } }

    /// The element itself: a view that SwiftUI only updates keeps it, another view has one of its own.
    func object(_ identifier: String) -> NSObject? {
        content.view.layoutSubtreeIfNeeded()
        var found: NSObject?
        visit(content.view) { object, _ in
            if found == nil, string("accessibilityIdentifier", of: object) == identifier { found = object }
        }
        return found
    }

    /// Opens every closed row of the list, such as a project with sub-projects.
    func expandRows() {
        guard let outline = table(in: content.view) as? NSOutlineView else { return }
        for row in (0..<outline.numberOfRows).reversed() {
            let item = outline.item(atRow: row)
            if outline.isExpandable(item), !outline.isItemExpanded(item) { outline.expandItem(item) }
        }
    }

    /// Selects a row of the first list, as a click on it does.
    func selectRow(_ row: Int) {
        table(in: content.view)?.selectRowIndexes([row], byExtendingSelection: false)
    }

    /// Scrolls the first list to its end, as far as a user can.
    func scrollToEnd() {
        guard let scroll = table(in: content.view)?.enclosingScrollView, let list = scroll.documentView else { return }
        let clip = scroll.contentView
        let end = list.frame.height + scroll.contentInsets.bottom - clip.bounds.height
        clip.scroll(to: CGPoint(x: clip.bounds.minX, y: max(-scroll.contentInsets.top, end)))
        scroll.reflectScrolledClipView(clip)
        content.view.layoutSubtreeIfNeeded()
    }

    /// Chooses an item of a row's context menu, without opening the menu. `false` if it has none
    /// of that name.
    func chooseFromContextMenu(of identifier: String, _ title: String) -> Bool {
        guard let row = element(identifier)?.row else { return false }
        let root = content.view
        let point = CGPoint(x: row.midX, y: root.isFlipped ? row.midY : root.bounds.height - row.midY)
        let place = root.convert(point, to: nil)
        guard
            let click = NSEvent.mouseEvent(
                with: .rightMouseDown, location: place, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        else { return false }
        var view = root.hitTest(root.superview?.convert(place, from: nil) ?? place)
        while let current = view {
            if let menu = current.menu(for: click) {
                menu.update()
                guard let index = menu.items.firstIndex(where: { $0.title == title }) else { return false }
                menu.performActionForItem(at: index)
                return true
            }
            view = current.superview
        }
        return false
    }

    /// Presses a button, as VoiceOver does.
    func press(_ identifier: String) -> Bool {
        var pressed = false
        visit(content.view) { object, _ in
            let press = NSSelectorFromString("accessibilityPerformPress")
            guard !pressed, object.responds(to: press),
                string("accessibilityIdentifier", of: object) == identifier
            else { return }
            _ = object.perform(press)
            pressed = true
        }
        return pressed
    }

    /// The view as drawn now, without the filters of Core Animation. So the effect that covers
    /// rows under a bar is missing, and they look as if they were drawn over it.
    func bitmap() -> NSBitmapImageRep? {
        let view = content.view
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }

    private func frame(of view: NSView) -> CGRect {
        let frame = view.convert(view.bounds, to: content.view)
        guard !content.view.isFlipped else { return frame }
        return CGRect(
            x: frame.minX, y: content.view.bounds.height - frame.maxY, width: frame.width, height: frame.height)
    }

    private func visit(
        _ object: Any, depth: Int = 0, row: CGRect? = nil, _ body: (_ object: NSObject, _ row: CGRect?) -> Void
    ) {
        guard depth < 60, let object = object as? NSObject else { return }
        body(object, row)
        // The rows' own elements are below the row views; the table lists rows without them.
        if let table = object as? NSTableView {
            for row in 0..<table.numberOfRows {
                if let view = table.rowView(atRow: row, makeIfNecessary: true) {
                    visit(view, depth: depth + 1, row: frame(of: view), body)
                }
            }
            return
        }
        let children = NSSelectorFromString("accessibilityChildren")
        guard object.responds(to: children),
            let list = object.perform(children)?.takeUnretainedValue() as? [Any]
        else { return }
        for child in list { visit(child, depth: depth + 1, row: row, body) }
    }

    /// An element's own frame, which it gives in screen coordinates.
    private func frame(ofElement object: NSObject) -> CGRect {
        guard object.responds(to: NSSelectorFromString("accessibilityFrame")),
            let screen = object.value(forKey: "accessibilityFrame") as? CGRect
        else { return .zero }
        let frame = window.convertFromScreen(screen)
        return CGRect(
            x: frame.minX, y: content.view.bounds.height - frame.maxY, width: frame.width, height: frame.height)
    }

    /// SwiftUI's elements answer without conforming to `NSAccessibilityProtocol`.
    private func isEnabled(_ object: NSObject) -> Bool {
        guard object.responds(to: NSSelectorFromString("isAccessibilityEnabled")) else { return true }
        return object.value(forKey: "accessibilityEnabled") as? Bool ?? true
    }

    private func string(_ selector: String, of object: NSObject) -> String {
        let selector = NSSelectorFromString(selector)
        guard object.responds(to: selector), let value = object.perform(selector)?.takeUnretainedValue() else {
            return ""
        }
        return (value as? NSAttributedString)?.string ?? value as? String ?? ""
    }

    private func table(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        return view.subviews.lazy.compactMap { self.table(in: $0) }.first
    }
}
#endif
