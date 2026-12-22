import Foundation
import Synchronization

/// The start of a task's notes as one line of plain text, for the muted line under a task
/// row's title (owner decision of 2026-12-11). Pure, so it is tested on Linux.
///
/// The notes are Markdown (``OpenTodoModel/TaskItem/notes``). The preview keeps their
/// words and drops the markup: heading, quote and list markers, emphasis, code marks,
/// link targets (the link's text stays), images' targets (the description stays), HTML
/// tags and rules. Line breaks and runs of spaces become one space. Text longer than
/// ``maximumLength`` characters ends with "…", cut between words where one ends nearby.
/// Nothing is added: notes that are empty, or hold only markup, have no preview.
public enum NotesPreview {
    /// The most characters a preview has, the "…" included. A row shows one line and cuts
    /// what doesn't fit; this bounds the text VoiceOver reads and the work per row.
    public static let maximumLength = 140

    /// The notes' characters that are read at all. A preview never needs more, and notes
    /// can be 64 KB.
    static let scannedLength = 1_000

    /// The preview of `notes`, or `nil` when there is nothing to show.
    public static func text(for notes: String?, maximumLength: Int = maximumLength) -> String? {
        guard let notes, !notes.isEmpty, maximumLength > 1 else { return nil }
        let scanned = notes.prefix(scannedLength)
        let wasCut = scanned.endIndex < notes.endIndex
        var words: [String] = []
        for line in scanned.split(whereSeparator: \.isNewline) {
            words.append(contentsOf: plainText(ofLine: line).split(whereSeparator: \.isWhitespace).map(String.init))
        }
        let text = words.joined(separator: " ")
        guard !text.isEmpty else { return nil }
        return truncated(text, to: maximumLength, hasMore: wasCut)
    }

    /// ``text(for:maximumLength:)`` at the default length, remembered per notes text: a
    /// list row asks for its preview every time its `body` runs (when it scrolls into
    /// view, when anything in its list changes, and once a minute for the due texts), and
    /// taking the markup off again each time is work on the main thread while scrolling
    /// (issue #414). The same notes always give the same preview, so nothing can go stale.
    public static func cachedText(for notes: String?) -> String? {
        guard let notes, !notes.isEmpty else { return nil }
        return NotesPreviewCache.shared.text(for: notes)
    }

    /// Drops every remembered preview with the notes it was made from. The app calls it when
    /// the open account changes, so an account's notes, decrypted ones included, do not stay
    /// in memory after a switch or a sign-out (issue #81).
    public static func forgetCached() {
        NotesPreviewCache.shared.removeAll()
    }

    /// `true` when `preview` says nothing the title doesn't: the same text, whatever the
    /// case, the spacing and a cut's "…". VoiceOver then reads the title only.
    public static func duplicates(_ preview: String, title: String) -> Bool {
        let title = normalized(title)
        var preview = normalized(preview)
        if preview.hasSuffix("…") {
            preview.removeLast()
            preview = normalized(preview)
            return !preview.isEmpty && title.hasPrefix(preview)
        }
        return preview == title
    }

    private static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    // MARK: Lines

    /// One line of Markdown without its markup; empty for a line that is only markup (a
    /// rule, a code fence).
    static func plainText(ofLine line: Substring) -> String {
        var rest = line.drop(while: \.isWhitespace)
        if isFence(rest) || isRule(rest) { return "" }
        // Block markers can nest ("> - [ ] # Title"), so they are taken off in a loop.
        while let stripped = droppingBlockMarker(rest) {
            rest = stripped.drop(while: \.isWhitespace)
        }
        // A closing heading marker: "## Title ##".
        var text = inlineText(rest)
        while text.hasSuffix("#") { text.removeLast() }
        return text
    }

    private static func isFence(_ line: Substring) -> Bool {
        line.hasPrefix("```") || line.hasPrefix("~~~")
    }

    /// "---", "***", "___" and their spaced forms ("* * *"); a table's "|---|---|" too.
    private static func isRule(_ line: Substring) -> Bool {
        let marks = line.filter { !$0.isWhitespace }
        guard marks.count >= 3 else { return false }
        return marks.allSatisfy { $0 == "-" } || marks.allSatisfy { $0 == "*" } || marks.allSatisfy { $0 == "_" }
            || marks.allSatisfy { $0 == "=" } || marks.allSatisfy { "|-:".contains($0) }
    }

    /// `line` without its leading block marker, or `nil` when it has none.
    private static func droppingBlockMarker(_ line: Substring) -> Substring? {
        guard let first = line.first else { return nil }
        switch first {
        case "#":
            let after = line.drop { $0 == "#" }
            let level = line.count - after.count
            guard level <= 6, after.isEmpty || after.first?.isWhitespace == true else { return nil }
            return after
        case ">":
            return line.dropFirst()
        case "-", "*", "+":
            let after = line.dropFirst()
            guard after.first?.isWhitespace == true else { return nil }
            return after
        case "[":
            // A task list's box: "[ ] ", "[x] ".
            let box = line.prefix(3)
            guard box.count == 3, box.last == "]", let mark = box.dropFirst().first, " xX".contains(mark),
                line.dropFirst(3).first?.isWhitespace == true
            else { return nil }
            return line.dropFirst(3)
        default:
            // An ordered list: "1. ", "12) ".
            guard first.isASCII, first.isNumber else { return nil }
            let after = line.drop { $0.isASCII && $0.isNumber }
            guard line.count - after.count <= 9, let mark = after.first, mark == "." || mark == ")",
                after.dropFirst().first?.isWhitespace == true
            else { return nil }
            return after.dropFirst()
        }
    }

    // MARK: Inline markup

    /// `text` without emphasis and code marks, with a link's text in place of the link.
    private static func inlineText(_ text: Substring) -> String {
        let characters = Array(text)
        var result = ""
        var index = 0
        while index < characters.count {
            let character = characters[index]
            switch character {
            case "\\":
                // An escaped mark is the mark itself: "\*" is "*".
                if index + 1 < characters.count, characters[index + 1].isPunctuation || characters[index + 1].isSymbol {
                    result.append(characters[index + 1])
                    index += 2
                } else {
                    result.append(character)
                    index += 1
                }
            case "`", "*", "~":
                // Code marks, emphasis and strikethrough. A lone "*" or "~" between spaces
                // is the user's own character ("2 * 3", "~ 5 min").
                if character != "`", isStandalone(characters, at: index) {
                    result.append(character)
                }
                index += 1
            case "_":
                // Only at a word's edge: "snake_case" keeps its underscore.
                if isInsideWord(characters, at: index) || isStandalone(characters, at: index) {
                    result.append(character)
                }
                index += 1
            case "!" where index + 1 < characters.count && characters[index + 1] == "[":
                if let link = link(in: characters, at: index + 1) {
                    result.append(link.text)
                    index = link.end
                } else {
                    result.append(character)
                    index += 1
                }
            case "[":
                if let link = link(in: characters, at: index) {
                    result.append(link.text)
                    index = link.end
                } else {
                    result.append(character)
                    index += 1
                }
            case "<":
                if let tag = tag(in: characters, at: index) {
                    result.append(tag.text)
                    index = tag.end
                } else {
                    result.append(character)
                    index += 1
                }
            default:
                result.append(character)
                index += 1
            }
        }
        return result
    }

    private static func isStandalone(_ characters: [Character], at index: Int) -> Bool {
        let before = index == 0 || characters[index - 1].isWhitespace
        let after = index + 1 >= characters.count || characters[index + 1].isWhitespace
        return before && after
    }

    private static func isInsideWord(_ characters: [Character], at index: Int) -> Bool {
        guard index > 0, index + 1 < characters.count else { return false }
        let before = characters[index - 1]
        let after = characters[index + 1]
        return (before.isLetter || before.isNumber) && (after.isLetter || after.isNumber)
    }

    /// "[text](target)" or "[text][reference]" starting at the "[" at `start`: the text
    /// (itself without markup) and the index after the link. `nil` when it is not a link,
    /// so plain brackets stay as written.
    private static func link(in characters: [Character], at start: Int) -> (text: String, end: Int)? {
        guard let close = closing("]", of: "[", in: characters, from: start), close + 1 < characters.count else {
            return nil
        }
        let opener = characters[close + 1]
        guard opener == "(" || opener == "[" else { return nil }
        guard let end = closing(opener == "(" ? ")" : "]", of: opener, in: characters, from: close + 1) else {
            return nil
        }
        let text = inlineText(Substring(String(characters[(start + 1)..<close])))
        return (text, end + 1)
    }

    /// The index of the `close` that matches the `open` at `start`, on this line.
    private static func closing(_ close: Character, of open: Character, in characters: [Character], from start: Int)
        -> Int?
    {
        var depth = 0
        var index = start
        while index < characters.count {
            let character = characters[index]
            if character == "\\" {
                index += 2
                continue
            }
            if character == open {
                depth += 1
            } else if character == close {
                depth -= 1
                if depth == 0 { return index }
            }
            index += 1
        }
        return nil
    }

    /// An HTML tag ("<br>", "</b>") or an autolink ("<https://example.com>") at the "<" at
    /// `start`: a tag leaves a space, an autolink its address as the formatted note shows
    /// it (``NotesMarkdown/linkText(_:)``: a mail address without its `mailto:`). `nil` for
    /// any other "<" ("a < b").
    private static func tag(in characters: [Character], at start: Int) -> (text: String, end: Int)? {
        guard start + 1 < characters.count, let close = characters[start...].firstIndex(of: ">") else { return nil }
        let inner = String(characters[(start + 1)..<close])
        guard let first = inner.first, !inner.contains(where: \.isNewline) else { return nil }
        let isMail = inner.prefix(7).lowercased() == "mailto:"
        if inner.contains("://") || isMail, !inner.contains(where: \.isWhitespace) {
            return (NotesMarkdown.linkText(inner), close + 1)
        }
        guard first.isLetter || first == "/" else { return nil }
        return (" ", close + 1)
    }

    // MARK: Length

    /// `text` in at most `length` characters; a cut text ends with "…". The cut is at the
    /// last space of the final quarter when there is one, so no word is cut in two.
    private static func truncated(_ text: String, to length: Int, hasMore: Bool) -> String {
        guard text.count > length || (hasMore && text.count == length) else { return hasMore ? text + "…" : text }
        var kept = text.prefix(length - 1)
        if let space = kept.lastIndex(where: \.isWhitespace),
            kept.distance(from: kept.startIndex, to: space) >= (length - 1) * 3 / 4
        {
            kept = kept[..<space]
        }
        while let last = kept.last, last.isWhitespace || ",;:".contains(last) { kept.removeLast() }
        return String(kept) + "…"
    }
}

/// The previews of the notes that list rows showed lately (``NotesPreview/cachedText(for:)``).
///
/// - Keyed by the notes' text, so an edited note has a new entry and the old one is
///   simply not asked for again.
/// - More than ``limit`` entries empty the cache rather than grow it; a list on screen
///   needs a few dozen.
/// - Notes longer than ``longestCachedNotes`` bytes are not kept (a key holds on to its
///   text, and notes can be 64 KB); their preview is worked out each time, which reads
///   only their start.
/// - Safe from any thread: the Watch snapshot and the widgets make row texts off the main
///   thread.
final class NotesPreviewCache: Sendable {
    static let shared = NotesPreviewCache()

    /// How many previews are kept at most.
    let limit: Int
    /// The longest notes, in UTF-8 bytes, whose preview is kept.
    let longestCachedNotes: Int

    init(limit: Int = 1_024, longestCachedNotes: Int = 4_096) {
        self.limit = limit
        self.longestCachedNotes = longestCachedNotes
    }

    /// The preview of `notes` (not empty), or `nil` when there is nothing to show.
    func text(for notes: String) -> String? {
        guard notes.utf8.count <= longestCachedNotes else { return NotesPreview.text(for: notes) }
        if let cached = state.withLock({ $0.previews[notes] }) { return cached }
        // Outside the lock: two threads may both work it out, and both get the same text.
        let preview = NotesPreview.text(for: notes)
        state.withLock { state in
            if state.previews.count >= limit { state.previews.removeAll(keepingCapacity: true) }
            state.previews[notes] = .some(preview)
            state.computed += 1
        }
        return preview
    }

    /// Forgets every preview and its notes.
    func removeAll() {
        state.withLock { $0.previews = [:] }
    }

    /// Whether `notes` are kept, with or without a preview.
    func remembers(_ notes: String) -> Bool { state.withLock { $0.previews[notes] != nil } }

    /// How many previews are kept.
    var count: Int { state.withLock { $0.previews.count } }

    /// How many previews were worked out and stored so far.
    var computedCount: Int { state.withLock { $0.computed } }

    private struct State {
        /// `.some(nil)`: notes without a preview (only markup).
        var previews: [String: String?] = [:]
        var computed = 0
    }

    private let state = Mutex(State())
}
