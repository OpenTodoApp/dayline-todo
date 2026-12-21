#if os(macOS)
import AppKit
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodo

/// The Quick Entry panel after ⌘H, while the account's database is still opening, on small
/// and changing screens, and with ⌘Z and Return. Each test has its own controller and panel.
/// Invented data only.
@MainActor
@Suite(.serialized)
struct QuickEntryPanelTests {
    private func makeController(
        _ bridge: QuickAddIntentBridge, screens: QuickEntryScreens = .system
    ) -> QuickEntryController {
        QuickEntryController(
            bridge: bridge, draftStore: { InMemoryQuickAddDraftStore() },
            shortcut: QuickEntryShortcutModel(store: InMemoryQuickEntryShortcutStore(), registrar: NoRegistrar()),
            screens: screens)
    }

    /// ⌘H hides the app with its windows; the panel still shows over the app in front when
    /// the shortcut is pressed afterwards (audit F-7).
    @Test func panelIsNotHiddenWithTheApp() async throws {
        let bridge = QuickAddIntentBridge()
        bridge.follow(FixtureRepository(projects: [], tasks: []))
        let controller = makeController(bridge)
        defer {
            controller.close()
            bridge.follow(nil)
        }
        await controller.present(from: .menu)
        let panel = try #require(controller.panel)
        #expect(panel.isVisible)
        #expect(!panel.canHide)
        #expect(panel.canBecomeKey)
        #expect(await eventually { panel.firstResponder is NSTextView }, "Typing reaches the title")
        #expect(panel.accessibilityTitle() == panel.title)
        // Verify F5 for this process's panel only, without reading other apps' windows.
        func windowInfo() -> [String: Any]? {
            let windows = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(panel.windowNumber))
            return (windows as? [[String: Any]])?.first
        }
        try #require(await eventually { windowInfo() != nil }, "Window \(panel.windowNumber) was ordered in")
        let info = try #require(windowInfo())
        #expect(info[kCGWindowName as String] as? String == panel.title)
        #expect(info[kCGWindowLayer as String] as? Int == Int(CGWindowLevelForKey(.floatingWindow)))
    }

    /// The system can start the app for the shortcut while the account's database is still
    /// opening: the panel waits for it and shows the form, instead of asking to sign in
    /// when opening takes longer than a few tenths of a second (audit F-4/B-5).
    @Test func waitsForTheAccountInsteadOfAskingToSignIn() async throws {
        let bridge = QuickAddIntentBridge()
        let repository = FixtureRepository(projects: [], tasks: [])
        bridge.waitForAccount = { bridge.follow(repository) }
        let controller = makeController(bridge)
        defer {
            controller.close()
            bridge.follow(nil)
        }
        await controller.present(from: .menu)
        #expect(controller.shownContent == .form)
    }

    /// Invoked a second time, the panel keeps what was typed: while it is open the same form
    /// comes to the front, and after closing the draft is there again (issue #47).
    @Test func secondInvocationKeepsTheDraft() async throws {
        let bridge = QuickAddIntentBridge()
        bridge.follow(FixtureRepository(projects: [], tasks: []))
        let controller = makeController(bridge)
        defer {
            controller.close()
            bridge.follow(nil)
        }
        await controller.present(from: .globalShortcut)
        let panel = try #require(controller.panel)
        let model = try #require(controller.session?.model)
        model.title = "Water the herbs"
        model.priority = 2
        let form = panel.contentViewController

        await controller.present(from: .globalShortcut)
        #expect(panel.isVisible)
        #expect(panel.contentViewController === form, "The same form, not a new one")
        #expect(controller.session?.model === model)
        #expect(model.title == "Water the herbs")
        #expect(model.priority == 2)

        controller.close()
        #expect(!panel.isVisible)
        await controller.present(from: .menu)
        #expect(controller.session?.model.title == "Water the herbs")
        #expect(controller.session?.model.priority == 2)
    }

    // MARK: - Screens (U4, issue #47)

    /// A long title from Services on a small screen (a zoomed display, a large Dock): the
    /// panel opens inside the visible frame and is as tall as its room; the rest scrolls.
    /// Before U4 it took the content's whole height and reached below the screen's edge,
    /// with Add and Cancel out of reach.
    @Test func longTitleOnASmallScreenStaysInsideItsVisibleFrame() async throws {
        let (_, small) = try Self.inventedScreens()
        let screens = TestScreens([small])
        let bridge = QuickAddIntentBridge()
        bridge.follow(FixtureRepository(projects: [], tasks: []))
        let controller = makeController(bridge, screens: screens.source)
        defer {
            controller.close()
            bridge.follow(nil)
        }

        await controller.present(from: .service, title: Self.longTitle, notes: QuickAddNotes("More about it"))
        let panel = try #require(controller.panel)
        let room = small.placement.room
        #expect(controller.room.maxSize == room.size)
        #expect(
            await eventually { small.visibleFrame.contains(panel.frame) && abs(panel.frame.height - room.height) < 1 },
            "Inside \(small.visibleFrame) and \(room.height) pt tall: \(panel.frame)")
        #expect(panel.frame.width == QuickEntryView.width)
        #expect(controller.session?.model.title == Self.longTitle)
    }

    /// Services adds a long title while the panel is open: it grows up to its room and stays
    /// inside the visible frame, with what was typed and the same form.
    @Test func growingContentStaysInsideTheVisibleFrame() async throws {
        let (_, small) = try Self.inventedScreens()
        let screens = TestScreens([small])
        let bridge = QuickAddIntentBridge()
        bridge.follow(FixtureRepository(projects: [], tasks: []))
        let controller = makeController(bridge, screens: screens.source)
        defer {
            controller.close()
            bridge.follow(nil)
        }

        await controller.present(from: .menu)
        let panel = try #require(controller.panel)
        let model = try #require(controller.session?.model)
        model.title = "Typed first"
        let content = panel.contentViewController
        #expect(await eventually { small.visibleFrame.contains(panel.frame) })
        let shortHeight = panel.frame.height

        await controller.present(from: .service, title: Self.longTitle)
        #expect(panel.contentViewController === content, "The same form, not a new one")
        #expect(model.title == "Typed first " + Self.longTitle)
        #expect(
            await eventually {
                small.visibleFrame.contains(panel.frame) && panel.frame.height > shortHeight
                    && panel.frame.height <= small.placement.room.height + 0.5
            },
            "Grown, inside \(small.visibleFrame): \(panel.frame)")
    }

    /// The display the panel is on is disconnected while the user types: the panel moves to
    /// a screen that is still there, with its text, its form and its focus.
    @Test func disconnectedDisplayKeepsThePanelAndWhatWasTyped() async throws {
        let (upper, lower) = try Self.inventedScreens()
        let screens = TestScreens([upper, lower], active: upper)
        let bridge = QuickAddIntentBridge()
        bridge.follow(FixtureRepository(projects: [], tasks: []))
        let controller = makeController(bridge, screens: screens.source)
        defer {
            controller.close()
            bridge.follow(nil)
        }

        await controller.present(from: .globalShortcut)
        let panel = try #require(controller.panel)
        let model = try #require(controller.session?.model)
        model.title = "Typed before the display went"
        #expect(await eventually { upper.visibleFrame.contains(panel.frame) })
        let content = panel.contentViewController
        let responder = panel.firstResponder

        screens.all = [lower]
        screens.active = lower
        controller.screensDidChange()

        #expect(lower.visibleFrame.contains(panel.frame), "On the remaining screen: \(panel.frame)")
        #expect(panel.isVisible)
        #expect(panel.contentViewController === content)
        #expect(panel.firstResponder === responder)
        #expect(controller.session?.model === model)
        #expect(model.title == "Typed before the display went")
    }

    /// The shortcut, pressed again while the user works on another screen, brings the open
    /// panel there with what was typed; pressed on the panel's own screen, it stays where the
    /// user moved it.
    @Test func openingAgainFromAnotherScreenBringsThePanelThere() async throws {
        let (upper, lower) = try Self.inventedScreens()
        let screens = TestScreens([upper, lower], active: upper)
        let bridge = QuickAddIntentBridge()
        bridge.follow(FixtureRepository(projects: [], tasks: []))
        let controller = makeController(bridge, screens: screens.source)
        defer {
            controller.close()
            bridge.follow(nil)
        }

        await controller.present(from: .globalShortcut)
        let panel = try #require(controller.panel)
        let model = try #require(controller.session?.model)
        model.title = "Half a thought"
        #expect(await eventually { upper.visibleFrame.contains(panel.frame) })
        let content = panel.contentViewController
        // The user drags it to the screen's left edge.
        let left = upper.visibleFrame.minX + 4
        panel.setFrameOrigin(CGPoint(x: left, y: panel.frame.minY))

        await controller.present(from: .globalShortcut)
        #expect(panel.frame.minX == left, "Same screen: where the user put it, not centred again")
        #expect(upper.visibleFrame.contains(panel.frame))

        screens.active = lower
        await controller.present(from: .globalShortcut)
        #expect(lower.visibleFrame.contains(panel.frame), "On the screen in use: \(panel.frame)")
        #expect(panel.contentViewController === content)
        #expect(model.title == "Half a thought")
    }

    // MARK: - Return and ⌘Z (U4)

    /// Return reaches both the title and Add: the task is saved once, handed to a window's
    /// undo once, and the panel closes.
    @Test func returnSavesOnce() async throws {
        let bridge = QuickAddIntentBridge()
        let repository = FixtureRepository(projects: [], tasks: [])
        bridge.follow(repository)
        let controller = makeController(bridge)
        defer {
            controller.close()
            bridge.follow(nil)
        }

        await controller.present(from: .globalShortcut)
        let model = try #require(controller.session?.model)
        model.title = "Water the plants"
        async let first = model.save()
        async let second = model.save()
        let saved = await [first, second]

        #expect(saved.filter { $0 }.count == 1)
        #expect(await repository.allTasks().map(\.title) == ["Water the plants"])
        #expect(controller.undoHandoff.pendingCount == 1)
        #expect(await eventually { controller.panel?.isVisible == false }, "Saving closes the panel")
    }

    /// ⌘Z and ⇧⌘Z undo and redo the typing in the panel's text while there is typing to undo;
    /// without, they go on to Edit › Undo (the panel doesn't take them).
    @Test func commandZUndoesTheTypingFirst() throws {
        let panel = QuickEntryPanel(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 100), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true)
        panel.isReleasedWhenClosed = false
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
        text.allowsUndo = true
        panel.contentView = text
        try #require(panel.makeFirstResponder(text))
        #expect(!panel.performKeyEquivalent(with: try Self.key("z", [.command], in: panel)), "Nothing typed yet")

        text.insertText("Buy stamps", replacementRange: NSRange(location: NSNotFound, length: 0))
        text.breakUndoCoalescing()
        try #require(text.string == "Buy stamps")

        #expect(panel.performKeyEquivalent(with: try Self.key("z", [.command], in: panel)))
        #expect(text.string.isEmpty)
        #expect(panel.performKeyEquivalent(with: try Self.key("Z", [.command, .shift], in: panel)))
        #expect(text.string == "Buy stamps")
    }

    @Test(arguments: [
        UndoKey("z", .command, .undo),
        UndoKey("Z", [.command, .shift], .redo),
        UndoKey("z", [.command, .capsLock], .undo),
        UndoKey("z", [.command, .option], nil),
        UndoKey("z", [.command, .control], nil),
        UndoKey("z", [], nil),
        UndoKey("y", .command, nil),
    ])
    func typingUndoKeys(_ key: UndoKey) throws {
        #expect(QuickEntryPanel.typingUndo(for: try Self.key(key.characters, key.modifiers, in: nil)) == key.expected)
    }

    /// A key equivalent and what it does to the typing.
    struct UndoKey: Sendable, CustomTestStringConvertible {
        let characters: String
        let modifiers: NSEvent.ModifierFlags
        let expected: QuickEntryPanel.TypingUndo?

        init(_ characters: String, _ modifiers: NSEvent.ModifierFlags, _ expected: QuickEntryPanel.TypingUndo?) {
            self.characters = characters
            self.modifiers = modifiers
            self.expected = expected
        }

        var testDescription: String { "\(characters) with modifiers \(modifiers.rawValue)" }
    }

    // MARK: - Helpers

    private static let longTitle = String(
        repeating: "Ask the landlord whether the heating in the back room can be checked before winter. ", count: 10
    ).trimmingCharacters(in: .whitespaces)

    /// Two invented screens, one above the other, inside the visible frame of the Mac the
    /// tests run on, so the panel never leaves a real display: 600 × 300 points each, with a
    /// 20-point menu bar, like a small display whose Dock takes much of its height.
    private static func inventedScreens() throws -> (upper: QuickEntryScreen, lower: QuickEntryScreen) {
        let real = try #require(NSScreen.main?.visibleFrame ?? NSScreen.screens.first?.visibleFrame, "A display")
        try #require(real.width >= 640 && real.height >= 640, "Room for two invented screens: \(real)")
        func screen(at y: CGFloat) -> QuickEntryScreen {
            let frame = CGRect(x: real.minX + 20, y: y, width: 600, height: 300)
            let visible = CGRect(x: frame.minX, y: frame.minY, width: 600, height: 280)
            return QuickEntryScreen(frame: frame, visibleFrame: visible)
        }
        return (screen(at: real.minY + 320), screen(at: real.minY + 20))
    }

    private static func key(
        _ characters: String, _ modifiers: NSEvent.ModifierFlags, in window: NSWindow?
    ) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: window?.windowNumber ?? 0, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 6))
    }

    /// For what the panel's views and AppKit do after this test suspends.
    private func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}

/// Where and how large the panel goes on one screen, without a panel (U4, issue #47).
struct QuickEntryPlacementTests {
    private let laptop = QuickEntryPlacement(visibleFrame: CGRect(x: 0, y: 70, width: 1440, height: 805))

    /// On a screen with room, the panel opens where it did before U4: centred, its top 22 %
    /// of the visible height below the visible frame's top.
    @Test func opensWhereItAlwaysDid() {
        let frame = laptop.openingFrame(for: CGSize(width: 560, height: 200))
        #expect(frame.origin.x == 440)
        #expect(frame.origin.y == 875 - 805 * 0.22 - 200)
        #expect(frame.size == CGSize(width: 560, height: 200))
    }

    /// On a short visible frame the usual position would put the panel's bottom below the
    /// Dock: it moves up, inside the margin, at its size.
    @Test func movesUpOnAShortScreen() {
        let short = QuickEntryPlacement(visibleFrame: CGRect(x: 0, y: 100, width: 1024, height: 300))
        let frame = short.openingFrame(for: CGSize(width: 560, height: 276))
        #expect(frame == CGRect(x: 232, y: 112, width: 560, height: 276))
        #expect(short.visibleFrame.contains(frame))
    }

    @Test func maxSizeIsTheVisibleFrameLessTheMargin() {
        #expect(laptop.maxSize == CGSize(width: 1416, height: 781))
        let tiny = QuickEntryPlacement(visibleFrame: CGRect(x: 0, y: 0, width: 20, height: 400))
        #expect(tiny.room == tiny.visibleFrame, "Too narrow for a margin")
    }

    @Test(arguments: [
        // Inside: stays where the user put it, also close to an edge.
        (CGRect(x: 100, y: 500, width: 560, height: 200), CGRect(x: 100, y: 500, width: 560, height: 200)),
        (CGRect(x: 2, y: 72, width: 560, height: 200), CGRect(x: 2, y: 72, width: 560, height: 200)),
        // Above the top (behind the menu bar): down, inside the margin.
        (CGRect(x: 100, y: 800, width: 560, height: 200), CGRect(x: 100, y: 663, width: 560, height: 200)),
        // Below the bottom (behind the Dock): up.
        (CGRect(x: 100, y: 0, width: 560, height: 200), CGRect(x: 100, y: 82, width: 560, height: 200)),
        // Off the left and the right edge.
        (CGRect(x: -300, y: 500, width: 560, height: 200), CGRect(x: 12, y: 500, width: 560, height: 200)),
        (CGRect(x: 1200, y: 500, width: 560, height: 200), CGRect(x: 868, y: 500, width: 560, height: 200)),
        // Taller than the room: the top, where the title is, stays in it.
        (CGRect(x: 100, y: 0, width: 560, height: 900), CGRect(x: 100, y: -37, width: 560, height: 900)),
    ])
    func reachable(frame: CGRect, expected: CGRect) {
        #expect(laptop.reachable(frame) == expected)
    }

    @Test func screenIsTheOneShowingMostOfTheFrame() {
        let left = QuickEntryScreen(frame: CGRect(x: 0, y: 0, width: 1000, height: 800), visibleFrame: .zero)
        let right = QuickEntryScreen(frame: CGRect(x: 1000, y: 0, width: 1000, height: 800), visibleFrame: .zero)
        func screen(at x: CGFloat) -> QuickEntryScreen? {
            QuickEntryPlacement.screen(for: CGRect(x: x, y: 100, width: 300, height: 200), among: [left, right])
        }
        #expect(screen(at: 900) == right)
        #expect(screen(at: 800) == left)
        #expect(screen(at: 3000) == nil, "No screen shows it")
    }
}

/// Invented screens a test changes, as connecting and disconnecting displays would.
@MainActor
private final class TestScreens {
    var all: [QuickEntryScreen]
    var active: QuickEntryScreen?

    init(_ all: [QuickEntryScreen], active: QuickEntryScreen? = nil) {
        self.all = all
        self.active = active ?? all.first
    }

    var source: QuickEntryScreens {
        QuickEntryScreens(all: { self.all }, active: { self.active })
    }
}
#endif
