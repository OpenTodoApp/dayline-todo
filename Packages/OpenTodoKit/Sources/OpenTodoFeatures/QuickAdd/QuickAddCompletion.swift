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
        /// What goes after the `@` or `#`: the name; for a project whose name another project
        /// has too, `Parent/Name`, or `/Name` at the top level (names without their spaces).
        public var text: String
        /// The name as shown.
        public var name: String
        /// The parent project's name for a sub-project, else `nil`.
        public var detail: String?
        /// The project as it was listed; `nil` for a label.
        public var project: ShownProject?
        public var id: String { text }

        public init(text: String, name: String, detail: String? = nil, project: ShownProject? = nil) {
            self.text = text
            self.name = name
            self.detail = detail
            self.project = project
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
    /// inside a link is no reference; nor is one in a quote, which is never read. A word that
    /// already spells out the only name that fits is left alone: there is nothing to choose.
    /// - Parameters:
    ///   - projects: The projects to offer.
    ///   - known: Every project the line is read with, also the ones that are not offered
    ///     because the user may only view them: a name one of them has too needs its path.
    ///     `nil`: the same as `projects`.
    ///   - shown: A project as the window lists it (``ProjectsModel/shown(_:)``).
    public static func suggestions(
        in line: String, caret: Int, labels: [TaskLabel], projects: [Project], known: [Project]? = nil,
        shown: (ProjectID) -> ShownProject? = { _ in nil }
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
            candidates = projectItems(projects, among: known ?? projects, shown: shown)
        }
        let items = ranked(candidates, typed: typed)
        guard !items.isEmpty else { return nil }
        let spelledOut = items.contains { path($0.text) == path(typed) }
        if spelledOut, items.count == 1 || typed.contains("/") { return nil }
        guard !LocalQuickAddGrammar.isShielded(line.index(line.startIndex, offsetBy: triggerIndex), in: line) else {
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

    /// Open, readable projects. A name that several of `known` share gets its path, so that
    /// the line reads it as exactly this project.
    private static func projectItems(
        _ projects: [Project], among known: [Project], shown: (ProjectID) -> ShownProject?
    ) -> [Item] {
        func readable(_ projects: [Project]) -> [Project] {
            ProjectDestinations.projects(in: projects).filter { !EncryptedValue.isEncrypted($0.name) }
        }
        let known = readable(known)
        let byID = Dictionary(known.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let counts = Dictionary(grouping: known, by: { ProjectMatcher.folded($0.name) }).mapValues(\.count)
        return readable(projects).compactMap { project in
            guard !project.name.isEmpty else { return nil }
            let parent = project.parentID.flatMap { byID[$0] }
            let isShared = (counts[ProjectMatcher.folded(project.name)] ?? 0) > 1
            let text = isShared ? path(of: project, in: parent) ?? project.name : project.name
            return Item(text: text, name: project.name, detail: parent?.name, project: shown(project.id))
        }
    }

    /// `Parent/Name`, or `/Name` at the top level, each name as one word: letters and numbers
    /// only, all the matcher compares ("#PaperWork/Prototypes"). `nil` when a name has none, or
    /// the parent is not known.
    private static func path(of project: Project, in parent: Project?) -> String? {
        func word(_ name: String) -> String { name.filter { $0.isLetter || $0.isNumber } }
        let name = word(project.name)
        guard !name.isEmpty else { return nil }
        if project.parentID == nil { return "/\(name)" }
        guard let parent = parent.map({ word($0.name) }), !parent.isEmpty else { return nil }
        return "\(parent)/\(name)"
    }

    /// `text` as the matchers compare it, with the `/` of a path.
    private static func path(_ text: String) -> String {
        ProjectMatcher.folded(text).filter { $0.isLetter || $0.isNumber || $0 == "/" }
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
