@preconcurrency import ApplicationServices
import AppKit
import AVFoundation

@MainActor
final class Session: ObservableObject {
    enum Phase { case starting, recording, finishing, cleaning, retry, access, recovery, failed, pasting }
    @Published var phase = Phase.starting
    @Published var text = ""
    @Published var detail = ""
    @Published var levels = [Float](repeating: 0, count: 48)
    @Published private(set) var isPaused = false
    @Published private(set) var reconnecting = false
    @Published private(set) var disconnected = false
    var elapsed: Int { speech.recordedFrames / 16_000 }
    private let store: UserDefaults
    lazy var history = History(store: store)
    @Published private(set) var dictionary: [String] {
        didSet {
            store.set(dictionary, forKey: "dictionary")
            if !isPaused { configureRecognition() }
        }
    }
    @Published var boostVocabulary: Bool {
        didSet {
            store.set(boostVocabulary, forKey: "boostVocabulary")
            if !isPaused { configureRecognition() }
        }
    }
    lazy var catalog = Catalog.local()
    @Published var preferences: Preferences { didSet { preferences.save(to: store) } }
    @Published var recognition: RecognitionEngine {
        didSet {
            store.set(recognition.rawValue, forKey: "recognition")
            configureRecognition()
        }
    }
    @Published private(set) var recognitionStatus = ""
    var isListening: Bool {
        phase == .recording && !isPaused && !reconnecting && !disconnected
    }

    var placeholder: String {
        if isPaused { return "Click Done or press Escape to resume dictation." }
        if isListening { return "Speak now" }
        if !recognitionStatus.isEmpty { return recognitionStatus }
        if phase == .starting && AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            return "Requesting microphone access…"
        }
        if phase == .starting || reconnecting { return "Checking microphone input…" }
        if phase == .finishing { return "Finishing transcript…" }
        return ""
    }

    var listeningHint: String? {
        guard isListening, text.isEmpty else { return nil }
        if !recognitionStatus.isEmpty { return recognitionStatus + " Audio is buffered." }
        if speech.hasSignal && elapsed >= 5 { return "Audio received. Press Return to finish or ⌘, to try another recognizer." }
        if !speech.hasSignal && elapsed >= 4 { return "Input is quiet. Check your microphone or speak closer." }
        return nil
    }

    @Published private(set) var destination: Destination?
    let speech: Dictation
    var toggleHistory: () -> Void = {}
    var showDictionary: () -> Void = {}
    var showSettings: () -> Void = {}
    var present: () -> Void = {}
    var hide: () -> Void = {}
    var onClose: () -> Void = {}
    private var work: Task<Void, Never>?
    private var raw = ""
    private var askedForAccess = false
    private var closed = false
    private var textFrame = 0
    private var finishedByVoice = false

    init(destination: Destination?, store: UserDefaults = .standard, speech: Dictation = Dictation()) {
        self.speech = speech
        self.store = store
        dictionary = store.stringArray(forKey: "dictionary") ?? []
        boostVocabulary = store.object(forKey: "boostVocabulary") as? Bool ?? true
        preferences = Preferences.load(from: store)
        recognition = store.string(forKey: "recognition").flatMap(RecognitionEngine.init(rawValue:)) ?? .apple
        self.destination = destination
        configureRecognition()
        speech.onStatus = { [weak self] value in self?.recognitionStatus = value }
        speech.onText = { [weak self] value in
            guard let self else { return }
            text = value
            textFrame = self.speech.recordedFrames
        }
        speech.onReconnect = { [weak self] in
            self?.reconnecting = true
            self?.levels = [Float](repeating: 0, count: 48)
        }
        speech.onDisconnect = { [weak self] in
            guard let self else { return }
            reconnecting = false
            disconnected = true
            // Even before the cue, a short utterance can be available to finish.
            if phase == .starting { phase = .recording }
            detail = "Microphone disconnected. Press Return to finish with the audio recorded so far, or Escape to cancel."
        }
        speech.onAudio = { [weak self] level in
            guard let self, !closed, !isPaused, phase == .starting || phase == .recording else { return }
            if phase == .starting { phase = .recording }
            if reconnecting { reconnecting = false }
            levels.removeFirst()
            levels.append(level)
            finishIfSpoken()
        }
        speech.onError = { [weak self] error in self?.fail(error) }
    }

    private func configureRecognition() {
        speech.select(recognition, vocabulary: boostVocabulary ? dictionary : [])
    }

    func setEditorOpen(_ open: Bool) {
        guard !closed, !disconnected, phase == .starting || phase == .recording,
              isPaused != open else { return }
        isPaused = open
        reconnecting = !open && phase == .recording
        levels = [Float](repeating: 0, count: 48)
        // Replay once after a batch of dictionary edits, before the microphone resumes.
        if !open { configureRecognition() }
        speech.microphone.setPaused(open)
    }

    var title: String {
        if isPaused { return "Dictation paused" }
        if reconnecting && (phase == .starting || phase == .recording) { return "Reconnecting microphone" }
        if disconnected && phase == .recording { return "Microphone disconnected" }
        return switch phase {
        case .starting: "Starting dictation"
        case .recording: recognition == .apple ? "Listening" : "Listening · Parakeet"
        case .finishing: "Finishing transcript"
        case .cleaning: "Editing with \(preferences.provider.rawValue)"
        case .retry: "Cleanup failed"
        case .access: "Allow automatic paste"
        case .recovery: "Text ready to copy"
        case .failed: "Recording stopped"
        case .pasting: "Pasting"
        }
    }

    var action: String? {
        if isPaused { return nil }
        return switch phase {
        case .recording: "Paste"
        case .retry: "Retry"
        case .access: "Paste"
        case .recovery: "Copy"
        case .failed: "Close"
        default: nil
        }
    }

    var canConfigure: Bool { [.starting, .recording, .retry, .failed].contains(phase) }
    var canShowHistory: Bool { canConfigure || phase == .access || phase == .recovery }

    func dictionaryEntry(_ input: String) -> String? {
        let term = input.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !term.isEmpty, !dictionary.contains(where: { $0.caseInsensitiveCompare(term) == .orderedSame })
        else { return nil }
        return term
    }

    @discardableResult
    func addWord(_ input: String) -> Bool {
        guard let term = dictionaryEntry(input) else { return false }
        dictionary.insert(term, at: 0)
        return true
    }

    func removeWord(_ term: String) {
        dictionary.removeAll { $0 == term }
    }

    func start() {
        // Start the tap before the synchronous Accessibility query and before showing the panel.
        if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized {
            do { try speech.startCapture() } catch { fail(error) }
        } else {
            work = Task {
                do {
                    try await speech.start()
                } catch { if !Task.isCancelled { fail(error) } }
            }
        }
        destination = Destination.capture()
    }

    private func fail(_ error: Error) {
        guard !closed, [.starting, .recording, .finishing].contains(phase) else { return }
        isPaused = false
        reconnecting = false
        phase = .failed
        detail = error.localizedDescription
        speech.cancel()
    }

    func cancel() {
        guard !closed else { return }
        closed = true
        work?.cancel()
        speech.cancel()
        hide()
        if let app = destination?.app, !app.isTerminated { app.activate(options: []) }
        if (phase == .cleaning || phase == .pasting), let work {
            // Wait for CLI cleanup or clipboard restoration before allowing a new session.
            Task { await work.value; onClose() }
        } else {
            onClose()
        }
    }

    func copy() {
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        cancel()
    }

    func handleShortcut() {
        // Only invoke Paste globally. Retry, Copy and Close require the recorder.
        if !isPaused && (phase == .recording || phase == .access) {
            confirm()
        } else {
            present()
        }
    }

    private func finishIfSpoken() {
        guard isListening,
              VoiceCommand.isDue(quietFrames: speech.quietFrames, unchangedFrames: speech.recordedFrames - textFrame),
              VoiceCommand.removed(from: text) != nil else { return }
        finishedByVoice = true
        confirm()
    }

    func confirm() {
        guard !isPaused else { return }
        switch phase {
        case .recording:
            detail = ""
            reconnecting = false
            phase = .finishing
            work = Task {
                do {
                    raw = try await speech.finish()
                    try Task.checkCancellation()
                    guard phase == .finishing else { return }
                    if finishedByVoice, let spoken = VoiceCommand.removed(from: raw) {
                        raw = spoken
                        // Only the command was spoken, so there is nothing to paste.
                        if raw.isEmpty { cancel(); return }
                    }
                    if raw.isEmpty { fail(AppError("No speech detected. Close and start a new dictation.")); return }
                    await process()
                } catch { if !Task.isCancelled { fail(error) } }
            }
        case .retry:
            phase = .finishing
            work = Task { await process() }
        case .access:
            work = Task { await deliver() }
        case .recovery: copy()
        case .failed: cancel()
        default: break
        }
    }

    private func process() async {
        detail = ""
        text = raw
        let config = preferences
        if config.provider != .none {
            phase = .cleaning
            do {
                let output = try await Cleanup(preferences: config, dictionary: dictionary, catalog: catalog).run(raw)
                try Task.checkCancellation()
                text = output
            } catch {
                guard !Task.isCancelled else { return }
                detail = error.localizedDescription
                phase = .retry
                return
            }
        }
        // Save the finished output once, even if paste needs permission or manual recovery.
        guard !closed, !Task.isCancelled else { return }
        history.record(text)
        await deliver()
    }

    private func deliver() async {
        guard !closed, !Task.isCancelled else { return }
        guard let destination else {
            detail = "No destination found. Copy the text and paste it into your editor."
            phase = .recovery
            return
        }
        guard AXIsProcessTrusted() else {
            phase = .access
            detail = "Enable TypeAloud in Privacy & Security → Accessibility. Return here and press Enter, or copy your text."
            if !askedForAccess {
                askedForAccess = true
                let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
                _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
            } else {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
            }
            return
        }
        phase = .pasting
        hide()
        do {
            try await destination.paste(text)
            guard !closed else { return }
            closed = true
            onClose()
        } catch {
            guard !closed else { return }
            detail = error.localizedDescription
            phase = .recovery
            present()
        }
    }
}
