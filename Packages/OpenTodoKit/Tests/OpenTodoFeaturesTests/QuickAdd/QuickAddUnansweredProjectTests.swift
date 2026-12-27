import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// Issue #81: Add is pressed before the server said what a `#word` names. With server recognition on, that can be a
/// project this device doesn't have yet, so the save waits for the answer, for a limited time. Without one the text
/// stays in the form, unless the device can tell. ``LiveServerOnlyProjectTests`` has the same with the real
/// repository and sync. Invented data only.
@Suite("Quick Add: Add before the server read the #project", .timeLimit(.minutes(5)))
@MainActor
struct QuickAddUnansweredProjectTests {
    private nonisolated static let garden = Project(id: "garden", name: "Garden")
    private nonisolated static let garage = Project(id: "garage", name: "Garage")

    /// The parse route. It knows only the projects of ``knows(_:as:)``.
    private final class Server: Sendable {
        private struct State {
            var asked: [String] = []
            var names: [String: ProjectID] = [:]
            var isOffline = false
            /// The user's choice, when it changes during the test.
            var mode: QuickAddRecognitionMode?
        }
        private let state = Mutex(State())

        var asked: [String] { state.withLock { $0.asked } }
        func knows(_ words: String, as id: ProjectID?) { state.withLock { $0.names[words] = id } }
        func set(offline: Bool) { state.withLock { $0.isOffline = offline } }
        var mode: QuickAddRecognitionMode? { state.withLock { $0.mode } }
        func set(mode: QuickAddRecognitionMode) { state.withLock { $0.mode = mode } }

        func answer(_ line: String) async throws -> QuickAddParseAnswer? {
            let (isOffline, names) = state.withLock { state in
                state.asked.append(line)
                return (state.isOffline, state.names)
            }
            if isOffline { throw AppError.offline }
            guard let (words, id) = names.first(where: { line.contains($0.key) }), let range = line.range(of: words)
            else {
                return QuickAddParseAnswer(title: line, fields: .init(), chips: [])
            }
            let start = line[..<range.lowerBound].utf16.count
            return QuickAddParseAnswer(
                title: line.replacingOccurrences(of: words, with: ""), fields: .init(projectID: id),
                chips: [.init(kind: "project", text: "", start: start, end: start + words.utf16.count)])
        }
    }

    /// Holds the answers until ``open()``, also when the request is cancelled, as if they were on their way.
    private final class Gate: Sendable {
        private let state = Mutex((isShut: false, waiting: [CheckedContinuation<Void, Never>]()))

        func shut() { state.withLock { $0.isShut = true } }
        func open() {
            let waiting = state.withLock { state in
                state.isShut = false
                defer { state.waiting = [] }
                return state.waiting
            }
            for continuation in waiting { continuation.resume() }
        }
        func pass() async {
            await withCheckedContinuation { continuation in
                let isShut = state.withLock { state in
                    if state.isShut { state.waiting.append(continuation) }
                    return state.isShut
                }
                if !isShut { continuation.resume() }
            }
        }
    }

    /// The app's parser, with the answers held on their way back.
    private struct Asking: QuickAddStagedParsing {
        let base: LocalFirstQuickAddParser
        let gate: Gate
        var asksServer: Bool { base.asksServer }

        func parse(_ line: String) async throws -> QuickAddParseResult? { try await base.parse(line) }
        func preview(_ line: String) async -> QuickAddParseResult? { await base.preview(line) }
        func refined(_ line: String, preview: QuickAddParseResult?) async throws -> QuickAddParseResult? {
            let asks = base.asksServer
            let answer = try await base.refined(line, preview: preview)
            // Without a request there is no answer to hold.
            if asks { await gate.pass() }
            return answer
        }
    }

    /// Stands for the time that a save waits for the server: it ends when the test says so.
    private final class Limit: Sendable {
        private struct State {
            var asked: [Duration] = []
            /// The save that waits, or the last one that did.
            var waiting: AsyncStream<Void>.Continuation?
            /// How many saves will not wait, because their time was over before.
            var ended = 0
        }
        private let state = Mutex(State())

        /// How long each save would have waited at most.
        var asked: [Duration] { state.withLock { $0.asked } }
        /// The time of one save is over, or will be as soon as it waits.
        func end() {
            state.withLock { state in
                if case .enqueued? = state.waiting?.yield() { state.waiting = nil } else { state.ended += 1 }
            }
        }
        func sleep(for duration: Duration) async throws {
            // A stream for each save: one that got its answer cancels its wait, which ends the stream for good.
            let (ends, waiting) = AsyncStream<Void>.makeStream()
            state.withLock { state in
                state.asked.append(duration)
                if state.ended > 0 {
                    state.ended -= 1
                    waiting.yield()
                } else {
                    state.waiting = waiting
                }
            }
            for await _ in ends { return }
            throw CancellationError()
        }
    }

    private let server = Server()
    private let gate = Gate()
    private let store = InMemoryQuickAddDraftStore()
    private let repository = FixtureRepository(
        projects: [garden, garage], calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
    private let projects: ProjectsModel

    init() async throws {
        projects = ProjectsModel(repository: repository, status: StatusModel(repository: repository))
        projects.apply(try await repository.currentProjects())
    }

    /// - Parameter limit: `nil` for the app's own limit, in real time. On a busy Mac that can be over before an answer
    ///   that the test gives at once, so a test that needs what the server says has a ``Limit``.
    private func quickAdd(
        in context: QuickAddContext = .inbox, relaunching draft: QuickAddDraft? = nil,
        mode: QuickAddRecognitionMode = .automatic,
        isOnDevice: Bool = false, isEnabled: Bool = true, interval: Duration = .zero, limit: Limit? = nil
    ) -> QuickAddModel {
        let (server, now) = (server, { @Sendable in Fixtures.referenceDate })
        let device = LocalQuickAddParser(
            calendar: Fixtures.referenceCalendar, now: now, projects: { [Self.garden, Self.garage] })
        let asking = LocalFirstQuickAddParser(
            local: device,
            server: ServerQuickAddParser(calendar: Fixtures.referenceCalendar, now: now) { line, _, _ in
                try await server.answer(line)
            }, mode: { server.mode ?? mode })
        let add = QuickAddModel(
            repository: repository, projects: projects,
            store: draft.map { InMemoryQuickAddDraftStore(draft: $0) } ?? store,
            parsing: isOnDevice ? device : Asking(base: asking, gate: gate), recognitionEnabled: { isEnabled },
            // Typing never pauses long enough: a line is read by `parseNow()` or a save.
            parseDelay: .seconds(3_600), serverInterval: interval,
            sleep: { duration in
                if let limit { try await limit.sleep(for: duration) } else { try await Task.sleep(for: duration) }
            }, calendar: Fixtures.referenceCalendar, now: now)
        add.present(in: context)
        return add
    }

    private var saved: [TaskItem] { get async { await repository.allTasks() } }

    /// Add keeps the text and says that the project is unavailable.
    private func expectKept(
        _ add: QuickAddModel, _ note: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        let line = add.title
        #expect(await add.save() == false, note, sourceLocation: sourceLocation)
        #expect(add.failure == .projectUnavailable && add.title == line, note, sourceLocation: sourceLocation)
        #expect(add.projectID == QuickAddModel.untoldProject, note, sourceLocation: sourceLocation)
        #expect(add.projectName == nil && add.isPresented, note, sourceLocation: sourceLocation)
        #expect(add.lastSaved == nil, "Nothing says that it was added", sourceLocation: sourceLocation)
        #expect(await saved.isEmpty, note, sourceLocation: sourceLocation)
    }

    private func expectSaved(
        _ add: QuickAddModel, _ title: String, in project: ProjectID?, _ note: Comment? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        #expect(await add.save(), note, sourceLocation: sourceLocation)
        let tasks = await saved
        #expect(tasks.map(\.title) == [title], note, sourceLocation: sourceLocation)
        #expect(tasks.map(\.projectID) == [project], note, sourceLocation: sourceLocation)
        #expect(await add.save() == false, note, sourceLocation: sourceLocation)
    }

    /// When Add is pressed.
    enum Moment: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case beforeThePause = "before typing paused"
        case whileAsked = "while the server is asked"
        var testDescription: String { rawValue }
    }

    // MARK: - The answer comes in time

    @Test(
        "Add waits for the answer to one request, and keeps a project only the server knows",
        arguments: Moment.allCases)
    func serverOnly(_ moment: Moment) async throws {
        for context in [QuickAddContext.inbox, .project("garden")] {
            server.knows("#Attic", as: "attic")
            gate.shut()
            let asked = server.asked.count
            let limit = Limit()
            let add = quickAdd(in: context, limit: limit)
            add.title = "Call Ann #Attic"
            let reading = moment == .whileAsked ? Task { await add.parseNow() } : nil
            if reading != nil { #expect(await eventually { server.asked.count == asked + 1 }) }
            let saving = Task { await add.save() }
            #expect(await eventually { add.isSaving && server.asked.count == asked + 1 })
            #expect(await staysTrue { add.isSaving })
            // A double click, or Return pressed again.
            #expect(await add.save() == false && add.isSaving)
            #expect(await saved.isEmpty)
            gate.open()

            #expect(await saving.value == false)
            await reading?.value
            #expect(add.failure == .projectUnavailable && add.title == "Call Ann #Attic")
            await expectKept(add, "\(context)")
            #expect(server.asked.count == asked + 1, "Add asked nothing that was answered or on its way")
            #expect(limit.asked.count == 1)
            add.title = ""
            add.invalidate()
        }
    }

    @Test("Words that the server doesn't know either are text, as after a pause", arguments: Moment.allCases)
    func unmatched(_ moment: Moment) async throws {
        gate.shut()
        let add = quickAdd(limit: Limit())
        add.title = "Call Ann #errands"
        let reading = moment == .whileAsked ? Task { await add.parseNow() } : nil
        if reading != nil { #expect(await eventually { server.asked.count == 1 }) }
        let saving = Task { await add.save() }
        #expect(await eventually { add.isSaving && server.asked.count == 1 })
        #expect(await add.save() == false, "Pressed twice")
        gate.open()
        #expect(await saving.value)
        await reading?.value
        #expect(await saved.map(\.title) == ["Call Ann #errands"])
        #expect(await saved.map(\.projectID) == [nil])
        #expect(server.asked.count == 1)
    }

    @Test("Words that only the server reads as a project of this device go there")
    func serverWords() async {
        server.knows("#crew", as: "garden")
        let add = quickAdd(limit: Limit())
        add.title = "Call Ann #crew tomorrow"
        await expectSaved(add, "Call Ann", in: "garden")
        #expect(await saved.first?.due != nil, "The device's own reading is kept beside the answer")
    }

    /// Without the answer they would go to Garden.
    @Test(
        "A short name, and a name that goes on, can be a project only the server knows",
        arguments: ["#Gard", "#Gar", "#Garden Shed"])
    func couldBeAnother(words: String) async {
        server.knows(words, as: "shed")
        let add = quickAdd(limit: Limit())
        add.title = "Call Ann \(words)"
        await expectKept(add)
        #expect(server.asked.count == 1)

        // Typed again and saved at once: the server has said it.
        server.set(offline: true)
        for rest in ["", ", tomorrow"] {
            add.title = "Call Ann"
            add.title = "Call Ann \(words)\(rest)"
            await expectKept(add, "\(rest)")
        }
        #expect(server.asked.count == 1)
    }

    @Test("The device's reading of a name that goes on gives way to the answer, also after a pause")
    func readAsAnother() async {
        server.knows("#Garden Shed", as: "shed")
        gate.shut()
        let add = quickAdd()
        add.title = "Call Ann #Garden Shed"
        let reading = Task { await add.parseNow() }
        #expect(await eventually { add.projectID == "garden" && server.asked.count == 1 })
        gate.open()
        await reading.value
        await expectKept(add)
    }

    @Test("What is typed while Add waits is read as well, within the time of the same save", arguments: [false, true])
    func typedOn(isAnswered: Bool) async throws {
        server.knows("#Attic", as: "attic")
        gate.shut()
        let limit = Limit()
        let add = quickAdd(limit: limit)
        add.title = "Call Ann #crew"
        let saving = Task { await add.save() }
        #expect(await eventually { server.asked == ["Call Ann #crew"] })
        add.title = "Call Ann #Attic"
        #expect(await eventually { server.asked == ["Call Ann #crew", "Call Ann #Attic"] })
        if isAnswered { gate.open() } else { limit.end() }
        #expect(await saving.value == false)
        #expect(add.failure == .projectUnavailable && add.title == "Call Ann #Attic")
        #expect(await saved.isEmpty)
        // The app's limit, less what the save had taken by then, and one for both lines.
        #expect(limit.asked.count == 1)
        #expect(limit.asked.allSatisfy { $0 > .seconds(-60) && $0 < .seconds(3) })
        gate.open()
    }

    /// The real limit. An answer that never comes, and a request that doesn't end when it is cancelled.
    @Test("Add gives up on the server after three seconds")
    func realLimit() async {
        gate.shut()
        defer { gate.open() }
        #expect(QuickAddModel.serverWait == .seconds(3))
        let add = quickAdd()
        add.title = "Call Ann #Attic"
        let start = ContinuousClock.now
        await expectKept(add)
        #expect(start.duration(to: .now) >= .milliseconds(2_900))
        #expect(server.asked.count == 1)
    }

    // MARK: - There is no answer

    /// A line, and where it goes while the server can't be reached.
    struct Line: Sendable, CustomTestStringConvertible {
        var text: String
        var title: String
        var project: ProjectID?
        /// How often the server is asked first.
        var asks = 1
        var testDescription: String { text }
    }

    @Test(
        "Offline, what the device can tell is saved as before",
        arguments: [
            Line(text: "Call Ann", title: "Call Ann", asks: 0),
            Line(text: "Call Ann #Garden", title: "Call Ann", project: "garden", asks: 0),
            Line(text: "Call Ann #Garden tomorrow p2", title: "Call Ann", project: "garden", asks: 0),
            Line(text: "Call Ann #Gard", title: "Call Ann", project: "garden"),
            Line(text: "#Garden call Ann", title: "call Ann", project: "garden"),
            // It names a project of this device beside the unknown one.
            Line(text: "Call Ann #Garden #nowhere", title: "Call Ann #nowhere", project: "garden"),
            // Tickets, and words that are never read.
            Line(text: "Fix #4711", title: "Fix #4711"),
            Line(text: "Fix #12-34 and #7", title: "Fix #12-34 and #7"),
            Line(text: "Fix # 5", title: "Fix # 5", asks: 0),
            Line(text: "Write \"#Attic\" on it", title: "Write \"#Attic\" on it", asks: 0),
            Line(text: "Read https://example.com/a#Attic", title: "Read https://example.com/a#Attic", asks: 0),
        ])
    func offline(line: Line) async {
        server.set(offline: true)
        for pauses in [false, true] {
            let before = server.asked.count
            let add = quickAdd(limit: Limit())
            add.title = line.text
            if pauses { await add.parseNow() }
            let count = server.asked.count
            #expect(await add.save(), "after a pause: \(pauses)")
            let task = add.lastSaved?.task
            #expect(task?.title == line.title && task?.projectID == line.project, "after a pause: \(pauses)")
            #expect(server.asked.count == (pauses ? count : before) + line.asks)
        }
    }

    enum Silence: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case offline, late
        var testDescription: String { rawValue }
    }

    @Test(
        "Without an answer a word that could be a project keeps the text, for a limited time each",
        arguments: Silence.allCases, Moment.allCases)
    func unanswered(_ silence: Silence, _ moment: Moment) async throws {
        for context in [QuickAddContext.inbox, .project("garden")] {
            server.knows("#Attic", as: "attic")
            if silence == .offline { server.set(offline: true) } else { gate.shut() }
            let asked = server.asked.count
            let limit = Limit()
            let add = quickAdd(in: context, limit: limit)
            add.title = "Call Ann #Attic tomorrow"
            let reading = moment == .whileAsked ? Task { await add.parseNow() } : nil
            if reading != nil { #expect(await eventually { server.asked.count == asked + 1 }) }

            for _ in 1...2 {
                if silence == .late { limit.end() }
                await expectKept(add, "\(context)")
                #expect(store.load()?.title == add.title)
            }
            // The answer comes at last. It saves nothing by itself.
            server.set(offline: false)
            gate.open()
            await reading?.value
            #expect(await staysTrue { !add.isSaving && add.isPresented })
            #expect(await saved.isEmpty && add.title == "Call Ann #Attic tomorrow")
            add.title = ""
            add.invalidate()
        }
    }

    /// What the user does after Add gave up, while the answer is still on its way.
    enum Change: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case text = "the text"
        case project = "another project"
        case inbox = "the Inbox"
        case account = "another account"
        var testDescription: String { rawValue }
    }

    @Test("An answer that comes after something else was chosen changes and saves nothing", arguments: Change.allCases)
    func answeredAfterChange(_ change: Change) async throws {
        for giveUp in [true, false] {
            server.knows("#crew", as: "garden")
            gate.shut()
            let limit = Limit()
            let add = quickAdd(limit: limit)
            add.title = "Call Ann #crew"
            let asked = server.asked.count
            let reading = Task { await add.parseNow() }
            #expect(await eventually { server.asked.count == asked + 1 })
            // Or the user changes it while Add waits. The session of an account that is left ends then.
            let saving = Task { await add.save() }
            #expect(await eventually { limit.asked.count == 1 })
            if giveUp {
                limit.end()
                #expect(await saving.value == false)
            }
            switch change {
            case .text: add.title = "Call Ann"
            case .project: add.projectID = "garage"
            case .inbox: add.projectID = nil
            case .account: add.invalidate()
            }
            let (title, project) = (add.title, add.projectID)
            if !giveUp, change != .text { limit.end() }
            let isSaved = await saving.value
            gate.open()
            await reading.value

            #expect(await staysTrue { !add.isSaving })
            if giveUp || change == .account {
                #expect(!isSaved && add.title == title && add.projectID == project, "gave up: \(giveUp)")
                #expect(await saved.isEmpty)
                #expect(store.load()?.title == title, "The draft is still there")
            } else {
                // Add was pressed for it, and it needs no answer any more.
                #expect(isSaved && add.lastSaved?.task.title == title)
                #expect(add.lastSaved?.task.projectID == (change == .project ? "garage" : nil))
                #expect(await saved.count == 1)
            }
            #expect(server.asked.count == asked + 1)
            store.save(nil)
        }
    }

    @Test("A save that is cancelled while it waits keeps the draft")
    func cancelled() async {
        gate.shut()
        let add = quickAdd(limit: Limit())
        add.title = "Call Ann #Attic"
        let saving = Task { await add.save() }
        #expect(await eventually { server.asked.count == 1 })
        saving.cancel()
        #expect(await saving.value == false)
        gate.open()
        #expect(await staysTrue { !add.isSaving })
        #expect(add.title == "Call Ann #Attic" && add.failure == nil && add.isPresented)
        #expect(store.load()?.title == "Call Ann #Attic")
        #expect(await saved.isEmpty)
    }

    /// Until December 2026 it was saved as text at once, also with server recognition on.
    @Test("A name that fits several projects here can be one that only the server knows")
    func ambiguous() async {
        let line = "Mail anna.p2@example.com #Gar"
        server.knows("#Gar", as: "gar")
        server.set(offline: true)
        var add = quickAdd(limit: Limit())
        add.title = line
        await expectKept(add)
        server.set(offline: false)
        await expectKept(add, "The server has a project of that name")
        add.title = ""

        // Nobody has one, or nobody is asked: text, as before.
        server.knows("#Gar", as: nil)
        for mode in [QuickAddRecognitionMode.automatic, .onDevice] {
            let asked = server.asked.count
            add = quickAdd(mode: mode, limit: Limit())
            add.title = line
            #expect(await add.save())
            #expect(add.lastSaved?.task.title == line && add.lastSaved?.task.projectID == nil)
            #expect(server.asked.count == asked + (mode == .automatic ? 1 : 0))
        }
    }

    @Test("Once the server answered, Add goes on: the words are text, or a project")
    func answeredLater() async throws {
        server.set(offline: true)
        let add = quickAdd(limit: Limit())
        add.title = "Call Ann #errands"
        await expectKept(add)
        server.set(offline: false)
        await expectSaved(add, "Call Ann #errands", in: nil)

        server.set(offline: true)
        add.present(in: .inbox)
        add.title = "Call Bob #crew"
        #expect(await add.save() == false)
        server.set(offline: false)
        server.knows("#crew", as: "garden")
        // Read at the next pause, not by Add.
        await add.parseNow()
        #expect(add.projectID == "garden" && add.isRecognised(.project))
        #expect(await add.save())
        #expect(add.lastSaved?.task.projectID == "garden" && add.lastSaved?.task.title == "Call Bob")
    }

    /// ``QuickAddConfirmedProjectTests`` has the words that waited for something else before.
    @Test(
        "However often the answer was missing, new words are text once it names no project",
        arguments: Silence.allCases,
        [["Call Ann #errands", "Call Ann #errands"], ["Call Ann #errands", "#later Call Ann #errands soon"]])
    func answeredAfterSeveral(_ silence: Silence, lines: [String]) async {
        for pauses in [false, true] {
            if silence == .offline { server.set(offline: true) } else { gate.shut() }
            let limit = Limit()
            let add = quickAdd(limit: limit)
            for line in lines {
                add.title = line
                if silence == .late { limit.end() }
                await expectKept(add, "after a pause: \(pauses)")
            }
            server.set(offline: false)
            gate.open()
            if pauses { await add.parseNow() }
            #expect(await add.save(), "after a pause: \(pauses)")
            #expect(add.lastSaved?.task.title == lines.last && add.lastSaved?.task.projectID == nil)
            #expect(await saved.count == 1)
            #expect(await add.undoLastSave())
        }
    }

    /// Until December 2026 Garden took the text then, and the user had done nothing.
    @Test(
        "A project behind words that began to wait takes the text only once the user names it",
        arguments: [false, true])
    func behindWaiting(isOpenedAgain: Bool) async throws {
        for pauses in [false, true] {
            let note: Comment = "after a pause: \(pauses)"
            let line = "Call Ann #Attic #Garden"
            server.knows("#Garden", as: nil)
            server.knows("#Attic", as: "attic")
            var add = quickAdd(limit: Limit())
            add.title = line
            await expectKept(add, note)
            // Attic is gone there, and Garden is the first name that the server has a project for.
            server.knows("#Attic", as: nil)
            server.knows("#Garden", as: "garden")
            if isOpenedAgain {
                let draft = try JSONDecoder().decode(QuickAddDraft.self, from: JSONEncoder().encode(add.draft))
                add.invalidate()
                add = quickAdd(relaunching: draft, limit: Limit())
            }
            for title in [line, "Please: " + line, line] {
                add.title = title
                if pauses { await add.parseNow() }
                for _ in 1...2 { await expectKept(add, note) }
            }

            add.title = "Call Ann #Attic"
            add.title = line
            await add.parseNow()
            #expect(add.projectID == "garden" && add.isRecognised(.project), note)
            #expect(await add.save(), note)
            #expect(add.lastSaved?.task.title == "Call Ann #Attic", note)
            #expect(add.lastSaved?.task.projectID == "garden", note)
            #expect(await add.undoLastSave())
        }
    }

    /// What comes between "#Garage" and its deletion.
    enum Between: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case atOnce = "Add at once"
        case pauses = "typing pauses"
        case offline = "the device goes offline"
        case relaunched = "the app ends"
        case unnoted = "the app ends, and the draft doesn't say what was there before"
        var testDescription: String { rawValue }
    }

    /// The names begin alike, so the change of the line alone doesn't tell whose letters are new.
    private nonisolated static let besideWaiting = ["#Attic #Garage #Garden", "#Garage #Attic #Garden"]

    private func opensAgain(_ add: inout QuickAddModel, isNoted: Bool = true) throws {
        var draft = try JSONDecoder().decode(QuickAddDraft.self, from: JSONEncoder().encode(add.draft))
        if !isNoted { draft.typedBeforeWait = nil }
        let project = add.projectID
        add.invalidate()
        add = quickAdd(relaunching: draft, limit: Limit())
        #expect(add.projectID == project)
    }

    /// The line is the same as before then. Until December 2026 Garden took the text, and nobody had typed it again.
    @Test(
        "Nor does it once a project typed beside those words is deleted again", arguments: besideWaiting,
        Between.allCases)
    func behindWaitingAgain(words: String, _ between: Between) async throws {
        let line = "Call Ann #Attic #Garden"
        server.knows("#Attic", as: "attic")
        var add = quickAdd(limit: Limit())
        add.title = line
        await expectKept(add)
        // Attic is gone there. The server names the first project that it has.
        server.knows("#Attic", as: nil)
        for time in 1...2 {
            let note: Comment = "time \(time)"
            server.knows("#Garden", as: nil)
            server.knows("#Garage", as: "garage")
            add.title = "Call Ann " + words
            await add.parseNow()
            #expect(add.projectID == "garage" && add.savedTitle == line, note)
            if between == .relaunched || between == .unnoted {
                try opensAgain(&add, isNoted: between == .relaunched)
            }
            server.knows("#Garage", as: nil)
            server.knows("#Garden", as: "garden")
            server.set(offline: between == .offline)
            add.title = line
            if between == .pauses { await add.parseNow() }
            for _ in 1...2 { await expectKept(add, note) }
            server.set(offline: false)
            await add.parseNow()
            await expectKept(add, "read once more, \(note)")
        }
        add.title = "Call Ann #Attic"
        add.title = line
        await add.parseNow()
        await expectSaved(add, "Call Ann #Attic", in: "garden")
    }

    @Test(
        "A project named since the others wait takes the text, also once the one beside it is deleted",
        arguments: besideWaiting, [false, true])
    func namedSinceWaiting(words: String, isOpenedAgain: Bool) async throws {
        for start in ["Call Ann #Attic", "Call Ann #Attic #Garden"] {
            let note: Comment = "\(start)"
            server.knows("#Attic", as: "attic")
            server.knows("#Garden", as: nil)
            var add = quickAdd(limit: Limit())
            add.title = start
            await expectKept(add, note)
            server.knows("#Attic", as: nil)
            server.knows("#Garage", as: "garage")
            add.title = "Call Ann #Attic"
            add.title = "Call Ann " + words
            await add.parseNow()
            #expect(add.projectID == "garage", note)
            if isOpenedAgain { try opensAgain(&add) }

            server.knows("#Garage", as: nil)
            server.knows("#Garden", as: "garden")
            add.title = "Call Ann #Attic #Garden"
            await add.parseNow()
            #expect(add.projectID == "garden" && add.isRecognised(.project), note)
            #expect(await add.save(), note)
            #expect(add.lastSaved?.task.title == "Call Ann #Attic", note)
            #expect(add.lastSaved?.task.projectID == "garden", note)
            #expect(await add.undoLastSave())
        }
    }

    enum WayOut: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case inbox = "the Inbox"
        case project = "a project"
        case quotes = "quotes around it"
        case deleted = "the word deleted"
        var testDescription: String { rawValue }
    }

    @Test("Offline the user can still decide", arguments: WayOut.allCases)
    func decided(_ wayOut: WayOut) async throws {
        server.set(offline: true)
        for typesOn in [false, true] {
            let add = quickAdd(in: .project("garden"), limit: Limit())
            add.title = "Call Ann #Attic"
            #expect(await add.save() == false)
            let asked = server.asked.count
            var title = "Call Ann #Attic"
            switch wayOut {
            case .inbox: add.shownProject = nil
            case .project: add.shownProject = try #require(add.projectOptions.first { $0.id == "garden" }).shown
            case .quotes:
                title = "Call Ann \"#Attic\""
                add.title = title
            case .deleted:
                title = "Call Ann"
                add.title = title
            }
            if typesOn { add.title += " tomorrow" }
            #expect(await add.save(), "typed on: \(typesOn)")
            let task = add.lastSaved?.task
            #expect(task?.title == title && task?.projectID == (wayOut == .inbox ? nil : "garden"))
            #expect(server.asked.count == asked, "What the user decided isn't asked")
        }
    }

    @Test("Opened again, the draft still waits, until the word is typed again")
    func relaunched() async throws {
        server.set(offline: true)
        var add = quickAdd()
        add.title = "Call Ann #errands"
        await expectKept(add)
        let draft = try JSONDecoder().decode(QuickAddDraft.self, from: JSONEncoder().encode(add.draft))
        add.invalidate()
        server.set(offline: false)
        add = quickAdd(relaunching: draft, limit: Limit())
        #expect(add.title == "Call Ann #errands")
        await expectKept(add)
        add.title = "Call Ann"
        add.title = "Call Ann #errands"
        await expectSaved(add, "Call Ann #errands", in: nil)
    }

    @Test("Add keeps to one request in each interval")
    func paced() async {
        let limit = Limit()
        limit.end()
        let add = quickAdd(interval: .seconds(3_600), limit: limit)
        add.title = "Call Ann #errands"
        await add.parseNow()
        #expect(server.asked.count == 1)
        let asked = add.lastParseStart
        #expect(asked != nil)
        add.title = "Call Ann #home"
        await expectKept(add)
        #expect(server.asked.count == 1)
        #expect(add.lastParseStart == asked, "A request that was not sent doesn't put off the next one")
    }

    // MARK: - No answer, and a project of this device beside the word or in it

    /// ``garden`` is named in each, but the server could take another project. "#Gar" fits two here.
    private nonisolated static let doubtful = [
        "Call Ann #Attic #Garden", "Call Ann #Attic, #Garden tomorrow", "Call Ann #Attic. #Garden",
        "Call Ann #Gar #Garden", "#Attic call Ann #Garden", "Fix #4711 #Attic #Garden", "Call Ann #Attic #Gard",
        "Call Ann #Garden&Shed", "Call Ann #Garden&Shed.", "Call Ann #Garden's", "Call Ann #Garden.Shed tomorrow",
        "Call Ann #Garden++", "Call Ann #Garden🌱",
    ]

    /// Until December 2026 it went to Garden.
    @Test(
        "Without an answer, a project of this device doesn't take what could be meant for another one",
        arguments: doubtful, Silence.allCases)
    func inDoubt(line: String, _ silence: Silence) async {
        for moment in Moment.allCases {
            if silence == .offline { server.set(offline: true) } else { gate.shut() }
            let limit = Limit()
            let asked = server.asked.count
            // Offline the request ends by itself.
            let add = quickAdd(limit: limit)
            add.title = line
            let reading = moment == .whileAsked ? Task { await add.parseNow() } : nil
            if reading != nil { #expect(await eventually { server.asked.count == asked + 1 }) }
            for title in [line, "Please: " + line] {
                add.title = title
                if silence == .late { limit.end() }
                await expectKept(add, "\(moment)")
                #expect(store.load()?.title == title)
            }
            // The answer comes at last, and changes and saves nothing by itself.
            server.set(offline: false)
            gate.open()
            await reading?.value
            #expect(await staysTrue { !add.isSaving && add.isPresented && add.failure == .projectUnavailable })
            #expect(await saved.isEmpty && add.title == "Please: " + line)

            // Nobody has another project: Garden, now that the server says so.
            #expect(await add.save(), "\(moment)")
            #expect(add.lastSaved?.task.projectID == "garden", "\(moment)")
            #expect(await add.undoLastSave())
        }
    }

    @Test(
        "Without an answer, a mark behind the name, more words and a number leave it the project of this device",
        arguments: [
            Line(text: "Call Ann #Garden.", title: "Call Ann .", project: "garden", asks: 0),
            Line(text: "Call Ann #Garden!", title: "Call Ann !", project: "garden", asks: 0),
            Line(text: "Call Ann #Garden, tomorrow", title: "Call Ann ,", project: "garden", asks: 0),
            Line(text: "Call Ann (#Garden)", title: "Call Ann ()", project: "garden", asks: 0),
            Line(text: "Call Ann #Garden…", title: "Call Ann …", project: "garden"),
            Line(text: "Call Ann #Garden”", title: "Call Ann ”", project: "garden"),
            Line(text: "Call Ann #Garden]", title: "Call Ann ]", project: "garden"),
            Line(text: "Call Ann #Garden؟", title: "Call Ann ؟", project: "garden"),
            // No space follows the mark in Chinese and Japanese.
            Line(text: "#Garden，买花", title: "，买花", project: "garden"),
            Line(text: "#Garden、花を買う。", title: "、花を買う。", project: "garden"),
            Line(text: "Call Ann #Garden Shed", title: "Call Ann Shed", project: "garden"),
            Line(text: "Call Ann #Garden & Shed", title: "Call Ann & Shed", project: "garden", asks: 0),
            Line(text: "Call Ann #Garden #Attic", title: "Call Ann #Attic", project: "garden"),
            Line(text: "Fix #4711 #Garden", title: "Fix #4711", project: "garden"),
            Line(text: "Write \"#Attic\" #Garden", title: "Write \"#Attic\"", project: "garden", asks: 0),
        ])
    func notInDoubt(line: Line) async {
        await offline(line: line)
    }

    @Test("What is typed while Add waits decides, not the line that was asked about", arguments: [false, true])
    func correctedWhileWaiting(isInDoubtFirst: Bool) async {
        gate.shut()
        defer { gate.open() }
        for doubtful in ["Call Ann #Attic #Garden", "Call Ann #Garden&Shed"] {
            // "#Gard" is asked about, too, and is Garden without an answer.
            let lines = isInDoubtFirst ? [doubtful, "Call Ann #Garden"] : ["Call Ann #Gard", doubtful]
            let limit = Limit()
            let asked = server.asked.count
            let add = quickAdd(limit: limit)
            add.title = lines[0]
            let saving = Task { await add.save() }
            #expect(await eventually { server.asked.count == asked + 1 })
            add.title = lines[1]
            limit.end()
            #expect(await saving.value == isInDoubtFirst, "\(doubtful)")
            if isInDoubtFirst {
                #expect(add.lastSaved?.task.title == "Call Ann" && add.lastSaved?.task.projectID == "garden")
                #expect(await add.undoLastSave())
            } else {
                #expect(add.failure == .projectUnavailable && add.title == doubtful)
                add.title = ""
                add.invalidate()
            }
            #expect(await saved.isEmpty)
        }
    }

    @Test("The next task with the same words waits as well")
    func nextTask() async {
        server.set(offline: true)
        let add = quickAdd()
        for line in ["Call Ann #Attic #Garden", "Call Ann #Garden&Shed"] {
            for _ in 1...2 {
                add.present(in: .inbox)
                add.title = line
                await expectKept(add)
                add.shownProject = nil
                #expect(await add.save())
                #expect(add.lastSaved?.task.title == line && add.lastSaved?.task.projectID == nil)
                #expect(await add.undoLastSave())
            }
        }
    }

    /// The device can't read "#crew". The server did, before "#Garage" was there. Now it would take that one.
    @Test("A project typed in front of a word that only the server reads is asked about, and waits without an answer")
    func typedInFront() async {
        server.knows("#crew", as: "garden")
        let add = quickAdd(limit: Limit())
        add.title = "Call Ann #crew"
        await add.parseNow()
        #expect(add.projectID == "garden")
        server.set(offline: true)
        add.title = "Call Bob #crew"
        await add.parseNow()
        #expect(add.projectID == "garden", "Still what the server said")
        add.title = "Call Bob #Garage #crew"
        await expectKept(add)
        server.set(offline: false)
        server.knows("#crew", as: nil)
        server.knows("#Garage", as: "garage")
        await expectSaved(add, "Call Bob #crew", in: "garage")
    }

    // MARK: - Nobody is asked

    /// An encrypted account and the demo have only the device's parser.
    enum Local: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case mode = "server recognition off"
        case parser = "no server to ask"
        case recognition = "recognition off"
        var testDescription: String { rawValue }
    }

    @Test("Without server recognition an unknown name is text at once, and nobody is asked", arguments: Local.allCases)
    func local(_ local: Local) async {
        server.knows("#Attic", as: "attic")
        gate.shut()
        for pauses in [false, true] {
            let add = quickAdd(
                mode: local == .mode ? .onDevice : .automatic, isOnDevice: local == .parser,
                isEnabled: local != .recognition)
            add.title = "Call Ann #Attic"
            if pauses { await add.parseNow() }
            #expect(await add.save())
            #expect(add.lastSaved?.task.title == "Call Ann #Attic" && add.lastSaved?.task.projectID == nil)
        }
        #expect(server.asked.isEmpty)
    }

    @Test("Without server recognition the project of this device takes such a line at once", arguments: Local.allCases)
    func localInDoubt(_ local: Local) async {
        gate.shut()
        for line in Self.doubtful {
            for pauses in [false, true] {
                let add = quickAdd(
                    mode: local == .mode ? .onDevice : .automatic, isOnDevice: local == .parser,
                    isEnabled: local != .recognition)
                add.title = line
                if pauses { await add.parseNow() }
                #expect(await add.save(), "\(line)")
                #expect(add.lastSaved?.task.projectID == (local == .recognition ? nil : "garden"), "\(line)")
            }
        }
        #expect(server.asked.isEmpty)
    }

    @Test("What only this device had read is asked about once server recognition is on")
    func switchedOn() async {
        server.knows("#Garden Shed", as: "shed")
        server.set(mode: .onDevice)
        let add = quickAdd(limit: Limit())
        add.title = "Call Ann #Garden Shed"
        await add.parseNow()
        #expect(add.projectID == "garden" && server.asked.isEmpty)

        server.set(mode: .automatic)
        add.recognitionPreferenceChanged()

        await expectKept(add)
        #expect(server.asked.count == 1)
    }

    @Test("Once server recognition is off, the device decides about a line that waited for the server")
    func switchedOff() async {
        server.set(offline: true)
        for line in ["Call Ann #Attic #Garden", "Call Ann #Garden&Shed"] {
            server.set(mode: .automatic)
            let add = quickAdd(limit: Limit())
            add.title = line
            await expectKept(add)
            let asked = server.asked.count

            server.set(mode: .onDevice)
            add.recognitionPreferenceChanged()

            #expect(await add.save(), "\(line)")
            #expect(add.lastSaved?.task.projectID == "garden", "\(line)")
            #expect(server.asked.count == asked)
            #expect(await add.undoLastSave())
        }
    }

    @Test("The app's parser says for every line whether it asks the server")
    func appParser() async throws {
        let mode = Mutex(QuickAddRecognitionMode.onDevice)
        let server = server
        let now = { @Sendable in Fixtures.referenceDate }
        let parser: any QuickAddStagedParsing = LocalFirstQuickAddParser(
            local: LocalQuickAddParser(calendar: Fixtures.referenceCalendar, now: now),
            server: ServerQuickAddParser(calendar: Fixtures.referenceCalendar, now: now) { line, _, _ in
                try await server.answer(line)
            }, mode: { mode.withLock { $0 } })
        for (choice, asks) in [(QuickAddRecognitionMode.onDevice, 0), (.automatic, 1), (.onDevice, 1)] {
            mode.withLock { $0 = choice }
            #expect(parser.asksServer == (choice == .automatic))
            _ = try await parser.refined("Call Ann #Attic", preview: nil)
            #expect(server.asked.count == asks)
        }
        // The demo, and an encrypted account, have no route to ask.
        #expect(!repository.supportsServerQuickAddParsing)
        #expect(!(QuickAddRecognition.parser(for: repository, mode: { .automatic }) is any QuickAddStagedParsing))
    }
}
