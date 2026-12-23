import Foundation
import OpenTodoModel
import Synchronization

/// Turns a note into tasks, or says why it can't. The app passes one that asks the on-device
/// model; ``linesOnly`` is for sample data and wherever there is none.
///
/// It gets the note and the names of projects the note may mean, so it can neither read the
/// account nor change it.
public struct RambleProposer: Sendable {
    public typealias Unavailable = SubtaskStepGenerator.Unavailable

    /// What the proposer reads.
    public struct Note: Hashable, Sendable {
        public let text: String
        /// Existing projects with a word that is in the text.
        public let projectNames: [String]

        public init(text: String, projectNames: [String]) {
            self.text = text
            self.projectNames = projectNames
        }
    }

    /// Why no tasks can be proposed for a text (an empty one asks about the device); `nil`
    /// when they can.
    let unavailable: @Sendable (_ text: String) -> Unavailable?
    let propose: @Sendable (Note) async throws -> [RambleProposedTask]

    public init(
        unavailable: @escaping @Sendable (_ text: String) -> Unavailable?,
        propose: @escaping @Sendable (Note) async throws -> [RambleProposedTask]
    ) {
        self.unavailable = unavailable
        self.propose = propose
    }

    public static let linesOnly = RambleProposer(unavailable: { _ in .notSupported }, propose: { _ in [] })
}

/// Turns speech into text on the device. The app passes one over the system's on-device
/// transcription; ``unavailable`` is for sample data, which never asks for the microphone.
///
/// It keeps no audio: what the microphone hears goes to the transcription and is gone. One value is
/// one microphone: every Ramble that uses it takes turns (``record(in:waiting:sleep:)``).
public struct RambleSpeech: Sendable {
    public enum Permission: Hashable, Sendable {
        case undetermined
        case granted
        case denied
    }

    /// Whether a language can be transcribed on this device.
    public enum Readiness: Hashable, Sendable {
        case ready
        /// Apple's speech model for the language has to be downloaded first.
        case needsDownload
        case unsupported
    }

    /// Words of a running recording.
    public enum Update: Hashable, Sendable {
        /// The latest guess for the words after the last final ones. Replaces the guess before.
        case guess(String)
        /// Words that no longer change, after the final ones so far.
        case final(String)
    }

    /// A running recording.
    public struct Recording: Sendable {
        /// Ends once the last words are final, or throws when the recording broke off.
        let updates: AsyncThrowingStream<Update, any Error>
        /// Turns the microphone off and finishes what was heard; `updates` ends after it. The
        /// microphone is off when it returns, also when it was stopped or cancelled before.
        let stop: @Sendable () async -> Void
        /// Turns the microphone off and drops everything. The microphone is off when it returns.
        let cancel: @Sendable () async -> Void

        public init(
            updates: AsyncThrowingStream<Update, any Error>, stop: @escaping @Sendable () async -> Void,
            cancel: @escaping @Sendable () async -> Void
        ) {
            self.updates = updates
            self.stop = stop
            self.cancel = cancel
        }
    }

    let languages: @Sendable () async -> [Locale]
    let readiness: @Sendable (Locale) async -> Readiness
    let permission: @Sendable () -> Permission
    /// Shows the system's question, once per installation.
    let requestPermission: @Sendable () async -> Bool
    /// Downloads the speech model when it is missing.
    let prepare: @Sendable (Locale) async throws -> Void
    /// Turns the microphone on. It is off again when this throws.
    private let start: @Sendable (Locale) async throws -> Recording
    private let turns = RambleMicrophoneTurns()

    public init(
        languages: @escaping @Sendable () async -> [Locale],
        readiness: @escaping @Sendable (Locale) async -> Readiness,
        permission: @escaping @Sendable () -> Permission,
        requestPermission: @escaping @Sendable () async -> Bool,
        prepare: @escaping @Sendable (Locale) async throws -> Void,
        start: @escaping @Sendable (Locale) async throws -> Recording
    ) {
        self.languages = languages
        self.readiness = readiness
        self.permission = permission
        self.requestPermission = requestPermission
        self.prepare = prepare
        self.start = start
    }

    /// No languages, so only typing is offered.
    public static let unavailable = RambleSpeech(
        languages: { [] }, readiness: { _ in .unsupported }, permission: { .denied }, requestPermission: { false },
        prepare: { _ in }, start: { _ in throw CancellationError() })

    /// Turns the microphone on once it is off for every earlier recording, whichever sheet or
    /// window that belongs to. One that still runs is stopped and keeps its words, as when
    /// another app takes the microphone.
    /// - Throws: ``RambleTimeout`` when the microphone isn't off after `limit`; this recording
    ///   doesn't start then.
    func record(
        in language: Locale, waiting limit: Duration, sleep: @escaping @Sendable (Duration) async throws -> Void
    ) async throws -> Recording {
        let (turn, earlier) = turns.next()
        do {
            if let earlier {
                try await RambleDeadline.run(limit, sleep: sleep) { await earlier.giveUp() }
            }
            let recording = try await start(language)
            turn.began(stop: recording.stop)
            return Recording(
                updates: recording.updates,
                stop: {
                    await recording.stop()
                    turn.end()
                },
                cancel: {
                    await recording.cancel()
                    turn.end()
                })
        } catch {
            turn.end()
            throw error
        }
    }

    /// The language to start with: the first of `preferred` that is offered, in its own region
    /// when there is one. `nil` when none is, so the user picks.
    static func language(for preferred: [Locale], among offered: [Locale]) -> Locale? {
        for wish in preferred {
            let sameLanguage = offered.filter { $0.language.languageCode == wish.language.languageCode }
            if let found = sameLanguage.first(where: { $0.region == wish.region }) ?? sameLanguage.first {
                return found
            }
        }
        return nil
    }
}

/// Lets one recording at a time have the microphone. On iPhone and iPad they share the audio
/// session, so a microphone that goes off late would take the next recording's with it; anywhere,
/// two recordings would both hear what is said for one.
private final class RambleMicrophoneTurns: Sendable {
    /// One recording's turn, from before its microphone goes on until it is off.
    final class Turn: Sendable {
        /// Turns the running recording's microphone off; `nil` before it runs and after its end.
        private let stop = Mutex<(@Sendable () async -> Void)?>(nil)
        private let ended: AsyncStream<Void>.Continuation
        /// Done when the microphone is off for this recording and every one before it.
        private let isOff: Task<Void, Never>

        init(after earlier: Turn?) {
            let (end, ended) = AsyncStream.makeStream(of: Void.self)
            self.ended = ended
            isOff = Task {
                await earlier?.isOff.value
                for await _ in end {}
            }
        }

        func began(stop: @escaping @Sendable () async -> Void) {
            self.stop.withLock { $0 = stop }
        }

        /// The microphone is off, or never went on. More than once does nothing.
        func end() {
            stop.withLock { $0 = nil }
            ended.finish()
        }

        /// Stops the recording if it runs, and returns when the microphone is off.
        func giveUp() async {
            if let stop = stop.withLock({ $0 }) {
                await stop()
                end()
            }
            await isOff.value
        }
    }

    private let latest = Mutex<Turn?>(nil)

    /// A new turn, and the one that has to end first.
    func next() -> (turn: Turn, earlier: Turn?) {
        latest.withLock { latest in
            let earlier = latest
            let turn = Turn(after: earlier)
            latest = turn
            return (turn, earlier)
        }
    }
}

/// The work took longer than it may.
struct RambleTimeout: Error {}

enum RambleDeadline {
    /// The result of `work`, or ``RambleTimeout`` after `limit`. Neither the end of the time nor
    /// a cancellation waits for work that ignores being cancelled, as a model may.
    static func run<Value: Sendable>(
        _ limit: Duration, sleep: @escaping @Sendable (Duration) async throws -> Void,
        work: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        // The first to finish decides; a stream ignores whatever comes after its end.
        let (results, continuation) = AsyncThrowingStream.makeStream(of: Value.self, throwing: (any Error).self)
        let worker = Task {
            do {
                continuation.yield(try await work())
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        let timer = Task {
            // Cancelled when the work was in time.
            guard (try? await sleep(limit)) != nil else { return }
            continuation.finish(throwing: RambleTimeout())
        }
        defer {
            worker.cancel()
            timer.cancel()
        }
        for try await result in results { return result }
        throw CancellationError()
    }
}
