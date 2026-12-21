import Foundation
import OpenTodoModel

/// Suggestions while an `@label` or `#project` is typed in Quick Add's line: the names
/// that fit the words typed so far after the `@` or `#` under the insertion point.
///
/// They follow the rules that read the line (``LabelMatcher``, ``ProjectMatcher``): the
/// start of the name first, then the start of one of its words, then any part from three
/// characters on; case, accents, spaces and punctuation don't matter. Choosing one writes
/// the whole name in the line, so the line then reads it as exactly that label or project.
public struct QuickAddCompletion: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case label
        case project
    }

    /// One name to choose.
    public struct Item: Hashable, Sendable, Identifiable {
        /// What goes after the `@` or `#`: the name, or `Parent/Name` for a project whose
        /// name another project has too (the parent's name without spaces).
        public var text: String
        /// The name as shown.
        public var name: String
        /// The parent project's name for a sub-project, else `nil`.
        public var detail: String?
        public var id: String { text }

        public init(text: String, name: String, detail: String? = nil) {
            self.text = text
            self.name = name
            self.detail = detail
        }
    }

    public var kind: Kind
    /// The typed reference, `@` or `#` included, counted in `Character`s of the line.
    public var range: Range<Int>
    /// The names that fit, best first, at most ``limit``.
    public var items: [Item]

    /// The most names shown at once.
    public static let limit = 6

    public init(kind: Kind, range: Range<Int>, items: [Item]) {
        self.kind = kind
        self.range = range
        self.items = items
    }

    /// The suggestions for `line` with the insertion point at `caret`; `nil` when the
    /// insertion point is not right after an `@` or `#` word, or no name fits.
    ///
    /// The word starts at the line's start or after a space, so a mail address or a `#`
    /// inside a link is no reference. A word that already spells out the only name that
    /// fits is left alone: there is nothing to choose.
    public static func suggestions(
        in line: String, caret: Int, labels: [TaskLabel], projects: [Project]
    ) -> QuickAddCompletion? {
        let characters = Array(line)
        guard caret > 0, caret <= characters.count else { return nil }
        // The insertion point must end the word: a name goes on with letters after it.
        if caret < characters.count, isNameCharacter(characters[caret]) { return nil }
        var start = caret
        while start > 0, isNameCharacter(characters[start - 1]) { start -= 1 }
        guard start > 0 else { return nil }
        let trigger = characters[start - 1]
        guard trigger == "@" || trigger == "#" else { return nil }
        let triggerIndex = start - 1
        guard triggerIndex == 0 || characters[triggerIndex - 1].isWhitespace else { return nil }
        let typed = String(characters[start..<caret])
        let range = triggerIndex..<caret
        let kind: Kind = trigger == "@" ? .label : .project
        let candidates: [Item]
        switch kind {
        case .label:
            candidates = labels.filter { !EncryptedValue.isEncrypted($0.name) && !$0.name.isEmpty }
                .map { Item(text: $0.name, name: $0.name) }
        case .project:
            candidates = projectItems(projects)
        }
        let items = ranked(candidates, typed: typed)
        guard !items.isEmpty else { return nil }
        if items.count == 1, ProjectMatcher.normalized(items[0].text) == ProjectMatcher.normalized(typed) {
            return nil
        }
        return QuickAddCompletion(kind: kind, range: range, items: Array(items.prefix(limit)))
    }

    /// The line with `item` written in place of the typed reference, and where the
    /// insertion point goes: after the name and one space.
    public func accepting(_ item: Item, in line: String) -> (line: String, caret: Int) {
        var characters = Array(line)
        let lower = min(range.lowerBound, characters.count)
        let upper = min(range.upperBound, characters.count)
        let trigger: Character = kind == .label ? "@" : "#"
        var inserted = Array(String(trigger) + item.text)
        let followedBySpace = upper < characters.count && characters[upper].isWhitespace
        if !followedBySpace { inserted.append(" ") }
        characters.replaceSubrange(lower..<upper, with: inserted)
        return (String(characters), lower + inserted.count + (followedBySpace ? 1 : 0))
    }

    /// Characters of a typed name, as the line's references read them.
    private static func isNameCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_" || character == "-" || character == "/"
            || character.unicodeScalars.allSatisfy { $0.properties.generalCategory == .nonspacingMark }
    }

    /// Open, readable projects; a name that several projects share gets its parent's name.
    private static func projectItems(_ projects: [Project]) -> [Item] {
        let visible = ProjectDestinations.projects(in: projects).filter { !EncryptedValue.isEncrypted($0.name) }
        let byID = Dictionary(visible.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let counts = Dictionary(grouping: visible, by: { ProjectMatcher.normalized($0.name) }).mapValues(\.count)
        return visible.compactMap { project in
            guard !project.name.isEmpty else { return nil }
            let parent = project.parentID.flatMap { byID[$0] }
            let shared = (counts[ProjectMatcher.normalized(project.name)] ?? 0) > 1
            // A path is one word up to the `/`: the parent's name without its spaces, which
            // the matcher ignores ("#PaperWork/Prototypes").
            let text =
                shared && parent != nil
                ? "\(parent!.name.filter { !$0.isWhitespace })/\(project.name)" : project.name
            return Item(text: text, name: project.name, detail: parent?.name)
        }
    }

    /// The candidates that fit `typed`, by the matchers' rules in their order; an empty
    /// word fits every name, in list order.
    private static func ranked(_ candidates: [Item], typed: String) -> [Item] {
        let name = ProjectMatcher.normalized(typed)
        guard !name.isEmpty else { return candidates }
        let rules: [(Item) -> Bool] = [
            { ProjectMatcher.normalized($0.name).hasPrefix(name) },
            { item in ProjectMatcher.words(item.name).contains { $0.hasPrefix(name) } },
            { name.count >= 3 && ProjectMatcher.normalized($0.name).contains(name) },
        ]
        var result: [Item] = []
        for rule in rules {
            for item in candidates where rule(item) && !result.contains(item) { result.append(item) }
        }
        return result
    }
}
