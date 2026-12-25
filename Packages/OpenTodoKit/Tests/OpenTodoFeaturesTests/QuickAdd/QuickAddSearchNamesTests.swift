import Foundation
@testable import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing

/// The suggestions with names prepared by earlier searches, compared with ``OneSearch``: the same rules,
/// written down name by name, that keep nothing. Invented data only.
@Suite("Quick Add: suggestions with prepared names")
struct QuickAddSearchNamesTests {
    /// What one search is about.
    private struct Lists {
        var labels: [TaskLabel] = []
        var projects: [Project] = []
        /// As ``QuickAddModel/completion(caret:)`` passes them: also the ones the user may only view.
        var known: [Project] = []
        var marks: [ProjectID: RestoreMark] = [:]

        func shown(_ id: ProjectID) -> ShownProject? { ShownProject(id, listedAt: marks[id] ?? RestoreMark()) }

        /// The search with `names`, checked against one that knows no earlier search.
        func search(
            _ line: String, caret: Int? = nil, _ names: inout QuickAddSearchNames,
            sourceLocation: SourceLocation = #_sourceLocation
        ) -> QuickAddCompletion? {
            let caret = caret ?? line.count
            let found = QuickAddCompletion.suggestions(
                in: line, caret: caret, labels: labels, projects: projects, known: known, names: &names, shown: shown)
            let expected = OneSearch.suggestions(
                in: line, caret: caret, labels: labels, projects: projects, known: known, shown: shown)
            #expect(found == expected, "\(line)", sourceLocation: sourceLocation)
            #expect(Self.scalars(found) == Self.scalars(expected), "\(line)", sourceLocation: sourceLocation)
            return found
        }

        /// `==` calls "é" written as one and as two scalars equal; the line gets the ones the name has.
        private static func scalars(_ completion: QuickAddCompletion?) -> [[UInt8]] {
            completion?.items.flatMap { [Array($0.text.utf8), Array($0.name.utf8), Array(($0.detail ?? "").utf8)] }
                ?? []
        }
    }

    private static func label(_ id: LabelID, _ name: String) -> TaskLabel { TaskLabel(id: id, name: name) }

    /// A restore's mark; only another `generation` makes it another one.
    private static func mark(_ generation: Int) throws -> RestoreMark {
        let json = #"{"value":{"generation":"\#(generation)","guarded":[],"withheld":{}}}"#
        return try JSONDecoder().decode(RestoreMark.self, from: Data(json.utf8))
    }

    // MARK: The same suggestions

    @Test("Random names, lists and typed words: the same suggestions in the same order, search after search")
    func random() throws {
        var found = 0
        for seed in 1...12 as ClosedRange<UInt64> {
            var random = SearchRandom(state: seed)
            var lists = Lists()
            var names = QuickAddSearchNames()
            for _ in 0..<220 {
                if Int.random(in: 0..<5, using: &random) == 0 { try change(&lists, using: &random) }
                let (line, caret) = Self.line(for: lists, using: &random)
                if lists.search(line, caret: caret, &names) != nil { found += 1 }
            }
        }
        #expect(found > 600, "Of 2,640 searches only \(found) found a name")
    }

    private static let words = [
        "Garden", "garden", "GARDEN", "Paper Work", "Paper-Work", "PaperWork", "Work", "Straße", "STRASSE", "Istanbul",
        "İstanbul", "ıstanbul", "istanbul", "Café", "Cafe\u{301}", "Cafe", "Ångström", "A\u{30A}ngstro\u{308}m",
        "ﬁnance",
        "finance", "🏡 Home Office", "🏡", "👩‍👩‍👧 Family", "R&D", "Q&A", "Anna's list", "Anna’s list", "한국어",
        "\u{1112}\u{1161}\u{11AB}국어",
        "日本 旅行", "Привет мир", "Ёлка", "Елка", "عربي", "2026", "٣", "Ⅷ", "a", "A", "-", "", "  ", "enc:v1:c2VhbGVk",
        "enc:v",
        "Client/Plans", "Plans", "waiting for", "e\u{301}\u{323}t", "x_y-z", "Ǆ", "ŉ", "İ",
    ]

    private static func word(using random: inout SearchRandom) -> String {
        let word = words.randomElement(using: &random)!
        return Int.random(in: 0..<3, using: &random) == 0 ? word + " " + words.randomElement(using: &random)! : word
    }

    /// Labels and projects come, go, are renamed, moved, archived, closed to the user and restored.
    private func change(_ lists: inout Lists, using random: inout SearchRandom) throws {
        func oneIn(_ count: Int) -> Bool { Int.random(in: 0..<count, using: &random) == 0 }
        if oneIn(12) {
            lists = Lists()
            return
        }
        for _ in 0..<Int.random(in: 1...8, using: &random) {
            let index = Int.random(in: 0..<30, using: &random)
            let label = Self.label(LabelID("l\(index)"), Self.word(using: &random))
            if let known = lists.labels.firstIndex(where: { $0.id == label.id }) {
                if oneIn(3) { lists.labels.remove(at: known) } else { lists.labels[known] = label }
            } else {
                lists.labels.append(label)
            }
            let project = Project(
                id: ProjectID("p\(index)"), name: Self.word(using: &random),
                parentID: oneIn(2) ? ProjectID("p\(Int.random(in: 0..<34, using: &random))") : nil, isArchived: oneIn(9)
            )
            if let known = lists.known.firstIndex(where: { $0.id == project.id }) {
                if oneIn(3) { lists.known.remove(at: known) } else { lists.known[known] = project }
            } else {
                lists.known.insert(project, at: Int.random(in: 0...lists.known.count, using: &random))
            }
            lists.marks[project.id] = oneIn(3) ? try Self.mark(Int.random(in: 0..<3, using: &random)) : nil
        }
        // Sometimes the same project twice, as no list has it.
        if oneIn(8), let twice = lists.known.randomElement(using: &random) { lists.known.append(twice) }
        let viewOnly = Set((0..<30).filter { _ in oneIn(6) }.map { ProjectID("p\($0)") })
        lists.projects = lists.known.filter { !viewOnly.contains($0.id) }
    }

    /// Mostly the start of a name, as it is, in another case or without its spaces.
    private static func line(for lists: Lists, using random: inout SearchRandom) -> (String, Int) {
        func pick(_ count: Int) -> Int { Int.random(in: 0..<count, using: &random) }
        let isLabel = pick(2) == 0
        let name = (isLabel ? lists.labels.map(\.name) : lists.known.map(\.name)).randomElement(using: &random) ?? "x"
        var typed = String(name.dropFirst(pick(4) == 0 ? pick(5) : 0).prefix(pick(name.count + 2)))
        switch pick(6) {
        case 0: typed = typed.uppercased()
        case 1: typed = typed.lowercased()
        case 2: typed = typed.filter { !$0.isWhitespace }
        case 3: typed = ["", "/", "_", "/" + typed, typed + "/", "zz"][pick(6)]
        case 4 where !isLabel: typed = (lists.known.randomElement(using: &random)?.name ?? "") + "/" + typed
        default: break
        }
        let line =
            ["", "Call ", "🎉 ", "Ask Sam, ", "\t", "Read “", "mail@"][pick(7)] + (isLabel ? "@" : "#") + typed
            + ["", "", " later"][pick(3)]
        return (line, pick(6) == 0 ? pick(line.count + 2) : line.hasSuffix(" later") ? line.count - 6 : line.count)
    }

    // MARK: Never an earlier list

    @Test("A name written with other scalars is another one: the line gets the characters it has now")
    func scalars() throws {
        var names = QuickAddSearchNames()
        for name in ["Caf\u{E9}", "Cafe\u{301}", "Caf\u{E9}"] {
            let lists = Lists(
                labels: [Self.label("l", name)], projects: [Project(id: "p", name: name)],
                known: [Project(id: "p", name: name)])
            for line in ["@caf", "#caf"] {
                let item = try #require(lists.search(line, &names)?.items.first)
                #expect(Array(item.text.unicodeScalars) == Array(name.unicodeScalars))
            }
        }
    }

    @Test("A renamed, moved, archived, new or view-only project counts in the next search")
    func projects() throws {
        var names = QuickAddSearchNames()
        var lists = Lists(known: [
            Project(id: "studio", name: "Studio"), Project(id: "paper", name: "Paper Work"),
            Project(id: "a", name: "Plans", parentID: "studio"), Project(id: "b", name: "Notes", parentID: "paper"),
        ])
        func texts(_ line: String) -> [String] {
            lists.projects = lists.known.filter { $0.id != "closed" }
            return lists.search(line, &names)?.items.map(\.text) ?? []
        }
        #expect(texts("#pla") == ["Plans"])
        lists.known[3].name = "Plans"
        #expect(texts("#pla") == ["Studio/Plans", "PaperWork/Plans"], "The name is another project's now, too")
        lists.known[2].parentID = nil
        #expect(texts("#pla") == ["/Plans", "PaperWork/Plans"], "Moved")
        lists.known[1].name = "Office"
        #expect(texts("#pla") == ["/Plans", "Office/Plans"], "Its parent was renamed")
        lists.known[3].isArchived = true
        #expect(texts("#pla") == ["Plans"])
        lists.known.append(Project(id: "closed", name: "Plans", parentID: "studio"))
        #expect(texts("#pla") == ["/Plans"], "One the user may only view still shares the name")
        lists.known.removeAll { $0.id == "a" }
        #expect(texts("#pla").isEmpty)
    }

    @Test("A suggestion is the project as it is listed now, not as an earlier search found it")
    func restoreMarks() throws {
        var names = QuickAddSearchNames()
        let project = Project(id: "reno", name: "Renovation")
        var lists = Lists(projects: [project], known: [project])
        for generation in [1, 2, 1] {
            lists.marks["reno"] = try Self.mark(generation)
            let item = try #require(lists.search("#ren", &names)?.items.first)
            #expect(try item.project?.listedAt == Self.mark(generation) && item.project?.id == "reno")
        }
        // The same name under another ID, as a restore can bring it.
        lists.projects = [Project(id: "other", name: "Renovation")]
        lists.known = lists.projects
        #expect(lists.search("#ren", &names)?.items.map(\.project?.id) == ["other"])
    }

    // MARK: What is kept

    @Test("Each kind is read only behind its own character, and nothing without one")
    func readsOnlyWhatIsNeeded() {
        var names = QuickAddSearchNames()
        var read: [String] = []
        func labels() -> [TaskLabel] {
            read.append("labels")
            return [Self.label("l", "Errands")]
        }
        func projects(_ which: String) -> [Project] {
            read.append(which)
            return [Project(id: "p", name: "Errands")]
        }
        func search(_ line: String) -> [String] {
            read = []
            _ = QuickAddCompletion.suggestions(
                in: line, caret: line.count, labels: labels(), projects: projects("projects"), known: projects("known"),
                names: &names, shown: { ShownProject($0) })
            return read
        }
        #expect(search("Call Sam") == [])
        #expect(search("sam@err") == [])
        #expect(names.labels.count == 0 && names.projects.count == 0)
        #expect(search("Call @err") == ["labels"])
        #expect(names.labels.count == 1 && names.projects.count == 0)
        #expect(Set(search("Plan #err")) == ["projects", "known"])
        #expect(names.projects.count == 1)
    }

    @Test("Names are kept from one search to the next, and those of an earlier list are forgotten")
    func forgets() {
        var names = QuickAddSearchNames()
        var lists = Lists(labels: (0..<100).map { Self.label(LabelID("l\($0)"), "Label \($0)") })
        for line in ["@", "@l", "@la", "@label"] {
            _ = lists.search(line, &names)
            #expect(names.labels.count == 100)
        }
        // Renamed one after the other, the earlier names never add up.
        for index in lists.labels.indices {
            lists.labels[index].name = "Renamed \(index)"
            _ = lists.search("@re", &names)
        }
        #expect(names.labels.count <= 200)
        lists.labels = [Self.label("only", "Only")]
        _ = lists.search("@o", &names)
        _ = lists.search("@on", &names)
        #expect(names.labels.count == 1)
        lists.labels = []
        _ = lists.search("@", &names)
        #expect(names.labels.count == 0)
    }
}

/// The suggestions of ``QuickAddCompletion`` worked out from the names alone, every time anew: what a
/// search with prepared names has to find, too.
private enum OneSearch {
    typealias Item = QuickAddCompletion.Item

    static func suggestions(
        in line: String, caret: Int, labels: [TaskLabel], projects: [Project], known: [Project],
        shown: (ProjectID) -> ShownProject?
    ) -> QuickAddCompletion? {
        let characters = Array(line)
        guard caret > 0, caret <= characters.count else { return nil }
        if caret < characters.count, QuickAddCompletion.isNameCharacter(characters[caret]) { return nil }
        var start = caret
        while start > 0, QuickAddCompletion.isNameCharacter(characters[start - 1]) { start -= 1 }
        guard start > 0 else { return nil }
        let trigger = characters[start - 1]
        guard trigger == "@" || trigger == "#" else { return nil }
        let triggerIndex = start - 1
        guard triggerIndex == 0 || characters[triggerIndex - 1].isWhitespace else { return nil }
        let typed = String(characters[start..<caret])
        let candidates: [Item] =
            trigger == "@"
            ? labels.filter { !EncryptedValue.isEncrypted($0.name) && !$0.name.isEmpty }
                .map { Item(text: $0.name, name: $0.name) }
            : projectItems(projects, among: known, shown: shown)
        let items = ranked(candidates, typed: typed)
        guard !items.isEmpty else { return nil }
        let spelledOut = items.contains { path($0.text) == path(typed) }
        if spelledOut, items.count == 1 || typed.contains("/") { return nil }
        guard !LocalQuickAddGrammar.isShielded(line.index(line.startIndex, offsetBy: triggerIndex), in: line) else {
            return nil
        }
        return QuickAddCompletion(
            kind: trigger == "@" ? .label : .project, range: triggerIndex..<caret,
            items: Array(items.prefix(QuickAddCompletion.limit)))
    }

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

    private static func path(of project: Project, in parent: Project?) -> String? {
        func word(_ name: String) -> String { name.filter { $0.isLetter || $0.isNumber } }
        let name = word(project.name)
        guard !name.isEmpty else { return nil }
        if project.parentID == nil { return "/\(name)" }
        guard let parent = parent.map({ word($0.name) }), !parent.isEmpty else { return nil }
        return "\(parent)/\(name)"
    }

    private static func path(_ text: String) -> String {
        ProjectMatcher.folded(text).filter { $0.isLetter || $0.isNumber || $0 == "/" }
    }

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

/// SplitMix64: the same searches in every run.
private struct SearchRandom: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
