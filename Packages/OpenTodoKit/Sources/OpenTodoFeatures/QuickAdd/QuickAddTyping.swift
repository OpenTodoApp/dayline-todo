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
        /// The same for the words beside a project that was picked: ``listed`` has only that one.
        let window: ListedProjects?
        /// ``ListedProjects/fingerprint`` of the window's list; `nil` before it had one.
        let fingerprint: UInt64?
        /// Later moments of a line have higher numbers. 0 is a line from the store.
        let number: Int
        /// The user picked the project from the suggestions.
        let isPicked: Bool

        init(mark: RestoreMark?, listed: ListedProjects?, number: Int = 0, isPicked: Bool = false) {
            self.mark = mark
            self.listed = listed
            self.number = number
            self.isPicked = isPicked
            window = listed
            fingerprint = listed?.fingerprint
        }

        /// Of a project picked from a list that had `projects`, while the window lists those of `latest`.
        init(picking projects: [Project], shownAt mark: RestoreMark, during latest: Moment) {
            self.mark = mark
            listed = ListedProjects(projects: projects, mark: mark)
            (window, fingerprint, number) = (latest.window, latest.fingerprint, latest.number)
            isPicked = true
        }
    }

    private struct Key {
        var moment: Moment
        /// The line was read with this character in it.
        var isRead = false
        /// It was in the line when words of it began to wait for their project, and they still do, or will again once
        /// the project beside them is deleted (``QuickAddDraft/waitingBeside``).
        var isFromBeforeWait = false
        /// It is part of a name that was open when the line was stored (``QuickAddTypedNames/open``), and still is.
        var isOpen = false
    }

    /// What was known of a restore when the line from the store was typed (``QuickAddDraft/typedMark``).
    let storedMark: RestoreMark?
    /// Which projects there were then (``QuickAddDraft/typedAmong``).
    let storedFingerprint: UInt64?
    private var line: [Character]
    private var keys: [Key]
    /// Whether the line had given the draft a project, or was held back, when it was stored.
    private(set) var wasDecided = false
    /// The names that are open since then, as they were stored.
    private var openWords: Set<String> = []
    /// Every `#word` of the line.
    private var words: [Range<Int>]
    /// The last one, for the next key.
    private var latest: Moment

    /// - Parameters:
    ///   - listed: What the window lists now, for a line from the store.
    ///   - mark: When that line was typed; `nil` when it doesn't say.
    ///   - fingerprint: Which projects there were then; `nil` when it doesn't say.
    init(
        stored line: String = "", among listed: ListedProjects? = nil, typedAt mark: RestoreMark? = nil,
        fingerprint: UInt64? = nil
    ) {
        let moment = Moment(mark: nil, listed: listed)
        self.line = Array(line)
        keys = self.line.map { _ in Key(moment: moment) }
        words = Self.words(of: self.line)
        latest = moment
        storedMark = mark
        storedFingerprint = fingerprint
    }

    /// The line is `text` now. What is new in it was typed at `mark`, with `listed` in the window.
    mutating func change(to text: String, at mark: RestoreMark, among listed: ListedProjects? = nil) {
        if latest.mark != mark || latest.listed != listed {
            latest = Moment(mark: mark, listed: listed, number: latest.number + 1)
        }
        let new = Array(text)
        let start = zip(line, new).prefix { $0 == $1 }.count
        let end = zip(line.reversed(), new.reversed()).prefix(min(line.count, new.count) - start)
            .prefix { $0 == $1 }.count
        var (replaced, typed) = (start..<line.count - end, start..<new.count - end)
        if replaced.isEmpty != typed.isEmpty {
            // "#Garage " typed or deleted in front of "#Garden" is not the "age #Gar" that looks the same.
            let (text, part) = replaced.isEmpty ? (new, typed) : (line, replaced)
            let same = zip(text[..<part.lowerBound].reversed(), text[..<part.upperBound].reversed())
                .prefix { $0 == $1 }
            if text[part.lowerBound] != "#", let hash = same.firstIndex(where: { $0.0 == "#" }) {
                let word = start - hash - 1
                (replaced, typed) = (word..<word + replaced.count, word..<word + typed.count)
            }
        }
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
        oldest { $0.mark == nil ? storedMark : $0.listed?.mark }
    }

    /// Which projects there were when the `#words` were typed, for ``QuickAddDraft/typedAmong``, as
    /// ``oldestMark`` says when that was.
    var oldestFingerprint: UInt64? {
        oldest { $0.mark == nil ? storedFingerprint : $0.fingerprint }
    }

    private func oldest<Value: Equatable>(_ value: (Moment) -> Value?) -> Value? {
        guard !words.isEmpty else { return nil }
        let now = value(latest)
        var seen = latest
        for word in words {
            for key in keys[word.dropFirst()] where key.moment !== latest && key.moment !== seen {
                seen = key.moment
                let earlier = value(seen)
                if earlier != now { return earlier }
            }
        }
        return now
    }

    /// The characters at `range` name the one of `projects` that they fit, which was shown at `mark`.
    mutating func pick(_ range: Range<Int>, among projects: [Project], shownAt mark: RestoreMark) {
        let moment = Moment(picking: projects, shownAt: mark, during: latest)
        keys.replaceSubrange(range, with: repeatElement(Key(moment: moment), count: range.count))
    }

    /// The line was read as it is.
    mutating func wasRead() {
        for index in keys.indices { keys[index].isRead = true }
    }

    /// Words of the line as it is wait for their project from now on, or none do any more.
    mutating func setWaiting(_ isWaiting: Bool) {
        for index in keys.indices { keys[index].isFromBeforeWait = isWaiting }
    }

    /// Where the line has what was in it already when words of it began to wait, for ``QuickAddDraft/typedBeforeWait``.
    var rangesFromBeforeWait: [Range<Int>] {
        Array(keys.indices(where: \.isFromBeforeWait).ranges)
    }

    /// ``setWaiting(_:)`` for the line of a stored draft. If another project has its text and it doesn't say what was
    /// there before, that is everything but the name of this project.
    mutating func resumeWaiting(in draft: QuickAddDraft) {
        guard draft.isWaitingBeside else { return setWaiting(draft.projectID == QuickAddModel.untoldProject) }
        let named = draft.tokens(for: .project).map(\.range)
        for index in keys.indices {
            func isIn(_ ranges: [Range<Int>]) -> Bool { ranges.contains { $0.contains(index) } }
            keys[index].isFromBeforeWait = draft.typedBeforeWait.map(isIn) ?? !isIn(named)
        }
    }

    /// What the stored draft says of the names in the line.
    /// - Parameter wasDecided: Whether one of them gave the draft its project, or they waited for one.
    mutating func resume(_ names: QuickAddTypedNames, wasDecided: Bool) {
        self.wasDecided = wasDecided
        openWords = Set(names.open.map { String(line[$0.clamped(to: line.indices)]) })
        let picked = Moment(mark: nil, listed: latest.listed, isPicked: true)
        for index in keys.indices {
            keys[index].isOpen = names.open.contains { $0.contains(index) }
            if names.picked.contains(where: { $0.contains(index) }) { keys[index].moment = picked }
        }
    }

    /// Whether a part of the name at `range` is open since the line was stored, and was not typed again. The `#`
    /// doesn't count. One that the user picked can be, and counts until a letter of it is typed again.
    func isOpen(_ range: Range<Int>) -> Bool {
        keys[line[range].first == "#" ? range.dropFirst() : range].contains(where: \.isOpen)
    }

    /// The same for a name that is only gone from the line and back, typed again. That says nothing of the name behind
    /// it.
    func wasOpen(_ range: Range<Int>) -> Bool { isOpen(range) || openWords.contains(String(line[range])) }

    /// Somebody has said which name counts.
    mutating func settle() {
        openWords = []
        for index in keys.indices { keys[index].isOpen = false }
    }

    /// Where the names are that are open since the line was stored.
    var openRanges: [Range<Int>] { Array(keys.indices(where: \.isOpen).ranges) }

    /// Where the names are that the user picked from the suggestions.
    var pickedRanges: [Range<Int>] { Array(keys.indices(where: \.moment.isPicked).ranges) }

    /// Whether the user picked the name at `range`, all of it. The `#` doesn't count.
    func isPicked(_ range: Range<Int>) -> Bool { moments(of: range).allSatisfy(\.isPicked) }

    /// Whether the name at `range` was in the line already when words of it began to wait. The `#` doesn't count.
    func isFromBeforeWait(_ range: Range<Int>) -> Bool {
        keys[line[range].first == "#" ? range.dropFirst() : range].allSatisfy(\.isFromBeforeWait)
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

    /// When the parts of the name at `range` were typed, each moment once. The `#` doesn't count.
    func moments(of range: Range<Int>) -> [Moment] {
        keys[line[range].first == "#" ? range.dropFirst() : range].reduce(into: []) { moments, key in
            if !moments.contains(where: { $0 === key.moment }) { moments.append(key.moment) }
        }
    }

    /// Every `#word` of `line`, up to the first space or punctuation mark.
    private static func words(of line: [Character]) -> [Range<Int>] {
        line.indices.filter { line[$0] == "#" }.map { start in
            start..<(line[(start + 1)...].firstIndex { $0.isWhitespace || $0.isPunctuation } ?? line.endIndex)
        }
    }
}

extension ListedProjects {
    /// Tells later whether a project came or went: a hash of the IDs (FNV-1a), the same in every run of the app
    /// and in any order. A new name leaves it as it is.
    var fingerprint: UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for id in projects.map(\.id.rawValue).sorted() {
            for byte in Array(id.utf8) + [0] { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        }
        return hash
    }
}
