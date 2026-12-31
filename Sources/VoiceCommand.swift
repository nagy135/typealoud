import Foundation

// Say this at the end of a dictation to finish and paste without the keyboard.
enum VoiceCommand {
    static let phrase = "Dictation finished"

    // Return the transcript without a trailing command, or nil if it doesn't end with one.
    static func removed(from text: String) -> String? {
        let command = #/[\s,;:–—-]*\bdictation[\s,.–—-]+finished[\s.,!?…]*$/#.ignoresCase()
        guard let match = text.firstMatch(of: command) else { return nil }
        return String(text[..<match.range.lowerBound])
    }

    // Previews lag speech, so wait until later words would have appeared. Background noise
    // can keep the input from going quiet. In that case, wait for the preview to stop changing.
    static func isDue(quietFrames: Int, unchangedFrames: Int) -> Bool {
        (quietFrames >= 32_000 && unchangedFrames >= 8_000) || unchangedFrames >= 64_000
    }
}
