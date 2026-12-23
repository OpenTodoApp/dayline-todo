#if os(iOS)
import Foundation
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI
import Testing
import UIKit
@testable import OpenTodo

/// Issue #49: the insertion point and the selection in the notes of the iPhone and iPad detail
/// while the note changes elsewhere: in a field nobody typed in yet, with composed text and
/// with unsaved text. The field alone first, then the detail's own screen on a repository that
/// receives another device's revisions. Invented data only.
///
/// Move the caret only after the field has focus and keyboard attachment has settled.
/// Setting a range during attachment can block UIKit's keyboard task queue.
@MainActor
@Suite("Task detail notes: the insertion point stays put", .serialized)
struct TaskDetailNotesCaretTests {
    /// Offsets are UTF-16, as in `NSRange`.
    struct Case: Sendable, CustomTestStringConvertible {
        var testDescription: String
        var old: String
        var new: String
        var selection: NSRange
        var expected: NSRange

        init(_ name: String, _ old: String, _ new: String, at selection: NSRange, expect expected: NSRange) {
            testDescription = name
            self.old = old
            self.new = new
            self.selection = selection
            self.expected = expected
        }
    }

    nonisolated static let cases: [Case] = [
        Case(
            "a line above", "Milk\nBread", "Eggs\nMilk\nBread",
            at: NSRange(location: 7, length: 0), expect: NSRange(location: 12, length: 0)),
        Case(
            "a line below the insertion point at the end", "Milk\nBread", "Milk\nBread\nButter",
            at: NSRange(location: 10, length: 0), expect: NSRange(location: 10, length: 0)),
        Case(
            "a line above a selected word", "Milk\nBread", "Eggs\nMilk\nBread",
            at: NSRange(location: 5, length: 5), expect: NSRange(location: 10, length: 5)),
        // Typing replaces the selection, so the other device's line must not be in it. Both
        // lines start with the same letter, which a comparison from the start gets wrong.
        Case(
            "a line right above a selected line", "Milk\nBread", "Milk\nButter\nBread",
            at: NSRange(location: 5, length: 5), expect: NSRange(location: 12, length: 5)),
        Case(
            "the line above the insertion point removed", "Milk\nBread\nButter", "Milk\nButter",
            at: NSRange(location: 11, length: 0), expect: NSRange(location: 5, length: 0)),
        Case(
            "a change inside the selection", "Milk 1 l\nBread", "Milk 2,5 l\nBread",
            at: NSRange(location: 0, length: 8), expect: NSRange(location: 0, length: 10)),
        Case(
            "the edited line removed", "Milk\nBread\nEggs", "Milk\nEggs",
            at: NSRange(location: 8, length: 0), expect: NSRange(location: 5, length: 0)),
        Case(
            "shorter than the insertion point", "Milk\nBread", "Milk",
            at: NSRange(location: 10, length: 0), expect: NSRange(location: 4, length: 0)),
        Case(
            "the note removed", "Milk\nBread", "",
            at: NSRange(location: 7, length: 0), expect: NSRange(location: 0, length: 0)),
        Case(
            "emoji and umlauts before it", "🌱 Grüße an Zoë", "🌱 Viele Grüße an Zoë",
            at: NSRange(location: 8, length: 0), expect: NSRange(location: 14, length: 0)),
        // Never inside the new character.
        Case(
            "a skin tone added to the emoji before it", "Danke 👍", "Danke 👍🏽",
            at: NSRange(location: 8, length: 0), expect: NSRange(location: 10, length: 0)),
        Case(
            "English, end of first line", "Jam\nMilk", "Egg\nJam\nMilk",
            at: NSRange(location: 3, length: 0), expect: NSRange(location: 7, length: 0)),
        Case(
            "Arabic, middle of first line", "خبز\nحليب", "بيض\nخبز\nحليب",
            at: NSRange(location: 2, length: 0), expect: NSRange(location: 6, length: 0)),
        Case(
            "Chinese, before the last character", "你好", "早点你好",
            at: NSRange(location: 1, length: 0), expect: NSRange(location: 3, length: 0)),
        Case(
            "Emoji before a selection", "🍎🍞🍋", "🍐🍎🍞🍋",
            at: NSRange(location: 2, length: 2), expect: NSRange(location: 4, length: 2)),
        Case(
            "Arabic, a line above", "خبز\nحليب", "بيض\nخبز\nحليب",
            at: NSRange(location: 3, length: 0), expect: NSRange(location: 7, length: 0)),
    ]

    // MARK: Where the selection goes

    /// The ranges of `selection` in `text`.
    private func ranges(_ selection: TextSelection, in text: String) -> [NSRange] {
        switch selection.indices {
        case .selection(let range): [NSRange(range, in: text)]
        case .multiSelection(let set): set.ranges.map { NSRange($0, in: text) }
        @unknown default: []
        }
    }

    @Test("A note replaced from elsewhere moves the selection with its words", arguments: cases)
    func moved(_ example: Case) throws {
        let selection = TextSelection(range: try #require(Range(example.selection, in: example.old)))
        let moved = TaskDetailNotesField.selection(selection, from: example.old, to: example.new)
        #expect(ranges(moved, in: example.new) == [example.expected])
    }

    @Test("Without a selection of the old note the insertion point counts as at its end")
    func unknownSelection() {
        let new = "Milk\nBread"
        let end = [NSRange(location: 4, length: 0)]
        #expect(ranges(TaskDetailNotesField.selection(nil, from: "Milk", to: new), in: new) == end)
        let stale = TextSelection(insertionPoint: "Milk, bread and butter".endIndex)
        #expect(ranges(TaskDetailNotesField.selection(stale, from: "Milk", to: new), in: new) == end)
    }

    @Test("A selection of several ranges keeps those that are left, or an insertion point")
    func severalRanges() throws {
        let old = "Milk Bread Eggs"
        let words = try ["Milk", "Eggs"].map { word in try #require(old.range(of: word)) }
        let selection = TextSelection(ranges: RangeSet(words))

        let longer = "Tea Milk Bread Eggs"
        #expect(
            ranges(TaskDetailNotesField.selection(selection, from: old, to: longer), in: longer)
                == [NSRange(location: 4, length: 4), NSRange(location: 15, length: 4)])
        #expect(
            ranges(TaskDetailNotesField.selection(selection, from: old, to: ""), in: "")
                == [NSRange(location: 0, length: 0)])
    }

    // MARK: The field

    @Observable
    @MainActor
    final class Note {
        var text: String
        init(_ text: String) { self.text = text }
    }

    private struct Host: View {
        @Bindable var note: Note
        var width: CGFloat = 320
        var body: some View {
            TaskDetailNotesField(text: $note.text, prompt: Text(verbatim: "Notes"))
                .lineLimit(1...)
                .frame(width: width, alignment: .topLeading)
        }
    }

    /// Content in a window of its own.
    @MainActor
    private final class Hosted {
        let window: UIWindow

        init(_ content: some View) throws {
            let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(rootView: content)
            window.makeKeyAndVisible()
        }

        func close() {
            window.endEditing(true)
            window.isHidden = true
            window.rootViewController = nil
        }

        /// The text view with `text`, which SwiftUI makes for a field that grows with its lines.
        func field(showing text: String) -> UITextView? { Self.field(showing: text, in: window) }

        private static func field(showing text: String, in view: UIView) -> UITextView? {
            if let field = view as? UITextView, field.text == text { return field }
            for subview in view.subviews {
                if let found = field(showing: text, in: subview) { return found }
            }
            return nil
        }

        /// Lets SwiftUI hand changes to UIKit and back.
        func settle() async throws {
            for _ in 0..<4 {
                try await Task.sleep(for: .milliseconds(20))
                window.layoutIfNeeded()
            }
        }

        /// Waits for what comes before the behaviour under test, never for that itself.
        func wait(
            for what: Comment, sourceLocation: SourceLocation = #_sourceLocation,
            _ condition: @MainActor () async -> Bool
        ) async throws {
            let deadline = ContinuousClock.now + .seconds(10)
            while !(await condition()), ContinuousClock.now < deadline { try await settle() }
            try #require(await condition(), what, sourceLocation: sourceLocation)
            try await settle()
        }

        /// Gives the keyboard to the field with `text`, with `selection` in it.
        func edit(_ text: String, at selection: NSRange) async throws -> UITextView {
            try await wait(for: "The note is in a text view") { self.field(showing: text) != nil }
            let field = try #require(self.field(showing: text))
            if !field.isFirstResponder {
                try #require(field.becomeFirstResponder(), "The field takes the keyboard")
                try await settle()
            }
            // A pre-focus selection is not always reported to the SwiftUI binding.
            // Move as a reader would, after the editor has the keyboard.
            field.selectedRange = selection
            try await settle()
            try #require(field.isFirstResponder)
            try #require(field.selectedRange == selection)
            return field
        }
    }

    /// Types `text` one character at a time and checks the insertion point after each.
    private func typeText(_ text: String, into field: UITextView, of hosted: Hosted) async throws {
        var expected = field.selectedRange.location
        for character in text {
            field.insertText(String(character))
            expected += String(character).utf16.count
            try await hosted.settle()
            #expect(field.selectedRange == NSRange(location: expected, length: 0), "after “\(character)”")
        }
    }

    @Test("A note changed elsewhere before the user types keeps the selection, and typing goes there", arguments: cases)
    func changedBeforeTyping(_ example: Case) async throws {
        let note = Note(example.old)
        let hosted = try Hosted(Host(note: note))
        defer { hosted.close() }
        let field = try await hosted.edit(note.text, at: example.selection)

        note.text = example.new
        try await hosted.wait(for: "The field shows the new note") { field.text == example.new }
        #expect(hosted.field(showing: example.new) === field, "The same editor goes on")
        #expect(field.isFirstResponder)
        let actual = field.selectedRange
        #expect(actual == example.expected)
        #expect(note.text == example.new, "Showing a note is no edit")

        field.insertText("ö")
        try await hosted.settle()
        #expect(note.text == (example.new as NSString).replacingCharacters(in: example.expected, with: "ö"))
        #expect(field.text == note.text)
        #expect(field.selectedRange == NSRange(location: example.expected.location + 1, length: 0))
    }

    /// Exercise the narrow iPad inspector without giving SwiftUI a layout pass after each
    /// character. Check both the text view and its binding when the note wraps (issue #120).
    @Test("Rapid typing keeps the entire link in a narrow notes field", arguments: [false, true])
    func rapidTyping(yieldBetweenKeys: Bool) async throws {
        let note = Note("")
        let hosted = try Hosted(Host(note: note, width: 236))
        defer { hosted.close() }
        let field = try await hosted.edit("", at: NSRange(location: 0, length: 0))
        let link = "[Example document](exampledayline://open/items/one?source=notes&mode=read#part)"
        for character in link {
            field.insertText(String(character))
            if yieldBetweenKeys { await Task.yield() }
        }
        try await hosted.settle()
        #expect(field.text == link)
        #expect(note.text == link)
        #expect(field.selectedRange == NSRange(location: link.utf16.count, length: 0))
    }

    @Test("Typing in the middle and changes elsewhere take turns")
    func typingBetweenChanges() async throws {
        let note = Note("Milk\nBread")
        let hosted = try Hosted(Host(note: note))
        defer { hosted.close() }
        let field = try await hosted.edit(note.text, at: NSRange(location: 4, length: 0))
        try await typeText(", 2 Gläser 🌱", into: field, of: hosted)
        let typed = "Milk, 2 Gläser 🌱\nBread"
        #expect(note.text == typed)
        #expect(field.text == typed)
        let caret = "Milk, 2 Gläser 🌱".utf16.count

        // Below it, above it, and back again, as after Undo: the text is the typed one again.
        for (change, expected) in [
            (typed + "\nButter", caret), ("Eggs\n" + typed + "\nButter", caret + 5), ("Eggs\n" + typed, caret + 5),
            (typed, caret),
        ] {
            note.text = change
            try await hosted.wait(for: "The field shows the new note") { field.text == change }
            #expect(field.selectedRange == NSRange(location: expected, length: 0), "\(change)")
        }
        try await typeText("!", into: field, of: hosted)
        #expect(note.text == "Milk, 2 Gläser 🌱!\nBread")
        #expect(field.isFirstResponder)
    }

    /// A keystroke in the moment between a change and SwiftUI's next update is an edit of a
    /// note that is gone. It must not bring that note back.
    @Test("A keystroke that meets a change elsewhere does not replace it")
    func keystrokeMeetsChange() async throws {
        let note = Note("Milk")
        let hosted = try Hosted(Host(note: note))
        defer { hosted.close() }
        let field = try await hosted.edit(note.text, at: NSRange(location: 4, length: 0))

        for change in ["Eggs and bread", "Tea"] {
            note.text = change
            field.insertText("x")
            #expect(note.text == change)
            try await hosted.wait(for: "The field shows the new note") { field.text == change }
            #expect(note.text == change)
        }
        field.insertText("ö")
        try await hosted.settle()
        #expect(note.text.count == 4 && note.text.contains("ö"), "The next keystroke counts: \(note.text)")
        #expect(field.text == note.text)
    }

    @Test("Composed text grows in its place and is an edit from its first letter")
    func composing() async throws {
        let note = Note("Milk\nBread")
        let hosted = try Hosted(Host(note: note))
        defer { hosted.close() }
        let field = try await hosted.edit(note.text, at: NSRange(location: 4, length: 0))

        for reading in ["k", "か", "かな", "仮名"] {
            let length = reading.utf16.count
            field.setMarkedText(reading, selectedRange: NSRange(location: length, length: 0))
            try await hosted.settle()
            #expect(field.markedTextRange != nil, "“\(reading)” is still composed")
            #expect(field.selectedRange == NSRange(location: 4 + length, length: 0))
            // What tells the model that there is unsaved text, so nothing replaces it.
            #expect(note.text == "Milk\(reading)\nBread")
        }
        field.unmarkText()
        try await hosted.settle()
        #expect(field.markedTextRange == nil)
        #expect(note.text == "Milk仮名\nBread")
        #expect(field.selectedRange == NSRange(location: 6, length: 0))
    }

    // MARK: The screen, and another device

    /// The detail of a task with "Milk" and "Bread" in its notes, on its screen, with the
    /// keyboard in the notes and the insertion point explicitly placed at the end.
    @MainActor
    private final class Detail {
        static let start = "Milk\nBread"

        let repository: FixtureRepository
        let hosted: Hosted
        let model: TaskDetailModel
        let field: UITextView

        init() async throws {
            let task = TaskItem(
                id: "t", title: "Groceries", notes: Self.start, createdAt: Date(timeIntervalSince1970: 0))
            let repository = FixtureRepository(tasks: [task])
            let continuity = TaskDetailContinuity()
            let lists = TaskLists(repository: repository)
            let hosted = try Hosted(
                NavigationStack {
                    TaskDetailScreen(lists: lists, taskID: "t", initialTask: task, continuity: continuity)
                })
            self.repository = repository
            self.hosted = hosted
            do {
                try await hosted.wait(for: "The task is on screen") { continuity.model?.phase == .loaded }
                model = try #require(continuity.model)
                // As after a change of layout: the field takes the place of the formatted notes.
                continuity.edit(.notes)
                try await hosted.wait(for: "The notes have the keyboard") {
                    hosted.field(showing: Self.start)?.isFirstResponder == true
                }
                field = try await hosted.edit(Self.start, at: NSRange(location: Self.start.utf16.count, length: 0))
            } catch {
                hosted.close()
                throw error
            }
        }

        /// Another device saves `notes`, and a sync brings its revision.
        func otherDeviceSaves(_ notes: String) async throws {
            var revised = try #require(await repository.task("t"))
            revised.notes = notes
            await repository.receiveRevision(revised)
            try await hosted.wait(for: "The revision has arrived") { self.model.task?.notes == notes }
        }

        var storedNotes: String? {
            get async { await repository.task("t")?.notes }
        }
    }

    @Test(
        "Another device's change reaches notes without unsaved text and leaves the insertion point in its line",
        arguments: [false, true])
    func revisionWithoutUnsavedText(typedAndSavedFirst: Bool) async throws {
        let detail = try await Detail()
        defer { detail.hosted.close() }
        var line = Detail.start
        if typedAndSavedFirst {
            try await typeText("!", into: detail.field, of: detail.hosted)
            await detail.model.commitNotes()
            line += "!"
            try #require(await detail.storedNotes == line)
        }
        let caret = line.utf16.count
        try #require(detail.field.selectedRange == NSRange(location: caret, length: 0))

        for (notes, expected) in [(line + "\nButter", caret), ("Eggs\n" + line + "\nButter", caret + 5)] {
            try await detail.otherDeviceSaves(notes)
            #expect(detail.field.text == notes)
            #expect(detail.hosted.field(showing: notes) === detail.field, "The same editor goes on")
            #expect(detail.field.isFirstResponder)
            #expect(detail.field.selectedRange == NSRange(location: expected, length: 0))
            #expect(detail.model.noteConflict == nil)
        }

        try await typeText(" ö", into: detail.field, of: detail.hosted)
        await detail.model.commitNotes()
        #expect(await detail.storedNotes == "Eggs\n\(line) ö\nButter")
    }

    @Test("Another device's change leaves unsaved text and its insertion point alone, and both notes are kept")
    func revisionWithUnsavedText() async throws {
        let detail = try await Detail()
        defer { detail.hosted.close() }
        try await typeText("\nButter", into: detail.field, of: detail.hosted)
        let caret = detail.field.selectedRange

        for theirs in ["Eggs\nMilk\nBread", "Eggs"] {
            try await detail.otherDeviceSaves(theirs)
            #expect(detail.field.text == "Milk\nBread\nButter")
            #expect(detail.hosted.field(showing: "Milk\nBread\nButter") === detail.field, "The same editor goes on")
            #expect(detail.field.isFirstResponder)
            #expect(detail.field.selectedRange == caret)
            #expect(detail.model.noteConflict?.storedNotes == theirs)
        }

        try await typeText("!", into: detail.field, of: detail.hosted)
        #expect(detail.field.text == "Milk\nBread\nButter!")
        await detail.model.commitNotes()
        #expect(await detail.storedNotes == "Eggs")
        #expect(detail.model.noteConflict?.draft == "Milk\nBread\nButter!")
    }

    @Test("Another device's change does not end a composition, and both notes are kept")
    func revisionWhileComposing() async throws {
        let detail = try await Detail()
        defer { detail.hosted.close() }
        let end = Detail.start.utf16.count
        detail.field.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0))
        try await detail.hosted.settle()
        try #require(detail.field.markedTextRange != nil)

        try await detail.otherDeviceSaves("Eggs\nMilk\nBread")
        #expect(detail.field.isFirstResponder)
        #expect(detail.field.markedTextRange != nil, "Still composed")
        #expect(detail.field.text == "Milk\nBreadか")
        #expect(detail.field.selectedRange == NSRange(location: end + 1, length: 0))

        detail.field.setMarkedText("仮名", selectedRange: NSRange(location: 2, length: 0))
        detail.field.unmarkText()
        try await detail.hosted.settle()
        #expect(detail.field.text == "Milk\nBread仮名")
        #expect(detail.field.selectedRange == NSRange(location: end + 2, length: 0))

        await detail.model.commitNotes()
        #expect(await detail.storedNotes == "Eggs\nMilk\nBread")
        #expect(detail.model.noteConflict?.draft == "Milk\nBread仮名")
        #expect(detail.model.noteConflict?.storedNotes == "Eggs\nMilk\nBread")
    }
}
#endif
