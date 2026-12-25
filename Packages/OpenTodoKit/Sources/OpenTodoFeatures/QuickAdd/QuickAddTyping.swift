import OpenTodoRepository

/// Before or after which server restore each character of Quick Add's line was typed (issue #81).
///
/// The line is read once typing pauses, or by a save. A restore can come before that and put another owner's
/// project under the name and the ID of the one a `#project` was typed for. The words still mean the project
/// of the time they were typed, whatever was typed next to them since.
///
/// The `#word` up to the first space decides: it says that a project is meant. The words after it can belong
/// to the name or to the title ("#Paper work out the plan").
struct QuickAddTyping {
    private struct Key {
        /// What was known of a restore; `nil` in a line from the store.
        var mark: RestoreMark?
        /// The line was read with this character in it.
        var isRead = false
    }

    private var line: [Character]
    private var keys: [Key]

    init(stored line: String = "") {
        self.line = Array(line)
        keys = self.line.map { _ in Key() }
    }

    /// The line is `text` now. What is new in it was typed at `mark`.
    mutating func change(to text: String, at mark: RestoreMark) {
        let new = Array(text)
        let start = zip(line, new).prefix { $0 == $1 }.count
        let end = zip(line.reversed(), new.reversed()).prefix(min(line.count, new.count) - start)
            .prefix { $0 == $1 }.count
        let (replaced, typed) = (start..<line.count - end, start..<new.count - end)
        var keys = keys
        keys.replaceSubrange(replaced, with: repeatElement(Key(mark: mark), count: typed.count))
        // One change can replace the whole line (dictation, a paste). A `#word` that is still in it was not
        // typed again.
        for word in Self.words(of: new) where word.overlaps(typed) {
            let same = Self.words(of: line).first { $0.overlaps(replaced) && line[$0] == new[word] }
            if let same { keys.replaceSubrange(word, with: self.keys[same]) }
        }
        (line, self.keys) = (new, keys)
    }

    /// The characters at `range` name a project that was shown at `mark`.
    mutating func pick(_ range: Range<Int>, shownAt mark: RestoreMark) {
        keys.replaceSubrange(range, with: repeatElement(Key(mark: mark), count: range.count))
    }

    /// The line was read as it is.
    mutating func wasRead() {
        for index in keys.indices { keys[index].isRead = true }
    }

    /// What was known of a restore when the project that the words at `range` name was typed; `nil` when that
    /// is not known.
    /// - Parameters:
    ///   - isNew: The draft had another project until now, or none.
    ///   - isReplaced: Whether another owner's project took the place of this one after a mark.
    func mark(of range: Range<Int>, isNew: Bool, isReplaced: (RestoreMark?) -> Bool) -> RestoreMark? {
        let name = line[range].first == "#" ? range.dropFirst() : range
        let word = name.prefix { !line[$0].isWhitespace }
        guard let earlier = word.first(where: { isReplaced(keys[$0].mark) }) else {
            return word.first.flatMap { keys[$0].mark }
        }
        // Read without what was typed since, the words named something else, or nothing.
        if isNew, keys[earlier].isRead, let later = name.last(where: { !isReplaced(keys[$0].mark) }) {
            return keys[later].mark
        }
        return keys[earlier].mark
    }

    /// Every `#word` of `line`, up to the first space or punctuation mark.
    private static func words(of line: [Character]) -> [Range<Int>] {
        line.indices.filter { line[$0] == "#" }.map { start in
            start..<(line[(start + 1)...].firstIndex { $0.isWhitespace || $0.isPunctuation } ?? line.endIndex)
        }
    }
}
