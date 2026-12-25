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
        var names = QuickAddSearchNames()
        return suggestions(
            in: line, caret: caret, labels: labels, projects: projects, known: known ?? projects, names: &names,
            shown: shown)
    }

    /// The same with the names an earlier search prepared. The labels are read only at an `@`, the
    /// projects only at a `#`.
    static func suggestions(
        in line: String, caret: Int, labels: @autoclosure () -> [TaskLabel], projects: @autoclosure () -> [Project],
        known: @autoclosure () -> [Project], names: inout QuickAddSearchNames, shown: (ProjectID) -> ShownProject?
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
        let candidates: [Candidate]
        switch kind {
        case .label:
            candidates = labels().filter { !EncryptedValue.isEncrypted($0.name) && !$0.name.isEmpty }.map {
                let name = names.labels($0.name)
                return Candidate(name: name, text: name)
            }
            names.labels.endSearch()
        case .project:
            candidates = projectCandidates(projects(), among: known(), names: &names.projects)
            names.projects.endSearch()
        }
        let found = ranked(candidates, typed: typed, shown: shown)
        guard !found.isEmpty else { return nil }
        let typedPath = QuickAddSearchNames.Name(typed).path
        let spelledOut = found.contains { $0.text.path == typedPath }
        if spelledOut, found.count == 1 || typed.contains("/") { return nil }
        guard !LocalQuickAddGrammar.isShielded(line.index(line.startIndex, offsetBy: triggerIndex), in: line) else {
            return nil
        }
        return QuickAddCompletion(kind: kind, range: range, items: found.prefix(limit).map { $0.item(shown) })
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
    static func isNameCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_" || character == "-" || character == "/"
            || character.unicodeScalars.allSatisfy { $0.properties.generalCategory == .nonspacingMark }
    }

    /// A label or project the typed word may mean.
    private struct Candidate {
        var name: QuickAddSearchNames.Name
        /// What choosing it writes (``Item/text``).
        var text: QuickAddSearchNames.Name
        var detail: String?
        var projectID: ProjectID?

        func item(_ shown: (ProjectID) -> ShownProject?) -> Item {
            Item(text: text.text, name: name.text, detail: detail, project: projectID.flatMap(shown))
        }
    }

    /// Open, readable projects. A name that several of `known` share gets its path, so that
    /// the line reads it as exactly this project.
    private static func projectCandidates(
        _ projects: [Project], among known: [Project], names: inout QuickAddSearchNames.NameForms
    ) -> [Candidate] {
        func readable(_ projects: [Project]) -> [Project] {
            ProjectDestinations.projects(in: projects).filter { !EncryptedValue.isEncrypted($0.name) }
        }
        let known = readable(known)
        let byID = Dictionary(known.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var counts: [String: Int] = [:]
        for project in known { counts[names(project.name).folded, default: 0] += 1 }
        return readable(projects).compactMap { project in
            guard !project.name.isEmpty else { return nil }
            let name = names(project.name)
            let parent = project.parentID.flatMap { byID[$0] }
            let isShared = (counts[name.folded] ?? 0) > 1
            let path = isShared ? path(of: project, in: parent, names: &names) : nil
            return Candidate(
                name: name, text: path.map { names($0) } ?? name, detail: parent?.name, projectID: project.id)
        }
    }

    /// `Parent/Name`, or `/Name` at the top level, each name as one word: letters and numbers
    /// only, all the matcher compares ("#PaperWork/Prototypes"). `nil` when a name has none, or
    /// the parent is not known.
    private static func path(
        of project: Project, in parent: Project?, names: inout QuickAddSearchNames.NameForms
    ) -> String? {
        let name = names(project.name).pathWord
        guard !name.isEmpty else { return nil }
        if project.parentID == nil { return "/\(name)" }
        guard let parent = parent.map({ names($0.name).pathWord }), !parent.isEmpty else { return nil }
        return "\(parent)/\(name)"
    }

    /// The candidates that fit `typed`, by the matchers' rules in their order; an empty
    /// word fits every name, in list order. Of several that read the same only the first is kept.
    private static func ranked(
        _ candidates: [Candidate], typed: String, shown: (ProjectID) -> ShownProject?
    ) -> [Candidate] {
        let name = ProjectMatcher.normalized(typed)
        guard !name.isEmpty else { return candidates }
        let rules: [(QuickAddSearchNames.Name) -> Bool] = [
            { $0.normalized.hasPrefix(name) },
            { $0.words.contains { $0.hasPrefix(name) } },
            { name.count >= 3 && $0.normalized.contains(name) },
        ]
        var result: [Candidate] = []
        var items: Set<Item> = []
        var fits = Array(repeating: false, count: candidates.count)
        for rule in rules {
            for (index, candidate) in candidates.enumerated() where !fits[index] && rule(candidate.name) {
                fits[index] = true
                if items.insert(candidate.item(shown)).inserted { result.append(candidate) }
            }
        }
        return result
    }
}
