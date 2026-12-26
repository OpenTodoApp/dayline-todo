#if os(macOS)
import AppKit
import SwiftUI

/// Tab and Shift-Tab in Quick Add's title on the Mac: they move the keyboard through the form and
/// type nothing (issue #42).
///
/// The title is a `TextEditor`. Unlike a text field's field editor, its text view takes Tab as text
/// (`NSText.isFieldEditor`) and ignores Shift-Tab. So the title passes both on to the window's key
/// view loop, as a text field does. The loop follows the Mac's setting: without Keyboard navigation
/// (System Settings › Keyboard) it holds text fields and lists only. In Quick Add that is the title
/// alone, which then keeps the keyboard.
enum QuickAddTabKey: Hashable {
    case next
    case previous

    /// AppKit sends Shift-Tab as a character of its own (`NSBackTabCharacter`), which `.tab` doesn't match.
    static let backTab = KeyEquivalent("\u{19}")

    /// What `onKeyPress` has to listen for.
    static let keys: Set<KeyEquivalent> = [.tab, backTab]

    /// `nil` for any other key, while an input method composes text, and with ⌃, ⌥ or ⌘: the text
    /// view handles ⌃Tab (moves) and ⌥Tab (types a tab) itself.
    init?(_ key: KeyEquivalent, modifiers: EventModifiers, isComposing: Bool = false) {
        guard !isComposing, modifiers.isDisjoint(with: [.control, .option, .command]) else { return nil }
        switch key {
        case .tab: self = modifiers.contains(.shift) ? .previous : .next
        case Self.backTab: self = .previous
        default: return nil
        }
    }

    /// The same for the event behind a change of the text. A pasted tab has another one and stays.
    @MainActor
    init?(_ event: NSEvent?) {
        guard let event, event.type == .keyDown,
            event.modifierFlags.isDisjoint(with: [.control, .option, .command]),
            let character = event.charactersIgnoringModifiers?.first
        else { return nil }
        self.init(KeyEquivalent(character), modifiers: event.modifierFlags.contains(.shift) ? .shift : [])
    }

    /// Moves the keyboard from the title's text view, unless it has left by itself by then. Only
    /// after the key press: the text view is still handling it when this is called.
    @MainActor
    @discardableResult
    func move(from title: NSTextView) -> Task<Void, Never> {
        Task { @MainActor in
            guard let window = title.window, window.firstResponder === title else { return }
            switch self {
            case .next: window.selectNextKeyView(nil)
            case .previous: window.selectPreviousKeyView(nil)
            }
        }
    }
}
#endif
