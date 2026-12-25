import OpenTodoModel
import OpenTodoRepository

/// Before or after which server restore each character of Quick Add's line was typed (issue #81), and which
/// projects there were.
///
/// The line is read once typing pauses, or by a save. A restore can come before that and put another owner's
/// project under the name of the one a `#project` was typed for, with its ID or another. The words still mean
/// the project of the time they were typed, whatever was typed next to them since.
///
/// The `#word` up to the first space decides: it says that a project is meant. The words after it can belong
/// to the name or to the title ("#Paper work out the plan").
struct QuickAddTyping {
    /// What the window knew when a part of the line was typed. The characters share it, so a long line holds
    /// each list of projects once, and only while something typed with it is left.
    final class Moment: Sendable {
        /// What was known of a restore; `nil` in a line from the store.
        let mark: RestoreMark?
        /// The projects as the window listed them; `nil` before it had a list. For a line from the store it is
        /// the list it was opened with, which can be from after a restore (``QuickAddTyping/storedMark``).
        let listed: ListedProjects?

        init(mark: RestoreMark?, listed: ListedProjects?) {
            self.mark = mark
            self.listed = listed
        }
    }

    private struct Key {
        var moment: Moment
        /// The line was read with this character in it.
        var isRead = false
    }

    /// What was known of a restore when the line from the store was typed (``QuickAddDraft/typedMark``).
    let storedMark: RestoreMark?
    private var line: [Character]
    private var keys: [Key]
    /// Every `#word` of the line.
    private var words: [Range<Int>]
    /// The last one, for the next key.
    private var latest: Moment

    /// - Parameters:
    ///   - listed: What the window lists now, for a line from the store.
    ///   - mark: When that line was typed; `nil` when it doesn't say.
    init(stored line: String = "", among listed: ListedProjects? = nil, typedAt mark: RestoreMark? = nil) {
        let moment = Moment(mark: nil, listed: listed)
        self.line = Array(line)
        keys = self.line.map { _ in Key(moment: moment) }
        words = Self.words(of: self.line)
        latest = moment
        storedMark = mark
    }

    /// The line is `text` now. What is new in it was typed at `mark`, with `listed` in the window.
    mutating func change(to text: String, at mark: RestoreMark, among listed: ListedProjects? = nil) {
        if latest.mark != mark || latest.listed != listed { latest = Moment(mark: mark, listed: listed) }
        let new = Array(text)
        let start = zip(line, new).prefix { $0 == $1 }.count
        let end = zip(line.reversed(), new.reversed()).prefix(min(line.count, new.count) - start)
            .prefix { $0 == $1 }.count
        let (replaced, typed) = (start..<line.count - end, start..<new.count - end)
        var keys = keys
        keys.replaceSubrange(replaced, with: repeatElement(Key(moment: latest), count: typed.count))
        // One change can replace the whole line (dictation, a paste). A `#word` that is still in it was not
        // typed again.
        let newWords = Self.words(of: new)
        let typedWords = newWords.filter { $0.overlaps(typed) }
        if !typedWords.isEmpty {
            let earlier = Dictionary(
                words.filter { $0.overlaps(replaced) }.map { (line[$0], $0) },
                uniquingKeysWith: { first, _ in first })
            for word in typedWords {
                if let same = earlier[new[word]] { keys.replaceSubrange(word, with: self.keys[same]) }
            }
        }
        (line, self.keys, words) = (new, keys, newWords)
    }

    /// What was known of a restore when the `#words` were typed, for ``QuickAddDraft/typedMark``. If they are of
    /// several times it is an earlier one than now. `nil` without a `#word`, and when it isn't known. As in
    /// ``moment(of:isNew:isReplaced:)`` the `#` itself doesn't count.
    var oldestMark: RestoreMark? {
        guard !words.isEmpty else { return nil }
        let now = mark(of: latest)
        var seen = latest
        for word in words {
            for key in keys[word.dropFirst()] where key.moment !== latest && key.moment !== seen {
                seen = key.moment
                let mark = mark(of: seen)
                if mark != now { return mark }
            }
        }
        return now
    }

    private func mark(of moment: Moment) -> RestoreMark? {
        moment.mark == nil ? storedMark : moment.listed?.mark
    }

    /// The characters at `range` name the one of `projects` that they fit, which was shown at `mark`.
    mutating func pick(_ range: Range<Int>, among projects: [Project], shownAt mark: RestoreMark) {
        let moment = Moment(mark: mark, listed: ListedProjects(projects: projects, mark: mark))
        keys.replaceSubrange(range, with: repeatElement(Key(moment: moment), count: range.count))
    }

    /// The line was read as it is.
    mutating func wasRead() {
        for index in keys.indices { keys[index].isRead = true }
    }

    /// What the window knew when the project that the words at `range` name was typed; `nil` when the words are
    /// none of the line.
    /// - Parameters:
    ///   - isNew: Whether the draft had another project until now than the words named at a moment, or none.
    ///   - isReplaced: Whether another project took the place of the one the words named at a moment.
    func moment(of range: Range<Int>, isNew: (Moment) -> Bool, isReplaced: (Moment) -> Bool) -> Moment? {
        let name = line[range].first == "#" ? range.dropFirst() : range
        let word = name.prefix { !line[$0].isWhitespace }
        guard let earlier = word.first(where: { isReplaced(keys[$0].moment) }) else {
            return word.first.map { keys[$0].moment }
        }
        // Read without what was typed since, the words named something else, or nothing.
        if keys[earlier].isRead, isNew(keys[earlier].moment),
            let later = name.last(where: { !isReplaced(keys[$0].moment) })
        {
            return keys[later].moment
        }
        return keys[earlier].moment
    }

    /// Whether any part of the name at `range` was typed at such a moment. The `#` doesn't count.
    func contains(_ range: Range<Int>, where isSuch: (Moment) -> Bool) -> Bool {
        keys[line[range].first == "#" ? range.dropFirst() : range].contains { isSuch($0.moment) }
    }

    /// Every `#word` of `line`, up to the first space or punctuation mark.
    private static func words(of line: [Character]) -> [Range<Int>] {
        line.indices.filter { line[$0] == "#" }.map { start in
            start..<(line[(start + 1)...].firstIndex { $0.isWhitespace || $0.isPunctuation } ?? line.endIndex)
        }
    }
}
