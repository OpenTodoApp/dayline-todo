import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// Speaking a note (issue #11): what is asked and when, and that Stop keeps the words while
/// Cancel drops them. No microphone: ``FakeMicrophone`` hears what the test says.
@Suite("Ramble recording", .timeLimit(.minutes(1)))
@MainActor
struct RambleRecordingTests {
    /// The ways to leave a recording without Stop.
    enum Leaving: CaseIterable {
        case cancel
        case background
        case close

        @MainActor
        func leave(_ model: RambleModel) {
            switch self {
            case .cancel: model.cancelRecording()
            case .background: model.pause()
            case .close: model.end()
            }
        }
    }

    private func ramble(
        _ microphone: FakeMicrophone, sleep: @escaping @Sendable (Duration) async throws -> Void = RambleTest.never
    ) async -> RambleModel {
        let repository = RambleTest.repository()
        let model = RambleModel(
            speech: microphone.speech, proposer: .linesOnly, repository: repository,
            undo: UndoCoordinator(repository: repository, toastDuration: .seconds(60)),
            now: { Fixtures.referenceDate }, calendars: .fixed(Fixtures.referenceCalendar), sleep: sleep)
        await model.load(preferred: [Locale(identifier: "de-DE")])
        return model
    }

    // MARK: Permission

    @Test("Opening asks for nothing; Start Recording asks before the microphone is on")
    func askFirst() async throws {
        let microphone = FakeMicrophone(permission: .undetermined)
        let model = await ramble(microphone)
        #expect(model.stage == .start)
        #expect(model.offersSpeech)
        #expect(model.language?.identifier == "de_DE")
        #expect(model.canRecord)
        #expect(microphone.calls.isEmpty)

        let run = try #require(model.record())
        #expect(await eventually { model.stage == .recording })
        #expect(microphone.calls == ["ask", "prepare", "start de_DE"])
        #expect(model.recordingStart == Fixtures.referenceDate)
        #expect(model.hasWork)
        model.cancelRecording()
        await run.value
    }

    @Test("Allowed only after the user left, nothing is prepared or recorded", arguments: Leaving.allCases)
    func allowedTooLate(way: Leaving) async throws {
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let microphone = FakeMicrophone(
            permission: .undetermined,
            // The system's question stays open when the task is cancelled.
            beforeAnswer: { await Task.detached { for await _ in gate { break } }.value })
        let model = await ramble(microphone)
        let run = try #require(model.record())
        #expect(await eventually { microphone.calls == ["ask"] })
        way.leave(model)
        #expect(model.stage == .start)
        open.finish()
        await run.value
        #expect(microphone.calls == ["ask"])
        #expect(model.stage == .start)
        #expect(model.speechProblem == nil)
        #expect(!model.hasWork)
    }

    @Test("Denied: nothing is recorded, typing works, and Settings can change it")
    func denied() async throws {
        let microphone = FakeMicrophone(permission: .undetermined, isAllowed: false)
        let model = await ramble(microphone)
        await model.record()?.value
        #expect(model.stage == .start)
        #expect(model.speechProblem == .permissionDenied)
        #expect(!model.canRecord)
        #expect(model.record() == nil)
        #expect(microphone.calls == ["ask"], "Asked once, never recorded")

        model.typeInstead()
        #expect(model.stage == .transcript)
        model.transcript = "Milch kaufen"
        #expect(model.canPropose)

        microphone.setPermission(.granted)
        model.readPermission()
        #expect(model.speechProblem == nil)
        #expect(model.canRecord)
    }

    @Test("Denied before: it says so at once and doesn't ask")
    func deniedBefore() async {
        let microphone = FakeMicrophone(permission: .denied)
        let model = await ramble(microphone)
        #expect(model.speechProblem == .permissionDenied)
        #expect(model.record() == nil)
        #expect(microphone.calls.isEmpty)
    }

    @Test("A device or language that can't be transcribed leaves typing")
    func unsupported() async {
        let microphone = FakeMicrophone(readiness: .unsupported)
        let model = await ramble(microphone)
        #expect(model.offersSpeech)
        #expect(!model.canRecord)
        #expect(model.record() == nil)

        let none = RambleModel(
            speech: .unavailable, proposer: .linesOnly, repository: RambleTest.repository(),
            undo: UndoCoordinator(repository: RambleTest.repository(), toastDuration: .seconds(60)))
        await none.load(preferred: [Locale(identifier: "de-DE")])
        #expect(!none.offersSpeech)
        #expect(none.speechProblem == nil, "No microphone is asked for, so none is denied")
        none.typeInstead()
        #expect(none.stage == .transcript)
    }

    // MARK: Stop and Cancel

    @Test("Stop keeps what was heard, the last guess too")
    func stop() async throws {
        let microphone = FakeMicrophone()
        let model = await ramble(microphone)
        let run = try #require(model.record())
        #expect(await eventually { model.stage == .recording })
        microphone.hear(.guess("Call"))
        microphone.hear(.final("Call Anna "))
        microphone.hear(.guess("tomorrow"))
        #expect(await eventually { model.guess == "tomorrow" })
        #expect(model.heard == "Call Anna ")
        model.stopRecording()
        await run.value
        #expect(model.stage == .transcript)
        #expect(model.transcript == "Call Anna tomorrow")
        #expect(model.speechProblem == nil)
        #expect(model.heard.isEmpty && model.guess.isEmpty)
        #expect(microphone.calls.last == "stop")
    }

    @Test("Cancel drops what was heard; the note from before stays")
    func cancel() async throws {
        let microphone = FakeMicrophone()
        let model = await ramble(microphone)
        model.typeInstead()
        model.transcript = "Milch kaufen"
        let run = try #require(model.record())
        #expect(await eventually { model.stage == .recording })
        microphone.hear(.final("Geheimnis"))
        #expect(await eventually { model.heard == "Geheimnis" })
        model.cancelRecording()
        #expect(model.stage == .transcript)
        #expect(model.heard.isEmpty)
        await run.value
        #expect(model.transcript == "Milch kaufen")
        #expect(await eventually { microphone.calls.last == "cancel" })
    }

    @Test("Recording more adds a line to the note")
    func recordMore() async throws {
        let microphone = FakeMicrophone()
        let model = await ramble(microphone)
        model.typeInstead()
        model.transcript = "Milch kaufen\n"
        let run = try #require(model.record())
        #expect(await eventually { model.stage == .recording })
        microphone.hear(.final("Anna anrufen"))
        #expect(await eventually { model.heard == "Anna anrufen" })
        model.stopRecording()
        await run.value
        #expect(model.transcript == "Milch kaufen\nAnna anrufen")
    }

    @Test(
        "Cancelled or closed while the last words are transcribed, none reach the note",
        arguments: [Leaving.cancel, .close])
    func leaveWhileFinishing(way: Leaving) async throws {
        let microphone = FakeMicrophone(ignoresStop: true)
        let model = await ramble(microphone)
        model.typeInstead()
        model.transcript = "Milch kaufen"
        let run = try #require(model.record())
        #expect(await eventually { model.stage == .recording })
        microphone.hear(.final("Geheimnis"))
        #expect(await eventually { model.heard == "Geheimnis" })
        model.stopRecording()
        #expect(model.stage == .finishing)
        #expect(await eventually { microphone.calls.last == "stop" })
        way.leave(model)
        microphone.hear(.final(" verraten"))
        await run.value
        #expect(model.stage == .transcript)
        #expect(model.transcript == "Milch kaufen")
        #expect(model.heard.isEmpty)
        #expect(await eventually { microphone.calls.last == "cancel" })
    }

    @Test("Left while it gets ready, the microphone never goes on", arguments: Leaving.allCases)
    func leaveWhilePreparing(way: Leaving) async throws {
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let microphone = FakeMicrophone(beforePrepare: { for await _ in gate { break } })
        let model = await ramble(microphone)
        let run = try #require(model.record())
        #expect(await eventually { microphone.calls == ["prepare"] })
        #expect(model.stage == .preparing)
        way.leave(model)
        #expect(model.stage == .start)
        open.yield()
        await run.value
        #expect(model.stage == .start)
        #expect(microphone.calls == ["prepare"])
        #expect(model.speechProblem == nil)
    }

    @Test("Cancelled while the microphone goes on, it goes off again")
    func cancelWhileStarting() async throws {
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let microphone = FakeMicrophone(
            // Ignores the cancellation, as the audio system may.
            beforeStart: { await Task.detached { for await _ in gate { break } }.value })
        let model = await ramble(microphone)
        let run = try #require(model.record())
        #expect(await eventually { microphone.calls.contains("start de_DE") })
        model.cancelRecording()
        open.yield()
        await run.value
        #expect(model.stage == .start)
        #expect(microphone.calls == ["prepare", "start de_DE", "cancel"])
    }

    @Test("Going to the background stops the recording and keeps the words")
    func pause() async throws {
        let microphone = FakeMicrophone()
        let model = await ramble(microphone)
        let run = try #require(model.record())
        #expect(await eventually { model.stage == .recording })
        microphone.hear(.final("Milch kaufen"))
        #expect(await eventually { !model.heard.isEmpty })
        model.pause()
        await run.value
        #expect(model.stage == .transcript)
        #expect(model.transcript == "Milch kaufen")
        #expect(microphone.calls.last == "stop")
        model.pause()
        #expect(model.stage == .transcript, "Nothing to stop")
    }

    @Test("Closing the sheet turns the microphone off")
    func end() async throws {
        let microphone = FakeMicrophone()
        let model = await ramble(microphone)
        let run = try #require(model.record())
        #expect(await eventually { model.stage == .recording })
        model.end()
        await run.value
        #expect(await eventually { microphone.calls.last == "cancel" })
        #expect(model.transcript.isEmpty)
    }

    // MARK: What goes wrong

    @Test("The transcriber ends normally before Stop, turning capture off and keeping the note")
    func endsWithoutStop() async throws {
        let microphone = FakeMicrophone()
        let model = await ramble(microphone)
        let run = try #require(model.record())
        try #require(await eventually { model.stage == .recording })
        microphone.hear(.final("Call Anna"))
        microphone.finish()
        await run.value
        #expect(microphone.calls == ["prepare", "start de_DE", "cancel"])
        #expect(model.stage == .transcript)
        #expect(model.transcript == "Call Anna")
        #expect(model.speechProblem == nil)
        #expect(model.canRecord)
    }

    @Test("A recording that breaks off keeps the words and says so")
    func breaksOff() async throws {
        let microphone = FakeMicrophone()
        let model = await ramble(microphone)
        let run = try #require(model.record())
        #expect(await eventually { model.stage == .recording })
        microphone.hear(.final("Anna anrufen"))
        microphone.breakOff()
        await run.value
        #expect(model.stage == .transcript)
        #expect(model.transcript == "Anna anrufen")
        #expect(model.speechProblem == .recordingFailed)
        #expect(microphone.calls.last == "cancel", "The microphone is off")
        #expect(model.canRecord, "It can be tried again")
    }

    @Test("Without a word it stays on the first page and says so")
    func nothingHeard() async throws {
        let microphone = FakeMicrophone()
        let model = await ramble(microphone)
        let run = try #require(model.record())
        #expect(await eventually { model.stage == .recording })
        model.stopRecording()
        await run.value
        #expect(model.stage == .start)
        #expect(model.speechProblem == .nothingHeard)
        #expect(model.canRecord)
        #expect(!model.hasWork)
    }

    @Test("Without the speech model or the microphone it can be tried again")
    func notStarted() async throws {
        let unprepared = await ramble(
            FakeMicrophone(readiness: .needsDownload, beforePrepare: { throw AppError.offline }))
        #expect(unprepared.readiness == .needsDownload)
        await unprepared.record()?.value
        #expect(unprepared.stage == .start)
        #expect(unprepared.speechProblem == .notPrepared)
        #expect(unprepared.canRecord)

        let silent = await ramble(FakeMicrophone(beforeStart: { throw AppError.offline }))
        await silent.record()?.value
        #expect(silent.stage == .start)
        #expect(silent.speechProblem == .recordingFailed)
        #expect(silent.canRecord)
    }

    @Test("A recording ends by itself after the longest time")
    func longestRecording() async throws {
        let microphone = FakeMicrophone()
        let limit = RambleModel.maximumRecording
        let model = await ramble(microphone) { duration in
            if duration != limit { try await RambleTest.never(duration) }
        }
        await model.record()?.value
        #expect(microphone.calls.contains("stop"))
        #expect(model.stage == .start)
    }

    @Test("Last words that never come don't hold up the note")
    func finishingTakesTooLong() async throws {
        let microphone = FakeMicrophone(ignoresStop: true)
        let limit = RambleModel.finishingTime
        let model = await ramble(microphone) { duration in
            if duration != limit { try await RambleTest.never(duration) }
        }
        let run = try #require(model.record())
        #expect(await eventually { model.stage == .recording })
        microphone.hear(.final("Anna anrufen"))
        #expect(await eventually { !model.heard.isEmpty })
        model.stopRecording()
        #expect(await eventually { model.stage == .transcript })
        #expect(model.transcript == "Anna anrufen")
        await run.value
        #expect(await eventually { microphone.calls.last == "cancel" })
    }
}

/// What the Ramble tests share.
enum RambleTest {
    /// Two English projects and a German one, nothing else.
    static func repository(workspaces: [Workspace] = []) -> FixtureRepository {
        FixtureRepository(
            projects: [
                Project(id: "garden", name: "Garden", position: 1),
                Project(id: "garten", name: "Garten", position: 2),
                Project(id: "website", name: "Website", position: 3, workspaceID: workspaces.last?.id),
            ],
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate }, workspaces: workspaces)
    }

    /// A limit that isn't reached: it ends only when it is cancelled.
    static let never: @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3_600)) }
}

/// A microphone and transcription that hear what a test says, and list what was asked of them.
final class FakeMicrophone: Sendable {
    private struct State {
        var permission: RambleSpeech.Permission
        var calls: [String] = []
        var words: AsyncThrowingStream<RambleSpeech.Update, any Error>.Continuation?
    }

    private let state: Mutex<State>
    private let isAllowed: Bool
    private let readiness: RambleSpeech.Readiness
    private let ignoresStop: Bool
    private let beforeAnswer: @Sendable () async -> Void
    private let beforePrepare: @Sendable () async throws -> Void
    private let beforeStart: @Sendable () async throws -> Void

    /// - Parameters:
    ///   - isAllowed: What the user answers when asked.
    ///   - ignoresStop: The words never end after Stop.
    ///   - beforeAnswer: Awaited while the system's question is open.
    init(
        permission: RambleSpeech.Permission = .granted, isAllowed: Bool = true,
        readiness: RambleSpeech.Readiness = .ready, ignoresStop: Bool = false,
        beforeAnswer: @escaping @Sendable () async -> Void = {},
        beforePrepare: @escaping @Sendable () async throws -> Void = {},
        beforeStart: @escaping @Sendable () async throws -> Void = {}
    ) {
        state = Mutex(State(permission: permission))
        self.isAllowed = isAllowed
        self.readiness = readiness
        self.ignoresStop = ignoresStop
        self.beforeAnswer = beforeAnswer
        self.beforePrepare = beforePrepare
        self.beforeStart = beforeStart
    }

    /// "ask", "prepare", "start de_DE", "stop" and "cancel", in the order they came.
    var calls: [String] { state.withLock { $0.calls } }

    func setPermission(_ permission: RambleSpeech.Permission) { state.withLock { $0.permission = permission } }

    func hear(_ update: RambleSpeech.Update) { _ = state.withLock { $0.words }?.yield(update) }

    func breakOff() { state.withLock { $0.words }?.finish(throwing: AppError.offline) }

    func finish() { state.withLock { $0.words }?.finish() }

    private func note(_ call: String) { state.withLock { $0.calls.append(call) } }

    var speech: RambleSpeech {
        RambleSpeech(
            languages: { ["en_US", "en_GB", "de_DE"].map { Locale(identifier: $0) } },
            readiness: { _ in self.readiness },
            permission: { self.state.withLock { $0.permission } },
            requestPermission: {
                self.note("ask")
                await self.beforeAnswer()
                self.setPermission(self.isAllowed ? .granted : .denied)
                return self.isAllowed
            },
            prepare: { _ in
                self.note("prepare")
                try await self.beforePrepare()
            },
            start: { language in
                self.note("start \(language.identifier)")
                try await self.beforeStart()
                let (updates, words) = AsyncThrowingStream.makeStream(
                    of: RambleSpeech.Update.self, throwing: (any Error).self)
                self.state.withLock { $0.words = words }
                return RambleSpeech.Recording(
                    updates: updates,
                    stop: {
                        self.note("stop")
                        if !self.ignoresStop { words.finish() }
                    },
                    cancel: {
                        self.note("cancel")
                        words.finish()
                    })
            })
    }
}
