import Foundation
import OpenTodoModel
import OpenTodoRepository

/// Parser selection shared by the iPhone sheet, Mac popover and Mac Quick Entry.
public enum QuickAddRecognition {
    /// The on-device parser alone for a repository without the parse route (fixtures, the
    /// demo); otherwise the device first and the server within its time limit
    /// (``LocalFirstQuickAddParser``), unless the device's choice is
    /// ``QuickAddRecognitionMode/onDevice``, which is read at every parse.
    public static func parser(
        for repository: any Repository,
        mode: @escaping @Sendable () -> QuickAddRecognitionMode = { QuickAddRecognitionMode.current() }
    ) -> any QuickAddParsing {
        let local = LocalQuickAddParser(repository: repository)
        guard repository.supportsServerQuickAddParsing else { return local }
        return LocalFirstQuickAddParser(local: local, server: ServerQuickAddParser(repository: repository), mode: mode)
    }
}

/// The device-wide Settings switch shared by Quick Add and the Mac's Quick Entry panel.
public enum QuickAddRecognitionPreference {
    public static let key = "quickAdd.recognition"
    public static let defaultValue = true

    public static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? defaultValue
    }
}

/// The Quick Add options that recognised words can set.
public enum QuickAddOption: String, Hashable, Sendable, Codable, CaseIterable {
    case due
    case deadline
    case priority
    case project
    /// A repeat rule (issue #312): "every Monday", "jeden Montag".
    case recurrence
    /// Labels: "@errands". A line can name several; each is a token of its own.
    case labels
}

/// Words in the typed line that parsing recognised (docs/design.md, "Capture"): what
/// they set and where they are. Quick Add highlights them, sets the option, and leaves
/// them out of the saved title, until the user keeps them as text (× on the chip).
///
/// This is Quick Add's own shape. The server's parse route reports what it found as chips
/// with UTF-16 positions, mapped to it by ``QuickAddParseMapping`` (issue #313).
public struct QuickAddToken: Hashable, Sendable, Codable {
    /// What the words set.
    public enum Value: Hashable, Sendable, Codable {
        case due(Due)
        case deadline(CalendarDay)
        /// 1 (highest) to 3.
        case priority(Int)
        case project(ProjectID)
        /// A repeat rule (issue #312) as the server reads it (`fields.recurrence`), and
        /// the first date it gives the task when the line names no date of its own
        /// (`fields.due`), `nil` when it does.
        case recurrence(String, firstDue: Due?)
        /// A label `@name` names, with the label's name as the chip shows it.
        case label(LabelID, name: String)
    }

    public var value: Value
    /// Where the words are in the line, counted in `Character`s.
    public var range: Range<Int>
    /// The words as typed, to find them again after the line was edited.
    public var text: String

    public init(value: Value, range: Range<Int>, text: String) {
        self.value = value
        self.range = range
        self.text = text
    }

    /// The token for the characters `range` of `line`; `nil` when `range` isn't inside
    /// `line` or covers only spaces.
    public init?(value: Value, range: Range<Int>, in line: String) {
        let characters = Array(line)
        guard range.lowerBound >= 0, range.upperBound <= characters.count, !range.isEmpty else { return nil }
        let text = String(characters[range])
        guard !text.allSatisfy(\.isWhitespace) else { return nil }
        self.init(value: value, range: range, text: text)
    }

    /// The option the words set.
    public var option: QuickAddOption {
        switch value {
        case .due: .due
        case .deadline: .deadline
        case .priority: .priority
        case .project: .project
        case .recurrence: .recurrence
        case .label: .labels
        }
    }
}

/// The rules for Quick Add's one-line title, shared by the editor and the model.
public enum QuickAddLine {
    /// What a change of the editor's text means.
    public struct Input: Hashable, Sendable {
        /// The line to keep: one line, without line breaks.
        public var line: String
        /// `true` when the change was Return, which saves.
        public var submits: Bool

        public init(line: String, submits: Bool) {
            self.line = line
            self.submits = submits
        }
    }

    /// Reads the editor's text `new` after it was `old`. The title is one line: Return
    /// (a single line break typed anywhere, or one at the end) saves and is not kept;
    /// line breaks inside pasted text become spaces.
    public static func input(old: String, new: String) -> Input {
        guard new.contains(where: \.isNewline) else { return Input(line: new, submits: false) }
        let typedReturn =
            new.count == old.count + 1 && new.filter(\.isNewline).count == 1
            && String(new.filter { !$0.isNewline }) == old
        if typedReturn, new.last?.isNewline != true {
            return Input(line: old, submits: true)
        }
        let endsWithReturn = new.last?.isNewline == true
        var line = String(new.map { $0.isNewline ? " " : $0 })
        if endsWithReturn {
            while line.last == " " { line.removeLast() }
        }
        return Input(line: line, submits: endsWithReturn)
    }

    /// `line` without the words of `tokens`, runs of spaces collapsed and trimmed: the
    /// title that is saved. `line` itself, trimmed, when nothing else would remain.
    public static func title(_ line: String, removing tokens: [QuickAddToken]) -> String {
        guard !tokens.isEmpty else { return line }
        var characters = Array(line)
        var removed = Set<Int>()
        for token in tokens {
            let lower = max(token.range.lowerBound, 0)
            let upper = min(token.range.upperBound, characters.count)
            guard lower < upper else { continue }
            removed.formUnion(lower..<upper)
        }
        characters = characters.indices.filter { !removed.contains($0) }.map { characters[$0] }
        var result = ""
        for character in characters {
            if character.isWhitespace {
                if let last = result.last, !last.isWhitespace { result.append(" ") }
            } else {
                result.append(character)
            }
        }
        let title = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? line : title
    }

    /// The words of `line` as written: runs of letters and numbers, and every other character
    /// that is no space by itself ("#Work" is "#" and "Work"). So "p1" is no word of "p10".
    static func words(_ line: String) -> Set<String> {
        var words: Set<String> = []
        var word = ""
        for character in line {
            if character.isLetter || character.isNumber {
                word.append(character)
                continue
            }
            if !word.isEmpty { words.insert(word) }
            word = ""
            if !character.isWhitespace { words.insert(String(character)) }
        }
        if !word.isEmpty { words.insert(word) }
        return words
    }

    /// `tokens` after the line became `line`: a token whose words are still where they
    /// were stays; one whose words moved follows them (the occurrence closest to where
    /// they were); one whose words are gone is dropped. The result is sorted by position
    /// and never overlaps.
    public static func relocate(_ tokens: [QuickAddToken], in line: String) -> [QuickAddToken] {
        let characters = Array(line)
        var placed: [QuickAddToken] = []
        func isFree(_ range: Range<Int>) -> Bool {
            !placed.contains { $0.range.overlaps(range) }
        }
        for token in tokens.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            let words = Array(token.text)
            guard !words.isEmpty, words.count <= characters.count else { continue }
            if token.range.lowerBound >= 0, token.range.upperBound <= characters.count,
                Array(characters[token.range]) == words, isFree(token.range)
            {
                placed.append(token)
                continue
            }
            let candidates = (0...(characters.count - words.count))
                .map { $0..<($0 + words.count) }
                .filter { Array(characters[$0]) == words && isFree($0) }
            guard let best = candidates.min(by: {
                abs($0.lowerBound - token.range.lowerBound) < abs($1.lowerBound - token.range.lowerBound)
            })
            else { continue }
            var moved = token
            moved.range = best
            placed.append(moved)
        }
        return placed.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }
}
