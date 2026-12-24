import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository

/// Suggests steps for a text, or says why it can't. The app passes one that asks the
/// on-device model; ``linesOnly`` is for sample data and wherever there is none.
///
/// It gets the text and nothing else, so it can neither read the account nor change it.
public struct SubtaskStepGenerator: Sendable {
    public enum Unavailable: Hashable, Sendable {
        /// Apple Intelligence is turned off.
        case notEnabled
        /// The model is still being downloaded or prepared.
        case notReady
        /// The device or the text's language is not supported.
        case notSupported
    }

    /// Why no steps can be generated for a text (an empty one asks about the device);
    /// `nil` when they can.
    let unavailable: @Sendable (_ text: String) -> Unavailable?
    let generate: @Sendable (_ text: String) async throws -> [SuggestedStep]

    public init(
        unavailable: @escaping @Sendable (_ text: String) -> Unavailable?,
        generate: @escaping @Sendable (_ text: String) async throws -> [SuggestedStep]
    ) {
        self.unavailable = unavailable
        self.generate = generate
    }

    public static let linesOnly = SubtaskStepGenerator(unavailable: { _ in .notSupported }, generate: { _ in [] })
}

/// "Suggest Subtasks…" in the task detail (issue #46): turns a text the user chose into a
/// short list of steps, which they edit and pick from before anything is written.
///
/// - **Text.** A copy of the notes or the title (``choose(_:)``) that the user cuts down to
///   what they want steps for. The task's own text never changes.
/// - **Suggesting** (``suggest(usingModel:)``) reads the text and the task's local subtasks
///   and writes nothing. Without a model, or when it fails, the text's own lines and
///   sentences become the steps (``SubtaskSteps/lineProposals(in:)``) and ``notice`` says so.
///   ``cancelSuggesting()`` stops it; an answer that arrives later is dropped. Trying again
///   from the list keeps its steps, edits and IDs until there are others to show.
/// - **Adding** (``add()``) checks the task as stored now first: that it is the same one, in
///   the same project, open and not read-only, and that no step repeats a subtask. Then it
///   only creates subtasks, after the existing ones, in one undo step.
/// - **When a write fails**, the steps that were stored leave the list and the others stay,
///   with the same IDs, so ``add()`` again is the retry. It repeats every check, which the
///   window's own Retry would not; so the failure is shown here and not also there.
@Observable
@MainActor
public final class SubtaskSuggestionsModel {
    public enum Stage: Hashable, Sendable {
        case text
        case suggesting
        case review
        case adding
    }

    public enum TextChoice: Hashable, Sendable, CaseIterable {
        case notes
        case title
    }

    /// Why the steps are the text's own lines although a model was asked for.
    public enum Notice: Hashable, Sendable {
        case unavailable(SubtaskStepGenerator.Unavailable)
        case failed

        /// Trying again can give other steps, so the user has something to do before editing
        /// these. Otherwise the notice only explains the steps, and comes after them.
        public var canRetry: Bool { self == .failed }
    }

    /// What VoiceOver starts a new list with.
    public enum ReviewStart: Hashable, Sendable {
        /// The ``notice`` with its Try Again.
        case failure
        case step(TaskID)
        case noSteps
    }

    /// Why ``add()`` did not add everything.
    public enum Problem: Hashable, Sendable {
        /// The task was deleted or is out of the user's reach.
        case taskGone
        case taskCompleted
        case readOnly
        /// The task is in another project now, whose members may be others. ``add()`` again
        /// adds the steps there.
        case taskMoved
        /// A subtask that says the same was added meanwhile; the steps are marked.
        case stepsChanged
        /// The local copy could not be read.
        case notChecked
        case notStored(added: Int, failed: Int)
    }

    public private(set) var stage: Stage = .text
    /// The text steps are suggested from. Editing it doesn't change the task.
    public var text: String {
        get { edits[choice] ?? texts[choice] ?? "" }
        set { edits[choice] = newValue == (texts[choice] ?? "") ? nil : newValue }
    }
    private var edits: [TextChoice: String] = [:]
    public private(set) var choice: TextChoice
    /// What the user can start from: the notes and the title, where there are any.
    public let choices: [TextChoice]
    /// The text the proposals' ``SourcePhrase``s point into.
    public private(set) var reviewedText = ""
    public private(set) var proposals: [SubtaskProposal] = []
    public private(set) var notice: Notice?
    /// The text lists more steps than ``SubtaskSteps/limit``.
    public private(set) var isShortened = false
    public private(set) var problem: Problem?

    @ObservationIgnored private let texts: [TextChoice: String]
    @ObservationIgnored private let generator: SubtaskStepGenerator
    @ObservationIgnored private let repository: any Repository
    @ObservationIgnored private let undo: UndoCoordinator
    @ObservationIgnored private let now: @Sendable () -> Date
    /// The task the user sees the steps for: what ``add()`` compares the stored one with.
    @ObservationIgnored private var parentID: TaskID
    @ObservationIgnored private var parentProjectID: ProjectID?
    /// Which task had ``parentID`` then (issue #81).
    @ObservationIgnored private var opened: OpenedTask
    private var existing: [TaskItem] = []
    @ObservationIgnored private var suggesting: Task<Void, Never>?
    /// Where ``cancelSuggesting()`` goes back to: the text, or the list for Try Again.
    @ObservationIgnored private var stageBeforeSuggesting: Stage = .text
    /// Counts the runs, so the answer of a cancelled one is dropped.
    @ObservationIgnored private var run = 0

    /// - Parameters:
    ///   - task: The task as the detail shows it.
    ///   - title: The title as typed; empty when it is encrypted.
    ///   - notes: The notes as typed; empty when they are encrypted.
    ///   - opened: Which task the detail shows; `nil` for the account's own.
    init(
        task: TaskItem, title: String, notes: String, opened: OpenedTask? = nil,
        generator: SubtaskStepGenerator, repository: any Repository, undo: UndoCoordinator,
        now: @escaping @Sendable () -> Date
    ) {
        // Never an encrypted value, whatever the caller passes.
        let texts = [TextChoice.notes: notes, .title: title].filter {
            !SubtaskSteps.normalizedTitle($0.value).isEmpty && !EncryptedValue.isEncrypted($0.value)
        }
        let choices = TextChoice.allCases.filter { texts[$0] != nil }
        let choice = choices.first ?? .notes
        self.texts = texts
        self.choices = choices
        self.choice = choice
        parentID = task.id
        parentProjectID = task.projectID
        self.opened = opened ?? OpenedTask(task.id)
        self.generator = generator
        // The whole account, not only the chosen workspace.
        self.repository = repository.unscoped
        self.undo = undo
        self.now = now
    }

    // MARK: Text

    /// Why the device has no model; `nil` when it has one.
    public var unavailable: SubtaskStepGenerator.Unavailable? { generator.unavailable("") }

    public var isTextTooLong: Bool { text.count > SubtaskSteps.maximumSourceLength }

    public var canSuggest: Bool {
        (stage == .text || stage == .review) && !isTextTooLong && !SubtaskSteps.normalizedTitle(text).isEmpty
    }

    /// Keep each copy, including an intentionally emptied one, until the sheet closes.
    public func choose(_ choice: TextChoice) {
        guard stage == .text, texts[choice] != nil else { return }
        self.choice = choice
    }

    /// Back from the list to the text. The steps go: they belong to the text as it was.
    public func changeText() {
        guard stage == .review else { return }
        clearReview()
        stage = .text
    }

    // MARK: Suggesting

    /// Suggests steps for ``text``.
    /// - Parameter usingModel: `false` splits the text into its lines and sentences.
    /// - Returns: The running task, for tests; ``cancelSuggesting()`` stops it.
    @discardableResult
    public func suggest(usingModel: Bool = true) -> Task<Void, Never>? {
        guard canSuggest else { return nil }
        // Listed steps stay until the answer is there: Stop goes back to them.
        stageBeforeSuggesting = stage
        stage = .suggesting
        run += 1
        let (text, run) = (text, run)
        let task = Task { await suggest(for: text, usingModel: usingModel, run: run) }
        suggesting = task
        return task
    }

    /// Stops suggesting and goes back to the text, or to the listed steps when it was tried
    /// again from there. Both are as the user left them.
    public func cancelSuggesting() {
        suggesting?.cancel()
        suggesting = nil
        run += 1
        if stage == .suggesting { stage = stageBeforeSuggesting }
    }

    private func suggest(for text: String, usingModel: Bool, run: Int) async {
        // Stopped before it began: the model isn't asked.
        guard run == self.run else { return }
        var proposals: [SubtaskProposal] = []
        var notice: Notice?
        if usingModel {
            if let reason = generator.unavailable(text) {
                notice = .unavailable(reason)
            } else {
                do {
                    let open = SubtaskSteps.withoutDoneLines(text)
                    proposals = SubtaskSteps.proposals(from: try await generator.generate(open), in: text)
                } catch {
                    // Any failure, a cancelled run's too, which is dropped below.
                }
                if proposals.isEmpty { notice = .failed }
            }
        }
        // The listed steps are the text's lines already, perhaps edited: a model that fails
        // again has nothing better.
        let keepsSteps = usingModel && proposals.isEmpty && !self.proposals.isEmpty
        var isShortened = false
        if proposals.isEmpty { (proposals, isShortened) = SubtaskSteps.lineProposals(in: text) }
        // Only marks what the task has already; ``add()`` reads them again.
        let existing = (try? await repository.currentSubtasks(of: parentID)) ?? []
        guard run == self.run, !Task.isCancelled else { return }
        suggesting = nil
        stage = .review
        self.notice = notice
        guard !keepsSteps else { return }
        let taken = SubtaskSteps.issues(in: proposals, existing: existing)
        for index in proposals.indices where taken[proposals[index].id] == .alreadySubtask {
            proposals[index].isSelected = false
        }
        self.existing = existing
        self.proposals = proposals
        self.isShortened = isShortened
        problem = nil
        reviewedText = text
    }

    private func clearReview() {
        proposals = []
        existing = []
        notice = nil
        problem = nil
        isShortened = false
        reviewedText = ""
    }

    // MARK: Review

    /// What is wrong with the proposals, by ID.
    public var issues: [TaskID: SubtaskProposalIssue] { SubtaskSteps.issues(in: proposals, existing: existing) }

    public var selectedCount: Int { proposals.count(where: \.isSelected) }

    public var canAddStep: Bool { stage == .review && proposals.count < SubtaskSteps.limit }

    /// At least one step is selected, and every selected one can be added.
    public var canAdd: Bool {
        guard stage == .review else { return false }
        let selected = proposals.filter(\.isSelected)
        let issues = issues
        return !selected.isEmpty && selected.allSatisfy { issues[$0.id] == nil }
    }

    /// Closing now loses edited text or steps, or would leave a write unreported.
    public var hasWork: Bool { stage == .adding || !proposals.isEmpty || !edits.isEmpty }

    /// The first thing in the list that the user can act on.
    public var reviewStart: ReviewStart {
        if notice?.canRetry == true { return .failure }
        return proposals.first.map { .step($0.id) } ?? .noSteps
    }

    public func setTitle(_ title: String, of id: TaskID) {
        guard stage == .review, let index = proposals.firstIndex(where: { $0.id == id }) else { return }
        // Return, or pasted lines: a title is one line.
        let title = title.contains(where: \.isNewline) ? SubtaskSteps.normalizedTitle(title) : title
        guard proposals[index].title != title else { return }
        proposals[index].title = title
    }

    public func setSelected(_ isSelected: Bool, of id: TaskID) {
        guard stage == .review, let index = proposals.firstIndex(where: { $0.id == id }) else { return }
        proposals[index].isSelected = isSelected
    }

    /// Adds an empty step to type into.
    /// - Returns: Its ID, `nil` when the list is full.
    @discardableResult
    public func addStep() -> TaskID? {
        guard canAddStep else { return nil }
        let step = SubtaskProposal(title: "", source: nil)
        proposals.append(step)
        return step.id
    }

    // MARK: Adding

    /// Adds the selected steps as subtasks, after checking the task as stored now. Again after
    /// a failure, it adds only what is still missing.
    /// - Returns: `true` when all of them are stored and the sheet can close.
    @discardableResult
    public func add() async -> Bool {
        guard canAdd else { return false }
        stage = .adding
        problem = nil
        defer {
            stage = .review
            // The steps that are left are to be added: Try Again would replace them.
            if problem != nil, notice?.canRetry == true { notice = nil }
        }
        let parent: TaskItem
        switch await checkedParent() {
        case let .success(task): parent = task
        case let .failure(found):
            problem = found.problem
            return false
        }
        // Stored by an earlier attempt that did not hear of it.
        let stored = Set(existing.map(\.id))
        proposals.removeAll { stored.contains($0.id) }
        let steps = proposals.filter(\.isSelected)
        guard !steps.isEmpty else { return true }
        let issues = issues
        guard steps.allSatisfy({ issues[$0.id] == nil }) else {
            problem = .stepsChanged
            return false
        }
        let commands = await commands(adding: steps, to: parent)
        let outcome = await undo.performUnits(commands.map { [$0] }, on: opened) { indexes in
            .subtaskAdded(title: Self.summary(indexes.map { SubtaskSteps.normalizedTitle(steps[$0].title) }))
        }
        if outcome.storedAll { return true }
        if outcome.isKeptAway {
            // After the check above. What has the ID now is not looked at for the steps.
            problem = .taskGone
            return false
        }
        return await keepUnstored(of: steps)
    }

    private struct Refusal: Error {
        let problem: Problem
    }

    /// The parent as stored now, with its subtasks in ``existing``.
    private func checkedParent() async -> Result<TaskItem, Refusal> {
        do {
            var team = await repository.currentTeam()
            team.archivedProjects = Set(try await repository.currentProjects().archived.map(\.id))
            var task = try await repository.currentTask(parentID)
            if task == nil, let copy = await repository.replacement(of: parentID) {
                // A move into or out of a shared project put a copy in its place.
                task = try await repository.currentTask(copy)
            }
            guard let task, !task.isDeleted else { return .failure(Refusal(problem: .taskGone)) }
            let found = try await repository.openedTask(task.id)
            if task.id == parentID, found.withheldKeys != opened.withheldKeys {
                // Another project's task has the ID since a server restore. The steps are not about it.
                return .failure(Refusal(problem: .taskGone))
            }
            existing = try await repository.currentSubtasks(of: task.id)
            if task.isCompleted { return .failure(Refusal(problem: .taskCompleted)) }
            if team.isReadOnly(task) { return .failure(Refusal(problem: .readOnly)) }
            if task.id != parentID || task.projectID != parentProjectID {
                parentID = task.id
                parentProjectID = task.projectID
                opened = found
                return .failure(Refusal(problem: .taskMoved))
            }
            return .success(task)
        } catch {
            return .failure(Refusal(problem: .notChecked))
        }
    }

    /// One create for each step, in order, after the last subtask.
    private func commands(adding steps: [SubtaskProposal], to parent: TaskItem) async -> [Command] {
        // As the "Add subtask" field does: in the parent's section, if it is still there.
        var sectionID = parent.sectionID
        if let project = parent.projectID, let sections = try? await repository.currentSections(project),
            !sections.contains(where: { $0.id == sectionID })
        {
            sectionID = nil
        }
        let created = now()
        var last = existing.map(\.position).max()
        return steps.map { step in
            var subtask = TaskItem(
                id: step.id, title: SubtaskSteps.normalizedTitle(step.title), projectID: parent.projectID,
                sectionID: sectionID, parentID: parent.id, createdAt: created)
            if let last, last >= subtask.position { subtask.position = last + 1 }
            last = subtask.position
            return .create(id: step.commandID, task: subtask)
        }
    }

    /// After a failure: the stored steps leave the list, the others wait for the next try.
    /// - Returns: `true` when nothing is missing after all.
    private func keepUnstored(of steps: [SubtaskProposal]) async -> Bool {
        let ids = Set(steps.map(\.id))
        let failure = undo.failure.flatMap { failure in
            !failure.commands.isEmpty && failure.commands.allSatisfy { ids.contains($0.taskID) } ? failure : nil
        }
        let unstored: Set<TaskID>
        if let subtasks = try? await repository.currentSubtasks(of: parentID) {
            existing = subtasks
            unstored = ids.subtracting(subtasks.map(\.id))
        } else {
            unstored = failure.map { Set($0.commands.map(\.taskID)) } ?? ids
        }
        // Shown and retried here, with every check.
        if let failure, undo.failure?.id == failure.id { undo.dismissFailure() }
        proposals.removeAll { ids.contains($0.id) && !unstored.contains($0.id) }
        guard !unstored.isEmpty else { return true }
        // Refused for the project, as for a shared one in an encrypted session: nothing was
        // queued, and adding again can't help.
        let isRefused = failure?.reason == .unsupported(.readOnlyProject) && unstored.count == ids.count
        problem = isRefused ? .readOnly : .notStored(added: ids.count - unstored.count, failed: unstored.count)
        return false
    }

    /// What Undo names: the step, or the first one and how many more ("Clear the bed (+2)").
    static func summary(_ titles: [String]) -> String {
        guard let first = titles.first else { return "" }
        return titles.count == 1 ? first : "\(first) (+\(titles.count - 1))"
    }
}

extension TaskLists {
    /// The suggestions for the task that `detail` shows, from its texts as typed.
    public func subtaskSuggestionsModel(
        for detail: TaskDetailModel, task: TaskItem, generator: SubtaskStepGenerator
    ) -> SubtaskSuggestionsModel {
        SubtaskSuggestionsModel(
            task: task, title: detail.titleDraft, notes: detail.notesDraft, opened: detail.shownTask,
            // Sample data gives the same steps on every device.
            generator: owner == .fixtures ? .linesOnly : generator,
            repository: repository, undo: undo, now: now)
    }
}
