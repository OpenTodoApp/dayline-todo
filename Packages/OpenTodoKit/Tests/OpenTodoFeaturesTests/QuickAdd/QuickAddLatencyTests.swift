import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing

/// Issue #427: Quick Add shows what the device read as soon as typing pauses, and the
/// server's answer when it arrives, without ever overwriting what the user did meanwhile.
@Suite("Quick Add: the device's reading first, the server's within its budget")
@MainActor
struct QuickAddLatencyTests {
    /// The device reads `p2` (unless `deviceReads` is `false`); the server, once
    /// ``answer()`` lets it, reads `p1` there.
    private final class StagedParser: QuickAddStagedParsing {
        private let state = Mutex(State())
        private let fails: Bool
        private let hints: [QuickAddHint]
        private let deviceReads: Bool

        private struct State {
            var previews: [String] = []
            var requests: [String] = []
            var requestTimes: [ContinuousClock.Instant] = []
            var waiting: [CheckedContinuation<Void, Never>] = []
            var open = false
        }

        init(
            answersAtOnce: Bool = false, fails: Bool = false, hints: [QuickAddHint] = [], deviceReads: Bool = true
        ) {
            self.fails = fails
            self.hints = hints
            self.deviceReads = deviceReads
            state.withLock { $0.open = answersAtOnce }
        }

        var asksServer: Bool { true }
        var previews: [String] { state.withLock { $0.previews } }
        var requests: [String] { state.withLock { $0.requests } }
        /// When each request reached the server.
        var requestTimes: [ContinuousClock.Instant] { state.withLock { $0.requestTimes } }

        /// Makes the server silent again: requests from now on wait for ``answer()``.
        func hold() {
            state.withLock { $0.open = false }
        }

        /// Lets the server answer every request, waiting ones included.
        func answer() {
            let waiting = state.withLock { state in
                state.open = true
                defer { state.waiting = [] }
                return state.waiting
            }
            for continuation in waiting { continuation.resume() }
        }

        private func token(_ level: Int, in line: String) -> [QuickAddToken] {
            guard let range = line.range(of: "p2") else { return [] }
            let start = line.distance(from: line.startIndex, to: range.lowerBound)
            return [QuickAddToken(value: .priority(level), range: start..<start + 2, text: "p2")]
        }

        func preview(_ line: String) async -> QuickAddParseResult? {
            state.withLock { $0.previews.append(line) }
            return QuickAddParseResult(tokens: deviceReads ? token(2, in: line) : [], hints: hints)
        }

        func refined(_ line: String, preview: QuickAddParseResult?) async throws -> QuickAddParseResult? {
            await withCheckedContinuation { continuation in
                let open = state.withLock { state in
                    state.requests.append(line)
                    state.requestTimes.append(.now)
                    if !state.open { state.waiting.append(continuation) }
                    return state.open
                }
                if open { continuation.resume() }
            }
            if fails { throw AppError.offline }
            return QuickAddParseResult(tokens: token(1, in: line))
        }

        func parse(_ line: String) async throws -> QuickAddParseResult? {
            try await refined(line, preview: await preview(line))
        }
    }

    let repository = makeRepository()

    private func makeModel(
        _ parser: any QuickAddParsing, parseDelay: Duration = .seconds(60), serverBudget: Duration = .milliseconds(800),
        serverInterval: Duration = .seconds(1)
    ) -> (QuickAddModel, TaskLists, Task<Void, Never>) {
        let (lists, run) = makeLists(repository)
        let model = QuickAddModel(
            repository: repository, projects: lists.projects, store: InMemoryQuickAddDraftStore(), parsing: parser,
            parseDelay: parseDelay, serverBudget: serverBudget, serverInterval: serverInterval,
            calendar: Fixtures.referenceCalendar,
            now: { Fixtures.referenceDate })
        return (model, lists, run)
    }

    @Test("While the server is silent the device's reading is shown; its answer replaces it")
    func previewThenAnswer() async {
        let parser = StagedParser()
        let (model, _, run) = makeModel(parser)
        defer { run.cancel() }
        model.title = "Call Anna p2"
        let parsing = Task { await model.parseNow() }
        #expect(await eventually { model.priority == 2 })
        #expect(model.tokens.map(\.text) == ["p2"] && model.savedTitle == "Call Anna")
        #expect(await eventually { parser.requests == ["Call Anna p2"] })
        #expect(model.priority == 2, "still the device's while the server is silent")

        parser.answer()
        await parsing.value
        #expect(model.priority == 1)
    }

    @Test("Typing pauses for the debounce, then the device's reading is there without the server")
    func debounce() async {
        let parser = StagedParser()
        let (model, _, run) = makeModel(parser, parseDelay: .milliseconds(20))
        defer { run.cancel() }
        // The request this starts is answered at the end, so nothing is left waiting.
        defer { parser.answer() }
        model.title = "Call Anna p"
        model.title = "Call Anna p2"
        #expect(await eventually { model.priority == 2 })
        #expect(parser.previews == ["Call Anna p2"], "one parse after the pause, not one per keystroke")
    }

    @Test("A server that fails or never answers leaves the device's reading, and saving does not wait")
    func silentServer() async throws {
        // A final dictation correction immediately followed by Return, before any preview (#4).
        let immediate = StagedParser()
        let (entry, _, entryRun) = makeModel(immediate)
        defer { entryRun.cancel() }
        entry.title = "Call Anne"
        entry.title = "Call Anna p2"
        #expect(immediate.previews.isEmpty)
        #expect(await entry.save())
        let saved = try #require(entry.lastSaved?.task)
        #expect(saved.title == "Call Anna" && saved.priority == 2)
        #expect(immediate.requests.isEmpty)

        let failing = StagedParser(answersAtOnce: true, fails: true)
        let (first, _, firstRun) = makeModel(failing)
        defer { firstRun.cancel() }
        first.title = "Call Anna p2"
        await first.parseNow()
        #expect(first.priority == 2 && first.savedTitle == "Call Anna")

        let silent = StagedParser()
        let (second, _, secondRun) = makeModel(silent)
        defer { secondRun.cancel() }
        second.title = "Call Anna p2"
        let parsing = Task { await second.parseNow() }
        #expect(await eventually { second.priority == 2 })
        #expect(await second.save())
        let task = try #require(second.lastSaved?.task)
        #expect(task.title == "Call Anna" && task.priority == 2)
        // The answer for the saved line arrives afterwards and changes nothing.
        silent.answer()
        await parsing.value
        #expect(second.title.isEmpty && second.priority == TaskItem.defaultPriority)
    }

    @Test("An answer for a line that has changed is dropped")
    func changedLine() async {
        let parser = StagedParser()
        let (model, _, run) = makeModel(parser)
        defer { run.cancel() }
        model.title = "Call Anna p2"
        let parsing = Task { await model.parseNow() }
        #expect(await eventually { parser.requests.count == 1 })
        model.title = "Call Anna p2 soon"
        parser.answer()
        await parsing.value
        #expect(model.priority == 2, "the device's reading of the old line, moved with its words")
        #expect(model.tokens.map(\.text) == ["p2"])
    }

    @Test("A late answer never overwrites an option chosen by hand; one within the budget still applies")
    func lateAnswerAfterHandEdit() async {
        // Past the budget: the user's choice stands and the words stay text.
        let late = StagedParser()
        let (model, _, run) = makeModel(late, serverBudget: .zero)
        defer { run.cancel() }
        model.title = "Call Anna p2"
        let parsing = Task { await model.parseNow() }
        #expect(await eventually { late.requests.count == 1 })
        model.priority = 3
        late.answer()
        await parsing.value
        #expect(model.priority == 3)
        #expect(model.tokens.isEmpty && model.savedTitle == "Call Anna p2")

        // Past the budget without a choice by hand: the answer applies.
        let untouched = StagedParser()
        let (second, _, secondRun) = makeModel(untouched, serverBudget: .zero)
        defer { secondRun.cancel() }
        second.title = "Call Anna p2"
        let secondParsing = Task { await second.parseNow() }
        #expect(await eventually { untouched.requests.count == 1 })
        untouched.answer()
        await secondParsing.value
        #expect(second.priority == 1)

        // Within the budget a choice by hand of another option does not hold the answer back;
        // words kept as text stay text either way.
        let quick = StagedParser()
        let (third, _, thirdRun) = makeModel(quick, serverBudget: .seconds(600))
        defer { thirdRun.cancel() }
        third.title = "Call Anna p2"
        let thirdParsing = Task { await third.parseNow() }
        #expect(await eventually { quick.requests.count == 1 })
        third.setDueDay(third.tomorrow)
        quick.answer()
        await thirdParsing.value
        #expect(third.priority == 1 && third.due == .allDay(third.tomorrow))
    }

    /// No wall-clock limits: a busy machine only makes everything later, which neither
    /// part of this test mistakes for a failure.
    @Test("The device is asked at every pause, the server at most once per interval")
    func serverPace() async {
        // An interval that never ends within the test: the device's reading of the next
        // line arrives all the same, and the server is not asked again.
        let waiting = StagedParser(answersAtOnce: true)
        let (first, _, firstRun) = makeModel(waiting, parseDelay: .milliseconds(10), serverInterval: .seconds(3_600))
        defer { firstRun.cancel() }
        first.title = "Call Anna p2"
        #expect(await eventually { waiting.requests == ["Call Anna p2"] && first.priority == 1 })
        first.title = "Call Anna p2 now"
        #expect(await eventually { waiting.previews.last == "Call Anna p2 now" }, "the device's reading does not wait")
        #expect(await staysTrue { waiting.requests == ["Call Anna p2"] }, "the next request waits for its interval")

        // A short interval: the second request follows, and not before the interval is over.
        let interval = Duration.milliseconds(300)
        let paced = StagedParser(answersAtOnce: true)
        let (second, _, secondRun) = makeModel(paced, parseDelay: .milliseconds(10), serverInterval: interval)
        defer { secondRun.cancel() }
        second.title = "Call Anna p2"
        #expect(await eventually { paced.requests == ["Call Anna p2"] })
        second.title = "Call Anna p2 now"
        #expect(await eventually { paced.requests == ["Call Anna p2", "Call Anna p2 now"] })
        let times = paced.requestTimes
        #expect(times.count == 2 && times[0].duration(to: times[1]) >= interval - .milliseconds(20))
    }

    // MARK: - What an earlier answer and the user's own choices are worth

    /// A word only the server reads (a phrase in a language the device does not know): its
    /// option must not vanish at every pause while the rest of the line is typed, and
    /// saving in that moment must not lose it.
    @Test("Words only the server read keep their option while the line is typed on, and are saved")
    func serverWordsSurviveTyping() async throws {
        let parser = StagedParser(answersAtOnce: true, deviceReads: false)
        let (model, _, run) = makeModel(parser)
        defer { run.cancel() }
        model.title = "Call Anna p2"
        await model.parseNow()
        #expect(model.priority == 1 && model.tokens.map(\.text) == ["p2"])

        // The server is silent from here on; the device still reads nothing.
        parser.hold()
        model.title = "Call Anna p2 now"
        let parsing = Task { await model.parseNow() }
        #expect(await eventually { parser.requests.count == 2 })
        #expect(model.priority == 1, "the server's reading of words that are still there stands")
        #expect(model.tokens.map(\.text) == ["p2"] && model.savedTitle == "Call Anna now")

        #expect(await model.save())
        let task = try #require(model.lastSaved?.task)
        #expect(task.title == "Call Anna now" && task.priority == 1)
        parser.answer()
        await parsing.value
    }

    @Test("Words the server read are let go when the device reads them otherwise, or when they change")
    func serverWordsGiveWay() async {
        let parser = StagedParser(answersAtOnce: true, deviceReads: false)
        let (model, _, run) = makeModel(parser)
        defer { run.cancel() }
        model.title = "Call Anna p2"
        await model.parseNow()
        #expect(model.priority == 1)

        // The words are gone: so is the option, without asking anyone.
        parser.hold()
        model.title = "Call Anna p"
        let parsing = Task { await model.parseNow() }
        #expect(await eventually { parser.requests.count == 2 })
        #expect(model.priority == TaskItem.defaultPriority && model.tokens.isEmpty)
        parser.answer()
        await parsing.value

        // Kept as text by the user: an earlier answer does not bring the option back.
        model.title = "Call Anna p2"
        await model.parseNow()
        #expect(model.priority == 1)
        model.clear(.priority)
        parser.hold()
        model.title = "Call Anna p2 now"
        let again = Task { await model.parseNow() }
        #expect(await eventually { parser.requests.count == 4 })
        #expect(model.priority == TaskItem.defaultPriority && model.savedTitle == "Call Anna p2 now")
        parser.answer()
        await again.value
        #expect(model.priority == TaskItem.defaultPriority && model.savedTitle == "Call Anna p2 now")
    }

    /// The words under a chip the user chose by hand are kept as text. That must hold as
    /// well when their recognition arrives after the choice: here only the server reads
    /// `p2`, and it answers in time.
    @Test("An option chosen by hand after the line was read is not set by that line's answer, even one in time")
    func handEditBeforeAnAnswerInTime() async throws {
        let parser = StagedParser(deviceReads: false)
        let (model, _, run) = makeModel(parser, serverBudget: .seconds(3_600))
        defer { run.cancel() }
        model.title = "Call Anna p2"
        let parsing = Task { await model.parseNow() }
        #expect(await eventually { parser.requests.count == 1 })
        model.priority = 3
        parser.answer()
        await parsing.value
        #expect(model.priority == 3 && model.tokens.isEmpty)
        #expect(model.savedTitle == "Call Anna p2", "the words stay text")

        // Typed on: the same words are not recognised again.
        model.title = "Call Anna p2 now"
        await model.parseNow()
        #expect(model.priority == 3 && model.savedTitle == "Call Anna p2 now")

        #expect(await model.save())
        let task = try #require(model.lastSaved?.task)
        #expect(task.priority == 3 && task.title == "Call Anna p2 now")
    }

    /// The request waits for its interval after the device's reading is shown. An option
    /// chosen by hand during that wait is "in the meantime" too.
    @Test("A late answer never overwrites an option chosen by hand while its request was still waiting")
    func handEditWhileTheRequestWaits() async {
        let parser = StagedParser(answersAtOnce: true, deviceReads: false)
        let (model, _, run) = makeModel(
            parser, parseDelay: .milliseconds(10), serverBudget: .zero, serverInterval: .milliseconds(400))
        defer { run.cancel() }
        model.title = "Call Anna"
        #expect(await eventually { parser.requests == ["Call Anna"] })

        parser.hold()
        model.title = "Call Anna p2"
        #expect(await eventually { parser.previews.last == "Call Anna p2" })
        model.priority = 3
        #expect(await eventually { parser.requests.count == 2 })
        parser.answer()
        #expect(await staysTrue { model.priority == 3 })
        #expect(model.savedTitle == "Call Anna p2")
    }

    // MARK: - Hints

    @Test("Why a #project was not applied: no match, several, view-only; gone with the words or a project")
    func hints() async {
        let hint = QuickAddHint(text: "#nowhere", range: 10..<18, reason: .noProject)
        let parser = StagedParser(answersAtOnce: true, fails: true, hints: [hint])
        let (model, _, run) = makeModel(parser)
        defer { run.cancel() }
        model.present(in: .inbox)
        model.title = "Call Anna #nowhere p2"
        await model.parseNow()
        #expect(model.hints == [hint] && model.projectHint == hint)
        #expect(model.savedTitle == "Call Anna #nowhere", "the words stay in the title")

        // Choosing a project by hand answers the hint.
        model.projectID = P.home.en
        #expect(model.projectHint == nil)
        model.projectID = nil
        #expect(model.projectHint == hint)

        // Deleting the words removes it at once, before the next parse.
        model.title = "Call Anna p2"
        #expect(model.hints.isEmpty)
    }

    @Test("A #project the user may only view says so (issue #334)")
    func viewOnlyHint() async {
        let viewer = ProjectMembership(projectID: P.home.en, role: .viewer)
        await repository.setTeam(Team(me: "u-me", memberships: [viewer]))
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let parser = LocalQuickAddParser(
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate },
            projects: { [Project(id: P.home.en, name: "Home")] })
        let model = QuickAddModel(
            repository: repository, projects: lists.projects, store: InMemoryQuickAddDraftStore(), parsing: parser,
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        model.team = lists.team
        #expect(await eventually { lists.team.isReadOnly(P.home.en) })
        model.present(in: .inbox)
        model.title = "Call the plumber p1 #Home"
        await model.parseNow()

        #expect(model.projectID == nil && model.tokens.map(\.text) == ["p1"])
        #expect(model.projectHint?.text == "#Home")
        if case let .viewOnly(name)? = model.projectHint?.reason {
            #expect(!name.isEmpty)
        } else {
            Issue.record("expected a view-only hint, got \(String(describing: model.projectHint))")
        }
        #expect(await model.save())
        #expect(model.hints.isEmpty)
    }

    @Test("With recognition switched off there are no hints")
    func hintsFollowTheSwitch() async {
        let enabled = Mutex(true)
        let hint = QuickAddHint(text: "#nowhere", range: 5..<13, reason: .noProject)
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let model = QuickAddModel(
            repository: repository, projects: lists.projects, store: InMemoryQuickAddDraftStore(),
            parsing: StagedParser(answersAtOnce: true, fails: true, hints: [hint]),
            recognitionEnabled: { enabled.withLock { $0 } }, parseDelay: .seconds(60))
        model.title = "Call #nowhere"
        await model.parseNow()
        #expect(model.hints == [hint])
        enabled.withLock { $0 = false }
        model.recognitionPreferenceChanged()
        #expect(model.hints.isEmpty && model.tokens.isEmpty)
    }
}
