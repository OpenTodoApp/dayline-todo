#if os(iOS)
import Foundation
import SwiftUI

/// The notes while they are typed, on iPhone and iPad (issue #49): SwiftUI's own field, whose
/// insertion point and selection stay with their words when the note changes elsewhere, as
/// after a sync or Undo.
///
/// SwiftUI puts the insertion point at the end of a text the field did not type. So the field
/// shows ``shown``, which takes over a change of ``text`` together with the selection moved
/// over it. The two always belong to each other: a selection past the end of a note that got
/// shorter never reaches SwiftUI.
///
/// Whether another device's note may replace the draft at all is the model's decision
/// (issue #27). Composed text counts as typed, so it is left alone like any unsaved edit.
struct TaskDetailNotesField: View {
    @Binding var text: String
    let prompt: Text

    /// The text in the field.
    @State private var shown: String
    /// Where the user is in ``shown``, as the field reports it; `nil` before its first report.
    @State private var selection: TextSelection?

    init(text: Binding<String>, prompt: Text) {
        _text = text
        self.prompt = prompt
        _shown = State(initialValue: Self.fieldText(text.wrappedValue))
    }

    var body: some View {
        TextField(text: typing, selection: $selection, prompt: prompt, axis: .vertical) {
            Text("Notes")
        }
        // Either one: the model can also put back what was typed before SwiftUI saw it change.
        .onChange(of: [text, shown]) { follow() }
    }

    private var typing: Binding<String> {
        Binding(
            get: { shown },
            set: { typed in
                // The field also hands back a text it was given; that is no edit.
                guard typed != shown else { return }
                // The note changed elsewhere and is not on screen yet. The typed text is an
                // edit of the old note and would replace the new one without a word (issue
                // #27). The new one follows with the next update, after the field has also
                // reported the selection of this keystroke.
                guard shown == text else { return }
                shown = typed
                text = typed
            })
    }

    /// Shows a text that was not typed here, with the selection in its place.
    private func follow() {
        guard shown != text else { return }
        let replacement = Self.fieldText(text)
        selection = Self.selection(selection, from: shown, to: replacement)
        shown = replacement
    }

    // The multiline iOS field reports UTF-16 indices. Keep selection endpoints and
    // the displayed text in the same encoding when a note changes under the caret.
    private static func fieldText(_ text: String) -> String {
        guard text.utf8.count != text.utf16.count else { return text }
        let units = Array(text.utf16)
        return NSString(characters: units, length: units.count) as String
    }

    /// `selection` in `old` at the same words of `new`. Without one that fits `old`, the
    /// insertion point is where the system puts it in a field that takes the keyboard: at the end.
    static func selection(_ selection: TextSelection?, from old: String, to new: String) -> TextSelection {
        var ranges: [Range<String.Index>] = []
        switch selection?.indices {
        case .selection(let range): ranges = [range]
        // Mixed writing directions: what looks like one selection can be several ranges.
        case .multiSelection(let set): ranges = Array(set.ranges)
        case nil: break
        @unknown default: break
        }
        if ranges.isEmpty || ranges.contains(where: { $0.upperBound > old.endIndex }) {
            ranges = [old.endIndex..<old.endIndex]
        }
        let moved = ranges.map { range($0, from: old, to: new) }
        let selected = moved.filter { !$0.isEmpty }
        guard let first = selected.first else { return TextSelection(insertionPoint: moved[0].lowerBound) }
        guard selected.count > 1 else { return TextSelection(range: first) }
        return TextSelection(ranges: RangeSet(selected))
    }

    private static func range(
        _ range: Range<String.Index>, from old: String, to new: String
    ) -> Range<String.Index> {
        let moved = TitleSelection.range(NSRange(range, in: old), from: old, to: new)

        // On whole characters: when 👍 before the insertion point becomes 👍🏽, typing between
        // its two parts would break it.
        let characters = new as NSString
        func edge(_ offset: Int, isEnd: Bool) -> String.Index {
            var offset = offset
            if offset > 0, offset < characters.length {
                let character = characters.rangeOfComposedCharacterSequence(at: offset)
                if character.location < offset { offset = isEnd ? NSMaxRange(character) : character.location }
            }
            return String.Index(utf16Offset: offset, in: new)
        }
        let end = edge(NSMaxRange(moved), isEnd: true)
        return (moved.length == 0 ? end : edge(moved.location, isEnd: false))..<end
    }
}
#endif
