import AVFoundation
import OpenTodoFeatures
import Speech

/// Transcribes speech on the device for Ramble (issue #11, docs/ramble.md) with the system's
/// `SpeechTranscriber`, which runs on the device only. Never `SFSpeechRecognizer`, which may send
/// audio to a server. Only the speech model for a language is downloaded, from Apple.
///
/// The audio goes from the microphone into the transcriber and nowhere else: no file, no log.
extension RambleSpeech {
    static let onDevice = RambleSpeech(
        languages: {
            guard SpeechTranscriber.isAvailable else { return [] }
            return await SpeechTranscriber.supportedLocales
        },
        readiness: { language in
            switch await AssetInventory.status(forModules: [RambleSpeech.transcriber(for: language)]) {
            case .installed: .ready
            case .supported, .downloading: .needsDownload
            case .unsupported: .unsupported
            @unknown default: .unsupported
            }
        },
        permission: {
            switch AVAudioApplication.shared.recordPermission {
            case .granted: .granted
            case .denied: .denied
            case .undetermined: .undetermined
            @unknown default: .denied
            }
        },
        requestPermission: { await AVAudioApplication.requestRecordPermission() },
        prepare: { language in
            try await RambleSpeech.reserve(language)
            // `nil` when the model is installed.
            let request = try await AssetInventory.assetInstallationRequest(
                supporting: [RambleSpeech.transcriber(for: language)])
            try await request?.downloadAndInstall()
        },
        start: { try await RambleSpeech.record(in: $0) })

    /// Keeps the language's model for this app. The system allows an app a few languages, and
    /// Ramble needs one at a time.
    private static func reserve(_ language: Locale) async throws {
        do {
            try await AssetInventory.reserve(locale: language)
        } catch {
            for other in await AssetInventory.reservedLocales where other != language {
                await AssetInventory.release(reservedLocale: other)
            }
            try await AssetInventory.reserve(locale: language)
        }
    }

    private static func transcriber(for language: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: language, preset: .progressiveTranscription)
    }

    private static func record(in language: Locale) async throws -> Recording {
        let transcriber = RambleSpeech.transcriber(for: language)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw RambleMicrophone.Failure.noFormat
        }
        try await analyzer.prepareToAnalyze(in: format)
        try Task.checkCancellation()

        let (audio, feed) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let microphone = RambleMicrophone(feed: feed)
        let (updates, continuation) = AsyncThrowingStream.makeStream(of: Update.self, throwing: (any Error).self)
        let reading = Task {
            do {
                for try await result in transcriber.results {
                    let words = String(result.text.characters)
                    continuation.yield(result.isFinal ? .final(words) : .guess(words))
                }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        @Sendable func finish() async {
            // Once: a second end would cut off the words the first one waits for.
            guard await microphone.stop() else { return }
            do {
                try await analyzer.finalizeAndFinishThroughEndOfInput()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        @Sendable func cancel() async {
            await microphone.stop()
            reading.cancel()
            await analyzer.cancelAndFinishNow()
            continuation.finish()
        }
        do {
            try await analyzer.start(inputSequence: audio)
            // A call, or another microphone: what was heard until then is kept.
            try await microphone.start(for: format) { Task { await finish() } }
        } catch {
            await cancel()
            throw error
        }
        return Recording(updates: updates, stop: finish, cancel: cancel)
    }
}

/// The microphone, in the format the transcriber wants.
private actor RambleMicrophone {
    enum Failure: Error {
        /// No microphone, or one in a format that can't be converted.
        case noFormat
    }

    private let engine = AVAudioEngine()
    private let feed: AsyncStream<AnalyzerInput>.Continuation
    private var observers: [any NSObjectProtocol] = []
    private var isStopped = false
    private var hasTap = false
    #if os(iOS)
    private var activatedSession = false
    #endif

    init(feed: AsyncStream<AnalyzerInput>.Continuation) {
        self.feed = feed
    }

    /// - Parameter onInterruption: Called when the system takes the microphone away.
    func start(for format: AVAudioFormat, onInterruption: @escaping @Sendable () -> Void) throws {
        guard !isStopped, !Task.isCancelled else { throw CancellationError() }
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default)
        try session.setActive(true)
        activatedSession = true
        #endif
        let input = engine.inputNode
        let native = input.outputFormat(forBus: 0)
        guard native.sampleRate > 0, native.channelCount > 0, let converter = AVAudioConverter(from: native, to: format)
        else { throw Failure.noFormat }
        // Without it the first words lose their beginning to the converter's warm-up.
        converter.primeMethod = .none
        input.installTap(
            onBus: 0, bufferSize: 4_096, format: native, block: Self.tap(converter, to: format, feed: feed))
        hasTap = true
        observe(onInterruption)
        engine.prepare()
        try Task.checkCancellation()
        try engine.start()
    }

    /// Turns the microphone off for good.
    /// - Returns: `false` when it was off already.
    @discardableResult
    func stop() -> Bool {
        guard !isStopped else { return false }
        isStopped = true
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        if hasTap {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        feed.finish()
        #if os(iOS)
        // Other apps' audio goes on. It fails while something else still plays, which is fine.
        if activatedSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        #endif
        return true
    }

    private func observe(_ onInterruption: @escaping @Sendable () -> Void) {
        let center = NotificationCenter.default
        // Another microphone was plugged in or taken out: the engine has stopped.
        observers.append(
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in
                onInterruption()
            })
        #if os(iOS)
        observers.append(
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { note in
                let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                if type == AVAudioSession.InterruptionType.began.rawValue { onInterruption() }
            })
        #endif
    }

    /// What the audio thread runs for each buffer. Made outside the actor: a closure isolated to
    /// it would stop the app on that thread.
    private static func tap(
        _ converter: AVAudioConverter, to format: AVAudioFormat, feed: AsyncStream<AnalyzerInput>.Continuation
    ) -> AVAudioNodeTapBlock {
        { buffer, _ in
            let ratio = format.sampleRate / buffer.format.sampleRate
            let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 16
            guard let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
            var isRead = false
            var problem: NSError?
            let status = converter.convert(to: converted, error: &problem) { _, state in
                guard !isRead else {
                    state.pointee = .noDataNow
                    return nil
                }
                isRead = true
                state.pointee = .haveData
                return buffer
            }
            guard status != .error, converted.frameLength > 0 else { return }
            feed.yield(AnalyzerInput(buffer: converted))
        }
    }
}
