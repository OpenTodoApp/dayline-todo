import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository

/// A project Ramble's tasks can go to.
public struct RambleTarget: Identifiable, Hashable, Sendable {
    public let id: ProjectID
    public let name: String
    /// The name of the project it is in, to tell two of the same name apart.
    public let parentName: String?
}

/// Ramble (issue #11, docs/ramble.md): a spoken or typed note becomes several tasks, which the
/// user edits and picks from before anything is written.
///
/// - **Speaking** (``record()``) asks for the microphone only after the sheet has explained it.
///   ``stopRecording()`` keeps what was heard, ``cancelRecording()`` drops it. Transcribed on the
///   device; the audio is never kept. Without the microphone or the language, typing stays.
/// - **The microphone** is on only while the app is in front (``setInFront(_:)``) and the account
///   is open, and for one recording at a time. ``pause()`` turns it off and keeps the words.
/// - **The note** (``transcript``) is only in this model: not stored, not logged, not sent.
/// - **Proposing** (``propose(usingModel:)``) reads the note and the account's project names and
///   writes nothing. Without a model, or when it fails or takes longer than ``modelTime``, the
///   note's own lines and sentences become the tasks and ``notice`` says so. An answer that
///   arrives after ``cancelProposing()`` is dropped. Trying again keeps the listed tasks, with
///   their edits and IDs, until there are others to show.
/// - **Saving** (``save()``) first checks that the account, the workspace and every project are
///   still the ones the user saw, and checks the first two again with each task. Then it creates
///   the selected tasks in one undo step.
/// - **When a write fails**, the tasks that were stored leave the list and the others stay, with
///   the same IDs, so ``save()`` again is the retry, with every check.
@Observable
@MainActor
public final class RambleModel: Identifiable {
    public enum Stage: Hashable, Sendable {
        /// Explains Ramble. Nothing has been asked or recorded.
        case start
        /// Waits for the microphone's permission or the speech model.
        case preparing
        case recording
        /// The microphone is off; the last words are being transcribed.
        case finishing
        case transcript
        case proposing
        case review
        case saving
    }

    /// Why there is no recording, or not all of it.
    public enum SpeechProblem: Hashable, Sendable {
        case permissionDenied
        /// The speech model could not be downloaded.
        case notPrepared
        /// The recording could not start, or broke off; what was heard is in the note.
        case recordingFailed
        case nothingHeard
    }

    /// Why the tasks are the note's own lines although a model was asked for.
    public enum Notice: Hashable, Sendable {
        case unavailable(RambleProposer.Unavailable)
        /// The note is longer than ``RambleProposals/modelTextLimit``.
        case tooLong
        case timedOut
        case failed

        /// Trying again can give other tasks.
        public var canRetry: Bool { self == .timedOut || self == .failed }
    }

    /// Why ``propose(usingModel:)`` or ``save()`` did not do everything.
    public enum Problem: Hashable, Sendable {
        /// Another account is open, or this one is being closed.
        case accountChanged
        /// This device shows another workspace now. ``useShownWorkspace()`` moves the tasks there.
        case workspaceChanged
        /// The account is not in the workspace any more.
        case workspaceGone
        /// A project is gone, archived or read-only now; its tasks are marked.
        case targetsChanged
        /// The local copy could not be read. Nothing was written.
        case notChecked
        case notStored(saved: Int, failed: Int)
        /// A write failed and the local copy could not be read after it. ``save()`` again finds
        /// out which tasks are stored before it writes the others.
        case unconfirmed
    }

    /// What VoiceOver starts the list with.
    public enum ReviewStart: Hashable, Sendable {
        /// The ``notice`` with its Try Again.
        case failure
        case task(TaskID)
        case noTasks
    }

    /// The longest recording; it stops by itself then.
    public static let maximumRecording: Duration = .seconds(300)
    /// How long the last words may take after the microphone is off.
    static let finishingTime: Duration = .seconds(10)
    /// How long a new recording waits for an earlier one's microphone to go off.
    static let handoverTime: Duration = .seconds(10)
    /// How long the model may take. docs/design.md expects 7 to 12 seconds; a long note on a busy
    /// or older device gets several times that.
    static let modelTime: Duration = .seconds(45)

    public private(set) var stage: Stage = .start

    // Speaking
    public private(set) var languages: [Locale] = []
    public private(set) var language: Locale?
    /// Whether ``language`` can be transcribed; `nil` until that is known.
    public private(set) var readiness: RambleSpeech.Readiness?
    public private(set) var speechProblem: SpeechProblem?
    /// When the running recording began.
    public private(set) var recordingStart: Date?
    /// The words of the running recording that no longer change, and the latest guess after them.
    public private(set) var heard = ""
    public private(set) var guess = ""

    // The note
    /// The note as the user edits it.
    public var transcript = ""

    // Review
    /// The note the proposals' ``SourcePhrase``s point into.
    public private(set) var reviewedText = ""
    public private(set) var proposals: [RambleProposal] = []
    public private(set) var notice: Notice?
    /// The note holds more tasks than ``RambleProposals/limit``.
    public private(set) var isShortened = false
    /// How many tasks of the model's answer were left out, because the note doesn't say them.
    public private(set) var leftOutCount = 0
    public private(set) var problem: Problem?
    /// Tasks stored so far. After a partly failed ``save()`` the note can't be read again: that
    /// would propose the stored ones a second time.
    public private(set) var savedCount = 0

    @ObservationIgnored private let speech: RambleSpeech
    @ObservationIgnored private let proposer: RambleProposer
    @ObservationIgnored private let repository: any Repository
    @ObservationIgnored private let undo: UndoCoordinator
    @ObservationIgnored private let accountIsCurrent: @MainActor () -> Bool
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let calendars: CalendarProvider
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void

    /// Where the tasks go, as the user sees it in the list.
    private struct Place {
        /// `nil` for an account without workspaces.
        var workspace: Workspace?
        /// The account has several, so it says something to name this one.
        var isOneOfSeveral: Bool
        var projects: [Project]
        /// What a server restore kept aside, read before ``projects`` (issue #81).
        var mark: RestoreMark
    }
    private var place: Place?
    /// Tasks sent by a ``save()`` whose result could not be read. They can't be edited until it
    /// is known whether they are stored.
    private var unconfirmed: Set<TaskID> = []
    /// Why the running ``save()`` stopped writing.
    @ObservationIgnored private var refusal: Problem?

    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var recording: RambleSpeech.Recording?
    @ObservationIgnored private var recordingLimit: Task<Void, Never>?
    @ObservationIgnored private var isInFront = true
    /// The microphone is being turned on: permission and speech model are there.
    @ObservationIgnored private var isStarting = false
    /// Finished when the app is in front again, for a recording that waits for it.
    @ObservationIgnored private var frontReturned: AsyncStream<Void>.Continuation?
    /// Where cancelling a recording or a proposal goes back to.
    @ObservationIgnored private var stageBefore: Stage = .start
    /// Counts the recordings and proposals, so what a cancelled one still says is dropped.
    @ObservationIgnored private var run = 0
    @ObservationIgnored private var hasEnded = false

    /// - Parameters:
    ///   - accountIsCurrent: Whether `repository` is still the open account's. Asked before
    ///     every task that is written.
    ///   - sleep: Waits for a limit; tests end one at once.
    init(
        speech: RambleSpeech, proposer: RambleProposer, repository: any Repository, undo: UndoCoordinator,
        accountIsCurrent: @escaping @MainActor () -> Bool = { true },
        now: @escaping @Sendable () -> Date = { Date() }, calendars: CalendarProvider = .system,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.speech = speech
        self.proposer = proposer
        self.repository = repository
        self.undo = undo
        self.accountIsCurrent = accountIsCurrent
        self.now = now
        self.calendars = calendars
        self.sleep = sleep
    }

    // MARK: Language and permission

    /// Reads what this device can transcribe. Asks for nothing.
    /// - Parameter preferred: The user's languages, the most wanted first.
    public func load(preferred: [Locale]) async {
        let offered = await speech.languages()
        languages = offered
        readPermission()
        guard language == nil, let first = RambleSpeech.language(for: preferred, among: offered) else { return }
        await choose(first)
    }

    public func choose(_ language: Locale) async {
        guard stage == .start || stage == .transcript else { return }
        self.language = language
        // Until it is known, a tap can't start a download nobody was told about.
        readiness = nil
        let readiness = await speech.readiness(language)
        guard self.language == language else { return }
        self.readiness = readiness
    }

    /// Reads the microphone's permission again: the user may have changed it in Settings.
    public func readPermission() {
        guard !languages.isEmpty else { return }
        if speech.permission() == .denied {
            speechProblem = .permissionDenied
        } else if speechProblem == .permissionDenied {
            speechProblem = nil
        }
    }

    /// Whether this device can transcribe any language. Otherwise only typing is offered.
    public var offersSpeech: Bool { !languages.isEmpty }

    public var canRecord: Bool {
        (stage == .start || stage == .transcript) && (readiness == .ready || readiness == .needsDownload)
            && speechProblem != .permissionDenied && transcript.count < RambleProposals.textLimit
    }

    // MARK: Recording

    /// Goes on to an empty note to type.
    public func typeInstead() {
        guard stage == .start else { return }
        stage = .transcript
    }

    /// Asks for the microphone when that is still open, gets the speech model and records. In the
    /// note, the new words come after the ones that are there.
    /// - Returns: The running task, for tests.
    @discardableResult
    public func record() -> Task<Void, Never>? {
        guard canRecord, isAccountOpen, let language else { return nil }
        stageBefore = stage
        stage = .preparing
        speechProblem = nil
        (heard, guess) = ("", "")
        run += 1
        let run = run
        let task = Task { await record(in: language, run: run) }
        work = task
        return task
    }

    private func record(in language: Locale, run: Int) async {
        guard run == self.run else { return }
        if speech.permission() != .granted {
            let isGranted = speech.permission() == .undetermined ? await speech.requestPermission() : false
            guard run == self.run else { return }
            guard isGranted else { return endRecording(.permissionDenied) }
        }
        do {
            try await speech.prepare(language)
        } catch {
            guard run == self.run else { return }
            return endRecording(.notPrepared)
        }
        guard run == self.run else { return }
        readiness = .ready
        // Getting the speech model can take minutes, and the system's question takes the front
        // on the Mac: the microphone waits until the user is back.
        await waitUntilInFront()
        guard run == self.run else { return }
        guard isAccountOpen else { return cancelRecording() }
        isStarting = true
        let recording: RambleSpeech.Recording
        do {
            recording = try await speech.record(in: language, waiting: Self.handoverTime, sleep: sleep)
        } catch {
            guard run == self.run else { return }
            return endRecording(.recordingFailed)
        }
        // Cancelled while the microphone was turned on: off again.
        guard run == self.run else { return await recording.cancel() }
        isStarting = false
        self.recording = recording
        // The account began to close while the microphone was turned on.
        guard isAccountOpen else { return cancelRecording() }
        recordingStart = now()
        stage = .recording
        limit(Self.maximumRecording) { $0.stopRecording() }
        var problem: SpeechProblem?
        do {
            for try await update in recording.updates {
                guard run == self.run else { return }
                switch update {
                case let .guess(words): guess = words
                case let .final(words):
                    heard += words
                    guess = ""
                }
            }
        } catch {
            problem = .recordingFailed
        }
        guard run == self.run else { return }
        // The transcriber can finish normally on its own. Stop capture even if the
        // person never pressed Stop, keeping the words it delivered before finishing.
        if problem != nil || stage == .recording {
            await recording.cancel()
            guard run == self.run else { return }
        }
        endRecording(problem)
    }

    /// Turns the microphone off and keeps what was heard.
    public func stopRecording() {
        guard stage == .recording, let recording else { return }
        stage = .finishing
        // The words so far, when the last ones take too long.
        limit(Self.finishingTime) { model in
            model.run += 1
            model.work?.cancel()
            Self.turnOff(recording.cancel)
            model.endRecording(nil)
        }
        Self.turnOff(recording.stop)
    }

    /// Runs a recording's Stop or Cancel off the main actor: the microphone doesn't stay on while
    /// the window is busy closing.
    private static func turnOff(_ end: @escaping @Sendable () async -> Void) {
        Task.detached(priority: .userInitiated) { await end() }
    }

    /// Turns the microphone off and drops what was heard. The note stays as it was.
    public func cancelRecording() {
        guard [.preparing, .recording, .finishing].contains(stage) else { return }
        run += 1
        work?.cancel()
        if let recording { Self.turnOff(recording.cancel) }
        clearRecording()
        stage = stageBefore
    }

    /// The app goes to the background, the device is locked or sleeps, or the account is being
    /// closed: it must not listen.
    public func pause() {
        if stage == .recording {
            stopRecording()
        } else if stage == .preparing {
            cancelRecording()
        }
    }

    /// Whether the app is the one in front. When it no longer is, a recording stops and keeps its
    /// words. One that waits for the permission or the speech model goes on once the app is back,
    /// because the system's question takes the front too.
    public func setInFront(_ isInFront: Bool) {
        self.isInFront = isInFront
        if isInFront {
            frontReturned?.finish()
            frontReturned = nil
        } else if stage == .recording {
            stopRecording()
        } else if isStarting {
            cancelRecording()
        }
    }

    /// Returns when the app is in front, or when the recording that waits was cancelled.
    private func waitUntilInFront() async {
        while !isInFront, !Task.isCancelled {
            let (front, returned) = AsyncStream.makeStream(of: Void.self)
            frontReturned = returned
            for await _ in front {}
        }
    }

    private func endRecording(_ problem: SpeechProblem?) {
        let words = SubtaskSteps.normalizedTitle(heard + guess)
        clearRecording()
        if !words.isEmpty {
            let note = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            transcript = note.isEmpty ? words : "\(note)\n\(words)"
        }
        speechProblem = problem ?? (words.isEmpty ? .nothingHeard : nil)
        stage = words.isEmpty ? stageBefore : .transcript
    }

    private func clearRecording() {
        recordingLimit?.cancel()
        recordingLimit = nil
        recording = nil
        recordingStart = nil
        isStarting = false
        work = nil
        (heard, guess) = ("", "")
    }

    /// Runs `action` after `duration`, unless the recording ended or another limit began.
    private func limit(_ duration: Duration, then action: @escaping @MainActor (RambleModel) -> Void) {
        recordingLimit?.cancel()
        let (run, sleep) = (run, sleep)
        recordingLimit = Task { [weak self] in
            guard (try? await sleep(duration)) != nil, !Task.isCancelled else { return }
            guard let self, run == self.run else { return }
            action(self)
        }
    }

    // MARK: Proposing

    /// Why the device has no model; `nil` when it has one.
    public var unavailable: RambleProposer.Unavailable? { proposer.unavailable("") }

    public var isTranscriptTooLong: Bool { transcript.count > RambleProposals.textLimit }

    public var canPropose: Bool {
        (stage == .transcript || (stage == .review && canChangeTranscript)) && !isTranscriptTooLong
            && !SubtaskSteps.normalizedTitle(transcript).isEmpty
    }

    /// Proposes tasks for ``transcript``.
    /// - Parameter usingModel: `false` splits the note into its lines and sentences.
    /// - Returns: The running task, for tests; ``cancelProposing()`` stops it.
    @discardableResult
    public func propose(usingModel: Bool = true) -> Task<Void, Never>? {
        guard canPropose else { return nil }
        // Listed tasks stay until the answer is there: Stop goes back to them.
        stageBefore = stage
        stage = .proposing
        speechProblem = nil
        problem = nil
        run += 1
        let (text, run) = (transcript, run)
        let task = Task { await propose(for: text, usingModel: usingModel, run: run) }
        work = task
        return task
    }

    /// Stops proposing and goes back to the note, or to the listed tasks when it was tried again
    /// from there. Both are as the user left them.
    public func cancelProposing() {
        guard stage == .proposing else { return }
        run += 1
        work?.cancel()
        work = nil
        stage = stageBefore
    }

    private func propose(for text: String, usingModel: Bool, run: Int) async {
        // Stopped before it began: the model isn't asked.
        guard run == self.run else { return }
        let found = try? await currentPlace()
        // Stopped, or the sheet closed, while the projects were read: the model isn't asked either.
        guard run == self.run else { return }
        guard let place = found else {
            work = nil
            stage = stageBefore
            problem = .notChecked
            return
        }
        let reading = RambleReading(
            now: now(), calendar: calendars.current, dayStart: DayStart(minutes: repository.dayStartMinutes),
            projects: place.projects.filter { !EncryptedValue.isEncrypted($0.name) })
        var answer: (list: [RambleProposal], leftOut: Int) = ([], 0)
        var notice: Notice?
        if usingModel {
            if let reason = proposer.unavailable(text) {
                notice = .unavailable(reason)
            } else if text.count > RambleProposals.modelTextLimit {
                notice = .tooLong
            } else {
                do {
                    let note = RambleProposer.Note(text: text, projectNames: reading.projectNames(in: text))
                    let propose = proposer.propose
                    let tasks = try await RambleDeadline.run(Self.modelTime, sleep: sleep) { try await propose(note) }
                    answer = RambleProposals.proposals(from: tasks, in: text, reading: reading)
                    if answer.list.isEmpty { notice = .failed }
                } catch is RambleTimeout {
                    notice = .timedOut
                } catch {
                    // Any other failure, a cancelled run's too, which is dropped below.
                    notice = .failed
                }
            }
        }
        guard run == self.run, !Task.isCancelled else { return }
        work = nil
        stage = .review
        self.notice = notice
        // The listed tasks are the note's lines already, perhaps edited: a model that fails
        // again has nothing better.
        if usingModel, answer.list.isEmpty, !proposals.isEmpty { return }
        if answer.list.isEmpty {
            (proposals, isShortened) = RambleProposals.lineProposals(in: text, reading: reading)
            leftOutCount = 0
        } else {
            (proposals, leftOutCount) = answer
            isShortened = false
        }
        for index in proposals.indices { proposals[index].projectMark = place.mark }
        reviewedText = text
        self.place = place
    }

    // MARK: Review

    /// The workspace the tasks go to; `nil` for an account without several.
    public var workspace: Workspace? { place.flatMap { $0.isOneOfSeveral ? $0.workspace : nil } }

    /// The projects a task can go to, in the order of the project list.
    public var targets: [RambleTarget] {
        let projects = place?.projects ?? []
        let names = Dictionary(projects.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        return projects.map { project in
            RambleTarget(id: project.id, name: project.name, parentName: project.parentID.flatMap { names[$0] })
        }
    }

    /// What is wrong with the selected tasks, by ID.
    public var issues: [TaskID: RambleProposalIssue] {
        RambleProposals.issues(
            in: proposals, targets: Set((place?.projects ?? []).map(\.id)), mark: place?.mark ?? RestoreMark())
    }

    public var selectedCount: Int { proposals.count(where: \.isSelected) }

    public var canAddTask: Bool { stage == .review && proposals.count < RambleProposals.limit }

    /// Whether the note can still be changed and read again.
    public var canChangeTranscript: Bool { savedCount == 0 && unconfirmed.isEmpty }

    /// At least one task is selected, and every selected one can be saved.
    public var canSave: Bool {
        guard stage == .review else { return false }
        let selected = proposals.filter(\.isSelected)
        let issues = issues
        return !selected.isEmpty && selected.allSatisfy { issues[$0.id] == nil }
    }

    /// Closing now loses words or tasks, or would leave a write unreported.
    public var hasWork: Bool {
        ![.start, .transcript].contains(stage) || !proposals.isEmpty
            || !SubtaskSteps.normalizedTitle(transcript).isEmpty
    }

    /// The first thing in the list that the user can act on.
    public var reviewStart: ReviewStart {
        if notice?.canRetry == true { return .failure }
        return proposals.first.map { .task($0.id) } ?? .noTasks
    }

    /// Whether the task can be edited: not while it is unknown whether it is stored.
    public func canEdit(_ id: TaskID) -> Bool { stage == .review && !unconfirmed.contains(id) }

    /// Back from the list to the note. The tasks go: they belong to the note as it was.
    public func changeTranscript() {
        guard stage == .review, canChangeTranscript else { return }
        proposals = []
        notice = nil
        problem = nil
        isShortened = false
        leftOutCount = 0
        reviewedText = ""
        place = nil
        stage = .transcript
    }

    public func setTitle(_ title: String, of id: TaskID) {
        // Return, or pasted lines: a title is one line.
        edit(id) { $0.title = title.contains(where: \.isNewline) ? SubtaskSteps.normalizedTitle(title) : title }
    }

    public func setProject(_ projectID: ProjectID?, of id: TaskID) {
        let mark = place?.mark ?? RestoreMark()
        edit(id) { ($0.projectID, $0.projectMark) = (projectID, mark) }
    }

    public func setDue(_ due: Due?, of id: TaskID) {
        edit(id) { $0.due = due }
    }

    public func setSelected(_ isSelected: Bool, of id: TaskID) {
        edit(id) { $0.isSelected = isSelected }
    }

    private func edit(_ id: TaskID, _ change: (inout RambleProposal) -> Void) {
        guard canEdit(id), let index = proposals.firstIndex(where: { $0.id == id }) else { return }
        var proposal = proposals[index]
        change(&proposal)
        guard proposal != proposals[index] else { return }
        proposals[index] = proposal
    }

    /// The time the list's dates are said for ("Tomorrow").
    public var currentDate: Date { now() }

    /// The day a date starts with when the user turns it on: the account's today.
    public var today: CalendarDay {
        DayStart(minutes: repository.dayStartMinutes).day(of: now(), in: calendars.current)
    }

    /// Adds an empty task to type into.
    /// - Returns: Its ID, `nil` when the list is full.
    @discardableResult
    public func addTask() -> TaskID? {
        guard canAddTask else { return nil }
        let proposal = RambleProposal(title: "", source: nil)
        proposals.append(proposal)
        return proposal.id
    }

    // MARK: Saving

    /// Creates the selected tasks, after checking where they go. Again after a failure, it
    /// creates only what is still missing.
    /// - Returns: `true` when all of them are stored and the sheet can close.
    @discardableResult
    public func save() async -> Bool {
        guard canSave else { return false }
        stage = .saving
        problem = nil
        defer {
            stage = .review
            // The tasks that are left are to be saved: Try Again would replace them.
            if problem != nil, notice?.canRetry == true { notice = nil }
        }
        if let found = await check() {
            problem = found
            return false
        }
        let selected = proposals.filter(\.isSelected)
        guard !selected.isEmpty else { return true }
        let issues = issues
        guard selected.allSatisfy({ issues[$0.id] == nil }) else {
            problem = .targetsChanged
            return false
        }
        refusal = nil
        let workspace = place?.workspace
        let outcome = await undo.performCreates(commands(creating: selected)) { [self] command in
            do {
                return try await create(command, in: workspace)
            } catch let refused as Refusal {
                refusal = refused.problem
                throw refused
            }
        } action: { indexes in
            .tasksAdded(
                title: SubtaskSuggestionsModel.summary(
                    indexes.map { SubtaskSteps.normalizedTitle(selected[$0].title) }))
        }
        if outcome.storedAll {
            savedCount += selected.count
            proposals.removeAll { proposal in selected.contains { $0.id == proposal.id } }
            return true
        }
        return await keepUnstored(of: selected)
    }

    private struct Refusal: Error {
        let problem: Problem
    }

    /// Checks everything the tasks depend on, as stored now, and takes out the tasks an earlier
    /// attempt stored without hearing of it.
    /// - Returns: Why nothing may be written.
    private func check() async -> Problem? {
        guard isAccountOpen else { return .accountChanged }
        do {
            for id in unconfirmed {
                if try await repository.currentTask(id) != nil {
                    proposals.removeAll { $0.id == id }
                    savedCount += 1
                }
                unconfirmed.remove(id)
            }
            if let scoped = repository as? WorkspaceScopedRepository,
                let problem = try await scoped.placementScope().problem(placing: place?.workspace)
            {
                return Self.problem(problem)
            }
            let mark = try await repository.restoreMark()
            let projects = try await currentProjects()
            place?.projects = projects
            place?.mark = mark
        } catch {
            return unconfirmed.isEmpty ? .notChecked : .unconfirmed
        }
        return isAccountOpen ? nil : .accountChanged
    }

    private var isAccountOpen: Bool { !hasEnded && accountIsCurrent() }

    private static func problem(_ error: WorkspaceScopeError) -> Problem {
        switch error {
        case .unavailable: .notChecked
        case .notShown: .workspaceChanged
        case .gone: .workspaceGone
        }
    }

    /// Stores one task where the user saw it go, or nowhere: the account and the workspace are
    /// checked together with the write
    /// (``WorkspaceScopedRepository/create(_:id:in:chosenAt:isKnown:)``), and so is whether the
    /// project is still the chosen one: a server restore can have kept it aside, or the access to
    /// it ended. It was one of ``targets``, so this device had it.
    private func create(_ command: Command, in workspace: Workspace?) async throws -> CommandID {
        guard isAccountOpen else { throw Refusal(problem: .accountChanged) }
        guard case let .create(id, task) = command else { return try await repository.perform(command) }
        let mark = proposals.first { $0.id == task.id }?.projectMark ?? RestoreMark()
        guard let scoped = repository as? WorkspaceScopedRepository else {
            return try await repository.create(task, id: id, chosenAt: mark, isKnown: true)
        }
        do {
            return try await scoped.create(task, id: id, in: workspace, chosenAt: mark, isKnown: true)
        } catch let error as WorkspaceScopeError {
            throw Refusal(problem: Self.problem(error))
        }
    }

    /// One create for each task, in the order of the list.
    private func commands(creating proposals: [RambleProposal]) -> [Command] {
        let created = now()
        return proposals.enumerated().map { offset, proposal in
            var task = TaskItem(
                id: proposal.id, title: SubtaskSteps.normalizedTitle(proposal.title), due: proposal.due,
                projectID: proposal.projectID, createdAt: created)
            task.position += Double(offset)
            return .create(id: proposal.commandID, task: task)
        }
    }

    /// After a failure: the stored tasks leave the list, the others wait for the next try.
    /// - Returns: `true` when nothing is missing after all.
    private func keepUnstored(of selected: [RambleProposal]) async -> Bool {
        let ids = Set(selected.map(\.id))
        // Shown and retried here, with every check.
        if let failure = undo.failure, !failure.commands.isEmpty,
            failure.commands.allSatisfy({ ids.contains($0.taskID) })
        {
            undo.dismissFailure()
        }
        var stored: Set<TaskID> = []
        for id in ids {
            do {
                if try await repository.currentTask(id) != nil { stored.insert(id) }
            } catch {
                unconfirmed.insert(id)
            }
        }
        savedCount += stored.count
        proposals.removeAll { stored.contains($0.id) }
        guard stored.count < ids.count else { return true }
        problem =
            unconfirmed.isEmpty
            ? refusal ?? .notStored(saved: stored.count, failed: ids.count - stored.count) : .unconfirmed
        return false
    }

    /// Moves the tasks to the workspace this device shows now, after ``Problem/workspaceChanged``
    /// or ``Problem/workspaceGone``. A project that isn't there gives way to the Inbox. Saves
    /// nothing: the user looks at the list again first.
    public func useShownWorkspace() async {
        guard stage == .review, problem == .workspaceChanged || problem == .workspaceGone else { return }
        guard let place = try? await currentPlace() else {
            problem = .notChecked
            return
        }
        guard stage == .review else { return }
        self.place = place
        let ids = Set(place.projects.map(\.id))
        for index in proposals.indices {
            if let project = proposals[index].projectID, !ids.contains(project) { proposals[index].projectID = nil }
        }
        problem = nil
    }

    private func currentPlace() async throws -> Place {
        let scope = try await (repository as? WorkspaceScopedRepository)?.placementScope()
        let mark = try await repository.restoreMark()
        return Place(
            workspace: scope?.home, isOneOfSeveral: scope?.isPartitioned == true, projects: try await currentProjects(),
            mark: mark)
    }

    /// The projects the user can add tasks to in the shown workspace.
    private func currentProjects() async throws -> [Project] {
        let projects = try await repository.currentProjects()
        let team = await repository.currentTeam()
        return ProjectDestinations.projects(in: projects).filter { team.canWriteTasks(in: $0.id) }.sortedForList()
    }

    // MARK: Closing

    /// The sheet is gone, also because its account closed: the microphone goes off, and nothing
    /// is written any more.
    public func end() {
        cancelRecording()
        cancelProposing()
        hasEnded = true
    }
}

extension TaskLists {
    /// Ramble for this window's account.
    /// - Parameter accountIsCurrent: Whether the window's account is still the open one.
    public func rambleModel(
        speech: RambleSpeech, proposer: RambleProposer, accountIsCurrent: @escaping @MainActor () -> Bool
    ) -> RambleModel {
        // Sample data gives the same tasks on every device and never asks for the microphone.
        let isSample = owner == .fixtures
        return RambleModel(
            speech: isSample ? .unavailable : speech, proposer: isSample ? .linesOnly : proposer,
            repository: repository, undo: undo, accountIsCurrent: accountIsCurrent, now: now,
            calendars: calendars)
    }
}
