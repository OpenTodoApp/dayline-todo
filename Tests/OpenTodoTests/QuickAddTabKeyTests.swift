#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import OpenTodo

/// Tab and Shift-Tab in Quick Add's title (issue #42), in windows that never open. No event goes to
/// the user's key window. `MacQuickEntryTests` presses both keys in the real form.
@MainActor
@Suite("Tab in Quick Add's title on the Mac")
struct QuickAddTabKeyTests {
    @Test(
        "Tab goes on, Shift-Tab goes back, any other key stays with the text view",
        arguments: [
            Press("\t", [], [], .next),
            Press("\t", .capsLock, .capsLock, .next),
            Press("\u{19}", .shift, .shift, .previous),
            // The text system's own: ⌃Tab moves, ⌥Tab types a tab.
            Press("\t", .control, .control, nil),
            Press("\u{19}", [.control, .shift], [.control, .shift], nil),
            Press("\t", .option, .option, nil),
            Press("\r", [], [], nil),
            // A paste may bring a tab.
            Press("v", .command, .command, nil),
        ])
    func keys(_ press: Press) throws {
        let key = KeyEquivalent(press.character)
        #expect(QuickAddTabKey(key, modifiers: press.modifiers) == press.expected)
        #expect(QuickAddTabKey(try Self.event(.keyDown, press)) == press.expected)
        #expect(QuickAddTabKey(key, modifiers: press.modifiers, isComposing: true) == nil, "The input method's key")
        #expect(QuickAddTabKey.keys.contains(key) || press.expected == nil, "The title listens for it")
    }

    @Test("Text that no key press brought is not Tab")
    func otherEvents() throws {
        #expect(QuickAddTabKey(nil as NSEvent?) == nil)
        #expect(QuickAddTabKey(try Self.event(.keyUp, Press("\t", [], [], nil))) == nil)
    }

    @Test("The keyboard goes to the field after or before the title", arguments: [QuickAddTabKey.next, .previous])
    func moves(_ key: QuickAddTabKey) async throws {
        let form = Form()
        form.addFields()
        try #require(form.window.makeFirstResponder(form.title))

        await key.move(from: form.title).value
        #expect((form.after.currentEditor() != nil) == (key == .next))
        #expect((form.before.currentEditor() != nil) == (key == .previous))
        #expect(form.title.string == Form.text)
    }

    @Test("With nothing else to go to, the title keeps the keyboard", arguments: [QuickAddTabKey.next, .previous])
    func stays(_ key: QuickAddTabKey) async throws {
        let form = Form()
        try #require(form.window.makeFirstResponder(form.title))
        let caret = NSRange(location: 4, length: 0)
        form.title.setSelectedRange(caret)

        await key.move(from: form.title).value
        #expect(form.window.firstResponder === form.title)
        #expect(form.title.selectedRange() == caret)
        #expect(form.title.string == Form.text)
    }

    @Test("A keyboard that left the title in the meantime stays where it is")
    func leftAlready() async throws {
        let form = Form()
        form.addFields()
        try #require(form.window.makeFirstResponder(form.title))

        let move = QuickAddTabKey.next.move(from: form.title)
        try #require(form.window.makeFirstResponder(form.before))
        await move.value
        #expect(form.before.currentEditor() != nil)
    }

    // MARK: - Helpers

    /// A key as AppKit and as SwiftUI report it, and where it moves the keyboard.
    struct Press: Sendable, CustomTestStringConvertible {
        let character: Character
        let flags: NSEvent.ModifierFlags
        let modifiers: EventModifiers
        let expected: QuickAddTabKey?

        init(
            _ character: Character, _ flags: NSEvent.ModifierFlags, _ modifiers: EventModifiers,
            _ expected: QuickAddTabKey?
        ) {
            self.character = character
            self.flags = flags
            self.modifiers = modifiers
            self.expected = expected
        }

        var testDescription: String {
            "\(String(character).debugDescription) with modifiers \(modifiers.rawValue)"
        }
    }

    /// The title's text view, alone or between two text fields. Text fields take the keyboard
    /// whether or not the Mac has Keyboard navigation on.
    @MainActor
    private struct Form {
        static let text = "Mail the forms"
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 120), styleMask: [.titled], backing: .buffered,
            defer: true)
        let before = NSTextField(frame: NSRect(x: 0, y: 80, width: 300, height: 24))
        let title = NSTextView(frame: NSRect(x: 0, y: 40, width: 300, height: 24))
        let after = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))

        init() {
            window.isReleasedWhenClosed = false
            title.string = Self.text
            window.contentView?.addSubview(title)
        }

        func addFields() {
            window.contentView?.addSubview(before)
            window.contentView?.addSubview(after)
            before.nextKeyView = title
            title.nextKeyView = after
            after.nextKeyView = before
        }
    }

    private static func event(_ type: NSEvent.EventType, _ press: Press) throws -> NSEvent {
        let characters = String(press.character)
        return try #require(
            NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: press.flags, timestamp: 0, windowNumber: 0, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 48))
    }
}
#endif
