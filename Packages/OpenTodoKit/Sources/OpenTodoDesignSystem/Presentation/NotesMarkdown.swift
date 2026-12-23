import Foundation
import OpenTodoModel

/// A task's notes as blocks of formatted text, for reading them in the task detail
/// (issue #391, owner decision of 2026-12-12: formatted when reading, the raw text with
/// its Markdown marks when typing). Pure, so it is tested on Linux; ``FormattedNotes``
/// draws it.
///
/// The notes are Markdown (``OpenTodoModel/TaskItem/notes``). This is a small reader for
/// what people write in a task's notes, not a full CommonMark parser:
///
/// - **Blocks:** headings (`#` to `######`), paragraphs, bullet lists (`-`, `*`, `+`),
///   numbered lists (`1.`, `1)`), checklists (`- [ ]`, `- [x]`; shown, not changed here),
///   quotes (`>`), fenced code (three backticks or `~~~`) and rules (`---`). Lists nest
///   by their indentation.
/// - **Inline:** bold, italic, strikethrough, code, links (`[text](address)`, `<address>`
///   and a bare `https://…`) and images, which show their description.
/// - **Line breaks stay.** A paragraph's lines are shown as typed, as the comments do:
///   notes are often plain lines, and joining them would change what the user wrote.
/// - **Links open only `http`, `https` and `mailto` addresses** (``linkURL(_:)``), and
///   `[text](address)` may also lead to another app (``Inline/appLink``, issue #120), which
///   opens only when the account's list allows it. Any other link keeps its text and is not
///   a link.
/// - Anything it doesn't know (tables, HTML, reference links) stays as written.
///
/// Reading never changes the notes: the editor shows and saves the stored text.
public struct NotesMarkdown: Hashable, Sendable {
    /// The notes' blocks, in order. Empty for notes without text.
    public var blocks: [Block]

    public init(blocks: [Block]) {
        self.blocks = blocks
    }

    /// Reads `notes`.
    public init(_ notes: String) {
        blocks = Self.blocks(of: notes.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline), depth: 0)
    }

    /// `true` when there is nothing to show.
    public var isEmpty: Bool { blocks.isEmpty }

    /// One block.
    public indirect enum Block: Hashable, Sendable {
        /// A heading of level 1 to 6.
        case heading(level: Int, text: [Inline])
        /// Lines of text; a line break is a `"\n"` in a run's text.
        case paragraph([Inline])
        /// One item of a list.
        case listItem(ListItem)
        /// Quoted blocks.
        case quote([Block])
        /// A code block's text, as written.
        case code(String)
        /// A horizontal rule.
        case rule
    }

    /// What stands before a list item.
    public enum Marker: Hashable, Sendable {
        case bullet
        /// A numbered item with the number as written.
        case number(Int)
        /// A checklist item.
        case checkbox(isChecked: Bool)
    }

    /// One item of a list. `depth` is 0 for an outer list and counts up for nested ones.
    public struct ListItem: Hashable, Sendable {
        public var marker: Marker
        public var depth: Int
        public var text: [Inline]

        public init(marker: Marker, depth: Int, text: [Inline]) {
            self.marker = marker
            self.depth = depth
            self.text = text
        }
    }

    /// A run of text with one style.
    public struct Inline: Hashable, Sendable {
        public var text: String
        public var style: Style
        /// Where the run leads, when it is a link that may be opened (``NotesMarkdown/linkURL(_:)``).
        public var link: URL?
        /// The place in another app the run leads to. It says nothing about permission: the
        /// run is a link only where the account's list allows it (``AppLinkSettings``).
        public var appLink: AppLink?

        public init(_ text: String, style: Style = [], link: URL? = nil, appLink: AppLink? = nil) {
            self.text = text
            self.style = style
            self.link = link
            self.appLink = appLink
        }
    }

    /// The emphasis of a run.
    public struct Style: OptionSet, Hashable, Sendable {
        public let rawValue: Int

        public init(rawValue: Int) {
            self.rawValue = rawValue
        }

        public static let bold = Style(rawValue: 1 << 0)
        public static let italic = Style(rawValue: 1 << 1)
        public static let code = Style(rawValue: 1 << 2)
        public static let strikethrough = Style(rawValue: 1 << 3)
    }

    // MARK: Links

    /// The schemes a link in notes may open.
    public static let linkSchemes: Set<String> = ["http", "https", "mailto"]

    /// The address `target` as a link that may be opened, or `nil`: only `http` and
    /// `https` addresses with a host and `mailto` addresses with a recipient. A note can
    /// come from anyone who shares a project, so no other scheme (`tel`, `file`) is opened
    /// from it unasked; an app's own is an ``Inline/appLink``.
    public static func linkURL(_ target: String) -> URL? {
        let target = target.trimmingCharacters(in: .whitespaces)
        guard !target.isEmpty, !target.contains(where: { $0.isWhitespace || $0.isNewline }),
            let url = URL(string: target), let scheme = url.scheme?.lowercased(), linkSchemes.contains(scheme)
        else { return nil }
        if scheme == "mailto" {
            return target.count > "mailto:".count ? url : nil
        }
        guard let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    /// What a link without a text of its own shows for the address `target`
    /// (`<address>`): the address as written, and for a `mailto` address the recipient
    /// alone, without the scheme and without a subject or body after `?`. The link still
    /// opens the whole address.
    public static func linkText(_ target: String) -> String {
        let target = target.trimmingCharacters(in: .whitespaces)
        let scheme = "mailto:"
        guard target.count > scheme.count, target.prefix(scheme.count).lowercased() == scheme else { return target }
        let recipient = target.dropFirst(scheme.count).prefix { $0 != "?" }
        // "mailto:?subject=…" names nobody: the address as written says more.
        return recipient.isEmpty ? target : String(recipient)
    }

    /// The text of `runs` without its styles.
    public static func plainText(_ runs: [Inline]) -> String {
        runs.map(\.text).joined()
    }

    // MARK: Blocks

    /// Notes nest quotes and lists a few levels at most; deeper ones are read as text.
    private static let maximumDepth = 8

    private static func blocks(of lines: [Substring], depth: Int) -> [Block] {
        var result: [Block] = []
        var paragraph: [Substring] = []
        func endParagraph() {
            guard !paragraph.isEmpty else { return }
            result.append(.paragraph(inlines(joined(paragraph))))
            paragraph = []
        }

        var index = 0
        while index < lines.count {
            let line = lines[index]
            let content = line.drop(while: \.isWhitespace)
            if content.isEmpty {
                endParagraph()
                index += 1
            } else if let fence = fence(content) {
                endParagraph()
                var code: [Substring] = []
                index += 1
                while index < lines.count, !isClosing(fence, lines[index]) {
                    code.append(lines[index])
                    index += 1
                }
                index += 1
                result.append(.code(code.joined(separator: "\n")))
            } else if let (level, text) = heading(content) {
                endParagraph()
                result.append(.heading(level: level, text: inlines(text)))
                index += 1
            } else if isRule(content) {
                endParagraph()
                result.append(.rule)
                index += 1
            } else if content.first == ">", depth < maximumDepth {
                endParagraph()
                var quoted: [Substring] = []
                while index < lines.count {
                    let next = lines[index].drop(while: \.isWhitespace)
                    guard next.first == ">" else { break }
                    let inner = next.dropFirst()
                    quoted.append(inner.first == " " ? inner.dropFirst() : inner)
                    index += 1
                }
                result.append(.quote(blocks(of: quoted, depth: depth + 1)))
            } else if let item = listItem(line) {
                endParagraph()
                var text = [item.text]
                index += 1
                // An item's further lines: text until a blank line or another block.
                while index < lines.count, isContinuation(lines[index]) {
                    text.append(lines[index].drop(while: \.isWhitespace))
                    index += 1
                }
                result.append(
                    .listItem(ListItem(marker: item.marker, depth: item.depth, text: inlines(joined(text)))))
            } else {
                paragraph.append(content)
                index += 1
            }
        }
        endParagraph()
        return result
    }

    /// Lines as one text, each without the spaces or the backslash that end it (Markdown's
    /// marks for a line break, which every line break is here).
    private static func joined(_ lines: [Substring]) -> String {
        lines.map { line -> String in
            var line = line
            while let last = line.last, last.isWhitespace { line = line.dropLast() }
            if line.last == "\\", line.dropLast().last != "\\" { line = line.dropLast() }
            return String(line)
        }
        .joined(separator: "\n")
    }

    /// The fence a line opens: its character and length.
    private static func fence(_ content: Substring) -> (mark: Character, count: Int)? {
        guard let mark = content.first, mark == "`" || mark == "~" else { return nil }
        let count = content.prefix { $0 == mark }.count
        guard count >= 3 else { return nil }
        // "```swift" opens a block; "```code```" on one line is inline code.
        if mark == "`", content.dropFirst(count).contains("`") { return nil }
        return (mark, count)
    }

    private static func isClosing(_ fence: (mark: Character, count: Int), _ line: Substring) -> Bool {
        let content = line.drop(while: \.isWhitespace)
        let count = content.prefix { $0 == fence.mark }.count
        return count >= fence.count && content.dropFirst(count).allSatisfy(\.isWhitespace)
    }

    /// "## Title" and "## Title ##": the level and the title.
    private static func heading(_ content: Substring) -> (Int, String)? {
        let level = content.prefix { $0 == "#" }.count
        guard (1...6).contains(level) else { return nil }
        var rest = content.dropFirst(level)
        guard rest.isEmpty || rest.first?.isWhitespace == true else { return nil }
        rest = rest.drop(while: \.isWhitespace)
        while let last = rest.last, last.isWhitespace { rest = rest.dropLast() }
        // A closing run of "#" after a space.
        let closing = rest.reversed().prefix { $0 == "#" }.count
        if closing > 0 {
            let before = rest.dropLast(closing)
            if before.isEmpty || before.last?.isWhitespace == true {
                rest = before
                while let last = rest.last, last.isWhitespace { rest = rest.dropLast() }
            }
        }
        return (level, String(rest))
    }

    /// "---", "***", "___" and their spaced forms ("* * *").
    private static func isRule(_ content: Substring) -> Bool {
        guard let mark = content.first, mark == "-" || mark == "*" || mark == "_" else { return false }
        let marks = content.filter { !$0.isWhitespace }
        return marks.count >= 3 && marks.allSatisfy { $0 == mark }
    }

    /// The columns of a line's indentation; a tab counts as four.
    private static func indentation(_ line: Substring) -> Int {
        var columns = 0
        for character in line {
            if character == "\t" {
                columns += 4
            } else if character.isWhitespace {
                columns += 1
            } else {
                break
            }
        }
        return columns
    }

    private static func listItem(_ line: Substring) -> (marker: Marker, depth: Int, text: Substring)? {
        let content = line.drop(while: \.isWhitespace)
        guard let first = content.first else { return nil }
        var marker: Marker
        var rest: Substring
        if first == "-" || first == "*" || first == "+" {
            marker = .bullet
            rest = content.dropFirst()
        } else if first.isASCII, first.isNumber {
            let digits = content.prefix { $0.isASCII && $0.isNumber }
            let after = content.dropFirst(digits.count)
            guard digits.count <= 9, let number = Int(digits), let mark = after.first, mark == "." || mark == ")"
            else { return nil }
            marker = .number(number)
            rest = after.dropFirst()
        } else {
            return nil
        }
        // "- item", and "-" alone as an empty item; "-item" and "1.5" are text.
        guard rest.isEmpty || rest.first?.isWhitespace == true else { return nil }
        rest = rest.drop(while: \.isWhitespace)
        if marker == .bullet, rest.first == "[" {
            let box = rest.prefix(3)
            let after = rest.dropFirst(3)
            if box.count == 3, box.last == "]", let mark = box.dropFirst().first, " xX".contains(mark),
                after.isEmpty || after.first?.isWhitespace == true
            {
                marker = .checkbox(isChecked: mark != " ")
                rest = after.drop(while: \.isWhitespace)
            }
        }
        // Two columns per level, the least a nested list is indented by.
        return (marker, min(indentation(line) / 2, maximumDepth), rest)
    }

    /// A line that goes on with the list item before it: indented text that starts no
    /// block of its own.
    private static func isContinuation(_ line: Substring) -> Bool {
        let content = line.drop(while: \.isWhitespace)
        guard !content.isEmpty, indentation(line) >= 2 else { return false }
        return listItem(line) == nil && fence(content) == nil && heading(content) == nil && !isRule(content)
            && content.first != ">"
    }

    // MARK: Inline

    /// `text` as styled runs.
    static func inlines(_ text: String) -> [Inline] {
        var parser = InlineParser(characters: Array(text))
        parser.parse(0..<parser.characters.count, style: [], link: nil, depth: 0)
        return parser.runs
    }
}

/// Reads emphasis, code and links in one block's text.
private struct InlineParser {
    let characters: [Character]
    var runs: [NotesMarkdown.Inline] = []

    /// Where a link leads: to the web or mail, or into another app.
    enum Destination: Equatable {
        case system(URL)
        case app(AppLink)

        /// `nil` for an address nothing here may open.
        init?(_ address: String) {
            if let url = NotesMarkdown.linkURL(address) {
                self = .system(url)
            } else if let link = AppLink(address) {
                self = .app(link)
            } else {
                return nil
            }
        }

        var url: URL? { if case let .system(url) = self { url } else { nil } }
        var appLink: AppLink? { if case let .app(link) = self { link } else { nil } }
    }

    /// Emphasis inside emphasis inside a link is as deep as notes go.
    private static let maximumDepth = 12
    /// The most characters a link's text and its address have. Longer ones stay as written.
    private static let maximumLinkText = 1_000
    private static let maximumLinkAddress = 2_100

    /// Searches that found nothing up to the end of a range: a later search for the same
    /// thing in the same range finds nothing either. Notes can be 64 KB of anything, and
    /// without this a note of only marks would be read once per mark.
    private var noCodeSpan: Set<Search> = []
    private var noClosing: Set<Search> = []

    private struct Search: Hashable {
        var mark: Character
        var length: Int
        var end: Int
    }

    /// The last "]", ")" and ">" of the text: a bracket after the last one closes nowhere.
    private let lastClosing: [Character: Int]

    init(characters: [Character]) {
        self.characters = characters
        var last: [Character: Int] = [:]
        for (index, character) in characters.enumerated() where character == "]" || character == ")" || character == ">" {
            last[character] = index
        }
        lastClosing = last
    }

    private mutating func append(_ text: String, style: NotesMarkdown.Style, link: Destination?) {
        guard !text.isEmpty else { return }
        let run = NotesMarkdown.Inline(text, style: style, link: link?.url, appLink: link?.appLink)
        if let last = runs.last, last.style == run.style, last.link == run.link, last.appLink == run.appLink {
            runs[runs.count - 1].text += text
        } else {
            runs.append(run)
        }
    }

    mutating func parse(_ range: Range<Int>, style: NotesMarkdown.Style, link: Destination?, depth: Int) {
        var pending = ""
        var index = range.lowerBound
        func isBoundary(_ index: Int) -> Bool {
            index <= range.lowerBound || !(characters[index - 1].isLetter || characters[index - 1].isNumber)
        }
        while index < range.upperBound {
            let character = characters[index]
            // What a construct at `index` contributes, when it is one.
            var handled: (end: Int, emit: (inout InlineParser) -> Void)?
            switch character {
            case "\\":
                if index + 1 < range.upperBound, characters[index + 1].isPunctuation || characters[index + 1].isSymbol {
                    pending.append(characters[index + 1])
                    index += 2
                    continue
                }
            case "`":
                if let span = codeSpan(at: index, in: range) {
                    handled = (span.end, { $0.append(span.text, style: style.union(.code), link: link) })
                }
            case "*", "_", "~":
                if depth < Self.maximumDepth, let found = emphasis(at: index, in: range) {
                    handled = (
                        found.end,
                        { $0.parse(found.inner, style: style.union(found.style), link: link, depth: depth + 1) }
                    )
                }
            case "!":
                if index + 1 < range.upperBound, characters[index + 1] == "[", depth < Self.maximumDepth,
                    let target = linkTarget(at: index + 1, in: range)
                {
                    let destination = link ?? Destination(target.address)
                    handled = (target.end, { $0.parse(target.text, style: style, link: destination, depth: depth + 1) })
                }
            case "[":
                if depth < Self.maximumDepth, let target = linkTarget(at: index, in: range) {
                    let destination = link ?? Destination(target.address)
                    handled = (target.end, { $0.parse(target.text, style: style, link: destination, depth: depth + 1) })
                }
            case "<":
                if let found = autolink(at: index, in: range) {
                    handled = (found.end, { $0.append(found.text, style: style, link: link ?? .system(found.url)) })
                }
            case "h", "H":
                if link == nil, isBoundary(index), let bare = bareLink(at: index, in: range) {
                    handled = (bare.end, { $0.append(bare.text, style: style, link: .system(bare.url)) })
                }
            default:
                break
            }
            if let handled {
                append(pending, style: style, link: link)
                pending = ""
                handled.emit(&self)
                index = handled.end
            } else {
                pending.append(character)
                index += 1
            }
        }
        append(pending, style: style, link: link)
    }

    /// A code span that opens at `start`: its text and the index after it. The closing
    /// run of backticks is as long as the opening one.
    private mutating func codeSpan(at start: Int, in range: Range<Int>) -> (text: String, end: Int)? {
        var open = start
        while open < range.upperBound, characters[open] == "`" { open += 1 }
        let count = open - start
        let search = Search(mark: "`", length: count, end: range.upperBound)
        guard !noCodeSpan.contains(search) else { return nil }
        var index = open
        while index < range.upperBound {
            guard characters[index] == "`" else {
                index += 1
                continue
            }
            var close = index
            while close < range.upperBound, characters[close] == "`" { close += 1 }
            if close - index == count {
                var text = String(characters[open..<index])
                // "`` `a` ``": one space on each side is the span's padding.
                if text.count > 2, text.hasPrefix(" "), text.hasSuffix(" "), text.contains(where: { $0 != " " }) {
                    text = String(text.dropFirst().dropLast())
                }
                return text.isEmpty ? nil : (text.replacingOccurrences(of: "\n", with: " "), close)
            }
            index = close
        }
        noCodeSpan.insert(search)
        return nil
    }

    /// Emphasis that opens at `start`: its style, what it holds and the index after it.
    private mutating func emphasis(
        at start: Int, in range: Range<Int>
    ) -> (style: NotesMarkdown.Style, inner: Range<Int>, end: Int)? {
        let mark = characters[start]
        var open = start
        while open < range.upperBound, characters[open] == mark { open += 1 }
        let run = open - start
        // The longest marks first: "***both***", then "**bold**", then "*italic*".
        let lengths: [Int] = mark == "~" ? [2] : [3, 2, 1]
        for length in lengths where length <= run {
            // A longer run opens with its inner marks: "***a* b**" is tried as "**" + "*a* b".
            let contentStart = start + length
            guard contentStart < range.upperBound, !characters[contentStart].isWhitespace else { continue }
            // "snake_case" and "2*3": an underscore inside a word opens nothing.
            if mark == "_", start > range.lowerBound, isWordCharacter(characters[start - 1]) { continue }
            guard let close = closing(mark, length: length, from: contentStart, in: range) else { continue }
            let style: NotesMarkdown.Style =
                switch (mark, length) {
                case ("~", _): .strikethrough
                case (_, 3): [.bold, .italic]
                case (_, 2): .bold
                default: .italic
                }
            return (style, contentStart..<close, close + length)
        }
        return nil
    }

    private func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }

    /// The index of the run of `length` marks that closes emphasis whose text starts at
    /// `from`: after text (not a space), not inside a code span, and for "_" not inside a
    /// word.
    private mutating func closing(_ mark: Character, length: Int, from: Int, in range: Range<Int>) -> Int? {
        let search = Search(mark: mark, length: length, end: range.upperBound)
        guard !noClosing.contains(search) else { return nil }
        var index = from
        while index < range.upperBound {
            let character = characters[index]
            if character == "\\" {
                index += 2
                continue
            }
            if character == "`", let span = codeSpan(at: index, in: range) {
                index = span.end
                continue
            }
            guard character == mark else {
                index += 1
                continue
            }
            var end = index
            while end < range.upperBound, characters[end] == mark { end += 1 }
            let run = end - index
            let afterText = index > from && !characters[index - 1].isWhitespace
            let endsWord = mark != "_" || end >= range.upperBound || !isWordCharacter(characters[end])
            if run >= length, afterText, endsWord {
                // "**a *b***": the closing marks are the last ones of the run.
                return end - length
            }
            index = end
        }
        noClosing.insert(search)
        return nil
    }

    /// "[text](address)" with the "[" at `start`: the text's range, the address and the
    /// index after the link. `nil` for anything else, so plain brackets stay as written.
    private func linkTarget(at start: Int, in range: Range<Int>) -> (text: Range<Int>, address: String, end: Int)? {
        let textEnd = min(range.upperBound, start + Self.maximumLinkText)
        guard let close = matching("]", of: "[", from: start, in: start..<textEnd), close + 1 < range.upperBound,
            characters[close + 1] == "("
        else { return nil }
        let addressEnd = min(range.upperBound, close + 1 + Self.maximumLinkAddress)
        guard let end = matching(")", of: "(", from: close + 1, in: (close + 1)..<addressEnd) else { return nil }
        var address = String(characters[(close + 2)..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        // "(address "title")": the address ends at the first space, and only a quoted
        // title may follow it. "[a](b c)" is not a link.
        if let space = address.firstIndex(where: { $0.isWhitespace || $0.isNewline }) {
            let title = address[space...].trimmingCharacters(in: .whitespacesAndNewlines)
            guard let quote = title.first, "\"'(".contains(quote) else { return nil }
            address = String(address[..<space])
        }
        if address.hasPrefix("<"), address.hasSuffix(">"), address.count >= 2 {
            address = String(address.dropFirst().dropLast())
        }
        return ((start + 1)..<close, address, end + 1)
    }

    /// The index of the `close` that matches the `open` at `start`.
    private func matching(_ close: Character, of open: Character, from start: Int, in range: Range<Int>) -> Int? {
        guard let last = lastClosing[close], last > start else { return nil }
        var depth = 0
        var index = start
        while index < range.upperBound {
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

    /// "<https://example.com>" at `start`: shown as its address. A mail address is shown
    /// as the recipient ("<mailto:team@example.com>" as "team@example.com", issue #428).
    private func autolink(at start: Int, in range: Range<Int>) -> (text: String, url: URL, end: Int)? {
        guard let last = lastClosing[">"], last > start else { return nil }
        let limit = min(range.upperBound, start + Self.maximumLinkAddress)
        guard let close = characters[start..<limit].firstIndex(of: ">") else { return nil }
        let inner = String(characters[(start + 1)..<close])
        guard let url = NotesMarkdown.linkURL(inner) else { return nil }
        return (NotesMarkdown.linkText(inner), url, close + 1)
    }

    /// A bare "http://…" or "https://…" at `start`, up to the next space; punctuation
    /// that ends the sentence, and a bracket that closes one opened before it, stay text.
    private func bareLink(at start: Int, in range: Range<Int>) -> (text: String, url: URL, end: Int)? {
        let prefix = String(characters[start..<min(start + 8, range.upperBound)]).lowercased()
        guard prefix.hasPrefix("http://") || prefix.hasPrefix("https://") else { return nil }
        var end = start
        let limit = min(range.upperBound, start + Self.maximumLinkAddress)
        while end < limit, !characters[end].isWhitespace, !characters[end].isNewline,
            characters[end] != "<", characters[end] != ">"
        {
            end += 1
        }
        while end > start, let last = Optional(characters[end - 1]) {
            if ".,;:!?\"'*_~".contains(last) {
                end -= 1
            } else if last == ")" {
                let text = characters[start..<end]
                let opened = text.filter { $0 == "(" }.count
                let closed = text.filter { $0 == ")" }.count
                guard closed > opened else { break }
                end -= 1
            } else {
                break
            }
        }
        let text = String(characters[start..<end])
        guard let url = NotesMarkdown.linkURL(text) else { return nil }
        return (text, url, end)
    }
}
