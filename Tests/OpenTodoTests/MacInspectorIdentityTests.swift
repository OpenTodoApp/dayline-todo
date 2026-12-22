#if os(macOS)
import AppKit
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI
import Testing
@testable import OpenTodo

/// Which editor the Mac inspector shows, and where its selection is, while the task changes
/// elsewhere and while another task or account takes its place (issue #49). The other account
/// has a task with the same ID. Each case has a window of its own that stays invisible, and
/// text goes straight to its field editor. Invented data only.
@MainActor
@Suite("The Mac inspector's editors keep to their task", .serialized)
struct MacInspectorIdentityTests {
    /// What the window shows.
    @Observable
    @MainActor
    final class Shown {
        var repository: FixtureRepository
        var taskID: TaskID
        var isOpen = true
        /// Hears which version of the task the inspector shows.
        @ObservationIgnored let tasks = MacShownTasks()

        init(_ taskID: TaskID, in repository: FixtureRepository) {
            self.repository = repository
            self.taskID = taskID
        }
    }

    /// The identity that `AccountWindow` gives a window's content.
    private struct WindowContent: View {
        let shown: Shown

        var body: some View {
            if shown.isOpen {
                Shell(repository: shown.repository, shown: shown)
                    .id(ObjectIdentifier(shown.repository))
            }
        }
    }

    /// As in `MacShell`, the lists are made once for each identity.
    private struct Shell: View {
        let shown: Shown
        @State private var lists: TaskLists
        @FocusState private var focus: MacFocus?

        init(repository: FixtureRepository, shown: Shown) {
            self.shown = shown
            _lists = State(initialValue: TaskLists(repository: repository))
        }

        var body: some View {
            MacInspector(
                lists: lists, taskID: shown.taskID, initialTask: nil, focus: $focus, shownTasks: shown.tasks
            )
            .frame(width: 320, height: 740)
        }
    }

    @MainActor
    private final class Hosted {
        let window: NSWindow

        init(_ shown: Shown) {
            let content = NSHostingController(rootView: WindowContent(shown: shown))
            content.sceneBridgingOptions = []
            window = NSWindow(
                contentRect: CGRect(x: 0, y: 0, width: 320, height: 740),
                styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentViewController = content
            window.alphaValue = 0
            window.orderFrontRegardless()
        }

        func close() {
            window.close()
            window.contentViewController = nil
        }

        /// Gives the keyboard to the field with `text` and returns its field editor.
        func edit(_ text: String) async throws -> NSTextView {
            let deadline = ContinuousClock.now + .seconds(5)
            while (window.firstResponder as? NSTextView)?.string != text, ContinuousClock.now < deadline {
                if let field = field(showing: text) { window.makeFirstResponder(field) }
                try await settle()
            }
            let editor = try #require(window.firstResponder as? NSTextView)
            try #require(editor.string == text)
            return editor
        }

        /// The editable field with `text`, `nil` without one.
        func field(showing text: String) -> NSView? {
            window.contentView.flatMap { Self.field(showing: text, in: $0) }
        }

        /// Lets SwiftUI hand changes to AppKit and back.
        func settle() async throws {
            for _ in 0..<3 {
                try await Task.sleep(for: .milliseconds(20))
                window.contentView?.layoutSubtreeIfNeeded()
            }
        }

        private static func field(showing text: String, in view: NSView) -> NSView? {
            if let field = view as? NSTextField, field.isEditable, field.stringValue == text { return field }
            if let field = view as? NSTextView, field.isEditable, field.string == text { return field }
            for child in view.subviews {
                if let field = field(showing: text, in: child) { return field }
            }
            return nil
        }
    }

    private static let start = Date(timeIntervalSince1970: 0)

    private func insert(_ text: String, into editor: NSTextView, of hosted: Hosted) async throws {
        editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        try await hosted.settle()
    }

    private func waitUntil(_ hosted: Hosted, _ condition: @MainActor () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if try await condition() { return }
            try await hosted.settle()
        }
        try #require(try await condition(), "Timed out")
    }

    // MARK: Changes elsewhere

    @Test("A note changed elsewhere before the user types keeps the editor and what is selected in it")
    func noteChangedElsewhere() async throws {
        let task = TaskItem(id: "t", title: "Groceries", notes: "Milk\nBread", createdAt: Self.start)
        let repository = FixtureRepository(tasks: [task])
        let hosted = Hosted(Shown("t", in: repository))
        defer { hosted.close() }
        let editor = try await hosted.edit("Milk\nBread")
        editor.setSelectedRange(NSRange(location: 5, length: 5))  // "Bread"
        try await hosted.settle()

        var revised = task
        revised.notes = "Eggs\nMilk\nBread"
        await repository.receiveRevision(revised)
        try await waitUntil(hosted) { editor.string == "Eggs\nMilk\nBread" }
        try await hosted.settle()
        #expect(hosted.window.firstResponder === editor)
        #expect(editor.selectedRange() == NSRange(location: 10, length: 5))
    }

    @Test("Other fields changed elsewhere leave the title being typed and its insertion point alone")
    func otherFieldsChangedElsewhere() async throws {
        let task = TaskItem(id: "t", title: "Anna anrufen", createdAt: Self.start)
        let repository = FixtureRepository(projects: [Project(id: "garden", name: "Garden")], tasks: [task])
        let shown = Shown("t", in: repository)
        let hosted = Hosted(shown)
        defer { hosted.close() }
        let editor = try await hosted.edit("Anna anrufen")
        editor.setSelectedRange(NSRange(location: 5, length: 0))
        try await insert("bitte ", into: editor, of: hosted)
        try #require(editor.string == "Anna bitte anrufen")

        // The project names itself above the title, and the notes appear below it.
        var revised = task
        revised.projectID = "garden"
        revised.priority = 1
        revised.notes = "Ask for seeds"
        await repository.receiveRevision(revised)
        try await waitUntil(hosted) { shown.tasks.inspected?.projectID == "garden" }
        try await hosted.settle()
        #expect(hosted.window.firstResponder === editor)
        #expect(editor.string == "Anna bitte anrufen")
        #expect(editor.selectedRange() == NSRange(location: 11, length: 0))

        try await insert("noch ", into: editor, of: hosted)
        #expect(editor.string == "Anna bitte noch anrufen")
        #expect(editor.selectedRange() == NSRange(location: 16, length: 0))
        #expect(await repository.task("t")?.title == "Anna anrufen", "Nothing is saved while the user types")
    }

    // MARK: Another task, another account, a closed window

    enum Departure: String, Sendable, CaseIterable {
        case anotherTask, anotherAccount
        /// The window's content goes, as when the window closes.
        case contentGoes
    }

    private func server(_ name: String) -> FixtureRepository {
        FixtureRepository(
            tasks: (["t", "u"] as [TaskID]).map { id in
                TaskItem(id: id, title: "\(name) \(id.rawValue)", createdAt: Self.start)
            })
    }

    @Test(
        "Typed text is saved to its own task, and what is shown next has an editor of its own",
        arguments: Departure.allCases)
    func typedTextKeepsToItsTask(_ departure: Departure) async throws {
        let (home, work) = (server("Home"), server("Work"))
        let shown = Shown("t", in: home)
        let hosted = Hosted(shown)
        defer { hosted.close() }
        let editor = try await hosted.edit("Home t")
        editor.setSelectedRange(NSRange(location: 4, length: 0))
        try await insert(" typed", into: editor, of: hosted)
        try #require(editor.string == "Home typed t")

        switch departure {
        case .anotherTask: shown.taskID = "u"
        case .anotherAccount: shown.repository = work
        case .contentGoes: shown.isOpen = false
        }
        try await waitUntil(hosted) { await home.task("t")?.title == "Home typed t" }
        try await waitUntil(hosted) { hosted.field(showing: "Home typed t") == nil }

        if departure != .contentGoes {
            let next = departure == .anotherTask ? "Home u" : "Work t"
            let nextEditor = try await hosted.edit(next)
            nextEditor.setSelectedRange(NSRange(location: 4, length: 0))
            try await insert("!", into: nextEditor, of: hosted)
            #expect(nextEditor.string == next.replacingOccurrences(of: " ", with: "! "))
            #expect(nextEditor.selectedRange() == NSRange(location: 5, length: 0))
        }
        #expect(await home.task("t")?.title == "Home typed t")
        #expect(await home.task("u")?.title == "Home u")
        #expect(await work.task("t")?.title == "Work t")
    }
}
#endif
