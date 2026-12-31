# TypeAloud

Open TypeAloud once. It stays in the menu bar with the microphone off. In any text field, press **⌥⌘S** (Option + Command + S) to start dictating. The waveform menu also offers **Start Dictation** and **Quit TypeAloud**.

TypeAloud starts capturing audio before showing the recorder when it already has microphone permission. Start speaking when it says **Speak now**. Choose Apple or NVIDIA Parakeet Unified for live English transcription on your Mac. Drag the handle at the top of the recorder or the status row to move it. You can switch apps while speaking. Press **⌥⌘S** again from any app to finish and paste into the original text field, or press **Return** while the recorder has focus.

To finish hands-free, say **“dictation finished”** as your last words and stay quiet for two seconds. TypeAloud removes the phrase and pastes the rest. With steady background noise it waits until the transcript has been unchanged for four seconds. The phrase does nothing in the middle of a dictation. If you say only the phrase, TypeAloud closes without pasting. To keep those words at the end of your text, finish with Return or ⌥⌘S before the two seconds are up.

| Key | In the recorder |
| --- | --- |
| Return | Finish the transcript, run the selected cleanup if any, then paste |
| Escape | Cancel without pasting, including while waiting for cleanup |
| ⌘Q | Quit TypeAloud and release the global shortcut |
| ⌘, | Open Settings and pause dictation |
| ⌘H | Show or hide History above the recorder |

Settings apply to the current dictation and persist across launches. Opening Settings, Dictionary or History stops the microphone and pauses the timer. Click Done, press Escape or ⌘W, or close the window to resume the same dictation. The red dot indicates that the microphone is ready again. After a paste or cancellation, TypeAloud returns to the menu bar. While dictation is paused, the global shortcut brings the open window forward.

## History

Press **⌘H** with the recorder focused or click the clock icon to see your last 50 finished dictations, newest first. Click any entry to copy its full text. History stays open and your current draft stays paused. Press **⌘H** again to resume. Choose **Clear History** to remove all saved entries.

## Install

Use an Apple silicon Mac running macOS 26 or newer with Xcode 26.4 or newer (Swift 6.3+) selected.

```sh
git clone https://github.com/nagy135/typealoud.git
cd typealoud
make install
```

This installs and registers `~/Applications/TypeAloud.app`. Launch it from Raycast or with `open -a TypeAloud`. If you assign a launch shortcut in Raycast, use a different combination and leave ⌥⌘S free for dictation. Opening the app alone never starts recording. Quit and reopen after installing an update.

On first use, grant Microphone access. macOS may download the English (US) speech model. Automatic paste requires Accessibility access in System Settings → Privacy & Security. After granting access, return to the recorder and press Return again. Copy is available if you prefer to paste manually.

### Keep permissions across updates

Use the same signing certificate for each build. To save a local identity, put its 40-character SHA-1 fingerprint from `security find-identity -p codesigning` in `~/Library/Application Support/TypeAloud/signing-identity`. This file identifies a certificate in your Keychain. Keep the private key in Keychain. Alternatively, pass `SIGN_IDENTITY` to make.

Without a configured identity, new installations use ad hoc signing and macOS can prompt again after each rebuild. Switching from ad hoc signing to a persistent identity can require a fresh approval. Once installed with a persistent identity, `make install` checks the replacement against the installed app's designated requirement before copying it. If that check fails, the installed app stays in place. Never reset privacy permissions as a routine update step.

## Speech recognition

Press ⌘, while recording and select **Apple** (the default) or **Parakeet Unified**. Switching transcribes the current recording again with the new engine and remembers your selection. To compare raw transcripts, choose **None** under Text cleanup.

Parakeet downloads about 1.2 GB of verified model files from Hugging Face once. The files stay on disk. TypeAloud loads the selected engine after starting microphone capture, buffers your words while it loads, and waits for the final transcript if you press Return early.

TypeAloud uses an input-only AudioQueue to capture 20 ms chunks of 16 kHz mono audio. It buffers audio from the first frame while it checks the input. The red dot appears on the first buffer with sound, including faint room noise. Bluetooth inputs require two consecutive buffers with sound and at least 320 ms of audio to settle. Some microphones filter quiet rooms to complete silence, so the dot also appears after 1.5 seconds of continuous input. This is an estimate of readiness. A muted microphone can still deliver silence.

The timer counts received audio. If a microphone disconnects or stops delivering audio, TypeAloud pauses the timer and tries to reconnect up to three times. Once the recorder says **Listening** again, repeat anything said during the gap.

With Parakeet, a pause after a short phrase can trigger an early preview. If Return produces no words despite a signal, TypeAloud tries the buffered recording once more with Parakeet’s longer windows on this Mac.

Core ML can take several seconds to prepare a model the first time. To download and prepare Parakeet before dictating, run `~/Applications/TypeAloud.app/Contents/MacOS/TypeAloud --prepare-parakeet`. This leaves the microphone off and keeps your current settings.

## Text cleanup

- **None** is the default. Paste the selected recognizer's transcript directly.
- **Codex** uses the signed-in Codex CLI.
- **Claude** uses the signed-in Claude Code CLI.

Select a provider and use **Model** to choose a family. The menu shows the newest version of each family in the local CLI catalog, such as **Claude Opus 5.5**. Saved aliases and older model IDs follow the latest version in their family. If the catalog is unavailable, TypeAloud offers a built-in list. Both providers always use low reasoning effort.

Install and sign in to the relevant CLI before using either provider. Model availability and usage limits depend on your account and CLI version. Each provider has its own model selection, editable prompt and Restore default button.

If cleanup fails, press ⌘, to change the settings, then retry with Return. Select None to recover the original transcript without making another request.

### Personal dictionary

Click the book beside Settings in the recorder. Type a word or phrase exactly as it should appear and press Return or click Add. Click the trash icon to delete an entry. Changes save immediately and apply to the current dictation. Done or Escape returns to the recorder and resumes dictation.

**Boost vocabulary in Parakeet** is on by default. Parakeet uses the list on this Mac for its live preview and final transcript, including when Text cleanup is **None**. To compare the same recording, dictate a sentence, open the book, flip the switch and close the dictionary. TypeAloud replays the buffered audio with the new setting. Apple recognition is unchanged.

Parakeet considers alternative token scores from the audio before publishing a phrase. It favors complete entries such as `TypeAloud` over partial matches. Use entries that start with a letter and have at least three non-space characters. It can miss names if a spelling needs a different number of tokens, or pick an unwanted spelling for similar sounds. Delete the entry or disable boosting to compare.

Claude and Codex still use all saved spellings during cleanup, independent of the switch. Once recording has ended, changes can affect a cleanup retry but cannot reprocess the audio.

## Data handling

Recognition runs locally. To support switching, TypeAloud buffers the current recording in memory (about 2 MB per minute) until you finish or cancel. History saves the final text after any cleanup and its timestamp in local app preferences, even if automatic paste fails. It persists across launches. Audio and unfinished drafts are never saved to History.

When you select Codex or Claude, finishing dictation sends your transcript, editing instructions, and all saved dictionary entries through that CLI. Provider data policies apply. Cancelling can prevent a paste but cannot retract a request already sent.

TypeAloud uses the clipboard to send ⌘V to the original app and restores the previous clipboard if it hasn't changed. If the destination is missing or the detected field changes, TypeAloud offers Copy. Some apps expose limited accessibility information or ignore synthetic paste events. Check the destination before finishing dictation.

## Development

Use Make on a fresh checkout before running SwiftPM directly. It prepares a project-local copy of AnySpeechRecognizer 0.4.1 in `.vendor/` from a pinned Git revision. Edit `Patches/Parakeet.patch` and `Patches/VocabularyBoost.swift` to change the decoder integration and scoring. Make regenerates the local copy when those inputs change. The NVIDIA model files stay unchanged.

- `make build` creates a signed app bundle in `.build`.
- `make test` checks pausing and resuming capture, dictionary storage and prompt handling, settings, CLI behavior with local stubs, cancellation, clipboard handling and speech recognition using a synthesized recording. It needs the English speech assets and uses a private test clipboard.
- `TEST_PARAKEET=1 make test` also exercises Parakeet at dictation start, short phrases, audio format changes, blank transcripts, live switching, dictionary replay and early Return. It downloads the model if needed.
- `make install` builds and copies the app to your Applications folder.

## Acknowledgments

[AVFoundation and Speech](https://developer.apple.com/documentation/speech) provide audio capture and Apple transcription. [AnySpeechRecognizer](https://github.com/mattt/AnySpeechRecognizer) provides the Swift interface and Core ML runtime for [Parakeet Unified EN 0.6B](https://huggingface.co/nvidia/parakeet-unified-en-0.6b). The [Core ML conversion](https://huggingface.co/mattt/parakeet-unified-en-0.6b-coreml) is downloaded separately.

Licensed by NVIDIA Corporation under the [NVIDIA Open Model License](https://www.nvidia.com/en-us/agreements/enterprise-software/nvidia-open-model-license/).
