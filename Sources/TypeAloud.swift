import SwiftUI
import OSLog

final class RecorderPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@main
@MainActor
final class TypeAloud: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem!
    private lazy var shortcut = Shortcut { [weak self] in
        guard let self, !quitting else { return }
        if !active { startDictation() }
        else if editor != nil { present() }
        else if recorder.isVisible { session.handleShortcut() }
    }
    private var quitting = false
    private var recorder: RecorderPanel!
    private enum Editor: String { case settings = "Settings", dictionary = "Dictionary", history = "History" }
    private var editor: (kind: Editor, window: NSWindow)?
    private var recorderMove: (from: NSPoint, to: NSPoint)?
    private var session: Session!
    private var active = false
    private var keys: Any?

    static func main() {
        let delegate = TypeAloud()
        if CommandLine.arguments.contains("--prepare-parakeet") {
            Task {
                do {
                    try await RecognitionEngine.prepareParakeet()
                    print("Parakeet Unified is ready.")
                    exit(EXIT_SUCCESS)
                } catch {
                    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                    exit(EXIT_FAILURE)
                }
            }
            dispatchMain()
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupRecorder()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "TypeAloud")
        let menu = NSMenu()
        let start = menu.addItem(withTitle: "Start Dictation", action: #selector(startDictation), keyEquivalent: "")
        start.target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit TypeAloud", action: #selector(NSApp.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu

        let result = shortcut.register()
        let log = Logger(subsystem: "com.nagy135.typealoud", category: "Shortcut")
        if result == 0 {
            start.keyEquivalent = "s"
            start.keyEquivalentModifierMask = [.command, .option, .shift]
            statusItem.button?.toolTip = "TypeAloud (⌥⇧⌘S)"
            log.notice("Dictation shortcut registered")
        } else {
            log.error("Dictation shortcut registration failed (\(result))")
            statusItem.button?.toolTip = "TypeAloud — shortcut unavailable"
            let alert = NSAlert()
            alert.messageText = "TypeAloud couldn’t register ⌥⇧⌘S"
            alert.informativeText = "Check for another app using this shortcut, then relaunch TypeAloud. You can still start dictation from the waveform menu."
            alert.runModal()
        }
    }

    private func setupRecorder() {
        let menu = NSMenu()
        let edit = NSMenu(title: "Edit")
        for (title, action, key) in [("Undo", "undo:", "z"), ("Redo", "redo:", "Z"),
                                     ("Cut", "cut:", "x"), ("Copy", "copy:", "c"),
                                     ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.addItem(withTitle: title, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        let main = NSMenu(title: "TypeAloud")
        main.addItem(withTitle: "Quit TypeAloud", action: #selector(NSApp.terminate(_:)), keyEquivalent: "q")
        for submenu in [main, edit] {
            let item = NSMenuItem()
            item.submenu = submenu
            menu.addItem(item)
        }
        NSApp.mainMenu = menu

        recorder = RecorderPanel(contentRect: NSRect(x: 0, y: 0, width: 470, height: 206),
                                 styleMask: [.borderless], backing: .buffered, defer: false)
        recorder.title = "TypeAloud"
        recorder.backgroundColor = .clear
        recorder.isOpaque = false
        recorder.hasShadow = true
        recorder.level = .floating
        recorder.hidesOnDeactivate = false
        recorder.isMovableByWindowBackground = true
        recorder.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        prepareSession()
        recorder.center()
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handle(event) == true ? nil : event
        }
    }

    // Build the next recorder while idle. No audio device or recognizer is started here.
    private func prepareSession() {
        session = Session(destination: nil)
        session.toggleHistory = { [weak self] in self?.toggleHistory() }
        session.showSettings = { [weak self] in self?.open(.settings) }
        session.showDictionary = { [weak self] in self?.open(.dictionary) }
        session.present = { [weak self] in self?.present() }
        session.hide = { [weak self] in self?.recorder.orderOut(nil) }
        session.onClose = { [weak self] in self?.endDictation() }
        recorder.contentView = NSHostingView(rootView: RecorderView(session: session))
    }

    @objc private func startDictation() {
        guard !quitting else { return }
        if active {
            if recorder.isVisible { present() }
            return
        }
        active = true
        session.start()
        present()
    }

    private func endDictation() {
        active = false
        dismissEditor()
        if quitting { NSApp.reply(toApplicationShouldTerminate: true) }
        else { prepareSession() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard active, let session else { return .terminateNow }
        quitting = true
        // Let cancellation clean up the CLI or restore a paste in progress.
        Task { session.cancel() }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        shortcut.unregister()
    }

    private func present() {
        NSApp.activate(ignoringOtherApps: true)
        (editor?.window ?? recorder).makeKeyAndOrderFront(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if recorder?.isVisible == true { present() }
        return false
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard active, recorder.isVisible, editor?.window.attachedSheet == nil else { return false }
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if mods == .command && event.charactersIgnoringModifiers?.lowercased() == "h" {
            if !event.isARepeat { toggleHistory() }
            return true
        }
        if mods == .command && event.charactersIgnoringModifiers == "," {
            open(.settings)
            return true
        }
        let close = (mods == .command && event.charactersIgnoringModifiers == "w") ||
                    (mods.isEmpty && event.keyCode == 53)
        if let editor {
            if close { editor.window.close(); return true }
            return false
        }
        if close { session.cancel(); return true }
        if mods.isEmpty && [36, 76].contains(event.keyCode) {
            if !event.isARepeat { session.confirm() }
            return true
        }
        return false
    }

    private func toggleHistory() {
        if let editor, editor.kind == .history { editor.window.close() }
        else { open(.history) }
    }

    private func open(_ kind: Editor) {
        guard active, kind == .history ? session.canShowHistory : session.canConfigure else { return }
        if let editor, editor.kind == kind { editor.window.makeKeyAndOrderFront(nil); return }
        session.setEditorOpen(true)
        // Replacing an editor must not resume capture between the two windows.
        dismissEditor()
        let done: () -> Void = { [weak self] in self?.editor?.window.close() }
        let host: NSView
        switch kind {
        case .history:
            host = NSHostingView(rootView: HistoryView(history: session.history, done: done))
        case .settings:
            host = NSHostingView(rootView: SettingsView(session: session, done: done))
        case .dictionary:
            host = NSHostingView(rootView: DictionaryView(session: session, done: done))
        }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "TypeAloud " + kind.rawValue
        window.level = .floating
        window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.delegate = self
        editor = (kind, window)
        if kind == .history {
            let layout = Self.historyLayout(recorder: recorder.frame, history: window.frame.size,
                                            screen: recorder.screen?.visibleFrame)
            if layout.recorder != recorder.frame.origin {
                recorderMove = (recorder.frame.origin, layout.recorder)
                recorder.setFrameOrigin(layout.recorder)
            }
            window.setFrameOrigin(layout.history)
            recorder.addChildWindow(window, ordered: .above)
        } else {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
    }

    static func historyLayout(recorder: NSRect, history: NSSize, screen: NSRect?) -> (recorder: NSPoint, history: NSPoint) {
        let offset = recorder.height + 8
        var origin = recorder.origin
        if let screen {
            origin.x = max(screen.minX, min(origin.x, screen.maxX - history.width))
            origin.y = max(screen.minY, min(origin.y, screen.maxY - history.height - offset))
        }
        return (origin, NSPoint(x: origin.x, y: origin.y + offset))
    }

    private func dismissEditor() {
        guard let window = editor?.window else { return }
        window.delegate = nil
        detachEditor()
        window.close()
    }

    private func detachEditor() {
        if let editor, editor.kind == .history {
            recorder.removeChildWindow(editor.window)
            // Restore the original position unless the user dragged the recorder.
            if let move = recorderMove, recorder.frame.origin == move.to { recorder.setFrameOrigin(move.from) }
            recorderMove = nil
        }
        editor = nil
    }

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === editor?.window {
            detachEditor()
            session.setEditorOpen(false)
            present()
        }
    }
}
