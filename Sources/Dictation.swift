import AVFoundation
import AnySpeechRecognizer
import OSLog

// A serial microphone callback hands off one owned PCM buffer per chunk.
final class AudioFeed: @unchecked Sendable {
    struct Chunk: Sendable {
        let input: AnalyzerInput
        let frames: Int
        let level: Float
        let nonzero: Bool
        let capturedAt: ContinuousClock.Instant
    }

    private var converter: AVAudioConverter?
    let output: AVAudioFormat
    private let continuation: AsyncStream<Chunk>.Continuation
    let stream: AsyncStream<Chunk>

    init(output: AVAudioFormat) {
        self.output = output
        (stream, continuation) = AsyncStream.makeStream()
    }

    // Only the active tap calls push. Use its actual format, including after a reconnect.
    func push(_ buffer: AVAudioPCMBuffer) throws {
        let capturedAt = ContinuousClock.now
        guard buffer.frameLength > 0 else { return }
        let pcm = buffer.format == output ? buffer : try convert(buffer)
        guard pcm.frameLength > 0, let samples = pcm.int16ChannelData else { return }
        var energy: Float = 0
        for sample in UnsafeBufferPointer(start: samples[0], count: Int(pcm.frameLength)) {
            let value = Float(sample)
            energy += value * value
        }
        let rms = sqrt(energy / Float(pcm.frameLength)) / 32768
        let level = min(1, max(0, (20 * log10(max(0.00001, rms)) + 58) / 50))
        continuation.yield(Chunk(input: AnalyzerInput(buffer: pcm), frames: Int(pcm.frameLength),
                                 level: level, nonzero: energy > 0, capturedAt: capturedAt))
    }

    private func convert(_ buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: output)
        }
        guard let converter else { throw AppError("Cannot convert this microphone's audio format.") }
        let frames = ceil(Double(buffer.frameLength) * output.sampleRate / buffer.format.sampleRate)
        guard let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: AVAudioFrameCount(frames) + 32)
        else { throw AppError("Cannot allocate the speech buffer.") }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: converted, error: &error) { _, flag in
            if supplied {
                flag.pointee = .noDataNow
                return nil
            }
            supplied = true
            flag.pointee = .haveData
            return buffer
        }
        if let error { throw error }
        guard status != .error else { throw AppError("Audio conversion failed.") }
        return converted
    }

    func end() { continuation.finish() }
}

enum RecognitionEngine: String, CaseIterable {
    case apple = "Apple"
    case parakeet = "Parakeet Unified"

    func transcriber(live: Bool = true, vocabulary: [String] = []) -> SpeechTranscriber {
        switch self {
        case .apple:
            SpeechTranscriber(locale: Locale(identifier: "en-US"), preset: .progressiveTranscription)
        case .parakeet:
            SpeechTranscriber(model: ParakeetSpeechModel(variant: .unified, vocabularyHints: vocabulary),
                              reportingOptions: live ? [.volatileResults] : [])
        }
    }

    // Preflight the same live model under the installed app's own Core ML cache.
    // No microphone, window, or changes to the saved recognition preference.
    static func prepareParakeet() async throws {
        let transcriber = RecognitionEngine.parakeet.transcriber()
        if let assets = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await assets.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        try await analyzer.prepareToAnalyze(in: Dictation.inputFormat())
        await analyzer.cancelAndFinishNow()
    }

    static var attribution: String { ParakeetSpeechModel(variant: .unified).attribution }
}

@MainActor
final class Dictation {
    let microphone: Microphone
    private let log = Logger(subsystem: "com.nagy135.typealoud", category: "Recognition")
    private var firstPause: Task<Void, Never>?
    private var receivedText = false
    private var activeFrames = 0
    private(set) var quietFrames = 0
    private(set) var recordedFrames = 0
    var hasSignal: Bool { activeFrames >= 3_200 }
    private var feed: AudioFeed?
    private var pump: Task<Void, Never>?
    private var history: [AnalyzerInput] = []
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var recognition: Task<String, Error>?
    private var analyzer: SpeechAnalyzer?
    private(set) var selected: RecognitionEngine = .apple
    private(set) var vocabulary: [String] = []
    var onText: (String) -> Void = { _ in }
    var onAudio: (Float) -> Void = { _ in }
    var onReconnect: () -> Void = {}
    var onDisconnect: () -> Void = {}
    var onStatus: (String) -> Void = { _ in }
    var onError: (Error) -> Void = { _ in }

    init(microphone: Microphone = Microphone()) {
        self.microphone = microphone
    }

    func start() async throws {
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            throw AppError("Allow microphone access in System Settings → Privacy & Security → Microphone, then start a new dictation.")
        }
        try Task.checkCancellation()
        try startCapture()
    }

    func startCapture() throws {
        let feed = try makeFeed()
        microphone.reconnecting = { [weak self] in self?.onReconnect() }
        microphone.failed = { [weak self] error in
            guard let self else { return }
            if hasSignal { onDisconnect() } else { onError(error) }
        }
        microphone.start(tap: Self.tap(feed, owner: self))
        startRecognition(feed)
    }

    // Create the closure outside MainActor so the audio thread never hops executors synchronously.
    nonisolated private static func tap(_ feed: AudioFeed, owner: Dictation) -> MicrophoneTap {
        { [weak owner] buffer in
            do {
                try feed.push(buffer)
            } catch {
                Task { @MainActor in owner?.onError(error) }
            }
        }
    }

    // Keep a compact 16 kHz mono stream (~1.9 MB/minute) only for the open dictation.
    // The tap can start immediately, before model loading, downloads or recognition.
    nonisolated static func inputFormat() throws -> AVAudioFormat {
        guard let pcm = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000,
                                      channels: 1, interleaved: false) else {
            throw AppError("Cannot create the speech input format.")
        }
        return pcm
    }

    func prepare() throws -> AudioFeed {
        let feed = try makeFeed()
        startRecognition(feed)
        return feed
    }

    private func makeFeed() throws -> AudioFeed {
        let feed = AudioFeed(output: try Self.inputFormat())
        self.feed = feed
        pump = Task { [weak self, stream = feed.stream] in
            for await buffer in stream {
                guard let self, !Task.isCancelled else { return }
                let ready = microphone.received(frames: buffer.frames, nonzero: buffer.nonzero,
                                                capturedAt: buffer.capturedAt)
                recordedFrames += buffer.frames
                if buffer.level > 0.2 {
                    activeFrames += buffer.frames
                    quietFrames = 0
                } else {
                    quietFrames += buffer.frames
                }
                if ready { onAudio(buffer.level) }
                history.append(buffer.input)
                input?.yield(buffer.input)
                checkFirstPause()
            }
        }
        return feed
    }

    func select(_ choice: RecognitionEngine, vocabulary: [String] = []) {
        let hints = choice == .parakeet ? vocabulary : []
        guard choice != selected || hints != self.vocabulary else { return }
        self.vocabulary = hints
        selected = choice
        guard let feed else { return }
        stopRecognition()
        onText("")
        startRecognition(feed)
    }

    // Parakeet normally waits for nearly three seconds of audio before its first
    // window. Commit a short utterance at a pause without closing the live stream.
    private func checkFirstPause() {
        guard selected == .parakeet, feed != nil, !receivedText, firstPause == nil,
              hasSignal, quietFrames >= 9_600, let analyzer else { return }
        let end = CMTime(value: Int64(recordedFrames - 1), timescale: 16_000)
        firstPause = Task {
            // Analysis reports errors via the main results stream. A switch or
            // Return can also close the analyzer while this request is pending.
            try? await analyzer.finalize(through: end)
        }
    }

    private func startRecognition(_ feed: AudioFeed, live: Bool = true) {
        let transcriber = selected.transcriber(live: live, vocabulary: vocabulary)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        self.analyzer = analyzer
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        input = continuation
        // Both the pump and this handoff run on MainActor, so new audio follows the replay.
        for buffer in history { continuation.yield(buffer) }
        let loading = "Loading \(selected.rawValue)…"
        onStatus(live ? loading : "Retrying the recording…")
        recognition = Task { [weak self, selected, format = feed.output] in
            do {
                if selected == .apple && !SpeechTranscriber.isAvailable {
                    throw AppError("Apple speech transcription is unavailable.")
                }
                if let assets = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                    try Task.checkCancellation()
                    let progress = Task { [weak self] in
                        while !Task.isCancelled {
                            let percent = Int(assets.progress.fractionCompleted * 100)
                            self?.onStatus("Downloading \(selected.rawValue)… \(percent)%")
                            try await Task.sleep(for: .milliseconds(300))
                        }
                    }
                    defer { progress.cancel() }
                    try await assets.downloadAndInstall()
                    try Task.checkCancellation()
                    self?.onStatus(loading)
                }
                try Task.checkCancellation()
                try await analyzer.prepareToAnalyze(in: format)
                try Task.checkCancellation()
                if live { self?.onStatus("") }
                async let processing: Void = Self.analyze(analyzer, stream: stream)
                var final = ""
                var preview = ""
                for try await part in transcriber.results {
                    try Task.checkCancellation()
                    var fragment = String(part.text.characters)
                    // Parakeet prefixes a separate punctuation token with a word space.
                    if selected == .parakeet, fragment.first == " ",
                       let next = fragment.dropFirst().first, ".,!?".contains(next) {
                        fragment.removeFirst()
                    }
                    let text = final + fragment
                    if part.isFinal { final = text }
                    let visible = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if visible != preview {
                        preview = visible
                        self?.receivedText = !visible.isEmpty
                        self?.onText(visible)
                    }
                }
                try await processing
                return final.trimmingCharacters(in: .whitespacesAndNewlines)
            } catch {
                if !Task.isCancelled {
                    let message = "\(selected.rawValue) failed. \(error.localizedDescription) You can switch engines in Settings (⌘,)."
                    self?.onError(AppError(message))
                }
                throw error
            }
        }
    }

    private static func analyze(_ analyzer: SpeechAnalyzer, stream: AsyncStream<AnalyzerInput>) async throws {
        do {
            _ = try await analyzer.analyzeSequence(stream)
            try await analyzer.finalizeAndFinishThroughEndOfInput()
        } catch {
            await analyzer.cancelAndFinishNow()
            throw error
        }
    }

    private func stopInput() {
        firstPause?.cancel()
        microphone.stop()
        feed?.end()
        feed = nil
    }

    private func stopRecognition() {
        firstPause?.cancel()
        firstPause = nil
        receivedText = false
        recognition?.cancel()
        input?.finish()
        if let analyzer { Task { await analyzer.cancelAndFinishNow() } }
        analyzer = nil
        recognition = nil
        input = nil
    }

    func finish() async throws -> String {
        let recording = feed
        stopInput()
        // Drain the tap even if Enter was pressed before the recognizer was ready.
        await pump?.value
        defer { history.removeAll() }
        input?.finish()
        let result = try await recognition?.value ?? ""
        try Task.checkCancellation()
        guard result.isEmpty, selected == .parakeet, hasSignal, let recording else { return result }

        // Re-decode all captured audio once with the longer, non-streaming windows.
        log.warning("Parakeet returned no words despite input. Retrying locally.")
        stopRecognition()
        startRecognition(recording, live: false)
        input?.finish()
        defer { onStatus("") }
        return try await recognition?.value ?? ""
    }

    func cancel() {
        stopInput()
        pump?.cancel()
        stopRecognition()
        history.removeAll()
    }
}
