#if os(macOS)
import AppKit
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI
import Testing
@testable import OpenTodo

/// Filters & Labels with the keyboard alone: ↓ highlights a filter or label, Return opens it and
/// ⌘[ goes back to it. The page's list is another one after each step, so the keyboard has to go
/// along. The real page in a window that never comes on screen and takes no focus from the Mac.
@MainActor
@Suite("Mac Filters & Labels keyboard", .serialized)
struct MacFiltersKeyboardTests {
    /// SwiftUI moves the focus only in the key window. This one says it is, without being it.
    private final class KeyWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }

    /// The page as the window's list column shows it, with the keyboard in the list.
    private struct Page: View {
        let lists: TaskLists
        let shown = MacShownTasks()
        var entry: MacListHandover { shown.listHandover }
        @State private var selection: Set<TaskID> = []
        @FocusState private var focus: MacFocus?

        var body: some View {
            FiltersAndLabelsView(
                lists: lists, window: FiltersWindowList(selection: $selection, focus: $focus, shown: shown),
                onOpen: { _ in }
            )
            // Enter through the same asynchronous focus request as View > Filters & Labels.
            // End it before testing Return and Back so only the page can pass focus on.
            .background { HostWindowReader(host: entry.host) }
            .task {
                entry.begin()
                entry.ask(entry.request) {
                    true
                } focusList: {
                    focus = .list
                } unfocusList: {
                    if focus == .list { focus = nil }
                }
            }
            .onChange(of: focus) { _, place in
                entry.ask(entry.focusChanged(to: place)) {
                    true
                } focusList: {
                    focus = .list
                } unfocusList: {
                    if focus == .list { focus = nil }
                }
            }
            .onDisappear { entry.end() }
            .task { await lists.run() }
        }
    }

    @MainActor
    private final class Keyboard {
        let window: KeyWindow
        let entry: MacListHandover

        init(_ view: Page) {
            entry = view.entry
            window = KeyWindow(
                contentRect: CGRect(x: 0, y: 0, width: 700, height: 600), styleMask: [.titled], backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            let content = NSHostingController(rootView: view.frame(width: 700, height: 600))
            content.sceneBridgingOptions = []
            window.contentViewController = content
        }

        func close() {
            window.contentViewController = nil
            window.close()
        }

        /// The list that has the keyboard.
        var list: NSTableView? { window.firstResponder as? NSTableView }

        func press(_ characters: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) throws {
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            if modifiers.contains(.command) {
                #expect(window.performKeyEquivalent(with: event))
            } else {
                window.sendEvent(event)
            }
        }

        func down() throws { try press("\u{F701}", 125, [.function, .numericPad]) }
        func open() throws { try press("\r", 36) }
        func back() throws { try press("[", 33, .command) }

        /// Another list than `old` has the keyboard.
        func nextList(
            after old: NSTableView?, sourceLocation: SourceLocation = #_sourceLocation
        ) async throws -> NSTableView {
            let deadline = ContinuousClock.now + .seconds(10)
            while ContinuousClock.now < deadline {
                if let list, list !== old, list.window === window, list.numberOfRows > 0 {
                    if old == nil {
                        _ = entry.focusChanged(to: .list)
                        entry.end()
                    }
                    return list
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            return try #require(
                nil, "The keyboard is in \(String(describing: window.firstResponder)), not in a list",
                sourceLocation: sourceLocation)
        }
    }

    private func page() -> Page {
        Page(lists: TaskLists(repository: FixtureScenario.sample.makeRepository(language: .english)))
    }

    @Test("Down highlights a filter, Return opens it, and Down selects its first task")
    func opensFilter() async throws {
        let keyboard = Keyboard(page())
        defer { keyboard.close() }
        let overview = try await keyboard.nextList(after: nil)
        #expect(overview.selectedRow == -1)
        try keyboard.down()
        #expect(overview.selectedRow >= 0)
        try keyboard.open()
        let tasks = try await keyboard.nextList(after: overview)
        #expect(tasks.selectedRow == -1)
        try keyboard.down()
        #expect(tasks.selectedRow >= 0)
    }

    @Test("The keyboard is in the list after every change of the page, and Back returns to the same row")
    func staysInList() async throws {
        let keyboard = Keyboard(page())
        defer { keyboard.close() }
        var overview = try await keyboard.nextList(after: nil)
        try keyboard.down()
        try keyboard.down()
        let row = overview.selectedRow
        #expect(row >= 0)
        for _ in 0..<8 {
            try keyboard.open()
            let tasks = try await keyboard.nextList(after: overview)
            try keyboard.back()
            overview = try await keyboard.nextList(after: tasks)
            #expect(overview.selectedRow == row)
        }
    }

    @Test("Return opens nothing without a highlighted row, or with one the search hides")
    func opensOnlyShownRows() {
        let overdue = FiltersDestination.filter(.overdue)
        let label = FiltersDestination.label("errands")
        func target(_ row: FiltersDestination?) -> FiltersDestination? {
            FiltersHighlight(row: .constant(row), shown: [overdue], open: { _ in }).target
        }
        #expect(target(nil) == nil)
        #expect(target(label) == nil)
        #expect(target(overdue) == overdue)
    }
}
#endif
