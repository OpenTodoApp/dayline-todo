import Foundation
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodo

#if os(macOS)
import AppKit
#endif

/// What turns Ramble's microphone off without a tap (issue #11): the window that goes and, on the
/// Mac, every sign that the user left. The notifications are posted to centers of the test's own,
/// so the Mac is neither locked nor put to sleep, and ``SilentSpeech`` stands in for the
/// microphone. Invented data only.
@MainActor
@Suite("Ramble's microphone without its user", .timeLimit(.minutes(1)))
struct RambleMicrophoneTests {
    private let speech = SilentSpeech()
    /// Of an account: sample data never records.
    private let lists = TaskLists(
        repository: FixtureRepository(projects: [], tasks: []), owner: .account(AccountID(rawValue: "home")))

    private func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    /// The presenter of a window whose Ramble has heard "Buy milk".
    private func recordingPresenter() async throws -> (RamblePresenter, RambleModel) {
        let presenter = RamblePresenter(lists: lists, speech: speech.speech)
        presenter.open()
        let model = try #require(presenter.model)
        await model.load(preferred: [Locale(identifier: "en-US")])
        try #require(model.record() != nil)
        try #require(await eventually { model.stage == .recording })
        speech.hear("Buy milk")
        try #require(await eventually { model.heard == "Buy milk" })
        return (presenter, model)
    }

    @Test("A window that closes or shows another account ends its recording at once")
    func windowCloses() async throws {
        let (presenter, model) = try await recordingPresenter()
        presenter.windowClosed()
        #expect(model.stage == .start)
        #expect(model.transcript.isEmpty)
        #expect(model.record() == nil)
        #expect(await eventually { speech.ends == ["cancel"] })
    }

    #if os(macOS)
    private let app = NotificationCenter()
    private let workspace = NotificationCenter()

    /// The documented signs that nobody is at this Mac, and whether the workspace posts them.
    private nonisolated static let leaving: [(Notification.Name, Bool)] = [
        (NSWorkspace.willSleepNotification, true),
        (NSWorkspace.screensDidSleepNotification, true),
        (NSWorkspace.sessionDidResignActiveNotification, true),
        (.NSApplicationProtectedDataWillBecomeUnavailable, false),
        // The lock screen, or another app, in front.
        (NSApplication.didResignActiveNotification, false),
    ]

    @Test("Leaving the Mac stops a recording and keeps its words", arguments: leaving)
    func leavingStops(name: Notification.Name, isWorkspace: Bool) async throws {
        let (_, model) = try await recordingPresenter()
        let presence = RambleMacPresence(app: app, workspace: workspace)
        presence.follow(model, isActive: true)
        #expect(model.stage == .recording)
        (isWorkspace ? workspace : app).post(name: name, object: nil)
        #expect(await eventually { model.stage == .transcript })
        #expect(model.transcript == "Buy milk")
        #expect(speech.ends == ["stop"])
        presence.stop()
    }

    @Test("Opened behind another app, it records once Dayline is the active app")
    func waitsUntilActive() async throws {
        let presence = RambleMacPresence(app: app, workspace: workspace)
        let model = lists.rambleModel(speech: speech.speech, proposer: .linesOnly) { true }
        await model.load(preferred: [Locale(identifier: "en-US")])
        presence.follow(model, isActive: false)
        try #require(model.record() != nil)
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.stage == .preparing)
        #expect(speech.starts == 0)
        app.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(await eventually { model.stage == .recording })
        #expect(speech.starts == 1)
        presence.stop()
        model.end()
    }

    @Test("A sheet that is gone no longer listens to the Mac")
    func stopsFollowing() async throws {
        let (_, model) = try await recordingPresenter()
        let presence = RambleMacPresence(app: app, workspace: workspace)
        presence.follow(model, isActive: true)
        presence.stop()
        workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        app.post(name: NSApplication.didResignActiveNotification, object: nil)
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.stage == .recording)
        model.end()
    }
    #endif
}

/// Hears what a test says and lists how its recordings ended.
private final class SilentSpeech: Sendable {
    private struct State {
        var starts = 0
        var ends: [String] = []
        var words: AsyncThrowingStream<RambleSpeech.Update, any Error>.Continuation?
    }

    private let state = Mutex(State())

    var starts: Int { state.withLock { $0.starts } }
    var ends: [String] { state.withLock { $0.ends } }

    func hear(_ words: String) { _ = state.withLock { $0.words }?.yield(.final(words)) }

    private func end(_ way: String) {
        let words = state.withLock { state in
            state.ends.append(way)
            return state.words
        }
        words?.finish()
    }

    var speech: RambleSpeech {
        RambleSpeech(
            languages: { [Locale(identifier: "en_US")] }, readiness: { _ in .ready }, permission: { .granted },
            requestPermission: { true }, prepare: { _ in },
            start: { _ in
                let (updates, words) = AsyncThrowingStream.makeStream(
                    of: RambleSpeech.Update.self, throwing: (any Error).self)
                self.state.withLock { state in
                    state.starts += 1
                    state.words = words
                }
                return RambleSpeech.Recording(
                    updates: updates, stop: { self.end("stop") }, cancel: { self.end("cancel") })
            })
    }
}
