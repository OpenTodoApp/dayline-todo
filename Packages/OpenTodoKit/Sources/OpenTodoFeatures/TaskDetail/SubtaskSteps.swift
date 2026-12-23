import Foundation
import OpenTodoModel

/// The words of a text that a suggested step (issue #46) or a Ramble task (issue #11) comes
/// from.
public struct SourcePhrase: Hashable, Sendable {
    /// Where the words are in ``SubtaskSuggestionsModel/reviewedText`` or
    /// ``RambleModel/reviewedText``. Valid only for it.
    public let range: Range<String.Index>
    /// The words as they are written there.
    public let text: String

    init(_ range: Range<String.Index>, in text: String) {
        self.range = range
        self.text = String(text[range])
    }
}

/// A step as a generator returns it: unchecked, with the words it says it comes from.
public struct SuggestedStep: Hashable, Sendable {
    public var title: String
    public var source: String

    public init(title: String, source: String) {
        self.title = title
        self.source = source
    }
}

/// One suggested subtask in the review list (issue #46). Nothing is written until the user
/// confirms.
public struct SubtaskProposal: Identifiable, Hashable, Sendable {
    /// The ID the subtask gets when it is added. It is made once and stays the same through
    /// edits, selection and retries, so a retried write can't add the step twice.
    public let id: TaskID
    /// The command that adds it, the same on every attempt.
    let commandID: CommandID
    /// `nil` for a step the user added by hand.
    public let source: SourcePhrase?
    public var title: String
    public var isSelected: Bool

    init(title: String, source: SourcePhrase?, isSelected: Bool = true) {
        id = .generate()
        commandID = .generate()
        self.source = source
        self.title = title
        self.isSelected = isSelected
    }
}

/// Why a step can't be added as it is.
public enum SubtaskProposalIssue: Hashable, Sendable {
    case empty
    case tooLong
    /// It reads as an end-to-end encrypted value (`enc:v1:…`), which every screen would hide.
    case notAllowed
    /// Another selected step above it says the same.
    case duplicate
    /// The task already has a subtask, open or completed, that says the same.
    case alreadySubtask
}

/// The rules for steps: how text is split without a model, how a model's answer is tied back
/// to the text, and what may be added. Pure and the same on every device.
public enum SubtaskSteps {
    /// The most steps one list holds, suggested and typed ones together.
    public static let limit = 8
    /// The longest title of a step, in characters.
    public static let maximumTitleLength = 200
    /// The longest text steps are suggested from, in characters: with the instructions and
    /// the answer it fits the on-device model's context in every language.
    public static let maximumSourceLength = 2_000

    /// `text` on one line, without space around it.
    public static func normalizedTitle(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// What two titles have in common when they say the same: case, width, spacing and a
    /// closing punctuation mark don't count. Accents do ("schon" is not "schön").
    static func key(_ title: String) -> String {
        let folded = normalizedTitle(title.precomposedStringWithCompatibilityMapping).lowercased()
        return folded.trimmingCharacters(in: CharacterSet(charactersIn: " .,;:!…。，；！"))
    }

    /// What is wrong with the proposals, by ID. An unselected step is only marked when the
    /// task already has it, which says why it is not selected.
    static func issues(
        in proposals: [SubtaskProposal], existing: [TaskItem]
    ) -> [TaskID: SubtaskProposalIssue] {
        let taken = Set(existing.filter { !$0.isTitleEncrypted }.map { key($0.title) })
        var seen: Set<String> = []
        var issues: [TaskID: SubtaskProposalIssue] = [:]
        for proposal in proposals {
            let title = normalizedTitle(proposal.title)
            let key = key(title)
            if !key.isEmpty, taken.contains(key) {
                issues[proposal.id] = .alreadySubtask
                continue
            }
            guard proposal.isSelected else { continue }
            if key.isEmpty {
                issues[proposal.id] = .empty
            } else if title.count > maximumTitleLength || !SyncValueSize.fits(title) {
                issues[proposal.id] = .tooLong
            } else if EncryptedValue.isEncrypted(title) {
                issues[proposal.id] = .notAllowed
            } else if !seen.insert(key).inserted {
                issues[proposal.id] = .duplicate
            }
        }
        return issues
    }

    // MARK: A model's answer

    /// The proposals of a model's answer. A step whose source words are not in `text` is left
    /// out: nothing shows where it comes from. So is one that repeats another.
    static func proposals(from steps: [SuggestedStep], in text: String) -> [SubtaskProposal] {
        var next = text.startIndex
        let grounded = steps.compactMap { step -> (String, SourcePhrase)? in
            // Steps come in the order of the text, so words that occur twice are looked for
            // after the previous step first.
            guard
                let range = range(of: step.source, in: text, from: next)
                    ?? range(of: step.source, in: text, from: text.startIndex)
            else { return nil }
            // Several steps may come from the same words.
            next = range.lowerBound
            return (step.title, SourcePhrase(range, in: text))
        }
        return proposals(grounded).list
    }

    /// Where `phrase` is in `text`, whatever its case and line breaks: whole words first,
    /// then anywhere, for languages written without spaces.
    static func range(of phrase: String, in text: String, from start: String.Index) -> Range<String.Index>? {
        let trimmed = phrase.trimmingCharacters(
            in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'“”„‘’‚«»「」….,;:")))
        let words = trimmed.split(whereSeparator: \.isWhitespace)
        guard trimmed.count >= 2, !words.isEmpty else { return nil }
        let pattern = words.map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "\\s+")
        for pattern in ["(?<![\\p{L}\\p{N}])\(pattern)(?![\\p{L}\\p{N}])", pattern] {
            if let found = text.range(
                of: pattern, options: [.regularExpression, .caseInsensitive], range: start..<text.endIndex)
            {
                return found
            }
        }
        return nil
    }

    /// `text` without its checked-off lines, for the model: it can't be relied on to leave
    /// them out itself.
    static func withoutDoneLines(_ text: String) -> String {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .filter { Line($0.startIndex..<$0.endIndex, in: text)?.isDone != true }
            .joined(separator: "\n")
    }

    // MARK: Without a model

    /// The steps the text itself lists: one for each line, without its bullet, number or
    /// checkbox; one for each sentence where the text is a single paragraph or a line is too
    /// long for a title. Checked-off lines are left out, and so are headings when anything
    /// else is there.
    /// - Returns: At most ``limit`` steps, and whether the text has more.
    static func lineProposals(in text: String) -> (list: [SubtaskProposal], isShortened: Bool) {
        proposals(lineSteps(in: text))
    }

    /// Every step ``lineProposals(in:)`` chooses from, repeated ones too, in the order of the
    /// text: its title and the words it comes from.
    /// - Parameter everySentence: Splits every line into its sentences, for a text that was
    ///   spoken: a line there is everything one recording holds.
    static func lineSteps(
        in text: String, everySentence: Bool = false
    ) -> [(title: String, source: SourcePhrase)] {
        var lines: [Line] = []
        text.enumerateSubstrings(in: text.startIndex..., options: [.byLines, .substringNotRequired]) {
            _, range, _, _ in
            if let line = Line(range, in: text) { lines.append(line) }
        }
        let numbered = lines.filter { $0.number != nil }
        // "3. Mai anrufen" alone is a date and not the third item of a list.
        let isNumberedList = numbered.count > 1 || numbered.first?.number == 1
        lines.removeAll(where: \.isDone)
        if lines.contains(where: { !$0.isHeading }) { lines.removeAll(where: \.isHeading) }

        var ranges: [Range<String.Index>] = []
        for line in lines {
            let range = line.number != nil && !isNumberedList ? line.whole : line.content
            if everySentence || lines.count == 1 || text[range].count > maximumTitleLength {
                ranges += sentences(in: range, of: text)
            } else {
                ranges.append(range)
            }
        }
        return ranges.map { range in
            (withoutClosingMark(normalizedTitle(String(text[range]))), SourcePhrase(range, in: text))
        }
    }

    /// The first ``limit`` different steps, each a proposal.
    private static func proposals(
        _ steps: [(title: String, source: SourcePhrase)]
    ) -> (list: [SubtaskProposal], isShortened: Bool) {
        var seen: Set<String> = []
        let distinct = steps.filter { step in
            let key = key(step.title)
            return !key.isEmpty && seen.insert(key).inserted
        }
        let list = distinct.prefix(limit).map { SubtaskProposal(title: normalizedTitle($0.title), source: $0.source) }
        return (list, distinct.count > limit)
    }

    /// A line of the text without its list marker.
    private struct Line {
        /// The line without space around it.
        let whole: Range<String.Index>
        /// The line without its marker.
        let content: Range<String.Index>
        /// The number of a numbered item.
        let number: Int?
        /// A checked checkbox.
        let isDone: Bool
        let isHeading: Bool

        init?(_ range: Range<String.Index>, in text: String) {
            guard let whole = SubtaskSteps.trimmed(range, in: text) else { return nil }
            let line = text[whole]
            var rest = line
            var number: Int?
            if let first = rest.first, "-*+•–—◦▪‣·".contains(first), rest.dropFirst().first?.isWhitespace == true {
                rest = rest.dropFirst().drop(while: \.isWhitespace)
            } else {
                let digits = rest.prefix(while: { $0.isASCII && $0.isNumber })
                let after = rest[digits.endIndex...]
                if (1...3).contains(digits.count), let mark = after.first, mark == "." || mark == ")",
                    after.dropFirst().first?.isWhitespace == true
                {
                    number = Int(digits)
                    rest = after.dropFirst().drop(while: \.isWhitespace)
                }
            }
            var isDone = false
            for (box, done) in [("[ ]", false), ("[]", false), ("[x]", true), ("[X]", true)] where rest.hasPrefix(box) {
                isDone = done
                rest = rest.dropFirst(box.count).drop(while: \.isWhitespace)
                break
            }
            let hashes = line.prefix(while: { $0 == "#" })
            let isMarkdownHeading =
                (1...6).contains(hashes.count) && line[hashes.endIndex...].first?.isWhitespace == true
            if isMarkdownHeading { rest = line[hashes.endIndex...].drop(while: \.isWhitespace) }
            // A rule between paragraphs ("---") is no step.
            guard rest.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
            self.whole = whole
            content = rest.startIndex..<rest.endIndex
            self.number = number
            self.isDone = isDone
            isHeading = isMarkdownHeading || rest.last == ":" || rest.last == "："
        }
    }

    private static func trimmed(_ range: Range<String.Index>, in text: String) -> Range<String.Index>? {
        let start = text[range].drop(while: \.isWhitespace)
        guard let last = start.lastIndex(where: { !$0.isWhitespace }) else { return nil }
        return start.startIndex..<text.index(after: last)
    }

    /// Words whose full stop does not end a sentence, in English and German.
    private static let abbreviations: Set<String> = [
        "dr", "mr", "mrs", "ms", "prof", "st", "vs", "etc", "approx", "no", "nr", "ca", "bzw", "usw", "ggf", "evtl",
        "inkl", "tel", "str", "hr", "fr", "bspw", "vgl", "e.g", "i.e", "z.b", "d.h", "u.a",
    ]

    /// The sentences in `range`. The system's own segmentation can change with its version;
    /// this gives the same steps everywhere.
    private static func sentences(in range: Range<String.Index>, of text: String) -> [Range<String.Index>] {
        var result: [Range<String.Index>] = []
        var start = range.lowerBound
        var index = range.lowerBound
        while index < range.upperBound {
            let next = text.index(after: index)
            if endsSentence(at: index, from: start, in: text[range]) {
                if let sentence = trimmed(start..<next, in: text) { result.append(sentence) }
                start = next
            }
            index = next
        }
        if let rest = trimmed(start..<range.upperBound, in: text) { result.append(rest) }
        // A mark on its own ("...") is no step.
        return result.filter { text[$0].contains { $0.isLetter || $0.isNumber } }
    }

    private static func endsSentence(at index: String.Index, from start: String.Index, in text: Substring) -> Bool {
        let mark = text[index]
        if "。！？；।؟؛".contains(mark) { return true }
        guard ".!?…;".contains(mark) else { return false }
        let after = text[text.index(after: index)...]
        guard after.first?.isWhitespace == true, let following = after.first(where: { !$0.isWhitespace }) else {
            return false
        }
        if mark == ";" { return true }
        if following.isLowercase { return false }
        guard mark == "." else { return true }
        // "am 3. Mai", "Dr. Weber", "z. B. Kies".
        let word = text[start..<index].split(whereSeparator: \.isWhitespace).last.map { $0.lowercased() } ?? ""
        if word.allSatisfy(\.isNumber) || (word.count == 1 && word.first?.isLetter == true) { return false }
        return !abbreviations.contains(word)
    }

    /// `title` without the full stop, comma or semicolon that closed it in the text.
    static func withoutClosingMark(_ title: String) -> String {
        guard let last = title.last, ".,;。；؛।".contains(last), !title.hasSuffix("..") else { return title }
        let rest = String(title.dropLast())
        let word = rest.split(separator: " ").last.map { $0.lowercased() } ?? ""
        return last == "." && abbreviations.contains(word) ? title : rest
    }
}
