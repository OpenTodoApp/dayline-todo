import Foundation
import OpenTodoModel
import OpenTodoRepository

/// Reads English and German Quick Add phrases using the device's clock and local projects.
public struct LocalQuickAddParser: QuickAddDeviceReading {
    /// The account's day (``DayContext``): the same source as the server's parser.
    private let dayContexts: DayContextSource
    private let projects: @Sendable () async -> [Project]
    private let labels: @Sendable () async -> [TaskLabel]

    /// Uses the current day start, visible projects and labels from the local repository.
    public init(
        repository: any Repository, calendar: Calendar = .autoupdatingCurrent,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.init(
            dayContexts: repository.dayContexts(calendars: .fixed(calendar), now: now),
            // `#project` never names an archived project (issue #418).
            projects: { ProjectDestinations.projects(in: (try? await repository.currentProjects()) ?? []) },
            labels: { (try? await repository.currentLabels()) ?? [] })
    }

    /// Supplies a clock and optional account context, for example on a device with no repository.
    public init(
        calendar: Calendar = .autoupdatingCurrent,
        now: @escaping @Sendable () -> Date = { Date() },
        dayStartMinutes: @escaping @Sendable () -> Int = { 0 },
        projects: @escaping @Sendable () async -> [Project] = { [] },
        labels: @escaping @Sendable () async -> [TaskLabel] = { [] }
    ) {
        self.init(
            dayContexts: DayContextSource(calendars: .fixed(calendar), now: now, dayStartMinutes: dayStartMinutes),
            projects: projects, labels: labels)
    }

    /// Reads the account's day from `dayContexts`, the projects from `projects` and the
    /// labels from `labels`.
    public init(
        dayContexts: DayContextSource, projects: @escaping @Sendable () async -> [Project] = { [] },
        labels: @escaping @Sendable () async -> [TaskLabel] = { [] }
    ) {
        self.dayContexts = dayContexts
        self.projects = projects
        self.labels = labels
    }

    public func preview(_ line: String) async -> QuickAddParseResult? {
        try? await parse(line)
    }

    public func parse(_ line: String) async throws -> QuickAddParseResult? {
        try Task.checkCancellation()
        // The same today as the server is sent (``DayContextSource/quickAddMoment()``). Due
        // dates use Gregorian components in the device's zone, whatever calendar it displays.
        let moment = dayContexts.quickAddMoment()
        let (calendar, now, dayStart, today) = (moment.calendar, moment.now, moment.dayStart, moment.today)
        let grammar = LocalQuickAddGrammar(line: line, today: today, now: now, calendar: calendar)
        var phrases = grammar.phrases()

        var tokens: [QuickAddToken] = []
        var hints: [QuickAddHint] = []
        func offsets(_ range: Range<String.Index>) -> Range<Int> {
            line.distance(from: line.startIndex, to: range.lowerBound)..<line.distance(
                from: line.startIndex, to: range.upperBound)
        }
        func add(_ value: QuickAddToken.Value, at range: Range<String.Index>) {
            tokens.append(QuickAddToken(value: value, range: offsets(range), text: String(line[range])))
        }

        // Names of several words, read as nothing else once found.
        var shieldedLong: [Range<String.Index>] = []
        if !phrases.projects.isEmpty {
            let visible = await projects().filter { !EncryptedValue.isEncrypted($0.name) }
            try Task.checkCancellation()
            // A name of several words ("#Paper Work") takes the words after the `#`, so they
            // are read as nothing else.
            var references = phrases.projects.map { phrase in
                ProjectMatcher.reference(at: phrase.range, in: line, projects: visible)
            }
            let long = references.map(\.range).filter { range in !phrases.projects.contains { $0.range == range } }
            if !long.isEmpty {
                shieldedLong += long
                phrases = grammar.phrases(shielding: shieldedLong)
                references = references.filter { reference in
                    long.contains(reference.range) || phrases.projects.contains { $0.range == reference.range }
                }
            }
            let matched = references.filter { if case .matched = $0.match { true } else { false } }
            for reference in references {
                let range = offsets(reference.range)
                let text = String(line[reference.range])
                switch reference.match {
                case let .matched(id):
                    if matched.count == 1 {
                        add(.project(id), at: reference.range)
                    } else {
                        hints.append(QuickAddHint(text: text, range: range, reason: .severalReferences))
                    }
                case .missing:
                    hints.append(QuickAddHint(text: text, range: range, reason: .noProject))
                case let .ambiguous(names):
                    hints.append(QuickAddHint(text: text, range: range, reason: .severalProjects(names)))
                }
            }
        }

        if !phrases.labels.isEmpty {
            let known = await labels().filter { !EncryptedValue.isEncrypted($0.name) }
            try Task.checkCancellation()
            // A name of several words ("@Waiting for") takes the words after the `@`, as
            // for projects: they are read as nothing else.
            var references = phrases.labels.map { phrase in
                LabelMatcher.reference(at: phrase.range, in: line, labels: known)
            }
            let long = references.map(\.range).filter { range in !phrases.labels.contains { $0.range == range } }
            if !long.isEmpty {
                shieldedLong += long
                phrases = grammar.phrases(shielding: shieldedLong)
                references = references.filter { reference in
                    long.contains(reference.range) || phrases.labels.contains { $0.range == reference.range }
                }
            }
            for reference in references {
                let range = offsets(reference.range)
                let text = String(line[reference.range])
                switch reference.match {
                case let .matched(label):
                    add(.label(label.id, name: label.name), at: reference.range)
                case .missing:
                    hints.append(QuickAddHint(text: text, range: range, reason: .noLabel))
                case let .ambiguous(names):
                    hints.append(QuickAddHint(text: text, range: range, reason: .severalLabels(names)))
                }
            }
        }

        let date = phrases.date
        let time = phrases.time
        var repetition = phrases.repetition

        func firstDay(with repetition: LocalQuickAddGrammar.Phrase<LocalQuickAddGrammar.Repetition>?) -> CalendarDay {
            if let date { return date.value }
            guard let time else { return repetition?.value.rule.firstOccurrence(onOrAfter: today) ?? today }
            // A standalone time means the next occurrence of that wall time.
            let earliest = LocalQuickAddGrammar.day(
                forTimeAlone: time.value, today: today, dayStart: dayStart, now: now, calendar: calendar)
            return repetition?.value.rule.firstOccurrence(onOrAfter: earliest) ?? earliest
        }
        var day = firstDay(with: repetition)
        var rule = repetition?.value.rule(startingOn: day)
        // A series that ends before it starts is no rule; its words stay text.
        if case let .until(lastDay)? = rule?.end, day > lastDay {
            repetition = nil
            rule = nil
            day = firstDay(with: nil)
        }

        // Match the server's floating due values. The device zone decides which day to use.
        let due = Due(date: day, time: time?.value)
        if let date { add(.due(due), at: date.range) }
        if let time, time.range != date?.range { add(.due(due), at: time.range) }
        if let repetition, let rule {
            let firstDue = date == nil && time == nil ? due : nil
            add(.recurrence(rule.stored(due: day), firstDue: firstDue), at: repetition.range)
        }
        if let priority = phrases.priority { add(.priority(priority.value), at: priority.range) }

        guard !tokens.isEmpty || !hints.isEmpty else { return nil }
        return QuickAddParseResult(tokens: tokens.sorted { $0.range.lowerBound < $1.range.lowerBound }, hints: hints)
    }
}

/// How `#name` finds a project on the device (issue #427).
///
/// The typed name and the project names are compared without case, accents, spaces and
/// punctuation (so a leading emoji never matters). Per name, the first rule that finds a
/// project decides: the whole name; the start of the name; the start of one of its words
/// ("#sap" finds "Work SAP"); any part of the name, from three characters on. Exactly one
/// project is a match; several are ambiguous and none is applied. `#A/B` names B inside A.
/// A name of several words can be typed with its spaces ("#Paper Work"): the longest whole
/// name that follows the `#` wins.
enum ProjectMatcher {
    enum Match: Hashable {
        case missing
        /// The names of the projects the words could mean, at most four.
        case ambiguous([String])
        case matched(ProjectID)
    }

    /// The reference that starts at `range` (a `#word`), extended over a whole project name
    /// of several words when one follows.
    static func reference(
        at range: Range<String.Index>, in line: String, projects: [Project]
    ) -> (range: Range<String.Index>, match: Match) {
        var best: (end: String.Index, ids: [ProjectID], names: [String])?
        for project in projects {
            let words = project.name.split(whereSeparator: \.isWhitespace)
            guard words.count > 1, let end = end(of: words, after: line.index(after: range.lowerBound), in: line),
                end > range.upperBound
            else { continue }
            if let current = best, current.end > end { continue }
            if let current = best, current.end == end {
                best = (end, current.ids + [project.id], current.names + [project.name])
            } else {
                best = (end, [project.id], [project.name])
            }
        }
        if let best {
            let match: Match = best.ids.count == 1 ? .matched(best.ids[0]) : .ambiguous(Array(best.names.prefix(4)))
            return (range.lowerBound..<best.end, match)
        }
        return (range, match(String(line[range].dropFirst()), in: projects))
    }

    /// Where `words` end when the line spells them out from `start`, single words apart by
    /// spaces, and ends or goes on with a space after them.
    static func end(of words: [Substring], after start: String.Index, in line: String) -> String.Index? {
        var index = start
        for (position, word) in words.enumerated() {
            if position > 0 {
                let spaces = line[index...].prefix { $0 == " " || $0 == "\t" }
                guard !spaces.isEmpty else { return nil }
                index = spaces.endIndex
            }
            guard let end = line.index(index, offsetBy: word.count, limitedBy: line.endIndex),
                folded(line[index..<end]) == folded(word)
            else { return nil }
            index = end
        }
        guard index == line.endIndex || line[index].isWhitespace else { return nil }
        return index
    }

    static func match(_ path: String, in projects: [Project]) -> Match {
        var parent: ProjectID?
        for component in path.split(separator: "/", omittingEmptySubsequences: false) {
            let name = normalized(component)
            guard !name.isEmpty else { return .missing }
            let candidates = projects.filter { parent == nil || $0.parentID == parent }
                .map { (project: $0, name: normalized($0.name)) }
                .filter { !$0.name.isEmpty }
            let rules: [((project: Project, name: String)) -> Bool] = [
                { $0.name == name },
                { $0.name.hasPrefix(name) },
                { candidate in words(candidate.project.name).contains { $0.hasPrefix(name) } },
                { name.count >= 3 && $0.name.contains(name) },
            ]
            let found = rules.lazy.map { rule in candidates.filter(rule) }.first { !$0.isEmpty } ?? []
            guard !found.isEmpty else { return .missing }
            guard found.count == 1 else { return .ambiguous(found.prefix(4).map(\.project.name)) }
            parent = found[0].project.id
        }
        return parent.map(Match.matched) ?? .missing
    }

    static func folded(_ text: some StringProtocol) -> String {
        String(text).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    static func normalized(_ name: some StringProtocol) -> String {
        folded(name).filter { $0.isLetter || $0.isNumber }
    }

    static func words(_ name: String) -> [String] {
        folded(name).split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}

/// How `@name` finds a label on the device, by the rules of ``ProjectMatcher``: the
/// typed name and the label names are compared without case, accents, spaces and
/// punctuation; the whole name, then the start of the name, then the start of one of its
/// words, then any part from three characters on; the first rule that finds a label
/// decides. Exactly one label is a match; several are ambiguous and none is applied. A
/// name of several words can be typed with its spaces ("@Waiting for"). An unknown name
/// creates no label: its words stay in the title, with a hint.
enum LabelMatcher {
    enum Match: Hashable {
        case missing
        /// The names of the labels the words could mean, at most four.
        case ambiguous([String])
        case matched(TaskLabel)
    }

    /// The reference that starts at `range` (an `@word`), extended over a whole label name
    /// of several words when one follows.
    static func reference(
        at range: Range<String.Index>, in line: String, labels: [TaskLabel]
    ) -> (range: Range<String.Index>, match: Match) {
        var best: (end: String.Index, labels: [TaskLabel])?
        for label in labels {
            let words = label.name.split(whereSeparator: \.isWhitespace)
            guard words.count > 1,
                let end = ProjectMatcher.end(of: words, after: line.index(after: range.lowerBound), in: line),
                end > range.upperBound
            else { continue }
            if let current = best, current.end > end { continue }
            if let current = best, current.end == end {
                best = (end, current.labels + [label])
            } else {
                best = (end, [label])
            }
        }
        if let best {
            let match: Match =
                best.labels.count == 1 ? .matched(best.labels[0]) : .ambiguous(best.labels.prefix(4).map(\.name))
            return (range.lowerBound..<best.end, match)
        }
        return (range, match(String(line[range].dropFirst()), in: labels))
    }

    static func match(_ typed: String, in labels: [TaskLabel]) -> Match {
        let name = ProjectMatcher.normalized(typed)
        guard !name.isEmpty else { return .missing }
        let candidates = labels.map { (label: $0, name: ProjectMatcher.normalized($0.name)) }
            .filter { !$0.name.isEmpty }
        let rules: [((label: TaskLabel, name: String)) -> Bool] = [
            { $0.name == name },
            { $0.name.hasPrefix(name) },
            { candidate in ProjectMatcher.words(candidate.label.name).contains { $0.hasPrefix(name) } },
            { name.count >= 3 && $0.name.contains(name) },
        ]
        let found = rules.lazy.map { rule in candidates.filter(rule) }.first { !$0.isEmpty } ?? []
        guard !found.isEmpty else { return .missing }
        guard found.count == 1 else { return .ambiguous(found.prefix(4).map(\.label.name)) }
        return .matched(found[0].label)
    }
}
