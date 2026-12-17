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
    @Published var started = Date()
    private let store: UserDefaults
    @Published var preferences: Preferences { didSet { preferences.save(to: store) } }
    let destination: Destination?
    let speech = Dictation()
    var showSettings: () -> Void = {}
    var present: () -> Void = {}
    var hide: () -> Void = {}
    var quit: () -> Void = { NSApp.terminate(nil) }
    private var work: Task<Void, Never>?
    private var raw = ""
    private var askedForAccess = false
    private var closed = false

    init(destination: Destination?, store: UserDefaults = .standard) {
        self.store = store
        preferences = Preferences.load(from: store)
        self.destination = destination
        speech.onText = { [weak self] value in self?.text = value }
        speech.onLevel = { [weak self] value in
            guard let self, phase == .recording else { return }
            levels.removeFirst()
            levels.append(value)
        }
        speech.onError = { [weak self] error in self?.fail(error) }
    }

    var title: String {
        switch phase {
        case .starting: "Preparing microphone"
        case .recording: "Listening"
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
        switch phase {
        case .recording: "Paste"
        case .retry: "Retry"
        case .access: "Paste"
        case .recovery: "Copy"
        case .failed: "Close"
        default: nil
        }
    }

    var canConfigure: Bool { [.starting, .recording, .retry, .failed].contains(phase) }

    func start() {
        work = Task {
            do {
                try await speech.start {
                    started = Date()
                    phase = .recording
                }
            } catch { if !Task.isCancelled { fail(error) } }
        }
    }

    private func fail(_ error: Error) {
        guard !closed, [.starting, .recording, .finishing].contains(phase) else { return }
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
        if phase == .cleaning, let work {
            // Give the cancelled task a turn to stop the CLI and delete its temporary files.
            Task { await work.value; quit() }
        } else {
            quit()
        }
    }

    func copy() {
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        cancel()
    }

    func confirm() {
        switch phase {
        case .recording:
            phase = .finishing
            work = Task {
                do {
                    raw = try await speech.finish()
                    try Task.checkCancellation()
                    guard phase == .finishing else { return }
                    if raw.isEmpty { fail(AppError("No speech detected. Reopen TypeAloud to try again.")); return }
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
                let output = try await Cleanup(preferences: config).run(raw)
                try Task.checkCancellation()
                text = output
            } catch {
                guard !Task.isCancelled else { return }
                detail = error.localizedDescription
                phase = .retry
                return
            }
        }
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
            quit()
        } catch {
            guard !closed else { return }
            detail = error.localizedDescription
            phase = .recovery
            present()
        }
    }
}
