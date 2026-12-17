import AVFoundation
import Accelerate
import Speech

// The engine's tap owns one converter and only hands off newly allocated buffers.
final class AudioFeed: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let output: AVAudioFormat
    private let continuation: AsyncStream<AnalyzerInput>.Continuation
    let stream: AsyncStream<AnalyzerInput>

    init(from input: AVAudioFormat, to output: AVAudioFormat) throws {
        guard let converter = AVAudioConverter(from: input, to: output) else {
            throw AppError("Cannot convert this microphone's audio format.")
        }
        self.converter = converter
        self.output = output
        (stream, continuation) = AsyncStream.makeStream()
    }

    func push(_ buffer: AVAudioPCMBuffer) throws -> Float {
        var rms: Float = 0
        if let samples = buffer.floatChannelData, buffer.frameLength > 0 {
            vDSP_rmsqv(samples[0], 1, &rms, vDSP_Length(buffer.frameLength))
        }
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
        if converted.frameLength > 0 { continuation.yield(AnalyzerInput(buffer: converted)) }
        return min(1, max(0, (20 * log10(max(0.00001, rms)) + 58) / 50))
    }

    func end() { continuation.finish() }
}

@MainActor
final class Dictation {
    private let engine = AVAudioEngine()
    private let transcriber = SpeechTranscriber(locale: Locale(identifier: "en-US"), preset: .progressiveTranscription)
    private lazy var analyzer = SpeechAnalyzer(modules: [transcriber])
    private var feed: AudioFeed?
    private var results: Task<String, Error>?
    private var tapped = false
    var onText: (String) -> Void = { _ in }
    var onLevel: (Float) -> Void = { _ in }
    var onError: (Error) -> Void = { _ in }

    func start(onReady: () -> Void) async throws {
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            throw AppError("Allow microphone access in System Settings → Privacy & Security → Microphone, then reopen TypeAloud.")
        }
        try Task.checkCancellation()
        let node = engine.inputNode
        let input = node.outputFormat(forBus: 0)
        guard input.channelCount > 0, input.sampleRate > 0 else {
            throw AppError("No audio input. Connect a microphone and try again.")
        }
        let feed = try await prepare(input: input)
        try Task.checkCancellation()
        node.installTap(onBus: 0, bufferSize: 1024, format: input, block: Self.tap(feed, owner: self))
        tapped = true
        engine.prepare()
        try engine.start()
        onReady()
    }

    // Create the closure outside MainActor so the audio thread never hops executors synchronously.
    nonisolated private static func tap(_ feed: AudioFeed, owner: Dictation) -> AVAudioNodeTapBlock {
        { [weak owner] buffer, _ in
            do {
                let level = try feed.push(buffer)
                Task { @MainActor in owner?.onLevel(level) }
            } catch {
                Task { @MainActor in owner?.onError(error) }
            }
        }
    }

    func prepare(input: AVAudioFormat) async throws -> AudioFeed {
        guard SpeechTranscriber.isAvailable else { throw AppError("Apple speech transcription is unavailable.") }
        if let assets = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await assets.downloadAndInstall()
        }
        guard let output = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw AppError("Apple's English speech model is unavailable.")
        }
        try Task.checkCancellation()
        let feed = try AudioFeed(from: input, to: output)
        self.feed = feed
        results = Task { [weak self, transcriber] in
            var final = ""
            do {
                for try await part in transcriber.results {
                    try Task.checkCancellation()
                    let text = final + String(part.text.characters)
                    if part.isFinal { final = text }
                    self?.onText(text)
                }
                return final.trimmingCharacters(in: .whitespacesAndNewlines)
            } catch {
                if !Task.isCancelled { self?.onError(error) }
                throw error
            }
        }
        try await analyzer.start(inputSequence: feed.stream)
        return feed
    }

    private func stopInput() {
        if tapped {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            tapped = false
        }
        feed?.end()
    }

    func finish() async throws -> String {
        stopInput()
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        return try await results?.value ?? ""
    }

    func cancel() {
        stopInput()
        results?.cancel()
        if feed != nil { Task { await analyzer.cancelAndFinishNow() } }
    }
}
