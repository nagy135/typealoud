import SwiftUI

private let sea = Color(red: 0.51, green: 0.89, blue: 0.86)
private let mist = Color(red: 0.72, green: 0.76, blue: 0.86)

struct RecorderView: View {
    @ObservedObject var session: Session

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                if session.phase == .recording {
                    Circle().fill(sea).frame(width: 8, height: 8)
                } else if session.action == nil {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "waveform").foregroundStyle(sea)
                }
                Text(session.title).font(.system(size: 14, weight: .semibold))
                if session.phase == .recording {
                    meter
                    TimelineView(.periodic(from: session.started, by: 1)) { context in
                        let elapsed = max(0, Int(context.date.timeIntervalSince(session.started)))
                        Text(String(format: "%02d:%02d", elapsed / 60, elapsed % 60))
                            .font(.system(size: 12).monospacedDigit()).foregroundStyle(mist)
                    }
                } else { Spacer() }
                Button(action: session.showSettings) {
                    Image(systemName: "gearshape").font(.system(size: 15)).frame(width: 24, height: 24)
                }
                .help("Settings (⌘,)").accessibilityLabel("Settings").disabled(!session.canConfigure)
            }.frame(height: 28)
            if session.detail.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        Text(session.text.isEmpty ? "Speak naturally…" : session.text)
                            .foregroundStyle(session.text.isEmpty ? mist : .white)
                            .font(.system(size: 18)).lineSpacing(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Color.clear.frame(height: 1).id("end")
                    }
                    .onChange(of: session.text) { proxy.scrollTo("end", anchor: .bottom) }
                    .scrollIndicators(.never)
                }
            } else {
                ScrollView {
                    Text(session.detail).foregroundStyle(mist).frame(maxWidth: .infinity, alignment: .leading)
                    if !session.text.isEmpty {
                        Text(session.text).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    }
                }.frame(maxWidth: .infinity)
            }
            Divider().overlay(.white.opacity(0.1))
            HStack(spacing: 15) {
                if let app = session.destination?.app {
                    if let image = app.icon {
                        Image(nsImage: image).resizable().frame(width: 18, height: 18).padding(.trailing, -10)
                    }
                    Text(app.localizedName ?? "Destination").lineLimit(1).truncationMode(.tail)
                } else { Text("Clipboard") }
                if session.preferences.provider != .none {
                    Text(session.preferences.provider.rawValue).foregroundStyle(sea)
                }
                Spacer(minLength: 0)
                if session.phase == .access || (session.phase == .failed && !session.text.isEmpty) {
                    Button("Copy", action: session.copy)
                }
                Button("Cancel  esc", action: session.cancel)
                if let label = session.action {
                    Button(action: session.confirm) {
                        HStack(spacing: 7) { Text(label); Image(systemName: "return") }
                            .fontWeight(.semibold).foregroundStyle(Color(red: 0.09, green: 0.14, blue: 0.21))
                            .padding(.horizontal, 12).frame(height: 28)
                            .background(sea, in: RoundedRectangle(cornerRadius: 9))
                    }
                }
            }.font(.system(size: 12)).foregroundStyle(mist).frame(height: 28)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20).padding(.vertical, 16)
        .frame(width: 470, height: 206)
        .background(Color(red: 0.115, green: 0.135, blue: 0.205), in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.17)))
        .environment(\.colorScheme, .dark)
    }

    private var meter: some View {
        Canvas { context, size in
            let step = size.width / CGFloat(session.levels.count)
            for (index, value) in session.levels.enumerated() {
                let h = 2 + CGFloat(value) * (size.height - 2)
                let rect = CGRect(x: CGFloat(index) * step, y: (size.height - h) / 2, width: 3, height: h)
                context.fill(Path(roundedRect: rect, cornerRadius: 1.5),
                             with: .color(sea.opacity(0.28 + 0.72 * Double(value))))
            }
        }.frame(height: 26).padding(.horizontal, 5).accessibilityLabel("Microphone level")
    }
}

struct SettingsView: View {
    @ObservedObject var session: Session
    let catalog: Catalog
    let done: () -> Void

    var body: some View {
        let prefs = session.preferences
        VStack(alignment: .leading, spacing: 15) {
            Text("Text cleanup").font(.title2.bold())
            Picker("Text cleanup", selection: $session.preferences.provider) {
                ForEach(Provider.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented)
            if prefs.provider == .none {
                Text("Paste Apple’s on-device transcript exactly as recognized. No text is sent to a cleanup service.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Only the transcript goes to \(prefs.provider.rawValue) for cleanup when you press Enter. Uses your signed-in CLI.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 12) {
                    GridRow {
                        Text("Model")
                        HStack {
                            TextField("CLI default or model ID", text: $session.preferences.profile.model)
                                .textFieldStyle(.roundedBorder).autocorrectionDisabled()
                            Menu("Choose") {
                                Button("CLI default") { session.preferences.profile.model = "" }
                                ForEach(catalog.names(prefs.provider), id: \.self) { model in
                                    Button(model) { session.preferences.profile.model = model }
                                }
                            }.fixedSize()
                        }
                    }
                    GridRow {
                        Text("Reasoning")
                        Picker("Reasoning", selection: $session.preferences.profile.effort) {
                            Text("CLI default").tag("")
                            ForEach(catalog.efforts(prefs), id: \.self) { Text($0.capitalized).tag($0) }
                        }.labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .onChange(of: prefs.profile.model) {
                    if !catalog.efforts(session.preferences).contains(session.preferences.profile.effort) {
                        session.preferences.profile.effort = ""
                    }
                }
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
                if session.phase == .recording {
                    Label("Still listening", systemImage: "waveform").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done", action: done).buttonStyle(.borderedProminent)
            }
        }.padding(22).frame(width: 490).fixedSize(horizontal: false, vertical: true)
    }
}
