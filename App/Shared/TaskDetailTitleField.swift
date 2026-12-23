import Foundation
import SwiftUI

/// Where the selection of the title field goes when its text is replaced from outside
/// the field, while it is being edited (issue #23). Text before the change keeps its
/// offset, text after it keeps its distance from the end, and a selection inside the
/// change ends up after the new text. Offsets are UTF-16, as in `NSRange`.
enum TitleSelection {
    static func range(_ selection: NSRange, from old: String, to new: String) -> NSRange {
        let old = Array(old.utf16)
        let new = Array(new.utf16)
        var prefix = 0
        while prefix < old.count, prefix < new.count, old[prefix] == new[prefix] { prefix += 1 }
        guard selection.location != NSNotFound else { return NSRange(location: new.count, length: 0) }
        // At an insertion, an empty caret stays on the left. A range starting
        // there follows the selected words on the right, even when the inserted
        // line and those words start with the same letter.
        if NSMaxRange(selection) <= prefix { return selection }
        var suffix = 0
        while suffix < old.count, suffix < new.count,
            old[old.count - 1 - suffix] == new[new.count - 1 - suffix]
        {
            suffix += 1
        }
        if selection.location >= old.count - suffix, NSMaxRange(selection) <= old.count {
            return NSRange(location: selection.location + new.count - old.count, length: selection.length)
        }
        // A selection spanning the edit must not count an overlapping part twice.
        suffix = min(suffix, old.count - prefix, new.count - prefix)
        func moved(_ offset: Int) -> Int {
            if offset <= prefix { return offset }
            if offset >= old.count - suffix { return min(max(offset + new.count - old.count, 0), new.count) }
            return new.count - suffix
        }
        let start = moved(selection.location)
        let end = max(moved(selection.location + selection.length), start)
        return NSRange(location: start, length: end - start)
    }
}

#if os(iOS)
import UIKit

struct TaskDetailTitleField: View {
    @Binding var text: String
    var isFocused: Bool
    var onFocusChange: (Bool) -> Void
    /// Escape while the title is edited; without it the key goes on as usual.
    var onEscape: (() -> Void)?

    var body: some View {
        TitleTextView(text: $text, isFocused: isFocused, onFocusChange: onFocusChange, onEscape: onEscape)
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text("Title")
                        .foregroundStyle(.placeholder)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
            }
            .keepsWordsWhole(text)
            .font(.title3.weight(.semibold))
    }
}

/// Use the same paragraph for sizing, drawing and typing. A standard label can
/// push a word onto the last line even when it fits on the preceding line.
private struct TitleTextView: UIViewRepresentable {
    @Binding var text: String
    var isFocused: Bool
    var onFocusChange: (Bool) -> Void
    var onEscape: (() -> Void)?

    private static let paragraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        style.lineBreakStrategy = []
        return style
    }()

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> EscapableTextView {
        let view = EscapableTextView(usingTextLayoutManager: true)
        view.backgroundColor = .clear
        view.isScrollEnabled = false
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.returnKeyType = .done
        view.delegate = context.coordinator
        // On iOS 26 a SwiftUI identifier on the whole field can resolve to its
        // zero-sized layout wrapper. Identify the editable accessibility element.
        view.accessibilityIdentifier = "task-title-field"
        view.accessibilityLabel = String(localized: "Title")
        return view
    }

    func updateUIView(_ view: EscapableTextView, context: Context) {
        let lostFocus = context.coordinator.field.isFocused && !isFocused
        context.coordinator.field = self
        view.onEscape = onEscape
        let environment = context.environment
        let font = (environment.font ?? .body).resolve(in: environment.fontResolutionContext).ctFont as UIFont
        let color: UIColor = environment.isEnabled ? .label : .secondaryLabel
        // Every keystroke updates the view (issue #23): only what changed is set, so
        // nothing here moves the insertion point while the title is typed.
        if view.isEditable != environment.isEnabled { view.isEditable = environment.isEnabled }
        if view.isSelectable != environment.isEnabled { view.isSelectable = environment.isEnabled }
        if view.font != font { view.font = font }
        if view.textColor != color { view.textColor = color }
        // While a word is composed (marked text), the view's text is ahead of the binding.
        if view.text != text, view.markedTextRange == nil {
            // New text puts the insertion point at the end; a title changed from
            // elsewhere (Undo, a sync) keeps it where it was, relative to the change.
            let old = view.text ?? ""
            let selection = view.selectedRange
            view.attributedText = NSAttributedString(
                string: text,
                attributes: [
                    .font: font, .foregroundColor: color, .paragraphStyle: Self.paragraph,
                ])
            if view.isFirstResponder {
                view.selectedRange = TitleSelection.range(selection, from: old, to: text)
            }
        }
        if view.typingAttributes[.paragraphStyle] as? NSParagraphStyle != Self.paragraph {
            view.typingAttributes[.paragraphStyle] = Self.paragraph
        }
        // While a tap transfers focus from Notes, UIKit already has the title as first
        // responder before SwiftUI reports that focus. Resigning during that render can
        // re-enter SwiftUI's responder graph. Only act on a transition out of the title,
        // after the update, and never dismiss a newer edit.
        if lostFocus, view.isFirstResponder {
            let edit = context.coordinator.edit
            Task { @MainActor [weak view, weak coordinator = context.coordinator] in
                guard let view, let coordinator, coordinator.edit == edit,
                    !coordinator.field.isFocused, view.isFirstResponder
                else { return }
                view.resignFirstResponder()
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: EscapableTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: size.height)
    }

    /// The text system takes Escape, and ⌘. with it, before any key command of the screen:
    /// the text view asks for it first and hands it to `onEscape` (audit E-4).
    final class EscapableTextView: UITextView {
        var onEscape: (() -> Void)?

        override var keyCommands: [UIKeyCommand]? {
            guard onEscape != nil else { return super.keyCommands }
            let escape = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escape))
            escape.wantsPriorityOverSystemBehavior = true
            return (super.keyCommands ?? []) + [escape]
        }

        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            if action == #selector(escape) { return onEscape != nil }
            return super.canPerformAction(action, withSender: sender)
        }

        @objc private func escape() {
            guard markedTextRange == nil else { return }
            onEscape?()
            // Restore the draft first. As with Return, release the text responder before
            // the list checks whether a field still owns the keyboard.
            resignFirstResponder()
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var field: TitleTextView
        private(set) var edit = 0

        init(_ field: TitleTextView) { self.field = field }

        func textView(
            _ textView: UITextView, shouldChangeTextInRanges ranges: [NSValue], replacementText: String
        ) -> Bool {
            guard replacementText == "\n", textView.markedTextRange == nil else { return true }
            textView.resignFirstResponder()
            return false
        }

        func textViewDidChange(_ textView: UITextView) { field.text = textView.text }

        func textViewDidBeginEditing(_ textView: UITextView) {
            edit += 1
            field.onFocusChange(true)
        }

        func textViewDidEndEditing(_ textView: UITextView) { field.onFocusChange(false) }
    }
}
#elseif os(macOS)
/// The native editable AppKit field uses late word wrapping in the inspector. The insertion
/// point stays where the user put it when the title changes elsewhere (``SelectionKeepingTextField``).
struct TaskDetailTitleField: View {
    @Binding var text: String

    var body: some View {
        SelectionKeepingTextField(text: $text, prompt: Text("Title", tableName: "Mac")) {
            Text("Title", tableName: "Mac")
        }
        .labelsHidden()
        .font(.title3.weight(.semibold))
    }
}

/// A sync, Undo or edit in another window can replace the draft while the field has focus.
/// SwiftUI then puts the insertion point at the end. Move it relative to the changed text
/// with ``TitleSelection``, leaving the field in charge of selection during typing.
struct SelectionKeepingTextField<Label: View>: View {
    @Binding var text: String
    var prompt: Text?
    @ViewBuilder var label: () -> Label

    /// Where the user's selection is, in ``text``, as the field reports it.
    @State private var selection: TextSelection?
    /// Only the next change can echo the field's edit. A later Undo can restore the same text.
    @State private var pendingEdit: String?

    var body: some View {
        TextField(text: typing, selection: $selection, prompt: prompt, axis: .vertical, label: label)
            .onChange(of: text) { old, new in
                if let edit = pendingEdit {
                    pendingEdit = nil
                    if new == edit { return }
                }
                follow(from: old, to: new)
            }
    }

    /// The field's own edits, told apart from changes made elsewhere. The field also hands
    /// back every text it was given; that is no edit.
    private var typing: Binding<String> {
        Binding(
            get: { text },
            set: { newValue in
                guard newValue != text else { return }
                pendingEdit = newValue
                text = newValue
            })
    }

    /// Moves the selection over a change of `old` to `new` that the field did not type.
    private func follow(from old: String, to new: String) {
        guard let selection, case let .selection(range) = selection.indices, range.upperBound <= old.endIndex,
            let moved = Range(TitleSelection.range(NSRange(range, in: old), from: old, to: new), in: new)
        else { return }
        self.selection = TextSelection(range: moved)
    }
}
#endif
