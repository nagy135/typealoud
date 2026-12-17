import AppKit
import AVFoundation
import SwiftUI

@main
struct Checks {
    @MainActor static func main() async throws {
        let suite = "TypeAloudTest-" + UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        let session = Session(destination: nil, store: store)
        precondition(session.preferences.provider == .none)
        let raw = "  um, no cleanup!\n"
        let unchanged = try await Cleanup(preferences: session.preferences).run(raw)
        precondition(unchanged == raw)
        session.preferences.provider = .codex
        session.preferences.profile = Profile(model: "example", effort: "medium", prompt: "Edit / \"test\"\nnow.")
        let codex = session.preferences.profile
        session.preferences.provider = .claude
        precondition(session.preferences.profile == Profile())
        session.preferences.profile.model = "sonnet"
        let saved = Preferences.load(from: store)
        precondition(saved.codex == codex && saved.claude.model == "sonnet")
        let args = try Cleanup(preferences: saved).arguments()
        precondition(args.contains("--restricted") && args.contains("sonnet"))
        precondition(!args.contains("example"))
        session.preferences.provider = .codex
        let codexArgs = try Cleanup(preferences: session.preferences).arguments()
        precondition(codexArgs.contains("model_reasoning_effort=\"medium\""))
        precondition(codexArgs.contains("read-only") && codexArgs.contains("example"))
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
            precondition(answer == input)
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
            precondition(board.string(forType: .string) == "First")
        }
        precondition(board.string(forType: .string) == "Before")
        try await Clipboard.withText("Second", on: board) {
            board.clearContents()
            board.setString("New copy", forType: .string)
        }
        precondition(board.string(forType: .string) == "New copy")
        print("PASS  Clipboard restoration and intervening copies")

        let audio = try AVAudioFile(forReading: URL(fileURLWithPath: CommandLine.arguments[1]))
        let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 1024)!
        let feed = try await session.speech.prepare(input: audio.processingFormat)
        session.preferences.provider = .none
        session.phase = .recording
        var peak: Float = 0
        while audio.framePosition < audio.length {
            try audio.read(into: buffer)
            let level = try feed.push(buffer)
            peak = max(peak, level)
            session.speech.onLevel(level)
        }
        session.confirm()
        for _ in 0..<200 where session.phase == .finishing {
            try await Task.sleep(for: .milliseconds(50))
        }
        print("Transcript", session.text, session.detail)
        guard session.phase == .recovery, peak > 0.1, session.text.lowercased().contains("friday"),
              session.text.lowercased().contains("agenda") else {
            throw AppError("Missing or incomplete speech recognition")
        }
        print("PASS  Real SpeechAnalyzer stream, finalization and missing destination fallback")
        var dismissed = false
        session.quit = { dismissed = true }
        session.cancel()
        precondition(dismissed)
        print("PASS  Dismissal")
    }
}
