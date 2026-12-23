import Foundation
import SwiftUI
import Testing
@testable import OpenTodo

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
#endif

/// Issue #23: the insertion point stays where the user types in a task's title, also
/// while a new time is typed into the middle of it. On the Mac also in the notes, and while
/// the title or the notes change elsewhere (a sync, Undo, another window). Invented data only.
@MainActor
@Suite("Task detail title: the insertion point stays put", .serialized)
struct TaskDetailTitleSelectionTests {
    struct Case: Sendable, CustomTestStringConvertible {
        var old: String
        var new: String
        var selection: NSRange
        var expected: NSRange
        var testDescription: String { "\(old) → \(new) at \(selection)" }
    }

    nonisolated static let cases: [Case] = [
        // Unchanged text: the selection stays.
        Case(
            old: "Anna anrufen", new: "Anna anrufen", selection: NSRange(location: 4, length: 0),
            expected: NSRange(location: 4, length: 0)),
        // A change after the caret: it keeps its offset.
        Case(
            old: "Anna anrufen", new: "Anna anrufen 8Uhr", selection: NSRange(location: 4, length: 0),
            expected: NSRange(location: 4, length: 0)),
        // A change before the caret: it keeps its distance from the end.
        Case(
            old: "Anna 9 Uhr anrufen", new: "Anna 8 Uhr anrufen", selection: NSRange(location: 11, length: 0),
            expected: NSRange(location: 11, length: 0)),
        Case(
            old: "Anna anrufen", new: "Morgen Anna anrufen", selection: NSRange(location: 5, length: 0),
            expected: NSRange(location: 12, length: 0)),
        // The caret inside replaced words: after the new words.
        Case(
            old: "Anna um 9 anrufen", new: "Anna um 10:30 anrufen", selection: NSRange(location: 9, length: 0),
            expected: NSRange(location: 13, length: 0)),
        // A selection around a change grows with it.
        Case(
            old: "Anna 9 Uhr anrufen", new: "Anna 10 Uhr anrufen", selection: NSRange(location: 5, length: 5),
            expected: NSRange(location: 5, length: 6)),
        // Remote insertions at the leading edge stay outside the selection.
        Case(
            old: "Milk\nBread", new: "Milk\nButter\nBread", selection: NSRange(location: 5, length: 5),
            expected: NSRange(location: 12, length: 5)),
        Case(
            old: "Buy milk", new: "Buy fresh milk", selection: NSRange(location: 4, length: 4),
            expected: NSRange(location: 10, length: 4)),
        Case(
            old: "Buy milk", new: "Buy fresh milk", selection: NSRange(location: 0, length: 4),
            expected: NSRange(location: 0, length: 4)),
        // Emoji count as two UTF-16 units, as in NSRange.
        Case(
            old: "🌱 gießen", new: "🌱 morgen gießen", selection: NSRange(location: 3, length: 0),
            expected: NSRange(location: 3, length: 0)),
        // Shorter text: never past the end.
        Case(
            old: "Anna anrufen 8 Uhr", new: "Anna", selection: NSRange(location: 18, length: 0),
            expected: NSRange(location: 4, length: 0)),
        Case(
            old: "Anna", new: "", selection: NSRange(location: 2, length: 0),
            expected: NSRange(location: 0, length: 0)),
    ]

    @Test("A title replaced from elsewhere keeps the selection relative to the change", arguments: cases)
    func replaced(_ example: Case) {
        #expect(TitleSelection.range(example.selection, from: example.old, to: example.new) == example.expected)
    }

    @Observable
    final class Title {
        var text: String
        var focused = true
        init(_ text: String) { self.text = text }
    }

    #if os(iOS)
    private struct Host: View {
        @Bindable var title: Title
        let savedTitle: String
        var body: some View {
            TaskDetailTitleField(
                text: $title.text, isFocused: title.focused, onFocusChange: { _ in },
                onEscape: { title.text = savedTitle }
            )
            .frame(width: 320, alignment: .topLeading)
        }
    }

    private func textView(in view: UIView) -> UITextView? {
        if let found = view as? UITextView { return found }
        for subview in view.subviews {
            if let found = textView(in: subview) { return found }
        }
        return nil
    }

    /// Wait for the host to apply the model. Never wait for the expected
    /// selection itself: that is the behaviour under test.
    private func displayedField(in window: UIWindow, showing text: String) async throws -> UITextView {
        let deadline = ContinuousClock.now + .seconds(3)
        repeat {
            window.layoutIfNeeded()
            if let field = textView(in: window), field.text == text { return field }
            try await Task.sleep(for: .milliseconds(20))
        } while ContinuousClock.now < deadline
        let field = try #require(textView(in: window), "The title field holds a text view")
        try #require(field.text == text, "The host applied the title binding")
        return field
    }

    @Test("A title that takes the keyboard before its focus binding catches up keeps it until Done")
    func delayedFocus() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let title = Title("Book")
        title.focused = false
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Host(title: title, savedTitle: title.text))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let field = try await displayedField(in: window, showing: title.text)
        try #require(field.becomeFirstResponder())
        // Force a representable update while the surrounding screen still has Notes focused.
        title.text = "Book train"
        _ = try await displayedField(in: window, showing: title.text)
        await Task.yield()
        try #require(field.isFirstResponder)
        title.focused = true
        title.text = "Book train tickets"
        _ = try await displayedField(in: window, showing: title.text)
        try #require(field.isFirstResponder)
        title.focused = false
        let deadline = ContinuousClock.now + .seconds(3)
        while field.isFirstResponder && ContinuousClock.now < deadline {
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!field.isFirstResponder)
    }

    @Test("Typing a time into the middle of a title keeps the insertion point after each keystroke")
    func typingInTheMiddle() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let title = Title("Anna anrufen")
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 200)
        window.rootViewController = UIHostingController(rootView: Host(title: title, savedTitle: title.text))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let field = try await displayedField(in: window, showing: title.text)
        #expect(field.accessibilityIdentifier == "task-title-field")
        // Set the starting caret before attaching the keyboard. Changing selection
        // synchronously during attachment can block UIKit's keyboard task queue.
        field.selectedRange = NSRange(location: 5, length: 0)
        try #require(field.becomeFirstResponder(), "The field takes the keyboard")
        await Task.yield()
        try #require(field.isFirstResponder)
        try #require(field.selectedRange == NSRange(location: 5, length: 0))
        for (index, character) in "8 Uhr ".enumerated() {
            field.insertText(String(character))
            // Exercise the SwiftUI round trip even for synchronous insertText.
            for _ in 0..<3 {
                try await Task.sleep(for: .milliseconds(20))
                window.layoutIfNeeded()
            }
            #expect(field.selectedRange == NSRange(location: 6 + index, length: 0), "after “\(character)”")
        }
        #expect(title.text == "Anna 8 Uhr anrufen")
        #expect(field.text == "Anna 8 Uhr anrufen")

        // A change from elsewhere, before the caret: the caret stays after the typed words.
        title.text = "Anna 9 Uhr anrufen"
        let updated = try await displayedField(in: window, showing: title.text)
        #expect(updated === field)
        #expect(field.text == "Anna 9 Uhr anrufen")
        #expect(field.selectedRange == NSRange(location: 11, length: 0))

        // The list checks for a text responder as soon as the draft is restored.
        // This must hold even before the next SwiftUI layout pass.
        let escape = try #require(field.keyCommands?.first { $0.input == UIKeyCommand.inputEscape })
        let action = try #require(escape.action)
        try #require(UIApplication.shared.sendAction(action, to: field, from: escape, for: nil))
        #expect(title.text == "Anna anrufen")
        #expect(!field.isFirstResponder)
    }
    #endif

    #if os(macOS)
    /// Text typed with the keyboard: several characters, umlauts and emoji (two UTF-16 units).
    struct Typing: Sendable, CustomTestStringConvertible {
        var typed: String
        var testDescription: String { "“\(typed)”" }
    }

    nonisolated static let typings: [Typing] = [
        Typing(typed: "8 Uhr "), Typing(typed: "über "), Typing(typed: "Straße "), Typing(typed: "🌱 "),
        Typing(typed: "👩‍👩‍👧 "),
    ]

    private struct MacHost: View {
        @Bindable var title: Title
        var body: some View {
            TaskDetailTitleField(text: $title.text)
                .frame(width: 320, alignment: .topLeading)
        }
    }

    private struct NotesHost: View {
        @Bindable var notes: Title
        var body: some View {
            SelectionKeepingTextField(text: $notes.text, prompt: Text(verbatim: "Notes")) {
                Text(verbatim: "Notes")
            }
            .labelsHidden()
            .lineLimit(3...)
            .frame(width: 320, alignment: .topLeading)
        }
    }

    private struct ModelHost: View {
        @Bindable var model: TaskDetailModel
        var body: some View {
            TaskDetailTitleField(text: $model.titleDraft)
                .frame(width: 320, alignment: .topLeading)
        }
    }

    /// A window of this process only, out of sight and never ordered in: the field takes
    /// the keyboard in it as in the inspector, and nothing reaches the screen.
    @MainActor
    private final class Hosted {
        let window: NSWindow
        let field: NSTextField

        init(_ view: some View) async throws {
            window = NSWindow(
                contentRect: NSRect(x: -20_000, y: -20_000, width: 360, height: 220), styleMask: [.titled],
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: view)
            try await Self.settle(window)
            let content = try #require(window.contentView)
            field = try #require(Self.editableField(in: content), "The view holds a field")
            try #require(window.makeFirstResponder(field), "The field takes the keyboard")
            try await Self.settle(window)
        }

        /// The field editor, while the field has the keyboard.
        var editor: NSTextView? { field.currentEditor() as? NSTextView }

        /// Where the insertion point or the selection is, in UTF-16.
        var selection: NSRange? { editor?.selectedRange() }

        /// Puts the insertion point at `location`, as a click between two letters does.
        func place(at location: Int) async throws {
            try #require(editor).setSelectedRange(NSRange(location: location, length: 0))
            try await settle()
        }

        /// One key press as the input system delivers it to the text view.
        func type(_ text: String) async throws {
            try #require(editor).insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            try await settle()
        }

        /// Composed text, as an input method or a dead key shows it before it is committed.
        func compose(_ text: String) async throws {
            try #require(editor).setMarkedText(
                text, selectedRange: NSRange(location: (text as NSString).length, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0))
            try await settle()
        }

        func settle() async throws { try await Self.settle(window) }

        func close() {
            _ = window.makeFirstResponder(nil)
            window.close()
        }

        /// Lets SwiftUI apply a change of the binding to the field, and the field its edit
        /// to the binding.
        static func settle(_ window: NSWindow) async throws {
            for _ in 0..<4 {
                try await Task.sleep(for: .milliseconds(20))
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }
        }

        private static func editableField(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            for subview in view.subviews {
                if let found = editableField(in: subview) { return found }
            }
            return nil
        }
    }

    @Test(
        "Typing into the middle of a title on the Mac keeps the insertion point after each keystroke",
        arguments: typings)
    func typingInTheMiddleOnMac(_ typing: Typing) async throws {
        let title = Title("Anna anrufen")
        let hosted = try await Hosted(MacHost(title: title))
        defer { hosted.close() }
        try await hosted.place(at: 5)

        var expected = 5
        for character in typing.typed {
            try await hosted.type(String(character))
            expected += String(character).utf16.count
            #expect(hosted.selection == NSRange(location: expected, length: 0), "after “\(character)”")
        }
        #expect(title.text == "Anna \(typing.typed)anrufen")
        #expect(hosted.editor?.string == "Anna \(typing.typed)anrufen")
    }

    @Test("Composed text in the middle of a title on the Mac: an input method and a dead key")
    func composingInTheMiddleOnMac() async throws {
        let title = Title("Anna anrufen")
        let hosted = try await Hosted(MacHost(title: title))
        defer { hosted.close() }
        try await hosted.place(at: 5)

        // Japanese input: the reading grows, then the chosen word is committed.
        for reading in ["k", "か", "かな"] {
            try await hosted.compose(reading)
            #expect(hosted.editor?.hasMarkedText() == true)
            #expect(hosted.selection == NSRange(location: 5 + (reading as NSString).length, length: 0))
        }
        // Nothing is saved while the text is composed.
        #expect(title.text == "Anna anrufen")
        try await hosted.type("仮名")
        #expect(hosted.editor?.hasMarkedText() == false)
        #expect(title.text == "Anna 仮名anrufen")
        #expect(hosted.selection == NSRange(location: 7, length: 0))

        // A dead key: ¨, then the letter it goes with.
        try await hosted.compose("¨")
        try await hosted.type("ü")
        #expect(title.text == "Anna 仮名üanrufen")
        #expect(hosted.selection == NSRange(location: 8, length: 0))
    }

    @Test(
        "A title replaced from elsewhere on the Mac keeps the selection relative to the change",
        arguments: cases)
    func replacedOnMac(_ example: Case) async throws {
        let title = Title(example.old)
        let hosted = try await Hosted(MacHost(title: title))
        defer { hosted.close() }
        hosted.editor?.setSelectedRange(example.selection)
        try await hosted.settle()

        title.text = example.new
        try await hosted.settle()
        #expect(hosted.editor?.string == example.new)
        #expect(hosted.selection == example.expected)
    }

    @Test("Restoring a previous edit from another window keeps the next space in the middle")
    func restoredEditOnMac() async throws {
        let title = Title("Anna anrufen")
        let hosted = try await Hosted(MacHost(title: title))
        defer { hosted.close() }
        try await hosted.place(at: 5)
        try await hosted.type("heute")
        let typed = title.text
        try #require(typed == "Anna heuteanrufen")
        title.text = "Morgen: " + typed
        try await hosted.settle()
        #expect(hosted.selection == NSRange(location: 18, length: 0))
        title.text = typed
        try await hosted.settle()
        #expect(hosted.selection == NSRange(location: 10, length: 0))
        try await hosted.type(" ")
        #expect(title.text == "Anna heute anrufen")
    }

    @Test("Notes replaced from elsewhere on the Mac keep the insertion point in its line")
    func notesReplacedOnMac() async throws {
        let notes = Title("Milk\nBread")
        let hosted = try await Hosted(NotesHost(notes: notes))
        defer { hosted.close() }
        try await hosted.place(at: 7)  // "Milk\nBr|ead"

        notes.text = "Eggs\nMilk\nBread"
        try await hosted.settle()
        #expect(hosted.selection == NSRange(location: 12, length: 0))
        try await hosted.type("ö")
        #expect(notes.text == "Eggs\nMilk\nBröead")
        #expect(hosted.selection == NSRange(location: 13, length: 0))
    }

    /// Waits until `condition` holds, for at most two seconds.
    private func waitUntil(_ hosted: Hosted, _ condition: () async throws -> Bool) async throws {
        for _ in 0..<40 {
            if try await condition() { return }
            try await hosted.settle()
        }
        Issue.record("Timed out")
    }

    @Test("The inspector's title on the Mac: a change stored elsewhere, typing and saving keep the insertion point")
    func storedChangesOnMac() async throws {
        let id = TaskID("caret-title")
        let repository = FixtureRepository(tasks: [
            TaskItem(id: id, title: "Pay the electricity bill", createdAt: .distantPast, position: 1)
        ])
        let lists = TaskLists(repository: repository)
        let model = lists.detailModel(id)
        let running = Task { await model.run() }
        defer { running.cancel() }
        let hosted = try await Hosted(ModelHost(model: model))
        defer { hosted.close() }
        try await waitUntil(hosted) { model.phase == .loaded && hosted.editor?.string == "Pay the electricity bill" }
        try await hosted.place(at: 4)  // "Pay |the electricity bill"

        // Another device renames the task before the user types: the draft follows the
        // stored title, and the insertion point stays before "the".
        let stored = try #require(try await repository.currentTask(id))
        var renamed = stored
        renamed.title = "Today: Pay the electricity bill"
        _ = try await repository.perform(try #require(Command.update(stored, to: renamed)))
        try await waitUntil(hosted) { hosted.editor?.string == "Today: Pay the electricity bill" }
        #expect(hosted.selection == NSRange(location: 11, length: 0))

        for (index, character) in "now ".enumerated() {
            try await hosted.type(String(character))
            #expect(hosted.selection == NSRange(location: 12 + index, length: 0), "after “\(character)”")
        }
        #expect(model.titleDraft == "Today: Pay now the electricity bill")

        // Saved while the field keeps the keyboard: nothing moves.
        await model.commitTitle()
        try await hosted.settle()
        #expect(try await repository.currentTask(id)?.title == "Today: Pay now the electricity bill")
        #expect(hosted.editor?.string == "Today: Pay now the electricity bill")
        #expect(hosted.selection == NSRange(location: 15, length: 0))

        // A change after the insertion point once the draft is saved: it stays put.
        let saved = try #require(try await repository.currentTask(id))
        var synced = saved
        synced.title = saved.title + " (paid)"
        _ = try await repository.perform(try #require(Command.update(saved, to: synced)))
        try await waitUntil(hosted) { hosted.editor?.string == "Today: Pay now the electricity bill (paid)" }
        #expect(hosted.selection == NSRange(location: 15, length: 0))
        try await hosted.type("ü")
        #expect(model.titleDraft == "Today: Pay now üthe electricity bill (paid)")
    }
    #endif
}
