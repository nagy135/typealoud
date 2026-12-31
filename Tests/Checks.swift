import AppKit
import AVFoundation
import Testing
@testable import TypeAloud

@MainActor private final class TestMicrophone: MicrophoneInput {
    var isRunning = false
    var isBluetooth = false
    var starts = 0
    private var tap: MicrophoneTap?

    func start(tap: @escaping MicrophoneTap) throws {
        starts += 1
        self.tap = tap
        isRunning = true
    }

    func send(_ buffer: AVAudioPCMBuffer) {
        tap?(buffer)
    }

    func play(_ audio: AVAudioFile) throws {
        audio.framePosition = 0
        let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 1024)!
        while audio.framePosition < audio.length {
            try audio.read(into: buffer)
            send(buffer)
        }
    }

    func stop() {
        tap = nil
        isRunning = false
    }
}

@Suite(.serialized)
struct Checks {
    @MainActor private func sample(short: Bool = false, _ words: String? = nil) throws -> AVAudioFile {
        let temp = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + (short ? ".wav" : ".aiff"))
        defer { try? FileManager.default.removeItem(at: temp) }
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", "Samantha", "-o", temp.path] + (short
            ? ["--file-format=WAVE", "--data-format=LEI16@16000", "Hello world"]
            : [words ?? "Please move the meeting to Friday at three. Send the updated agenda to the entire team."])
        try say.run()
        say.waitUntilExit()
        return try AVAudioFile(forReading: temp)
    }

    @Test @MainActor func microphoneRecovery() {
        let device = TestMicrophone()
        let mic = Microphone(device: device)
        var retries = 0
        var failed = false
        mic.reconnecting = { retries += 1 }
        mic.failed = { _ in failed = true }
        mic.start { _ in }
        mic.received(frames: 1024, nonzero: true)
        device.isRunning = false
        mic.check()
        #expect(device.isRunning && device.starts == 2 && retries == 1)
        mic.check(now: .now.advanced(by: .seconds(3)))
        #expect(device.starts == 3 && retries == 2)
        // Silent buffers are still successful capture. Stable audio resets the retry limit.
        mic.received(frames: 16_000, nonzero: false)
        mic.check()
        #expect(device.starts == 3)
        for _ in 0..<4 {
            device.isRunning = false
            mic.check()
        }
        #expect(failed && !device.isRunning && retries == 5)
        mic.check()
        #expect(device.starts == 6)
        mic.start { _ in }
        mic.stop()
        mic.check()
        #expect(!device.isRunning && device.starts == 7)
    }

    @Test @MainActor func inputReadiness() {
        let device = TestMicrophone()
        let mic = Microphone(device: device)
        mic.start { _ in }
        defer { mic.stop() }
        #expect(!mic.received(frames: 1024, nonzero: false))
        #expect(mic.received(frames: 1024, nonzero: true))
        let oldInput = ContinuousClock.now
        device.isBluetooth = true
        device.isRunning = false
        mic.check()
        #expect(!mic.received(frames: 24_000, nonzero: true, capturedAt: oldInput))
        for _ in 0..<4 { #expect(!mic.received(frames: 1024, nonzero: true)) }
        #expect(mic.received(frames: 1024, nonzero: true))
        // Once ready, quiet pauses between words must not turn off the red dot.
        #expect(mic.received(frames: 1024, nonzero: false))
        mic.setPaused(true)
        #expect(!mic.received(frames: 1024, nonzero: true))
        mic.setPaused(false)
        // A noise-gated input may stay silent until the user speaks.
        for _ in 0..<23 { #expect(!mic.received(frames: 1024, nonzero: false)) }
        #expect(mic.received(frames: 1024, nonzero: false))
    }

    @Test @MainActor func recorderStatus() {
        let suite = "TypeAloudTest-" + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        let session = Session(destination: nil, store: store)
        let speech = session.speech
        speech.onStatus("Downloading Apple… 42%")
        #expect(session.placeholder == "Downloading Apple… 42%")
        speech.onAudio(0.1)
        #expect(session.placeholder == "Speak now")
        #expect(session.listeningHint == "Downloading Apple… 42% Audio is buffered.")
        speech.onStatus("")
        speech.onReconnect()
        #expect(session.title == "Reconnecting microphone")
        #expect(session.placeholder == "Checking microphone input…")
        speech.onAudio(0.1)
        #expect(session.isListening && session.placeholder == "Speak now")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TEST_PARAKEET"] == "1"))
    @MainActor func bluetoothStartup() async throws {
        let suite = "TypeAloudTest-" + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        store.set(RecognitionEngine.parakeet.rawValue, forKey: "recognition")
        let device = TestMicrophone()
        device.isBluetooth = true
        let speech = Dictation(microphone: Microphone(device: device))
        let session = Session(destination: nil, store: store, speech: speech)
        let audio = try sample()
        try speech.startCapture()
        defer { speech.cancel() }
        // Match AudioQueue's 20 ms, 16 kHz Int16 packets. Each delivery owns its samples.
        let format = try Dictation.inputFormat()
        func send(_ sample: Int16 = 0) async throws {
            let goal = speech.recordedFrames + 320
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 320)!
            buffer.frameLength = 320
            buffer.int16ChannelData![0].initialize(repeating: sample, count: 320)
            device.send(buffer)
            for _ in 0..<100 where speech.recordedFrames < goal {
                try await Task.sleep(for: .milliseconds(5))
            }
            try #require(speech.recordedFrames == goal)
        }
        // Silent startup, then an isolated blip. The 320 ms boundary alone isn't enough.
        for _ in 0..<14 { try await send() }
        try await send(1)
        try await send()
        try await send(-1)
        #expect(!session.isListening && session.phase == .starting)
        try await send(1)
        #expect(session.isListening && session.placeholder == "Speak now")
        #expect(!speech.hasSignal)
        session.setEditorOpen(true)
        #expect(!session.isListening)
        session.setEditorOpen(false)
        try await send()
        #expect(!session.isListening && session.reconnecting)
        // Speech that starts before the cue still goes to Parakeet in full.
        try device.play(audio)
        for _ in 0..<100 where !session.isListening { try await Task.sleep(for: .milliseconds(5)) }
        #expect(session.isListening)
        let text = try await speech.finish().lowercased()
        #expect(text.hasPrefix("please move") && text.contains("team"))
    }

    @Test func voiceCommand() {
        #expect(VoiceCommand.removed(from: "Change its color. Dictation finished") == "Change its color.")
        #expect(VoiceCommand.removed(from: "Change its color, dictation finished.") == "Change its color")
        #expect(VoiceCommand.removed(from: "Change its color DICTATION, FINISHED!") == "Change its color")
        #expect(VoiceCommand.removed(from: "Dictation finished.") == "")
        #expect(VoiceCommand.removed(from: "The dictation finished early.") == nil)
        #expect(VoiceCommand.removed(from: "Dictation finish") == nil)
        #expect(VoiceCommand.removed(from: "Predictation finished") == nil)
        #expect(!VoiceCommand.isDue(quietFrames: 31_999, unchangedFrames: 32_000))
        #expect(!VoiceCommand.isDue(quietFrames: 40_000, unchangedFrames: 7_999))
        #expect(VoiceCommand.isDue(quietFrames: 32_000, unchangedFrames: 8_000))
        #expect(VoiceCommand.isDue(quietFrames: 0, unchangedFrames: 64_000))
    }

    enum Ending: String, CaseIterable { case quiet, noisy, commandOnly, midSentence }

    // Runs at live speed because the preview has to keep up with the microphone.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TEST_PARAKEET"] == "1"), arguments: Ending.allCases)
    @MainActor func finishByVoice(_ ending: Ending) async throws {
        let suite = "TypeAloudTest-" + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        store.set(RecognitionEngine.parakeet.rawValue, forKey: "recognition")
        let device = TestMicrophone()
        let speech = Dictation(microphone: Microphone(device: device))
        let session = Session(destination: nil, store: store, speech: speech)
        session.preferences.provider = .none
        defer { session.cancel() }
        var closed = false
        session.onClose = { closed = true }
        let words = switch ending {
        case .quiet, .noisy: "Please move the meeting to Friday. Dictation finished."
        case .commandOnly: "Dictation finished."
        case .midSentence: "The dictation finished early, so move the meeting to Friday."
        }
        let audio = try sample(words)
        try speech.startCapture()
        for _ in 0..<600 where !session.recognitionStatus.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        let format = audio.processingFormat
        let frames = AVAudioFrameCount(format.sampleRate / 10)
        let clock = ContinuousClock(), start = clock.now
        let spoken = Double(audio.length) / format.sampleRate
        var stopped: Double?
        for i in 1...Int((spoken + 7) * 10) {
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
            if audio.framePosition < audio.length {
                try audio.read(into: buffer, frameCount: frames)
            } else {
                buffer.frameLength = frames
                for j in 0..<Int(frames) {
                    buffer.floatChannelData![0][j] = ending == .noisy ? .random(in: -0.02...0.02) : 0
                }
            }
            device.send(buffer)
            try await Task.sleep(until: start + .milliseconds(i * 100))
            if session.phase != .recording && session.phase != .starting {
                stopped = Double(i) / 10 - spoken
                break
            }
        }
        for _ in 0..<200 where session.phase == .finishing && !closed { try await Task.sleep(for: .milliseconds(25)) }
        print("Finish by voice", ending, stopped ?? -1, session.phase, session.text)
        switch ending {
        case .quiet, .noisy:
            try #require(stopped != nil)
            #expect(session.phase == .recovery && !device.isRunning)
            #expect(session.text.lowercased().contains("friday") && !session.text.lowercased().contains("dictation"))
            #expect(session.history.entries.map(\.text) == [session.text])
        case .commandOnly:
            #expect(stopped != nil && closed && session.history.entries.isEmpty)
        case .midSentence:
            #expect(stopped == nil && session.phase == .recording)
            #expect(session.text.lowercased().contains("dictation finished early"))
        }
    }

    @Test @MainActor func queueInputLevels() async throws {
        let format = try Dictation.inputFormat()
        let feed = AudioFeed(output: format)
        for sample: Int16 in [0, -1, .min] {
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 320)!
            buffer.frameLength = 320
            buffer.int16ChannelData![0].initialize(repeating: sample, count: 320)
            try feed.push(buffer)
        }
        feed.end()
        var chunks: [AudioFeed.Chunk] = []
        for await chunk in feed.stream { chunks.append(chunk) }
        #expect(chunks.map(\.frames) == [320, 320, 320])
        #expect(chunks.map(\.nonzero) == [false, true, true])
        #expect(chunks.map(\.level) == [0, 0, 1])
    }

    @Test @MainActor func dictationShortcut() {
        let session = Session(destination: nil)
        defer { session.cancel() }
        var presentations = 0
        session.present = { presentations += 1 }
        let shortcut = Shortcut { session.handleShortcut() }

        shortcut.setPressed(true)
        #expect(presentations == 1)
        session.speech.onAudio(0.1)
        // Holding the shortcut as the microphone becomes ready must not finish.
        shortcut.setPressed(true)
        #expect(session.phase == .recording)
        shortcut.setPressed(false)

        session.setEditorOpen(true)
        shortcut.setPressed(true)
        shortcut.setPressed(false)
        #expect(session.isPaused && session.phase == .recording && presentations == 2)

        session.setEditorOpen(false)
        session.speech.onAudio(0.1)
        shortcut.setPressed(true)
        #expect(session.phase == .finishing && presentations == 2)
    }

    @Test @MainActor func consecutiveDictations() throws {
        let suite = "TypeAloudTest-" + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        let device = TestMicrophone()
        var closed = 0
        for count in 1...2 {
            let speech = Dictation(microphone: Microphone(device: device))
            let session = Session(destination: nil, store: store, speech: speech)
            session.onClose = { closed += 1 }
            #expect(!device.isRunning && session.text.isEmpty && session.phase == .starting)
            var capturingAtLoad = false
            speech.onStatus = { _ in capturingAtLoad = device.isRunning }
            try speech.startCapture()
            #expect(capturingAtLoad && device.starts == count)
            speech.onText("Draft")
            session.cancel()
            session.cancel()
            #expect(!device.isRunning && closed == count)
            #expect(session.history.entries.isEmpty)
        }
    }

    @Test @MainActor func dictationHistory() throws {
        let suite = "TypeAloudTest-" + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        let history = History(store: store)
        history.record(" \n\t")
        #expect(history.entries.isEmpty)
        for i in 1...History.limit { history.record("Output \(i)") }
        let output = "  First line\nSecond line 🎙️"
        history.record(output)

        let session = Session(destination: nil, store: store)
        session.speech.onAudio(0.1)
        session.speech.onText("Current draft")
        session.setEditorOpen(true)
        defer { session.cancel() }
        let entries = session.history.entries
        #expect(entries.count == History.limit)
        #expect(entries.last?.text == "Output 2")
        let newest = try #require(entries.first)
        #expect(newest.id == history.entries.first?.id)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        #expect(newest.copy(to: board))
        #expect(board.string(forType: .string) == output)
        #expect(entries[1].copy(to: board))
        #expect(board.string(forType: .string) == "Output \(History.limit)")
        #expect(session.isPaused && session.text == "Current draft")
        session.history.clear()
        #expect(History(store: store).entries.isEmpty)
    }

    @Test @MainActor func historyPlacement() {
        let screen = NSRect(x: -1280, y: 80, width: 1280, height: 720)
        let size = NSSize(width: 470, height: 312)
        var recorder = NSRect(x: -990, y: 120, width: 470, height: 206)
        let above = TypeAloud.historyLayout(recorder: recorder, history: size, screen: screen)
        #expect(above.recorder == recorder.origin && above.history.y == recorder.maxY + 8)
        recorder.origin = NSPoint(x: -400, y: 550)
        let adjusted = TypeAloud.historyLayout(recorder: recorder, history: size, screen: screen)
        #expect(screen.contains(NSRect(origin: adjusted.history, size: size)))
        #expect(screen.contains(NSRect(origin: adjusted.recorder, size: recorder.size)))
        #expect(adjusted.recorder.x == adjusted.history.x)
        #expect(adjusted.history.y == adjusted.recorder.y + recorder.height + 8)
    }

    @Test @MainActor func pauseDuringStartupAndCancel() throws {
        let suite = "TypeAloudTest-" + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        let device = TestMicrophone()
        let speech = Dictation(microphone: Microphone(device: device))
        let session = Session(destination: nil, store: store, speech: speech)
        session.setEditorOpen(true)
        try speech.startCapture()
        #expect(session.isPaused && !device.isRunning && device.starts == 0)
        session.setEditorOpen(false)
        #expect(device.isRunning && device.starts == 1)
        session.setEditorOpen(true)
        session.cancel()
        session.setEditorOpen(false)
        #expect(!device.isRunning && device.starts == 1)
    }

    @Test @MainActor func pauseForEditors() async throws {
        let suite = "TypeAloudTest-" + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        let device = TestMicrophone()
        let mic = Microphone(device: device)
        let speech = Dictation(microphone: mic)
        let session = Session(destination: nil, store: store, speech: speech)
        let before = try sample()
        let after = try sample(short: true)
        try speech.startCapture()
        defer { speech.cancel() }
        try device.play(before)
        for _ in 0..<200 where session.text.isEmpty {
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(session.phase == .recording && !session.text.isEmpty)
        let frames = speech.recordedFrames
        let preview = session.text
        session.setEditorOpen(true)
        #expect(session.isPaused && !device.isRunning && session.text == preview)
        #expect(session.levels.allSatisfy { $0 == 0 } && session.action == nil)
        session.confirm()
        session.addWord("TypeAloud")
        session.setEditorOpen(true)
        mic.check(now: .now.advanced(by: .seconds(30)))
        try device.play(before)
        try await Task.sleep(for: .milliseconds(50))
        #expect(session.phase == .recording && !device.isRunning && device.starts == 1)
        #expect(speech.recordedFrames == frames)
        session.setEditorOpen(false)
        session.setEditorOpen(false)
        #expect(!session.isPaused && device.isRunning && device.starts == 2)
        try device.play(after)
        let text = try await speech.finish().lowercased()
        #expect(speech.recordedFrames == frames + Int(after.length))
        #expect(text.contains("friday") && text.contains("hello"))
        #expect(text.components(separatedBy: "meeting").count == 2)
        #expect(!device.isRunning)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TEST_PARAKEET"] == "1"))
    @MainActor func blankTranscriptRetriesOnce() async throws {
        let speech = Dictation()
        speech.select(.parakeet)
        var retries = 0
        speech.onStatus = { if $0.hasPrefix("Retrying") { retries += 1 } }
        let feed = try speech.prepare()
        defer { speech.cancel() }
        // A steady tone moves the meter but contains no words to recognize.
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let tone = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000)!
        tone.frameLength = 16_000
        for i in 0..<16_000 {
            tone.floatChannelData![0][i] = 0.1 * sin(2 * Float.pi * 440 * Float(i) / 16_000)
        }
        try feed.push(tone)
        let result = try await speech.finish()
        #expect(speech.hasSignal && retries == 1)
        #expect(result.isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TEST_PARAKEET"] == "1"))
    @MainActor func shortPhraseAfterFormatChange() async throws {
        let suite = "TypeAloudTest-" + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        store.set(RecognitionEngine.parakeet.rawValue, forKey: "recognition")
        let session = Session(destination: nil, store: store)
        let feed = try session.speech.prepare()
        defer { session.speech.cancel() }
        #expect(session.phase == .starting && session.elapsed == 0)
        func silence(rate: Double, frames: AVAudioFrameCount) throws {
            let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
            buffer.frameLength = frames
            buffer.floatChannelData![0].initialize(repeating: 0, count: Int(frames))
            try feed.push(buffer)
        }
        try silence(rate: 44_100, frames: 4410)
        let audio = try sample(short: true)
        let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 1024)!
        func speak() throws {
            audio.framePosition = 0
            while audio.framePosition < audio.length {
                try audio.read(into: buffer)
                try feed.push(buffer)
            }
        }
        try speak()
        try silence(rate: 16_000, frames: 12_800)
        for _ in 0..<100 where session.text.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
        }
        print("Short phrase preview", session.elapsed, session.text, session.detail)
        #expect(session.phase == .recording && session.elapsed == 1)
        #expect(session.text.lowercased().contains("hello"))
        try speak()
        let result = try await session.speech.finish()
        print("Continued after pause", result)
        #expect(!result.contains(" ."))
        #expect(result.lowercased().components(separatedBy: "hello").count == 3)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TEST_PARAKEET"] == "1"))
    @MainActor func parakeet() async throws {
        // Starting from saved settings should use Parakeet before any settings UI opens.
        let suite = "TypeAloudTest-" + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        store.set(RecognitionEngine.parakeet.rawValue, forKey: "recognition")
        let session = Session(destination: nil, store: store)
        let audio = try sample()
        let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 1024)!
        let clock = ContinuousClock()
        let start = clock.now
        let feed = try session.speech.prepare()
        session.phase = .recording
        #expect(session.speech.selected == .parakeet)
        while audio.framePosition < audio.length {
            try audio.read(into: buffer)
            try feed.push(buffer)
        }
        // The entire utterance arrived before the model loading task got to run.
        for _ in 0..<1200 where !session.recognitionStatus.isEmpty && session.phase == .recording {
            try await Task.sleep(for: .milliseconds(50))
        }
        print("Parakeet ready after", start.duration(to: clock.now))
        for _ in 0..<200 where session.text.isEmpty && session.phase == .recording {
            try await Task.sleep(for: .milliseconds(50))
        }
        print("Live preview", session.text, session.detail)
        try #require(!session.text.isEmpty)
        session.setEditorOpen(true)
        session.recognition = .apple
        #expect(session.isPaused && session.text.isEmpty)
        for _ in 0..<200 where session.text.isEmpty && session.phase == .recording {
            try await Task.sleep(for: .milliseconds(50))
        }
        print("Apple replay", session.text, session.detail)
        try #require(!session.text.isEmpty)
        session.recognition = .parakeet
        session.setEditorOpen(false)
        // Enter before the new engine is ready must wait for all buffered words.
        session.confirm()
        for _ in 0..<600 where session.phase == .finishing {
            try await Task.sleep(for: .milliseconds(50))
        }
        print("Parakeet replay", session.text, session.detail)
        let text = session.text.lowercased()
        #expect(session.phase == .recovery)
        #expect(text.contains("please") && text.contains("friday") && text.contains("team"))
        #expect(text.components(separatedBy: "meeting").count == 2)
        session.speech.cancel()
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TEST_PARAKEET"] == "1"))
    @MainActor func vocabularyReplay() async throws {
        let suite = "TypeAloudTest-" + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        let session = Session(destination: nil, store: store)
        session.recognition = .parakeet
        let audio = try sample()
        let feed = try session.speech.prepare()
        defer { session.speech.cancel() }
        let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 1024)!
        while audio.framePosition < audio.length {
            try audio.read(into: buffer)
            try feed.push(buffer)
        }
        func waitForMeeting() async throws {
            for _ in 0..<300 where !session.text.lowercased().contains("meeting") {
                try await Task.sleep(for: .milliseconds(50))
            }
            try #require(session.text.lowercased().contains("meeting"))
        }
        try await waitForMeeting()
        let frames = session.speech.recordedFrames
        session.setEditorOpen(true)
        session.addWord("MeetING")
        session.setEditorOpen(false)
        try await waitForMeeting()
        #expect(session.text.contains("MeetING"))
        session.setEditorOpen(true)
        session.boostVocabulary = false
        session.setEditorOpen(false)
        let raw = try await session.speech.finish()
        #expect(raw.contains("meeting") && !raw.contains("MeetING"))
        #expect(session.speech.recordedFrames == frames)
    }

    @Test @MainActor func cancelDuringStartup() async throws {
        let speech = Dictation()
        var received = false
        speech.onText = { _ in received = true }
        speech.onError = { _ in received = true }
        let audio = try sample()
        let feed = try speech.prepare()
        let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 1024)!
        try audio.read(into: buffer)
        try feed.push(buffer)
        speech.cancel()
        try await Task.sleep(for: .milliseconds(100))
        #expect(!received)
    }

    @Test @MainActor func personalDictionary() async throws {
        let suite = "TypeAloudTest-" + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        var prefs = Preferences(provider: .claude)
        prefs.claude.prompt = "Keep my formatting."
        prefs.codex.prompt = "Keep my lists."
        prefs.save(to: store)
        let session = Session(destination: nil, store: store)
        #expect(session.dictionary.isEmpty)
        let original = try Cleanup(preferences: prefs).arguments()
        #expect(!original.joined().contains("personal dictionary"))

        session.phase = .recording
        session.text = "Open type aloud."
        #expect(session.addWord("  TypeAloud  "))
        #expect(!session.addWord("typealoud"))
        #expect(!session.addWord("   \n "))
        #expect(session.addWord("T3   Code"))
        #expect(session.addWord("Žilina"))
        #expect(session.addWord(#"A/B "Test" C++"#))
        #expect(session.dictionary == [#"A/B "Test" C++"#, "Žilina", "T3 Code", "TypeAloud"])
        #expect(session.phase == .recording && session.text == "Open type aloud.")
        let restored = Session(destination: nil, store: store)
        #expect(restored.dictionary == session.dictionary)
        #expect(restored.preferences == prefs)
        restored.removeWord("Žilina")
        let words = restored.dictionary
        #expect(Session(destination: nil, store: store).dictionary == words)

        for provider in [Provider.claude, .codex] {
            prefs.provider = provider
            let args = try Cleanup(preferences: prefs, dictionary: words).arguments()
            let instructions: String
            if provider == .claude {
                let index = try #require(args.firstIndex(of: "--system-prompt"))
                instructions = args[index + 1]
            } else {
                let prefix = "developer_instructions="
                let option = try #require(args.first { $0.hasPrefix(prefix) })
                instructions = try JSONDecoder().decode(String.self, from: Data(option.dropFirst(prefix.count).utf8))
            }
            #expect(instructions.contains(prefs.profile.prompt))
            #expect(instructions.contains("spelling hints"))
            #expect(!instructions.contains("Žilina"))
            let entries = try #require(instructions.split(separator: "\n").last)
            #expect(try JSONDecoder().decode([String].self, from: Data(entries.utf8)) == words)
        }
        let raw = Cleanup(preferences: Preferences(), dictionary: words)
        #expect(try raw.arguments().isEmpty)
        let result = try await raw.run(session.text)
        #expect(result == "Open type aloud.")
        for word in words { restored.removeWord(word) }
        #expect(restored.dictionary.isEmpty)
        #expect(try Cleanup(preferences: restored.preferences, dictionary: restored.dictionary).arguments() == original)
    }

    @Test func cleanupCatalog() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let directory = home.appending(path: "cache/model-catalog")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let claude = """
        {"catalog":{"config":{"models":[
            {"id":"claude-opus-5-2"},{"id":"claude-haiku-4-5-20251001"},
            {"id":"claude-opus-5-10"},{"id":"claude-sonnet-5-5"},
            {"id":"claude-opus-5"},{"id":"claude-haiku-5-5"}
        ]}}}
        """
        let codex = """
        {"models":[
            {"slug":"gpt-6-sol"},{"slug":"gpt-6.3-astra"},{"slug":"gpt-6.10-sol"},
            {"slug":"gpt-6.2-sol"},{"slug":"gpt-6.2-astra"},{"slug":"gpt-7-sol","visibility":"hide"},
            {"slug":"gpt-reserve","visibility":"hide"},{"slug":"codex-auto-review","visibility":"hide"}
        ]}
        """
        let cache = home.appending(path: "models_cache.json")
        try Data(codex.utf8).write(to: cache)
        try Data(claude.utf8).write(to: directory.appending(path: "account-cc.json"))
        try Data("invalid".utf8).write(to: directory.appending(path: "broken-cc.json"))
        let catalog = Catalog.load(claude: home, codex: home)
        #expect(catalog.models(.none).isEmpty)
        #expect(catalog.models(.claude).map(\.name) == ["Claude Opus 5.10", "Claude Haiku 5.5", "Claude Sonnet 5.5"])
        #expect(catalog.models(.codex).map(\.name) == ["GPT-6.10 Sol", "GPT-6.3 Astra", "GPT Reserve", "Codex Auto Review"])
        #expect(catalog.selection(Preferences(provider: .claude)) == "claude-sonnet-5-5")
        let legacy = """
        {"provider":"Claude","claude":{"model":"opus","effort":"max","prompt":"Keep lists."},
        "codex":{"model":"gpt-6.2-sol","effort":"high","prompt":"Keep names."}}
        """
        var prefs = try JSONDecoder().decode(Preferences.self, from: Data(legacy.utf8))
        #expect(prefs.claude.prompt == "Keep lists." && prefs.codex.prompt == "Keep names.")
        #expect(catalog.selection(prefs) == "claude-opus-5-10")
        prefs.profile.model = "claude-opus-5"
        let args = try Cleanup(preferences: prefs, catalog: catalog).arguments()
        #expect(args.suffix(4) == ["--effort", "low", "--model", "claude-opus-5-10"])
        prefs.provider = .codex
        let codexArgs = try Cleanup(preferences: prefs, catalog: catalog).arguments()
        #expect(codexArgs.suffix(5) == ["-c", #"model_reasoning_effort="low""#, "--model", "gpt-6.10-sol", "-"])
        try Data().write(to: cache)
        let fallback = Catalog.load(claude: directory, codex: home)
        #expect(fallback.models(.claude).contains { $0.family == "opus" && !$0.version.isEmpty })
        #expect(!fallback.models(.codex).isEmpty)
    }

    @Test @MainActor func checks() async throws {
        let suite = "TypeAloudTest-" + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        let session = Session(destination: nil, store: store)
        #expect(session.preferences.provider == .none)
        let raw = "  um, no cleanup!\n"
        let unchanged = try await Cleanup(preferences: session.preferences).run(raw)
        #expect(unchanged == raw)
        session.preferences.provider = .codex
        session.preferences.profile = Profile(model: "gpt-6.2-sol", prompt: "Edit / \"test\"\nnow.")
        let codex = session.preferences.profile
        session.preferences.provider = .claude
        #expect(session.preferences.profile == Profile())
        session.preferences.profile.model = "sonnet"
        let saved = Preferences.load(from: store)
        #expect(saved.codex == codex && saved.claude.model == "sonnet")
        let catalog = Catalog(claude: ["claude-sonnet-5-5"], codex: ["gpt-6.2-sol"])
        let args = try Cleanup(preferences: saved, catalog: catalog).arguments()
        #expect(args.contains("--restricted") && args.contains("claude-sonnet-5-5"))
        #expect(!args.contains("gpt-6.2-sol"))
        session.preferences.provider = .codex
        let codexArgs = try Cleanup(preferences: session.preferences, catalog: catalog).arguments()
        #expect(codexArgs.contains("model_reasoning_effort=\"low\""))
        #expect(codexArgs.contains("read-only") && codexArgs.contains("gpt-6.2-sol"))
        session.recognition = .parakeet
        let restored = Session(destination: nil, store: store)
        #expect(restored.speech.selected == .parakeet)
        #expect(restored.preferences == session.preferences)
        session.recognition = .apple
        print("PASS  Preferences, provider isolation, raw text and CLI arguments")

        let dir = FileManager.default.temporaryDirectory.appending(path: suite)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let stub = dir.appending(path: "stub")
        func writeStub(_ script: String) throws {
            try ("#!/bin/sh\n" + script + "\n").write(to: stub, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stub.path)
        }
        try writeStub("if [ \"$1\" = exec ]; then cat > result.txt; else cat; fi")
        for provider in [Provider.codex, .claude] {
            let item = Cleanup(preferences: Preferences(provider: provider), executableOverride: stub)
            let input = "hello\nworld $(echo 123) 🐚"
            let answer = try await item.run(input)
            #expect(answer == input)
        }
        let runner = Cleanup(preferences: saved, executableOverride: stub)
        try writeStub("echo failed; exit 1")
        do { _ = try await runner.run(raw); fatalError("accepted failed CLI output") }
        catch is AppError {}
        try writeStub("exec sleep 10")
        do { _ = try await runner.run(raw, timeout: 0.1); fatalError("missed timeout") }
        catch is AppError {}
        let run = Task { try await runner.run(raw) }
        try await Task.sleep(for: .milliseconds(90))
        run.cancel()
        do { _ = try await run.value; fatalError("ignored cancellation") }
        catch is CancellationError {}
        print("PASS  CLI input, output, failure, timeout and cancellation")

        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("Before", forType: .string)
        try await Clipboard.withText("First", on: board) {
            #expect(board.string(forType: .string) == "First")
        }
        #expect(board.string(forType: .string) == "Before")
        try await Clipboard.withText("Second", on: board) {
            board.clearContents()
            board.setString("New copy", forType: .string)
        }
        #expect(board.string(forType: .string) == "New copy")
        print("PASS  Clipboard restoration and intervening copies")

        let audio = try sample()
        let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 1024)!
        let feed = try session.speech.prepare()
        session.preferences.provider = .none
        session.phase = .recording
        while audio.framePosition < audio.length {
            try audio.read(into: buffer)
            try feed.push(buffer)
        }
        session.handleShortcut()
        for _ in 0..<200 where session.phase == .finishing {
            try await Task.sleep(for: .milliseconds(50))
        }
        print("Transcript", session.text, session.detail)
        guard session.phase == .recovery, session.text.lowercased().contains("friday"),
              session.text.lowercased().contains("agenda") else {
            throw AppError("Missing or incomplete speech recognition")
        }
        print("PASS  Real SpeechAnalyzer stream, finalization and missing destination fallback")
        #expect(History(store: store).entries.map(\.text) == [session.text])
        var dismissed = false
        session.onClose = { dismissed = true }
        var presented = false
        session.present = { presented = true }
        session.handleShortcut()
        #expect(presented && !dismissed && session.phase == .recovery)
        session.cancel()
        #expect(dismissed)
        print("PASS  Dismissal")
    }
}
