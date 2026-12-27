import FluidAudio
import Foundation

/// Sole owner of FluidAudio in Cardstock. All speech synthesis, including
/// verification after installation, runs with SDK downloads disabled.
public actor NeuralSpeech {
    public static let shared = NeuralSpeech(
        root: URL.applicationSupportDirectory
            .appending(path: "Cardstock/VoicePacks", directoryHint: .isDirectory))

    private let root: URL
    private var engines: [VoicePack: KokoroAneManager] = [:]
    private var idleTask: Task<Void, Never>?
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(root: URL) { self.root = root }

    private nonisolated func marker(_ pack: VoicePack) -> URL {
        root.appending(path: "\(pack.rawValue)-v3-8707eee7.ready")
    }

    public nonisolated var installed: Set<VoicePack> {
        Set(VoicePack.allCases.filter { FileManager.default.fileExists(atPath: marker($0).path) })
    }

    public nonisolated var hasFiles: Bool { FileManager.default.fileExists(atPath: root.path) }

    /// The SDK network switch is process-wide. An actor can be re-entered
    /// during model loading, so protect each whole operation across awaits.
    private func acquire() async {
        if busy { await withCheckedContinuation { waiting.append($0) } }
        busy = true
        idleTask?.cancel()
    }

    private func release() {
        ModelHub.offlineMode = true
        if !waiting.isEmpty {
            waiting.removeFirst().resume()
        } else {
            busy = false
            if !engines.isEmpty {
                idleTask = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(75)) } catch { return }
                    await self?.unloadIfIdle()
                }
            }
        }
    }

    private func unloadIfIdle() {
        if !busy && !Task.isCancelled { engines.removeAll() }
    }

    private func load(_ pack: VoicePack) async throws -> KokoroAneManager {
        if let cached = engines[pack] { return cached }
        let variant: KokoroAneVariant =
            switch pack {
            case .english: .english
            case .spanish: .spanish
            case .french: .french
            }
        // Share the compact base model across languages. The GPU and folded
        // generator variants require several hundred MB of extra downloads.
        let manager = KokoroAneManager(
            variant: variant, directory: root,
            computeUnits: .aneTailCpu, version: .v3, foldedGenerator: false)
        try await manager.initialize(preloadVoices: Set(pack.voices.map(\.rawValue)))
        engines[pack] = manager
        return manager
    }

    /// Explicit settings action. The only input is the desired language.
    /// An interrupted install can reuse the completed files on retry.
    public func install(_ pack: VoicePack) async throws {
        await acquire()
        defer { release() }
        try Task.checkCancellation()
        var directory = root
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        engines[pack] = nil
        ModelHub.offlineMode = false
        // A lexicon download error can otherwise be ignored by the runtime.
        let lexicon =
            switch pack {
            case .english: "us_lexicon_cache.json"
            case .spanish: "es_lexicon_cache.json"
            case .french: "fr_lexicon_cache.json"
            }
        try await KokoroAneResourceDownloader.ensureLexiconCache(lexicon, directory: root)
        try Task.checkCancellation()
        let engine = try await load(pack)
        ModelHub.offlineMode = true
        try Task.checkCancellation()
        let test =
            switch pack {
            case .english: "Hello."
            case .spanish: "Hola."
            case .french: "Bonjour."
            }
        let audio = try await engine.synthesize(text: test, voice: pack.primary.rawValue)
        guard audio.count > 1000 else { throw SpeechError.noAudio }
        try Task.checkCancellation()
        try Data(pack.rawValue.utf8).write(to: marker(pack), options: .atomic)
    }

    public func render(_ text: String, voice: NeuralVoice, speed: Float) async throws -> Data {
        await acquire()
        defer { release() }
        ModelHub.offlineMode = true
        try Task.checkCancellation()
        guard installed.contains(voice.pack) else { throw SpeechError.unavailable }
        guard !text.isEmpty, text.utf8.count <= 4096 else { throw SpeechError.unsuitableText }
        let engine = try await load(voice.pack)
        try Task.checkCancellation()
        let data = try await engine.synthesize(
            text: text, voice: voice.rawValue,
            speed: max(0.5, min(1.3, speed)))
        try Task.checkCancellation()
        guard data.count > 1000 else { throw SpeechError.noAudio }
        return data
    }

    public func removeDownloads() async throws {
        await acquire()
        defer { release() }
        engines.removeAll()
        if hasFiles { try FileManager.default.removeItem(at: root) }
    }

    enum SpeechError: Error { case unavailable, unsuitableText, noAudio }
}
