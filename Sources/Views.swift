import SwiftUI

private let recordingRed = Color(red: 1, green: 0.29, blue: 0.32)

struct RecorderView: View {
    @ObservedObject var session: Session
    @Environment(\.colorScheme) private var colorScheme

    private var panelBackground: Color {
        colorScheme == .dark ? Color(red: 0.115, green: 0.135, blue: 0.205) : Color(red: 0.96, green: 0.97, blue: 0.99)
    }

    private var secondaryText: Color {
        colorScheme == .dark ? Color(red: 0.72, green: 0.76, blue: 0.86) : Color(red: 0.31, green: 0.36, blue: 0.46)
    }

    private var teal: Color {
        colorScheme == .dark ? Color(red: 0.51, green: 0.89, blue: 0.86) : Color(red: 0.02, green: 0.42, blue: 0.41)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                statusRow.recorderDragArea()
                Button(action: session.toggleHistory) {
                    Image(systemName: "clock.arrow.circlepath").font(.system(size: 15)).frame(width: 24, height: 24)
                }
                .help("History (⌘H)").accessibilityLabel("History").disabled(!session.canShowHistory)
                Button(action: session.showDictionary) {
                    Image(systemName: "book.closed").font(.system(size: 15)).frame(width: 24, height: 24)
                }
                .help("Dictionary").accessibilityLabel("Dictionary").disabled(!session.canConfigure)
                Button(action: session.showSettings) {
                    Image(systemName: "gearshape").font(.system(size: 15)).frame(width: 24, height: 24)
                }
                .help("Settings (⌘,)").accessibilityLabel("Settings").disabled(!session.canConfigure)
            }
            if session.detail.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        if session.isListening && session.text.isEmpty {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(session.placeholder).font(.system(size: 22, weight: .semibold))
                                if let hint = session.listeningHint {
                                    Text(hint).font(.system(size: 13)).foregroundStyle(secondaryText)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            Text(session.text.isEmpty ? session.placeholder : session.text)
                                .foregroundStyle(session.text.isEmpty ? secondaryText : .primary)
                                .font(.system(size: 18)).lineSpacing(3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .onChange(of: session.text) { proxy.scrollTo("end", anchor: .bottom) }
                    .scrollIndicators(.never)
                }
            } else {
                ScrollView {
                    Text(session.detail).foregroundStyle(secondaryText).frame(maxWidth: .infinity, alignment: .leading)
                    if !session.text.isEmpty {
                        Text(session.text).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    }
                }.frame(maxWidth: .infinity)
            }
            Divider().overlay(Color.primary.opacity(0.1))
            HStack(spacing: 15) {
                if let app = session.destination?.app {
                    if let image = app.icon {
                        Image(nsImage: image).resizable().frame(width: 18, height: 18).padding(.trailing, -10)
                    }
                    Text(app.localizedName ?? "Destination").lineLimit(1).truncationMode(.tail)
                } else { Text("Clipboard") }
                if session.preferences.provider != .none {
                    Text(session.preferences.provider.rawValue).foregroundStyle(teal)
                }
                Spacer(minLength: 0)
                if session.phase == .access || (session.phase == .failed && !session.text.isEmpty) {
                    Button("Copy", action: session.copy)
                }
                Button(session.isPaused ? "Cancel dictation" : "Cancel  esc", action: session.cancel)
                if let label = session.action {
                    Button(action: session.confirm) {
                        HStack(spacing: 7) { Text(label); Image(systemName: "return") }
                            .fontWeight(.semibold).foregroundStyle(panelBackground)
                            .padding(.horizontal, 12).frame(height: 28)
                            .background(teal, in: RoundedRectangle(cornerRadius: 9))
                    }
                }
            }.font(.system(size: 12)).foregroundStyle(secondaryText).frame(height: 28)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20).padding(.vertical, 16)
        .frame(width: 470, height: 206)
        .background(panelBackground, in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Color.primary.opacity(0.17)))
        .overlay(alignment: .top) {
            Capsule().fill(secondaryText.opacity(0.55))
                .frame(width: 40, height: 4)
                .frame(maxWidth: .infinity).frame(height: 16)
                .recorderDragArea()
                .accessibilityHidden(true)
        }
    }

    private var statusRow: some View {
        HStack(spacing: 9) {
            if session.isPaused {
                Image(systemName: "pause.fill").foregroundStyle(teal)
            } else if session.isListening {
                Circle().fill(recordingRed).frame(width: 13, height: 13)
                    .background(Circle().fill(recordingRed.opacity(0.20)).padding(-4))
                    .accessibilityHidden(true)
            } else if session.action == nil || session.reconnecting {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "waveform").foregroundStyle(teal)
            }
            Text(session.title).font(.system(size: 14, weight: .semibold))
            if session.isListening { meter } else { Spacer() }
            if session.phase == .recording {
                Text(String(format: "%02d:%02d", session.elapsed / 60, session.elapsed % 60))
                    .font(.system(size: 12).monospacedDigit()).foregroundStyle(secondaryText)
            }
        }.frame(height: 28)
    }

    private var meter: some View {
        Canvas { context, size in
            let step = size.width / CGFloat(session.levels.count)
            for (index, value) in session.levels.enumerated() {
                let h = 2 + CGFloat(value) * (size.height - 2)
                let rect = CGRect(x: CGFloat(index) * step, y: (size.height - h) / 2, width: 3, height: h)
                context.fill(Path(roundedRect: rect, cornerRadius: 1.5),
                             with: .color(teal.opacity(0.28 + 0.72 * Double(value))))
            }
        }.frame(height: 26).padding(.horizontal, 5).accessibilityLabel("Microphone level")
    }
}

private extension View {
    func recorderDragArea() -> some View {
        contentShape(Rectangle())
            .gesture(WindowDragGesture())
            .allowsWindowActivationEvents()
            .pointerStyle(.grabIdle)
            .help("Drag to move the recorder")
    }
}

struct HistoryView: View {
    @ObservedObject var history: History
    let done: () -> Void
    @State private var hovered: UUID?
    @State private var copied: UUID?
    @State private var copyFailed = false
    @State private var confirmingClear = false

    var body: some View {
        VStack(spacing: 0) {
            if history.entries.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath").font(.title).foregroundStyle(.secondary)
                    Text("No dictations yet").fontWeight(.semibold)
                    Text("Your last \(History.limit) finished dictations will appear here.").foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(history.entries) { entry in
                            row(entry)
                            if entry.id != history.entries.last?.id { Divider().padding(.horizontal, 12) }
                        }
                    }.padding(8)
                }
            }
            Divider()
            HStack {
                Button("Clear History…") { confirmingClear = true }
                    .disabled(history.entries.isEmpty)
                    .alert("Clear all dictation history?", isPresented: $confirmingClear) {
                        Button("Clear History", role: .destructive) { history.clear() }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("This removes all saved outputs from this Mac. You can’t undo this.")
                    }
                Spacer()
                if !history.entries.isEmpty {
                    Text(copyFailed ? "Copy failed" : "Click an entry to copy")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done", action: done).buttonStyle(.borderedProminent)
            }.padding(.horizontal, 16).padding(.vertical, 12)
        }
        .frame(width: 470, height: 280)
        .task(id: copied) {
            guard copied != nil else { return }
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            copied = nil
        }
    }

    private func row(_ entry: History.Entry) -> some View {
        Button {
            copyFailed = !entry.copy()
            copied = copyFailed ? nil : entry.id
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                    Spacer()
                    if copied == entry.id {
                        Label("Copied", systemImage: "checkmark").foregroundStyle(.tint)
                    } else {
                        Image(systemName: "doc.on.doc")
                    }
                }.font(.caption).foregroundStyle(.secondary).frame(height: 16)
                Text(verbatim: entry.text).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(Color.primary.opacity(hovered == entry.id ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in hovered = inside ? entry.id : nil }
        .accessibilityHint("Copy this dictation to the clipboard")
    }
}

struct DictionaryView: View {
    @ObservedObject var session: Session
    let done: () -> Void
    @State private var draft = ""
    @FocusState private var editing: Bool

    private func add() {
        guard session.addWord(draft) else { return }
        draft = ""
        editing = true
    }

    var body: some View {
        let canAdd = session.dictionaryEntry(draft) != nil
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Personal dictionary").font(.title2.bold())
                Spacer()
                if session.isPaused {
                    Label("Dictation paused", systemImage: "pause.fill").foregroundStyle(.secondary)
                }
            }
            Toggle("Boost vocabulary in Parakeet", isOn: $session.boostVocabulary)
            Text("Parakeet can favor these words as you speak, even with cleanup off. Claude and Codex always use this list during cleanup.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                TextField("Word or phrase", text: $draft)
                    .textFieldStyle(.roundedBorder).autocorrectionDisabled()
                    .focused($editing).onSubmit(add)
                Button("Add", action: add).disabled(!canAdd).buttonStyle(.borderedProminent)
            }
            Group {
                if session.dictionary.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "book.closed").font(.title).foregroundStyle(.secondary)
                        Text("No words yet").fontWeight(.medium)
                        Text("Add names, technical terms, or phrases above.").foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(session.dictionary, id: \.self) { word in
                                    HStack {
                                        Text(verbatim: word).textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        Button {
                                            session.removeWord(word)
                                        } label: {
                                            Image(systemName: "trash").frame(width: 24, height: 24)
                                        }
                                        .buttonStyle(.plain).foregroundStyle(.secondary)
                                        .help("Delete \(word)").accessibilityLabel("Delete \(word)")
                                    }.padding(.horizontal, 12).padding(.vertical, 6)
                                    if word != session.dictionary.last { Divider().padding(.leading, 12) }
                                }
                            }
                        }
                        .onChange(of: session.dictionary.count) { old, new in
                            if new > old, let first = session.dictionary.first { proxy.scrollTo(first, anchor: .top) }
                        }
                    }
                }
            }
            .frame(height: 220)
            .background(.background, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
            HStack {
                if !canAdd && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("Already in your dictionary.")
                } else if session.preferences.provider == .none && (session.recognition != .parakeet || !session.boostVocabulary) {
                    Text("Enable Parakeet boosting or text cleanup to use these words.").font(.callout)
                }
                Spacer()
                Button("Done", action: done)
            }.foregroundStyle(.secondary)
        }
        .padding(22).frame(width: 460).fixedSize(horizontal: false, vertical: true)
        .onAppear { editing = true }
    }
}

struct SettingsView: View {
    @ObservedObject var session: Session
    let done: () -> Void
    @State private var showLicense = false

    private var recognitionHint: String {
        if session.phase == .failed { return "Your choice applies to the next dictation." }
        if !session.recognitionStatus.isEmpty { return session.recognitionStatus + " Your audio is buffered locally." }
        if session.phase == .retry { return "The recording has ended. You can still change text cleanup." }
        if session.recognition == .parakeet { return "NVIDIA Parakeet recognizes English on this Mac. Switch to compare the same recording." }
        return "Apple recognizes English on this Mac. Parakeet uses a 1.2 GB model downloaded once."
    }

    var body: some View {
        let prefs = session.preferences
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("Speech recognition").font(.title2.bold())
                Spacer()
                if session.recognition == .parakeet {
                    Button { showLicense = true } label: { Image(systemName: "info.circle") }
                        .buttonStyle(.plain).help("Parakeet license and attribution")
                        .accessibilityLabel("Parakeet license and attribution")
                        .popover(isPresented: $showLicense) {
                            Text(RecognitionEngine.attribution).textSelection(.enabled).padding().frame(width: 350)
                        }
                }
            }
            Picker("Speech recognition", selection: $session.recognition) {
                ForEach(RecognitionEngine.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().pickerStyle(.segmented)
            .disabled(![.starting, .recording, .failed].contains(session.phase))
            Text(recognitionHint).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            Text("Text cleanup").font(.title2.bold())
            Picker("Text cleanup", selection: $session.preferences.provider) {
                ForEach(Provider.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented)
            if prefs.provider == .none {
                Text("Paste the on-device transcript exactly as recognized. No text is sent to a cleanup service.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Pressing Return sends the transcript, prompt, and dictionary to \(prefs.provider.rawValue) through your signed-in CLI.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Picker("Model", selection: Binding(
                    get: { session.catalog.selection(session.preferences) },
                    set: { session.preferences.profile.model = $0 }
                )) {
                    ForEach(session.catalog.models(prefs.provider)) { model in
                        Text(model.name).tag(model.id)
                    }
                }
                .pickerStyle(.menu)
                HStack {
                    Text("Cleanup prompt").fontWeight(.medium)
                    Spacer()
                    Button("Restore default") { session.preferences.profile.prompt = Profile.defaultPrompt }
                        .buttonStyle(.link).disabled(prefs.profile.prompt == Profile.defaultPrompt)
                }
                TextEditor(text: $session.preferences.profile.prompt)
                    .font(.body).scrollContentBackground(.hidden).padding(7).frame(height: 155)
                    .background(.background, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.quaternary))
                    .accessibilityLabel("Cleanup prompt")
            }
            HStack {
                if session.isPaused {
                    Label("Dictation paused", systemImage: "pause.fill").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done", action: done).buttonStyle(.borderedProminent)
            }
        }.padding(22).frame(width: 490).fixedSize(horizontal: false, vertical: true)
    }
}
