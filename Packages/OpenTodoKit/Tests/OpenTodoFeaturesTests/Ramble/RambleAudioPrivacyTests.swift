import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// When the microphone may be on (issue #11): for one recording at a time, only while the app is
/// in front and only for the open account. No microphone: ``SharedMicrophone`` and
/// ``FakeMicrophone`` hear what the test says.
@Suite("Ramble audio privacy", .timeLimit(.minutes(1)))
@MainActor
struct RambleAudioPrivacyTests {
    private func ramble(
        _ speech: RambleSpeech, accountIsCurrent: @escaping @MainActor () -> Bool = { true },
        sleep: @escaping @Sendable (Duration) async throws -> Void = RambleTest.never
    ) async -> RambleModel {
        let repository = RambleTest.repository()
        let model = RambleModel(
            speech: speech, proposer: .linesOnly, repository: repository,
            undo: UndoCoordinator(repository: repository, toastDuration: .seconds(60)),
            accountIsCurrent: accountIsCurrent, now: { Fixtures.referenceDate },
            calendars: .fixed(Fixtures.referenceCalendar), sleep: sleep)
        await model.load(preferred: [Locale(identifier: "de-DE")])
        return model
    }

    // MARK: Cancelled, then started again

    @Test("Started again at once, a recording waits until the cancelled one's microphone is off")
    func cancelAndRestart() async throws {
        let microphone = SharedMicrophone()
        let model = await ramble(microphone.speech)
        let first = try #require(model.record())
        #expect(await eventually { model.stage == .recording })
        microphone.hear(.final("Geheimnis"), in: 0)
        #expect(await eventually { model.heard == "Geheimnis" })

        model.cancelRecording()
        let second = try #require(model.record())
        await first.value
        #expect(await staysTrue { model.stage == .preparing && microphone.starts == 1 })

        microphone.letGo()
        #expect(await eventually { model.stage == .recording })
        #expect(microphone.starts == 2)
        #expect(microphone.mostAtOnce == 1)
        #expect(model.heard.isEmpty)
        microphone.hear(.final("Milch kaufen"), in: 1)
        #expect(await eventually { model.heard == "Milch kaufen" })
        model.stopRecording()
        await second.value
        #expect(model.transcript == "Milch kaufen")
        #expect(await eventually { microphone.isOff })
    }

    @Test("Cancelled while the microphone goes on, it goes off before the next recording starts")
    func cancelWhileStartingAndRestart() async throws {
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        // Ignores the cancellation, as the audio system may.
        let microphone = SharedMicrophone(beforeFirstStart: { await Task.detached { for await _ in gate {} }.value })
        let model = await ramble(microphone.speech)
        let first = try #require(model.record())
        #expect(await eventually { microphone.starts == 1 })
        model.cancelRecording()
        let second = try #require(model.record())
        #expect(await staysTrue { model.stage == .preparing && microphone.starts == 1 })

        open.finish()
        #expect(await eventually { !microphone.isOff }, "The cancelled one goes on late")
        #expect(await staysTrue { model.stage == .preparing && microphone.starts == 1 })
        microphone.letGo()
        await first.value
        #expect(await eventually { model.stage == .recording })
        #expect(microphone.starts == 2)
        #expect(microphone.mostAtOnce == 1)
        model.end()
        await second.value
        #expect(await eventually { microphone.isOff })
    }

    @Test("Cancelled while it waits, a recording never starts, and the one after it does")
    func cancelWhileWaiting() async throws {
        let microphone = SharedMicrophone()
        let model = await ramble(microphone.speech)
        let first = try #require(model.record())
        #expect(await eventually { model.stage == .recording })
        model.cancelRecording()
        await first.value
        let second = try #require(model.record())
        #expect(await staysTrue { model.stage == .preparing && microphone.starts == 1 })
        model.cancelRecording()
        await second.value
        #expect(model.stage == .start)
        #expect(model.speechProblem == nil)

        let third = try #require(model.record())
        #expect(await staysTrue { model.stage == .preparing && microphone.starts == 1 })
        microphone.letGo()
        #expect(await eventually { model.stage == .recording })
        #expect(microphone.starts == 2)
        #expect(microphone.mostAtOnce == 1)
        model.end()
        await third.value
    }

    @Test("A microphone that doesn't go off keeps the next recording from starting, until it is")
    func neverOff() async throws {
        let microphone = SharedMicrophone()
        let isLate = Mutex(true)
        let limit = RambleModel.handoverTime
        let model = await ramble(
            microphone.speech,
            sleep: { duration in
                guard duration == limit, isLate.withLock({ $0 }) else { return try await RambleTest.never(duration) }
            })
        let first = try #require(model.record())
        #expect(await eventually { model.stage == .recording })
        model.cancelRecording()
        await first.value
        await model.record()?.value
        #expect(model.stage == .start)
        #expect(model.speechProblem == .recordingFailed)
        #expect(microphone.starts == 1)
        #expect(model.canRecord)

        isLate.withLock { $0 = false }
        microphone.letGo()
        let retry = try #require(model.record())
        #expect(await eventually { model.stage == .recording })
        #expect(microphone.starts == 2)
        #expect(microphone.mostAtOnce == 1)
        model.end()
        await retry.value
    }

    // MARK: Another sheet, window or account

    @Test("After the account changed, its microphone is off before the new account's goes on")
    func nextAccount() async throws {
        let microphone = SharedMicrophone()
        // The app has one microphone for every account.
        let speech = microphone.speech
        let old = await ramble(speech)
        let new = await ramble(speech)
        let first = try #require(old.record())
        #expect(await eventually { old.stage == .recording })
        microphone.hear(.final("Geheimnis"), in: 0)
        #expect(await eventually { old.heard == "Geheimnis" })

        old.end()
        let second = try #require(new.record())
        await first.value
        #expect(old.transcript.isEmpty)
        #expect(old.record() == nil, "A closed sheet doesn't record again")
        #expect(await staysTrue { new.stage == .preparing && microphone.starts == 1 })
        microphone.letGo()
        #expect(await eventually { new.stage == .recording })
        #expect(microphone.mostAtOnce == 1)
        #expect(new.heard.isEmpty)
        new.end()
        await second.value
    }

    @Test("Recording in another window stops the first one, which keeps its words")
    func anotherWindow() async throws {
        let microphone = SharedMicrophone()
        microphone.letGo()
        let speech = microphone.speech
        let one = await ramble(speech)
        let other = await ramble(speech)
        let first = try #require(one.record())
        #expect(await eventually { one.stage == .recording })
        microphone.hear(.final("Milch kaufen"), in: 0)
        #expect(await eventually { one.heard == "Milch kaufen" })

        let second = try #require(other.record())
        await first.value
        #expect(one.stage == .transcript)
        #expect(one.transcript == "Milch kaufen")
        #expect(one.speechProblem == nil)
        #expect(await eventually { other.stage == .recording })
        #expect(microphone.mostAtOnce == 1)
        other.end()
        await second.value
    }

    @Test("While the account closes, nothing starts to record")
    func accountCloses() async throws {
        let isOpen = Mutex(false)
        let microphone = FakeMicrophone()
        let closed = await ramble(microphone.speech, accountIsCurrent: { isOpen.withLock { $0 } })
        #expect(closed.record() == nil)
        #expect(closed.stage == .start)

        // It closes while the speech model is downloaded.
        isOpen.withLock { $0 = true }
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let slow = FakeMicrophone(beforePrepare: { for await _ in gate {} })
        let model = await ramble(slow.speech, accountIsCurrent: { isOpen.withLock { $0 } })
        let run = try #require(model.record())
        #expect(await eventually { slow.calls == ["prepare"] })
        isOpen.withLock { $0 = false }
        open.finish()
        await run.value
        #expect(model.stage == .start)
        #expect(slow.calls == ["prepare"])
        #expect(microphone.calls.isEmpty)
    }

    @Test("When the account closes while the microphone goes on, it goes off again")
    func accountClosesWhileStarting() async throws {
        let isOpen = Mutex(true)
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let microphone = FakeMicrophone(beforeStart: { for await _ in gate {} })
        let model = await ramble(microphone.speech, accountIsCurrent: { isOpen.withLock { $0 } })
        let run = try #require(model.record())
        #expect(await eventually { microphone.calls.contains("start de_DE") })
        isOpen.withLock { $0 = false }
        open.finish()
        await run.value
        #expect(model.stage == .start)
        #expect(await eventually { microphone.calls == ["prepare", "start de_DE", "cancel"] })
    }

    // MARK: The app in front

    @Test("Another app or the lock screen in front stops the recording and keeps the words")
    func leavesFront() async throws {
        let microphone = FakeMicrophone()
        let model = await ramble(microphone.speech)
        let run = try #require(model.record())
        #expect(await eventually { model.stage == .recording })
        microphone.hear(.final("Milch kaufen"))
        #expect(await eventually { !model.heard.isEmpty })
        model.setInFront(false)
        #expect(model.stage == .finishing)
        await run.value
        #expect(model.stage == .transcript)
        #expect(model.transcript == "Milch kaufen")
        #expect(microphone.calls == ["prepare", "start de_DE", "stop"])

        model.setInFront(true)
        #expect(await staysTrue { model.stage == .transcript }, "Being back starts nothing")
        #expect(microphone.calls.count == 3)
    }

    @Test("Behind another app, a permitted and prepared recording waits until the app is in front")
    func waitsForFront() async throws {
        let microphone = FakeMicrophone(permission: .undetermined, readiness: .needsDownload)
        let model = await ramble(microphone.speech)
        let run = try #require(model.record())
        // The system's question took the front.
        model.setInFront(false)
        #expect(await eventually { model.readiness == .ready })
        #expect(await staysTrue { microphone.calls == ["ask", "prepare"] })
        #expect(model.stage == .preparing)
        model.setInFront(true)
        #expect(await eventually { model.stage == .recording })
        #expect(microphone.calls == ["ask", "prepare", "start de_DE"])
        model.end()
        await run.value
    }

    @Test("Locked while it waits for the front, a recording doesn't start on return")
    func lockedWhileWaitingForFront() async throws {
        let microphone = FakeMicrophone(readiness: .needsDownload)
        let model = await ramble(microphone.speech)
        model.setInFront(false)
        let run = try #require(model.record())
        #expect(await eventually { model.readiness == .ready })
        model.pause()
        await run.value
        model.setInFront(true)
        #expect(await staysTrue { model.stage == .start })
        #expect(microphone.calls == ["prepare"])
    }

    @Test("Left while the microphone goes on, it goes off again and nothing is recorded")
    func leavesFrontWhileStarting() async throws {
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let microphone = FakeMicrophone(
            // Ignores the cancellation, as the audio system may.
            beforeStart: { await Task.detached { for await _ in gate {} }.value })
        let model = await ramble(microphone.speech)
        let run = try #require(model.record())
        #expect(await eventually { microphone.calls.contains("start de_DE") })
        model.setInFront(false)
        #expect(model.stage == .start)
        open.finish()
        await run.value
        #expect(model.stage == .start)
        #expect(model.speechProblem == nil)
        #expect(microphone.calls == ["prepare", "start de_DE", "cancel"])
    }
}

/// One microphone for several recordings. It goes off only after ``letGo()``, however a recording
/// ends, and counts how many recordings have it at once.
private final class SharedMicrophone: Sendable {
    private struct State {
        var starts = 0
        var on: Set<Int> = []
        var mostAtOnce = 0
        var words: [AsyncThrowingStream<RambleSpeech.Update, any Error>.Continuation] = []
    }

    private let state = Mutex(State())
    private let beforeFirstStart: @Sendable () async -> Void
    private let release: AsyncStream<Void>.Continuation
    /// Done after ``letGo()``.
    private let released: Task<Void, Never>

    init(beforeFirstStart: @escaping @Sendable () async -> Void = {}) {
        self.beforeFirstStart = beforeFirstStart
        let (gate, release) = AsyncStream.makeStream(of: Void.self)
        self.release = release
        released = Task { for await _ in gate {} }
    }

    var starts: Int { state.withLock { $0.starts } }
    var mostAtOnce: Int { state.withLock { $0.mostAtOnce } }
    var isOff: Bool { state.withLock { $0.on.isEmpty } }

    /// Lets the microphone go off, now and from now on.
    func letGo() { release.finish() }

    /// - Parameter recording: Counted from 0, in the order they went on.
    func hear(_ update: RambleSpeech.Update, in recording: Int) {
        _ = state.withLock { $0.words[recording] }.yield(update)
    }

    private func turnOff(_ recording: Int) async {
        await released.value
        let words = state.withLock { state in
            state.on.remove(recording)
            return state.words[recording]
        }
        words.finish()
    }

    /// Each value takes turns of its own: rambles that share the microphone share one.
    var speech: RambleSpeech {
        RambleSpeech(
            languages: { [Locale(identifier: "de_DE")] }, readiness: { _ in .ready }, permission: { .granted },
            requestPermission: { true }, prepare: { _ in },
            start: { _ in
                let start = self.state.withLock { state in
                    state.starts += 1
                    return state.starts
                }
                if start == 1 { await self.beforeFirstStart() }
                let (updates, words) = AsyncThrowingStream.makeStream(
                    of: RambleSpeech.Update.self, throwing: (any Error).self)
                let recording = self.state.withLock { state in
                    state.words.append(words)
                    let recording = state.words.count - 1
                    state.on.insert(recording)
                    state.mostAtOnce = max(state.mostAtOnce, state.on.count)
                    return recording
                }
                return RambleSpeech.Recording(
                    updates: updates, stop: { await self.turnOff(recording) },
                    cancel: { await self.turnOff(recording) })
            })
    }
}
