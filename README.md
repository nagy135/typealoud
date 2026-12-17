# TypeAloud

Launch TypeAloud from Raycast while editing text on your Mac. Start speaking when the waveform appears. Apple’s SpeechAnalyzer transcribes English on device and shows a live preview. TypeAloud remembers the app you were using and exits after each dictation.

| Key | In the recorder |
| --- | --- |
| Return | Finish the transcript, run the selected cleanup if any, then paste |
| Escape | Cancel without pasting, including while waiting for cleanup |
| ⌘, | Open Settings while the microphone keeps listening |

Settings apply to the current dictation and persist across launches. Click Done or press Escape in Settings to return to the recorder. TypeAloud registers no global shortcuts.

## Install

Use an Apple silicon Mac running macOS 26 or newer with Xcode 26 or newer selected.

```sh
git clone https://github.com/nagy135/typealoud.git
cd typealoud
make install
```

This installs and registers `~/Applications/TypeAloud.app`. In Raycast, assign a hotkey to the application itself. You can also launch it with `open -a TypeAloud`.

On first use, grant Microphone access. macOS may download the English (US) speech model. Automatic paste requires Accessibility access in System Settings → Privacy & Security. After granting access, return to the recorder and press Return again. Copy is available if you prefer to paste manually.

The default build uses ad hoc signing. macOS may ask for permissions again after a rebuild. If you have a signing identity, pass it with `make install SIGN_IDENTITY="Apple Development: …"` on a fresh build.

## Text cleanup

- **None** is the default. Paste Apple's transcript directly.
- **Codex** uses the signed-in Codex CLI. Choose a model from its local catalog or type a model ID.
- **Claude** uses the signed-in Claude Code CLI. Choose an alias or type the full model ID.

Install and sign in to the relevant CLI before using either provider. Model availability, reasoning levels and usage limits depend on your account and CLI version. Leave model and reasoning at their defaults to let the CLI select them. Each provider has its own editable prompt and Restore default button.

If cleanup fails, press ⌘, to change the settings, then retry with Return. Select None to recover the original transcript without making another request.

## Data handling

Audio goes to Apple's on-device speech recognizer. TypeAloud keeps no dictation history. When you select Codex or Claude, pressing Return sends your transcript and editing instructions through that CLI. Provider data policies apply. Cancelling can prevent a paste but cannot retract a request already sent.

TypeAloud uses the clipboard to send ⌘V to the original app and restores the previous clipboard if it hasn't changed. If the destination is missing or the detected field changes, TypeAloud offers Copy. Some apps expose limited accessibility information or ignore synthetic paste events. Check the destination before pressing Return.

## Development

- `make build` creates a signed app bundle in `.build`.
- `make test` checks settings, CLI behavior with local stubs, cancellation, clipboard handling and speech recognition using a synthesized recording. It needs the English speech assets and uses a private test clipboard.
- `make install` builds and copies the app to your Applications folder.
