import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI
import Testing
@testable import OpenTodo

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Words are recognised after typing paused, when text may be selected already. Highlighting
/// them changes no characters, so the selection stays: collapsed to its end, the next word was
/// added to the selected one instead of replacing it. Uses Quick Add's own text view.
@MainActor
@Suite("Quick Add title selection", .serialized)
struct QuickAddTitleSelectionTests {
    nonisolated private static let line = "👩‍👩‍👧 Call 👍🏽 later p1"

    @Test("Highlighting recognised words keeps the selection", arguments: ["Call", "👍🏽 later p", line])
    func highlightKeepsSelection(_ selected: String) async throws {
        let title = try await TitleTextView(line: Self.line)
        defer { title.close() }
        let range = (Self.line as NSString).range(of: selected)
        try await title.select([range])

        try await title.recognise("p1")
        #expect(title.selectedRanges == [range])
        #expect(title.text == Self.line)

        title.type("Ring")
        #expect(title.model.title == Self.line.replacingOccurrences(of: selected, with: "Ring"))
    }

    @Test("Highlighting recognised words keeps the insertion point")
    func highlightKeepsInsertionPoint() async throws {
        let title = try await TitleTextView(line: Self.line)
        defer { title.close() }
        let caret = NSRange(location: (Self.line as NSString).range(of: " later").location, length: 0)
        try await title.select([caret])

        try await title.recognise("p1")
        #expect(title.selectedRanges == [caret])
        title.type("!")
        #expect(title.model.title == "👩‍👩‍👧 Call 👍🏽! later p1")
    }

    #if os(macOS)
    // SwiftUI gives a `UITextView` only the first of several ranges.
    @Test("Highlighting recognised words keeps several selected ranges")
    func highlightKeepsSeveralRanges() async throws {
        let title = try await TitleTextView(line: Self.line)
        defer { title.close() }
        let ranges = ["👩‍👩‍👧", "later"].map { (Self.line as NSString).range(of: $0) }
        try await title.select(ranges)

        try await title.recognise("p1")
        #expect(title.selectedRanges == ranges)
    }
    #endif
}

/// Recognises a priority, but only once the test says so.
private actor LateParser: QuickAddParsing {
    private var words: String?
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func parse(_ line: String) async throws -> QuickAddParseResult? {
        if words == nil { await withCheckedContinuation { waiting.append($0) } }
        guard let words, let found = line.range(of: words) else { return nil }
        let start = line.distance(from: line.startIndex, to: found.lowerBound)
        let token = QuickAddToken(value: .priority(1), range: start..<(start + words.count), in: line)
        return QuickAddParseResult(tokens: [token].compactMap(\.self))
    }

    func answer(_ words: String) {
        self.words = words
        for parse in waiting { parse.resume() }
        waiting = []
    }
}

/// Quick Add in a window, and the platform's text view behind its title.
@MainActor
private final class TitleTextView {
    private enum Failure: Error { case timedOut }

    let model: QuickAddModel
    private let parser = LateParser()
    private let window: PlatformWindow
    private let view: PlatformTextView

    init(line: String) async throws {
        let repository = FixtureRepository()
        model = QuickAddModel(
            repository: repository, projects: TaskLists(repository: repository).projects,
            store: InMemoryQuickAddDraftStore(), parsing: parser, parseDelay: .zero)
        model.present(in: .inbox)
        model.title = line
        let content = QuickAddView(model: model, style: .popover)
            .environment(\.repository, repository)
            .environment(\.quickAddFocusesTitle, false)
            .frame(width: 400, height: 700, alignment: .topLeading)
        #if os(iOS)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: content)
        window.rootViewController = host
        window.makeKeyAndVisible()
        let root: UIView = host.view
        #else
        window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 400, height: 700), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        let root = NSHostingView(rootView: content)
        window.contentView = root
        #endif
        view = try await Self.wait { Self.textView(in: root).flatMap { Self.text(of: $0) == line ? $0 : nil } }
        #if os(iOS)
        view.becomeFirstResponder()
        #else
        window.makeFirstResponder(view)
        #endif
    }

    var text: String { Self.text(of: view) }

    var selectedRanges: [NSRange] {
        #if os(iOS)
        [view.selectedRange]
        #else
        view.selectedRanges.map(\.rangeValue)
        #endif
    }

    func select(_ ranges: [NSRange]) async throws {
        #if os(iOS)
        view.selectedRange = ranges[0]
        #else
        view.selectedRanges = ranges.map { NSValue(range: $0) }
        #endif
        // SwiftUI hears of the selection before the words are recognised.
        try await Task.sleep(for: .milliseconds(100))
        try #require(selectedRanges == ranges)
    }

    /// Lets the parser answer and waits until exactly `words` are highlighted.
    func recognise(_ words: String) async throws {
        try #require(highlighted.isEmpty)
        await parser.answer(words)
        _ = try await Self.wait { self.highlighted == [words] ? true : nil }
        try await Task.sleep(for: .milliseconds(100))
    }

    func type(_ text: String) {
        #if os(iOS)
        view.insertText(text)
        #else
        view.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        #endif
    }

    func close() {
        #if os(iOS)
        window.isHidden = true
        window.rootViewController = nil
        #else
        window.contentView = nil
        window.close()
        #endif
    }

    private var highlighted: [String] {
        let storage: NSTextStorage? = view.textStorage
        guard let storage else { return [] }
        var words: [String] = []
        let all = NSRange(location: 0, length: storage.length)
        storage.enumerateAttribute(.backgroundColor, in: all) { color, range, _ in
            if color != nil { words.append((storage.string as NSString).substring(with: range)) }
        }
        return words
    }

    private static func text(of view: PlatformTextView) -> String {
        #if os(iOS)
        view.text
        #else
        view.string
        #endif
    }

    private static func textView(in view: PlatformView) -> PlatformTextView? {
        if let match = view as? PlatformTextView { return match }
        return view.subviews.lazy.compactMap { textView(in: $0) }.first
    }

    private static func wait<Value>(for value: () -> Value?) async throws -> Value {
        let deadline = ContinuousClock.now + .seconds(10)
        repeat {
            if let value = value() { return value }
            try await Task.sleep(for: .milliseconds(20))
        } while ContinuousClock.now < deadline
        throw Failure.timedOut
    }
}

#if os(iOS)
private typealias PlatformView = UIView
private typealias PlatformTextView = UITextView
private typealias PlatformWindow = UIWindow
#else
private typealias PlatformView = NSView
private typealias PlatformTextView = NSTextView
private typealias PlatformWindow = NSWindow
#endif
