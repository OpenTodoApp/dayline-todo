import Foundation
import OpenTodoModel
import OpenTodoRepository

/// A task as a ``RambleProposer`` returns it: unchecked, with the words of the note it says it
/// comes from. It carries no date: the device reads that from those words.
public struct RambleProposedTask: Hashable, Sendable {
    public var title: String
    public var source: String
    /// The name of a project, or empty.
    public var project: String

    public init(title: String, source: String, project: String = "") {
        self.title = title
        self.source = source
        self.project = project
    }
}

/// One task in Ramble's review list (issue #11). Nothing is written until the user confirms.
public struct RambleProposal: Identifiable, Hashable, Sendable {
    /// The ID the task gets when it is saved. It is made once and stays the same through
    /// edits, selection and retries, so a retried write can't create the task twice.
    public let id: TaskID
    /// The command that creates it, the same on every attempt.
    let commandID: CommandID
    /// The words of the note it comes from; `nil` for a task the user added by hand.
    public let source: SourcePhrase?
    public var title: String
    /// `nil` is the Inbox.
    public var projectID: ProjectID?
    /// What a server restore had kept aside when the task got its ``projectID`` (issue #81).
    var projectMark = RestoreMark()
    public var due: Due?
    public var isSelected: Bool

    init(
        title: String, source: SourcePhrase?, projectID: ProjectID? = nil, due: Due? = nil, isSelected: Bool = true
    ) {
        id = .generate()
        commandID = .generate()
        self.source = source
        self.title = title
        self.projectID = projectID
        self.due = due
        self.isSelected = isSelected
    }
}

/// Why a task can't be saved as it is.
public enum RambleProposalIssue: Hashable, Sendable {
    case empty
    case tooLong
    /// It reads as an end-to-end encrypted value (`enc:v1:…`), which every screen would hide.
    case notAllowed
    /// Another selected task above it has the same title, project and date.
    case duplicate
    /// Its project is gone, archived or read-only for the user, or kept aside after a server
    /// restore, also when another owner's project has its ID now.
    case projectUnavailable
}

/// The rules for Ramble's tasks: how a note is split without a model, how a model's answer is
/// tied back to the note, and what may be saved. Pure and the same on every device.
public enum RambleProposals {
    /// The most tasks asked of the model in one answer (Spikes/RambleFM: a list without a
    /// bound can run away).
    public static let modelLimit = 12
    /// The most tasks one list holds, read and typed ones together.
    public static let limit = 30
    /// The longest note the model is asked about, in characters: about five minutes of
    /// speech, which fits its context with the instructions and the answer.
    public static let modelTextLimit = 4_500
    /// The longest note that is read at all, in characters.
    public static let textLimit = 20_000

    // MARK: A model's answer

    /// The tasks of a model's answer. One whose source words are not in `text` is left out:
    /// nothing shows where it comes from. A date or a correction the model made a task of its
    /// own goes into the task before it.
    /// - Returns: The tasks, and how many were left out.
    static func proposals(
        from tasks: [RambleProposedTask], in text: String, reading: RambleReading
    ) -> (list: [RambleProposal], leftOut: Int) {
        var next = text.startIndex
        var leftOut = 0
        var list: [RambleProposal] = []
        for task in tasks {
            // Tasks come in the order of the note, so words that occur twice are looked for
            // after the previous task first.
            guard
                let range = SubtaskSteps.range(of: task.source, in: text, from: next)
                    ?? SubtaskSteps.range(of: task.source, in: text, from: text.startIndex)
            else {
                leftOut += 1
                continue
            }
            let source = SourcePhrase(range, in: text)
            if let last = list.last, let lastSource = last.source, reading.isOnlyADate(source.text) {
                // A model can repeat a date it already quoted. Do not consume the
                // same word from the next task or extend this one's highlight.
                if last.due != nil,
                    SubtaskSteps.range(of: source.text, in: lastSource.text, from: lastSource.text.startIndex) != nil
                {
                    continue
                }
                next = range.upperBound
                let whole = min(lastSource.range.lowerBound, range.lowerBound)..<max(
                    lastSource.range.upperBound, range.upperBound)
                list[list.count - 1] = RambleProposal(
                    title: last.title, source: SourcePhrase(whole, in: text), projectID: last.projectID,
                    due: reading.phrase(in: source.text)?.due ?? last.due)
                continue
            }
            next = range.upperBound
            let title = SubtaskSteps.normalizedTitle(task.title)
            guard !SubtaskSteps.key(title).isEmpty else {
                leftOut += 1
                continue
            }
            let due = reading.phrase(in: source.text)?.due
            list.append(
                RambleProposal(
                    title: reading.title(title, withoutWordsFor: due), source: source,
                    projectID: reading.project(named: task.project, source: source, in: text), due: due))
        }
        return (distinct(list), leftOut)
    }

    // MARK: Without a model

    /// The tasks the note itself lists: one for each line and sentence, without a bullet,
    /// number or checkbox; two where "and" joins two parts that each name their own day.
    /// - Returns: At most ``limit`` tasks, and whether the note has more.
    static func lineProposals(
        in text: String, reading: RambleReading
    ) -> (list: [RambleProposal], isShortened: Bool) {
        let ranges = SubtaskSteps.lineSteps(in: text, everySentence: true).flatMap {
            reading.parts(of: $0.source.range, in: text)
        }
        let all = distinct(
            ranges.map { range in
                let source = SourcePhrase(range, in: text)
                let line = SubtaskSteps.withoutClosingMark(SubtaskSteps.normalizedTitle(source.text))
                let due = reading.phrase(in: line)?.due
                return RambleProposal(
                    title: reading.title(line, withoutWordsFor: due), source: source,
                    projectID: reading.spokenProject(in: line), due: due)
            })
        return (Array(all.prefix(limit)), all.count > limit)
    }

    // MARK: What may be saved

    /// What makes two tasks the same.
    private struct Key: Hashable {
        let title: String
        let projectID: ProjectID?
        let due: Due?

        init(_ proposal: RambleProposal) {
            title = SubtaskSteps.key(proposal.title)
            projectID = proposal.projectID
            due = proposal.due
        }
    }

    private static func distinct(_ list: [RambleProposal]) -> [RambleProposal] {
        var seen: Set<Key> = []
        return list.filter { proposal in
            let key = Key(proposal)
            return !key.title.isEmpty && seen.insert(key).inserted
        }
    }

    /// What is wrong with the selected tasks, by ID.
    /// - Parameters:
    ///   - targets: The projects a task can be created in.
    ///   - mark: What a server restore keeps aside while `targets` are listed.
    static func issues(
        in proposals: [RambleProposal], targets: Set<ProjectID>, mark: RestoreMark = RestoreMark()
    ) -> [TaskID: RambleProposalIssue] {
        var seen: Set<Key> = []
        var issues: [TaskID: RambleProposalIssue] = [:]
        for proposal in proposals where proposal.isSelected {
            let title = SubtaskSteps.normalizedTitle(proposal.title)
            let key = Key(proposal)
            if key.title.isEmpty {
                issues[proposal.id] = .empty
            } else if title.count > SubtaskSteps.maximumTitleLength || !SyncValueSize.fits(title) {
                issues[proposal.id] = .tooLong
            } else if EncryptedValue.isEncrypted(title) {
                issues[proposal.id] = .notAllowed
            } else if let project = proposal.projectID,
                !targets.contains(project) || mark.keepsAside(project, chosenAt: proposal.projectMark)
            {
                issues[proposal.id] = .projectUnavailable
            } else if !seen.insert(key).inserted {
                issues[proposal.id] = .duplicate
            }
        }
        return issues
    }
}

/// Reads dates and project names in a note on the device, with the grammar of Quick Add
/// (``LocalDuePhrase``) at one moment, so one list never mixes two days.
struct RambleReading: Sendable {
    let now: Date
    /// The device's calendar; only its time zone is used.
    let calendar: Calendar
    let dayStart: DayStart
    /// The projects a task can be created in.
    let projects: [Project]

    // MARK: Dates

    /// The date or time `words` name. After a spoken correction ("Tuesday, no wait,
    /// Thursday"; "am Dienstag, nein, Donnerstag") the words after it count, when they name
    /// one. `nil` when the words name none, or several.
    func phrase(in words: String) -> LocalDuePhrase? {
        if let corrected = Self.afterCorrection(words), let phrase = read(corrected) { return phrase }
        return read(words)
    }

    private func read(_ words: String) -> LocalDuePhrase? {
        LocalDuePhrase(in: words, now: now, calendar: calendar, dayStart: dayStart)
    }

    /// `title` without the words that say `due`. Unchanged when it says something else too,
    /// such as the day before a correction.
    func title(_ title: String, withoutWordsFor due: Due?) -> String {
        guard let due, let phrase = read(title), phrase.due == due else { return title }
        // The comma after "Tomorrow, buy milk" goes with the day.
        let rest = SubtaskSteps.normalizedTitle(phrase.title).replacingOccurrences(of: " ,", with: ",")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,;:–—-"))
        return rest.isEmpty ? title : rest
    }

    /// Whether `words` are a date and nothing else, after words that only correct ("nein,
    /// erst am Samstag um 11").
    func isOnlyADate(_ words: String) -> Bool {
        var rest = words
        while let cue = rest.range(of: Self.leadingCue, options: [.regularExpression, .caseInsensitive]) {
            rest = String(rest[cue.upperBound...])
        }
        let line = Self.trimmed(rest)
        guard !line.isEmpty, let phrase = read(line) else { return false }
        // The phrase gives the line back when nothing but the date is in it.
        return phrase.title == line || !phrase.title.contains { $0.isLetter || $0.isNumber }
    }

    private static let marks = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,;:!–—-…"))

    private static func trimmed(_ words: some StringProtocol) -> String {
        words.trimmingCharacters(in: marks)
    }

    private static let correction =
        #"(?<![\p{L}\p{N}])(?:nein|korrektur|ich meine|no,? wait|no,? sorry|wait,? no|i mean|actually)(?![\p{L}\p{N}])"#
    private static let leadingCue =
        #"^[\s.,;:!–—…-]*(?:ach,? nein|nein|doch|erst|korrektur|ich meine|no,? wait|no,? sorry|wait,? no|no|i mean|sorry|actually)(?![\p{L}\p{N}])"#

    /// The words after the last correction in `words`; `nil` without one.
    private static func afterCorrection(_ words: String) -> String? {
        var start = words.startIndex
        while let found = words.range(
            of: correction, options: [.regularExpression, .caseInsensitive], range: start..<words.endIndex)
        {
            start = found.upperBound
        }
        return start == words.startIndex ? nil : String(words[start...])
    }

    /// `range` of `text`, cut at an "and" between two parts that each name an action and a day
    /// of their own ("Buy milk tomorrow and call Anna on Friday"). Anything less stays one
    /// task: "Buy milk and bread tomorrow".
    func parts(of range: Range<String.Index>, in text: String) -> [Range<String.Index>] {
        func joint(after index: String.Index) -> Range<String.Index>? {
            text.range(
                of: #",?\s+(?:and|und)\s+"#, options: [.regularExpression, .caseInsensitive],
                range: index..<range.upperBound)
        }
        var parts: [Range<String.Index>] = []
        var start = range.lowerBound
        var search = range.lowerBound
        while let found = joint(after: search) {
            let end = joint(after: found.upperBound)?.lowerBound ?? range.upperBound
            if namesActionAndDay(text[start..<found.lowerBound]), namesActionAndDay(text[found.upperBound..<end]) {
                parts.append(start..<found.lowerBound)
                start = found.upperBound
            }
            search = found.upperBound
        }
        return parts + [start..<range.upperBound]
    }

    private func namesActionAndDay(_ words: Substring) -> Bool {
        let line = Self.trimmed(words)
        if let phrase = read(line), phrase.title != line {
            return phrase.title.split(separator: " ").count >= 2
        }
        // A deadline also separates actions, but stays literal on this due-only surface.
        let today = dayStart.day(of: now, in: calendar)
        let phrases = LocalQuickAddGrammar(line: line, today: today, now: now, calendar: calendar).phrases()
        guard let limit = phrases.deadline, !phrases.hasDueConflict, !phrases.hasRepeatWords else { return false }
        return line.replacingCharacters(in: limit.range, with: " ").split(separator: " ").count >= 2
    }

    // MARK: Projects

    /// Require the unique name in this task's words or in a heading for this list.
    /// A mention in a neighbouring task never suffices.
    func project(named name: String, source: SourcePhrase, in text: String) -> ProjectID? {
        let words = ProjectMatcher.words(name)
        guard !words.isEmpty, let id = only(projects.filter { ProjectMatcher.words($0.name) == words }) else {
            return nil
        }
        if Self.contains(words, in: ProjectMatcher.words(source.text)) { return id }

        // A heading ends at a colon. Stop at a new sentence, line or explicit project.
        let before = text[..<source.range.lowerBound]
        let start = before.lastIndex { $0.isNewline || ".!?;".contains($0) }.map { text.index(after: $0) }
        let line = before[(start ?? text.startIndex)...]
        // A time like 14:30 in the first item does not start a new list.
        guard
            let colon = line.indices.last(where: { i in
                line[i] == ":"
                    && !(line[..<i].last?.isNumber == true && line[line.index(after: i)...].first?.isNumber == true)
            })
        else { return nil }
        let rest = text[line.index(after: colon)..<source.range.upperBound]
        guard !ProjectMatcher.words(String(rest)).contains(where: { $0 == "project" || $0 == "projekt" })
        else { return nil }

        let heading = ProjectMatcher.words(String(line[..<colon]))
        let introductions = [[], ["project"], ["projekt"], ["fur", "das", "projekt"], ["furs", "projekt"]]
        if introductions.contains(where: { heading == $0 + words }) { return id }
        let subject = ["for", "the"] + words + ["project"]
        if heading == subject { return id }
        guard heading.count == subject.count + 2, ["tasks", "things"].contains(heading[1]),
            heading.dropFirst(2).elementsEqual(subject)
        else { return nil }
        return id
    }

    /// The project `line` names next to the word "project" or "Projekt": "Projekt Garten",
    /// "for the Website Relaunch project". Without that word a name is only a word: "Work" is
    /// also what someone does.
    func spokenProject(in line: String) -> ProjectID? {
        let words = ProjectMatcher.words(line)
        var found: [Project] = []
        for index in words.indices where ["project", "projekt"].contains(words[index]) {
            let (before, after) = (words[..<index], words[(index + 1)...])
            let named = projects.filter { project in
                let name = ProjectMatcher.words(project.name)
                return !name.isEmpty && (after.starts(with: name) || before.suffix(name.count).elementsEqual(name))
            }
            // "Projekt Garten Nord" is not also "Garten".
            let longest = named.map { ProjectMatcher.words($0.name).count }.max()
            found += named.filter { ProjectMatcher.words($0.name).count == longest }
        }
        return only(found)
    }

    /// The names of the projects the note may mean, for the model: those with a word that is in
    /// `text`. The others would only invite a wrong choice.
    func projectNames(in text: String) -> [String] {
        let words = Set(ProjectMatcher.words(text))
        return projects.map(\.name).filter { !words.isDisjoint(with: ProjectMatcher.words($0)) }
            .prefix(40).map { SubtaskSteps.normalizedTitle($0) }
    }

    private func only(_ found: [Project]) -> ProjectID? {
        let ids = Set(found.map(\.id))
        return ids.count == 1 ? ids.first : nil
    }

    private static func contains(_ name: [String], in words: [String]) -> Bool {
        words.indices.contains { words[$0...].starts(with: name) }
    }
}
