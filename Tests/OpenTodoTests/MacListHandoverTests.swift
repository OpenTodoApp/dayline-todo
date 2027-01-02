#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import OpenTodo

/// The keyboard goes from a list that closes to the next one, as after View › Projects
/// (``MacListHandover``), and is never taken from where the user put it. The windows never come on
/// screen and take no focus from the Mac.
@MainActor
@Suite("The keyboard goes from one Mac list to the next", .serialized)
struct MacListHandoverTests {
    /// A window's keyboard, without SwiftUI: what has it, and how often the list was asked for.
    @MainActor
    private final class Keyboard {
        let closing = NSTableView()
        let next = NSTableView()
        let window = NSWindow()
        var responder: NSResponder?
        var asked = 0
        var withdrawn = 0
        /// The ask that reaches the next list; the ones before it are forgotten.
        var answered = Int.max
        var isLoaded = true
        /// The time and the event a click in a field is judged by. Both stand still until a test moves
        /// them: neither a busy Mac nor an event from elsewhere decides who has the keyboard.
        var now = ContinuousClock.now
        var event: TimeInterval? = 1
        /// The handover reads the event at the click, and again as it decides who has the keyboard.
        private(set) var eventReads = 0
        private(set) lazy var handover = MacListHandover(
            responder: { [unowned self] in responder },
            now: { [unowned self] in now },
            event: { [unowned self] in
                eventReads += 1
                return event
            })

        init() {
            window.isReleasedWhenClosed = false
            responder = closing
        }

        /// As the window does it (``MacShell``).
        func requestList() {
            handover.begin()
            ask(handover.request)
        }

        func ask(_ request: MacListHandover.Request?) {
            handover.ask(request) {
                self.isLoaded
            } focusList: {
                self.asked += 1
                if self.asked >= self.answered { self.responder = self.next }
                return true
            } unfocusList: {
                self.withdrawn += 1
            }
        }

        func eventually(_ condition: () -> Bool) async throws -> Bool {
            let deadline = ContinuousClock.now + .seconds(10)
            while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            return condition()
        }

        /// Longer than the pauses between the first asks.
        func settle() async throws { try await Task.sleep(for: .milliseconds(400)) }
    }

    @Test("Return in a list can precede SwiftUI focus, but the sidebar and search keep their keyboard")
    func earlyReturn() {
        let keyboard = Keyboard()
        #expect(keyboard.handover.isInList(nil))
        #expect(!keyboard.handover.isInList(.sidebar))
        keyboard.responder = NSSearchField()
        #expect(!keyboard.handover.isInList(.list))
        #expect(!keyboard.handover.isInList(nil))
        keyboard.responder = keyboard.window
        #expect(!keyboard.handover.isInList(nil))
        #expect(keyboard.handover.isInList(.list))
    }

    @Test("The list is asked for until it has the keyboard, and then no more")
    func asksUntilTheListHasIt() async throws {
        let keyboard = Keyboard()
        keyboard.answered = 3
        keyboard.requestList()
        #expect(keyboard.asked == 0, "Not in the update that changes the list")
        #expect(try await keyboard.eventually { keyboard.responder === keyboard.next })
        try await keyboard.settle()
        #expect(keyboard.asked == 3)
    }

    @Test("The closed list lets go of the keyboard: the next one is asked for at once")
    func closedListLetsGo() async throws {
        let keyboard = Keyboard()
        keyboard.requestList()
        let request = try #require(keyboard.handover.request)
        #expect(try await keyboard.eventually { keyboard.asked > 0 })
        #expect(keyboard.handover.focusChanged(to: .list) == nil)
        #expect(keyboard.handover.focusChanged(to: nil) == request)
        // The next list loses it once more while it appears.
        keyboard.responder = keyboard.next
        #expect(!keyboard.handover.asks(request, isLoaded: true))
        keyboard.responder = keyboard.window
        #expect(keyboard.handover.focusChanged(to: nil) == request)
        #expect(keyboard.handover.asks(request, isLoaded: true))
    }

    @Test("⌘F right after the command: the list is never asked for, not even once")
    func findBeforeTheFirstAsk() async throws {
        let keyboard = Keyboard()
        keyboard.requestList()
        let request = try #require(keyboard.handover.request)
        keyboard.handover.end()
        try await keyboard.settle()
        #expect(keyboard.asked == 0)
        #expect(!keyboard.handover.asks(request, isLoaded: true))
        #expect(keyboard.handover.focusChanged(to: nil) == nil)
    }

    @Test("⌘F while the lists change places: the list is asked for no more")
    func findBetweenTwoAsks() async throws {
        let keyboard = Keyboard()
        keyboard.requestList()
        #expect(try await keyboard.eventually { keyboard.asked > 0 })
        keyboard.handover.end()
        let asked = keyboard.asked
        try await keyboard.settle()
        #expect(keyboard.asked == asked)
    }

    @Test("An unchanged focus value leaves no request to withdraw from a field")
    func unchangedFocus() async throws {
        let keyboard = Keyboard()
        let handover = keyboard.handover
        handover.begin()
        handover.ask(handover.request) {
            true
        } focusList: {
            keyboard.asked += 1
            return false
        } unfocusList: {
            keyboard.withdrawn += 1
        }
        #expect(try await keyboard.eventually { keyboard.asked > 0 })
        keyboard.responder = NSSearchField()
        handover.responderChanged()
        #expect(handover.request == nil)
        #expect(keyboard.withdrawn == 0)
    }

    @Test(
        "A delayed list request cannot undo a field click or override a newer command",
        arguments: [false, true])
    func pendingListAfterClick(newCommand: Bool) async throws {
        let keyboard = Keyboard()
        let page = Page()
        let window = hosted(page)
        defer { close(window) }
        let (field, table) = try await overtakenClick(keyboard, on: page, in: window)
        _ = keyboard.handover.focusChanged(to: .list)
        if newCommand {
            keyboard.handover.begin()
            try await keyboard.settle()
            #expect(window.firstResponder === table)
        } else {
            #expect(try await keyboard.eventually { MacListHandover.responder(in: window) === field })
        }
    }

    /// What comes between SwiftUI telling that the list has the keyboard and the handover's decision.
    enum Interim: Sendable { case almost300ms, exactly300ms, anotherEvent, movedFocus }

    @Test(
        "A field gets the keyboard back for less than 300 ms, in the same event and only from the list",
        arguments: [
            (Interim.almost300ms, true), (.exactly300ms, false), (.anotherEvent, false), (.movedFocus, false),
        ])
    func overtakenClickIsJudged(after interim: Interim, isRestored: Bool) async throws {
        let keyboard = Keyboard()
        let page = Page()
        let window = hosted(page)
        defer { close(window) }
        let (field, _) = try await overtakenClick(keyboard, on: page, in: window)
        _ = keyboard.handover.focusChanged(to: .list)
        switch interim {
        case .almost300ms: keyboard.now += .milliseconds(300) - .nanoseconds(1)
        case .exactly300ms: keyboard.now += .milliseconds(300)
        case .anotherEvent: keyboard.event = 2
        case .movedFocus: try #require(window.makeFirstResponder(nil))
        }
        let holder = window.firstResponder
        #expect(try await keyboard.eventually { keyboard.eventReads > 1 })
        #expect(MacListHandover.responder(in: window) === (isRestored ? field : holder))
    }

    /// The user clicks the field of `page` while `keyboard` asks for the list, and the list still
    /// gets the keyboard. SwiftUI hasn't told `keyboard` yet.
    private func overtakenClick(
        _ keyboard: Keyboard, on page: Page, in window: NSWindow
    ) async throws -> (field: NSTextField, table: NSTableView) {
        let table = try await nextList(in: window, after: nil)
        _ = page.handover.focusChanged(to: .list)
        page.handover.end()
        let field = try #require(textField(in: window.contentView))
        keyboard.requestList()
        #expect(try await keyboard.eventually { keyboard.asked > 0 })
        try #require(window.makeFirstResponder(field))
        try #require(MacListHandover.responder(in: window) === field)
        try #require(!field.isHiddenOrHasHiddenAncestor)
        keyboard.responder = field
        keyboard.handover.responderChanged()
        #expect(keyboard.handover.request == nil)

        // SwiftUI applies the old request after the field has already accepted the click.
        keyboard.responder = table
        try #require(window.makeFirstResponder(table))
        try #require(window.firstResponder === table)
        return (field, table)
    }

    @Test("A click in a field right after an ask SwiftUI hasn't acted on takes the ask back")
    func clickBeforeSwiftUIActs() async throws {
        let keyboard = Keyboard()
        keyboard.requestList()
        #expect(try await keyboard.eventually { keyboard.asked > 0 })
        keyboard.responder = keyboard.window
        keyboard.handover.responderChanged()
        #expect(keyboard.handover.request != nil, "The closed list let go")
        keyboard.responder = NSSearchField()
        keyboard.handover.responderChanged()
        #expect(keyboard.handover.request == nil)
        #expect(keyboard.withdrawn == 1)
        // Once SwiftUI has acted on the ask, there is nothing to take back.
        keyboard.requestList()
        let asked = keyboard.asked
        #expect(try await keyboard.eventually { keyboard.asked > asked })
        #expect(keyboard.handover.focusChanged(to: .list) == nil)
        keyboard.handover.end()
        #expect(keyboard.withdrawn == 1)
    }

    @Test("The user went to the sidebar or the inspector", arguments: [MacFocus.sidebar, .title, .notes, .subtask])
    func userWentOn(place: MacFocus) async throws {
        let keyboard = Keyboard()
        keyboard.requestList()
        #expect(keyboard.handover.focusChanged(to: place) == nil)
        #expect(keyboard.handover.request == nil)
        try await keyboard.settle()
        #expect(keyboard.asked == 0)
    }

    @Test("The user went to a field or button SwiftUI's focus has no name for, before the first ask")
    func userWentToAnotherView() async throws {
        let keyboard = Keyboard()
        keyboard.requestList()
        keyboard.responder = NSButton()
        try await keyboard.settle()
        #expect(keyboard.asked == 0)
        #expect(keyboard.handover.request == nil)
    }

    @Test("A click in the sidebar SwiftUI hasn't told of yet: the list doesn't take the keyboard back")
    func sidebarBeforeSwiftUIKnows() async throws {
        let keyboard = Keyboard()
        let sidebar = NSTableView()
        keyboard.requestList()
        keyboard.responder = sidebar
        try await keyboard.settle()
        #expect(keyboard.asked == 0)
    }

    @Test("A command given in a field takes the keyboard from there")
    func startsInField() async throws {
        let keyboard = Keyboard()
        let field = NSTextField()
        keyboard.responder = field
        keyboard.answered = 2
        keyboard.requestList()
        #expect(try await keyboard.eventually { keyboard.responder === keyboard.next })
    }

    @Test("A list that is still loading is asked for once it is there")
    func waitsForLoading() async throws {
        let keyboard = Keyboard()
        keyboard.isLoaded = false
        keyboard.answered = 1
        keyboard.requestList()
        try await keyboard.settle()
        // The closed list goes meanwhile, which alone asks for nothing.
        keyboard.responder = keyboard.window
        #expect(keyboard.handover.focusChanged(to: nil) == nil)
        #expect(keyboard.asked == 0)
        keyboard.isLoaded = true
        keyboard.ask(keyboard.handover.request)
        #expect(try await keyboard.eventually { keyboard.responder === keyboard.next })
    }

    @Test("The user went on while the list was loading: it doesn't take the keyboard when it is there")
    func wentOnWhileLoading() async throws {
        for goOn in [{ $0.handover.end() }, { $0.responder = NSButton() }] as [(Keyboard) -> Void] {
            let keyboard = Keyboard()
            keyboard.isLoaded = false
            keyboard.requestList()
            try await keyboard.settle()
            goOn(keyboard)
            keyboard.isLoaded = true
            keyboard.ask(keyboard.handover.request)
            try await keyboard.settle()
            #expect(keyboard.asked == 0)
        }
    }

    @Test("Quick Add right after the command keeps the keyboard, and the list has it afterwards")
    func covered() async throws {
        let keyboard = Keyboard()
        keyboard.answered = 1
        keyboard.requestList()
        keyboard.handover.setCovered(true, byPointer: false)
        keyboard.responder = NSTextView()
        try await keyboard.settle()
        #expect(keyboard.asked == 0)
        // AppKit gives the keyboard to the search field as the popover closes.
        keyboard.responder = NSSearchField()
        keyboard.handover.searchFieldFocused()
        keyboard.handover.setCovered(false, byPointer: false)
        keyboard.handover.searchFieldFocused()
        keyboard.ask(keyboard.handover.request)
        #expect(try await keyboard.eventually { keyboard.responder === keyboard.next })
        // From then on, the search field is the user's again.
        #expect(!keyboard.handover.asks(try #require(keyboard.handover.request), isLoaded: true))
        keyboard.handover.searchFieldFocused()
        #expect(keyboard.handover.request == nil)
    }

    @Test("A click in the search field that closes Quick Add keeps the keyboard there")
    func coverClosedByClick() async throws {
        for coversFirst in [true, false] {
            let keyboard = Keyboard()
            keyboard.requestList()
            keyboard.handover.setCovered(true, byPointer: false)
            try await keyboard.settle()
            keyboard.responder = NSSearchField()
            if coversFirst { keyboard.handover.setCovered(false, byPointer: true) }
            keyboard.handover.searchFieldFocused()
            if !coversFirst { keyboard.handover.setCovered(false, byPointer: true) }
            keyboard.ask(keyboard.handover.request)
            try await keyboard.settle()
            #expect(keyboard.asked == 0)
            #expect(keyboard.handover.request == nil)
        }
    }

    @Test("A moment after the list got the keyboard, the request is over")
    func settled() throws {
        let keyboard = Keyboard()
        let start = ContinuousClock.now
        keyboard.handover.begin()
        let request = try #require(keyboard.handover.request)
        #expect(keyboard.handover.asks(request, isLoaded: true, at: start))
        keyboard.responder = keyboard.next
        #expect(!keyboard.handover.asks(request, isLoaded: true, at: start))
        keyboard.responder = keyboard.window
        #expect(!keyboard.handover.asks(request, isLoaded: true, at: start + MacListHandover.settling))
        #expect(keyboard.handover.request == nil)
    }

    @Test("A page without a list is not asked on and on, nor long after the command")
    func givesUp() throws {
        let keyboard = Keyboard()
        let start = ContinuousClock.now
        keyboard.handover.begin()
        let request = try #require(keyboard.handover.request)
        #expect(keyboard.handover.asks(request, isLoaded: true, at: start))
        #expect(!keyboard.handover.asks(request, isLoaded: true, at: start + MacListHandover.patience))
        #expect(keyboard.handover.request == nil)
    }

    @Test("A second command replaces the first")
    func newerRequest() throws {
        let keyboard = Keyboard()
        keyboard.handover.begin()
        let first = try #require(keyboard.handover.request)
        keyboard.handover.begin()
        #expect(!keyboard.handover.asks(first, isLoaded: true))
        #expect(keyboard.handover.asks(try #require(keyboard.handover.request), isLoaded: true))
    }

    // MARK: - In a window

    /// SwiftUI moves the focus only in the key window. This one says it is, without being it.
    private final class KeyWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }

    @MainActor @Observable
    fileprivate final class Page {
        var number = 0
        @ObservationIgnored let handover = MacListHandover()
        @ObservationIgnored var focusField: () -> Void = {}

        /// As a View command shows another list.
        func showNext() {
            number += 1
            handover.begin()
        }
    }

    /// Two lists that change places, and a field.
    private struct PageView: View {
        let page: Page
        @FocusState private var focus: MacFocus?
        @FocusState private var fieldFocused: Bool

        var body: some View {
            VStack {
                TextField("Field", text: .constant("")).focused($fieldFocused)
                List(0..<20, id: \.self) { Text("Row \($0) of \(page.number)") }
                    .id(page.number)
                    .focused($focus, equals: .list)
            }
            .background { HostWindowReader(host: page.handover.host) }
            .onDisappear { page.handover.end() }
            .onChange(of: page.number) { ask(page.handover.request) }
            .onChange(of: focus) { _, place in ask(page.handover.focusChanged(to: place)) }
            .onAppear {
                page.handover.begin()
                ask(page.handover.request)
                page.focusField = {
                    page.handover.end()
                    fieldFocused = true
                }
            }
        }

        private func ask(_ request: MacListHandover.Request?) {
            guard request != nil else { return }
            page.handover.ask(request, focus: $focus)
        }
    }

    private func hosted(_ page: Page) -> KeyWindow {
        let window = KeyWindow(
            contentRect: CGRect(x: 0, y: 0, width: 500, height: 500), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let content = NSHostingController(rootView: PageView(page: page).frame(width: 500, height: 500))
        content.sceneBridgingOptions = []
        window.contentViewController = content
        return window
    }

    private func close(_ window: NSWindow) {
        window.contentViewController = nil
        window.close()
    }

    /// Another list than `old` has the keyboard in `window`.
    private func nextList(in window: NSWindow, after old: NSTableView?) async throws -> NSTableView {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if let list = window.firstResponder as? NSTableView, list !== old, list.window === window { return list }
            try await Task.sleep(for: .milliseconds(10))
        }
        return try #require(nil, "The keyboard is in \(String(describing: window.firstResponder)), not in a new list")
    }

    @Test("Each new list has the keyboard, and a field the user goes to at once keeps it")
    func realLists() async throws {
        let page = Page()
        let window = hosted(page)
        defer { close(window) }
        var list = try await nextList(in: window, after: nil)
        for _ in 0..<4 {
            page.showNext()
            list = try await nextList(in: window, after: list)
        }
        page.showNext()
        page.focusField()
        try await Task.sleep(for: .milliseconds(1_000))
        #expect(MacListHandover.responder(in: window) is NSTextField)
    }

    /// The click comes between the ask and SwiftUI's next update, where it used to be lost.
    @Test("A click in a field keeps the keyboard at every moment of the change")
    func clickWhileListsChange() async throws {
        let page = Page()
        let window = hosted(page)
        defer { close(window) }
        var list = try await nextList(in: window, after: nil)
        for turns in 0..<8 {
            page.showNext()
            for _ in 0..<turns { await Task.yield() }
            let field = try #require(textField(in: window.contentView))
            window.makeFirstResponder(field)
            try await Task.sleep(for: .milliseconds(400))
            #expect(MacListHandover.responder(in: window) === field, "After \(turns) turns")
            page.showNext()
            list = try await nextList(in: window, after: list)
        }
    }

    private func textField(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.isEditable { return field }
        return view.subviews.lazy.compactMap { textField(in: $0) }.first
    }

    @Test("Each window hands over its own keyboard")
    func windowsAreSeparate() async throws {
        let first = Page()
        let second = Page()
        let window = hosted(first)
        let other = hosted(second)
        defer {
            close(window)
            close(other)
        }
        let list = try await nextList(in: window, after: nil)
        _ = try await nextList(in: other, after: nil)
        first.showNext()
        second.focusField()
        _ = try await nextList(in: window, after: list)
        try await Task.sleep(for: .milliseconds(500))
        #expect(MacListHandover.responder(in: other) is NSTextField)
        #expect(window.firstResponder is NSTableView)
    }
}
#endif
