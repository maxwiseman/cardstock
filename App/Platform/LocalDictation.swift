import AVFAudio
import Foundation
import Observation
import Speech

/// Only installed SpeechAnalyzer modules see the live stream. Downloading
/// a language is a separate, explicit action and never starts the microphone.
@MainActor @Observable
final class LocalDictation {
    enum State { case idle, preparing, listening, finishing }
    private(set) var state: State = .idle
    private(set) var message: String?
    private var downloadable: (any SpeechModule)?
    private var installation: Task<Void, Never>?
    var canDownload: Bool { downloadable != nil && installation == nil }
    var installing: Bool { installation != nil }
    private var capture: AVAudioEngine?
    private var analyzer: SpeechAnalyzer?
    private var input: AsyncThrowingStream<AnalyzerInput, any Error>.Continuation?
    private var recognition: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var finishing: Task<Void, Never>?
    #if os(iOS)
        private var previousAudio: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
    #endif

    func start(locale: Locale, update: @escaping (String) -> Void) {
        guard state == .idle, !installing else { return }
        message = nil
        downloadable = nil
        state = .preparing
        recognition = Task {
            do {
                if SpeechTranscriber.isAvailable,
                    let match = await SpeechTranscriber.supportedLocale(equivalentTo: locale)
                {
                    let module = SpeechTranscriber(locale: match, preset: .progressiveTranscription)
                    if try await installed(module) {
                        try await listen(module, text: { $0.text }, update: update)
                        return
                    }
                }
                if let match = await DictationTranscriber.supportedLocale(equivalentTo: locale) {
                    let module = DictationTranscriber(locale: match, preset: .progressiveLongDictation)
                    if try await installed(module) {
                        try await listen(module, text: { $0.text }, update: update)
                        return
                    }
                }
                throw Issue.unavailable
            } catch {
                guard !Task.isCancelled else { return }
                switch error {
                case Issue.unavailable:
                    let language = Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
                    message =
                        canDownload
                        ? "Download Apple’s speech model for \(language) to dictate on this device."
                        : "On-device dictation is unavailable for \(language). You can type your explanation."
                case Issue.permission:
                    message = "Allow microphone access in Privacy & Security to dictate."
                default:
                    message = "Dictation stopped. Check your microphone or finish by typing."
                }
                cancel()
            }
        }
    }

    private func installed(_ module: any SpeechModule) async throws -> Bool {
        let status = await AssetInventory.status(forModules: [module])
        try Task.checkCancellation()
        switch status {
        case .installed:
            downloadable = nil
            return true
        case .supported, .downloading:
            if downloadable == nil { downloadable = module }
        default: break
        }
        return false
    }

    func install() {
        guard let module = downloadable, state == .idle, !installing else { return }
        message = nil
        installation = Task {
            defer { installation = nil }
            do {
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
                    try await request.downloadAndInstall()
                }
                guard await AssetInventory.status(forModules: [module]) == .installed else { throw Issue.unavailable }
                downloadable = nil
                message = "On-device dictation is ready. Tap Dictate to begin."
            } catch {
                message = "The speech model isn’t ready. Check your connection or try again later."
            }
        }
    }

    private func listen<T: SpeechModule>(
        _ module: T, text: (T.Result) -> AttributedString,
        update: @escaping (String) -> Void
    ) async throws {
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module])
        else { throw Issue.unavailable }
        try Task.checkCancellation()
        guard Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil,
            await AVAudioApplication.requestRecordPermission()
        else { throw Issue.permission }
        try Task.checkCancellation()

        let session = SpeechAnalyzer(modules: [module])
        analyzer = session
        let (stream, continuation) = AsyncThrowingStream<AnalyzerInput, any Error>.makeStream(
            bufferingPolicy: .bufferingNewest(24))
        input = continuation
        try await session.start(inputSequence: stream)
        try Task.checkCancellation()
        try beginCapture(format: format, output: continuation)
        state = .listening
        timer = Task {
            do { try await Task.sleep(for: .seconds(90)) } catch { return }
            stop()
        }

        var committed = ""
        var received = false
        for try await result in module.results {
            try Task.checkCancellation()
            let draft = committed + String(text(result).characters)
            if result.isFinal { committed = draft }
            if !draft.isEmpty {
                received = true
                update(draft)
            }
        }
        try Task.checkCancellation()
        if !received { message = "No words recognized. Try again or type your explanation." }
        cancel()
    }

    func stop() {
        guard state == .listening, let analyzer else {
            cancel()
            return
        }
        state = .finishing
        endCapture()
        timer = Task {
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            message = "Check the last few words before continuing."
            cancel()
        }
        finishing = Task {
            do { try await analyzer.finalizeAndFinishThroughEndOfInput() } catch {
                guard !Task.isCancelled else { return }
                message = "Check the last few words before continuing."
                cancel()
            }
        }
    }

    func cancel() {
        recognition?.cancel()
        recognition = nil
        finishing?.cancel()
        finishing = nil
        endCapture()
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        analyzer = nil
        state = .idle
    }

    private func beginCapture(format: AVAudioFormat, output: AsyncThrowingStream<AnalyzerInput, any Error>.Continuation)
        throws
    {
        #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            previousAudio = (session.category, session.mode, session.categoryOptions)
            try session.setCategory(.record, mode: .measurement)
            try session.setActive(true)
        #endif
        let engine = AVAudioEngine()
        let mic = engine.inputNode
        let source = mic.outputFormat(forBus: 0)
        guard source.channelCount > 0, source.sampleRate > 0,
            let converter = AVAudioConverter(from: source, to: format)
        else { throw Issue.audio }
        let tap = AudioTap(converter: converter, output: output)
        #if compiler(>=6.4)
            if #available(macOS 27, iOS 27, *) {
                try mic.installAudioTap(onBus: 0, bufferSize: 4096, format: source) { audio, _ in
                    tap.consume(AVAudioPCMBuffer(copying: audio))
                }
            } else {
                mic.installTap(onBus: 0, bufferSize: 4096, format: source) { @Sendable audio, _ in tap.consume(audio) }
            }
        #else
            mic.installTap(onBus: 0, bufferSize: 4096, format: source) { @Sendable audio, _ in tap.consume(audio) }
        #endif
        capture = engine
        engine.prepare()
        try engine.start()
    }

    private func endCapture() {
        timer?.cancel()
        timer = nil
        if let capture {
            capture.stop()
            capture.inputNode.removeTap(onBus: 0)
            self.capture = nil
        }
        input?.finish()
        input = nil
        #if os(iOS)
            if let (category, mode, options) = previousAudio {
                let session = AVAudioSession.sharedInstance()
                try? session.setActive(false, options: .notifyOthersOnDeactivation)
                try? session.setCategory(category, mode: mode, options: options)
                previousAudio = nil
            }
        #endif
    }

    private enum Issue: Error { case permission, unavailable, audio }

    /// Sole owner of the converter, used only by one input node's tap on
    /// its serial audio callback. A fresh PCM buffer enters the stream.
    nonisolated private final class AudioTap: @unchecked Sendable {
        private let converter: AVAudioConverter
        private let output: AsyncThrowingStream<AnalyzerInput, any Error>.Continuation

        init(converter: AVAudioConverter, output: AsyncThrowingStream<AnalyzerInput, any Error>.Continuation) {
            self.converter = converter
            self.output = output
        }

        func consume(_ audio: AVAudioPCMBuffer) {
            guard audio.frameLength > 0, audio.format == converter.inputFormat else { return }
            let rate = converter.outputFormat.sampleRate / converter.inputFormat.sampleRate
            let capacity = AVAudioFrameCount(ceil(rate * Double(audio.frameLength))) + 128
            guard let buffer = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else {
                output.finish(throwing: Issue.audio)
                return
            }
            var supplied = false
            let status = converter.convert(to: buffer, error: nil) { _, input in
                if supplied {
                    input.pointee = .noDataNow
                    return nil
                }
                supplied = true
                input.pointee = .haveData
                return audio
            }
            if status == .error {
                output.finish(throwing: Issue.audio)
            } else if buffer.frameLength > 0 {
                if case .dropped = output.yield(AnalyzerInput(buffer: buffer)) {
                    output.finish(throwing: Issue.audio)
                }
            }
        }
    }
}
