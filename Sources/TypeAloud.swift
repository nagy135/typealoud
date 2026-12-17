import SwiftUI

final class RecorderPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@main
@MainActor
final class TypeAloud: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var destination: Destination?
    private var recorder: RecorderPanel!
    private var settings: NSWindow?
    private var session: Session!
    private var keys: Any?

    static func main() {
        let delegate = TypeAloud()
        delegate.destination = Destination.capture()
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            // Launchers such as Raycast may still be dismissing their own panel.
            for _ in 0..<12 where destination == nil {
                destination = Destination.capture()
                if destination == nil { try? await Task.sleep(for: .milliseconds(35)) }
            }
            setup()
            session.start()
        }
    }

    func setup() {
        session = Session(destination: destination)
        session.showSettings = { [weak self] in self?.openSettings() }
        session.present = { [weak self] in self?.present() }
        session.hide = { [weak self] in self?.recorder.orderOut(nil) }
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
        recorder.contentView = NSHostingView(rootView: RecorderView(session: session))
        recorder.center()
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handle(event) == true ? nil : event
        }
        present()
    }

    private func present() {
        NSApp.activate(ignoringOtherApps: true)
        (settings ?? recorder).makeKeyAndOrderFront(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if recorder != nil, session.phase != .pasting { present() }
        return false
    }

    private func handle(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if mods == .command && event.charactersIgnoringModifiers == "q" {
            session.cancel()
            return true
        }
        if mods == .command && event.charactersIgnoringModifiers == "," {
            openSettings()
            return true
        }
        let close = (mods == .command && event.charactersIgnoringModifiers == "w") ||
                    (mods.isEmpty && event.keyCode == 53)
        if let settings {
            if close { settings.close(); return true }
            return false
        }
        if close { session.cancel(); return true }
        if mods.isEmpty && [36, 76].contains(event.keyCode) {
            if !event.isARepeat { session.confirm() }
            return true
        }
        return false
    }

    private func openSettings() {
        guard session.canConfigure else { return }
        if let settings { settings.makeKeyAndOrderFront(nil); return }
        let view = SettingsView(session: session, catalog: Catalog.local()) { [weak self] in
            self?.settings?.close()
        }
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "TypeAloud Settings"
        window.level = .floating
        window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.delegate = self
        window.center()
        settings = window
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === settings {
            settings = nil
            present()
        }
    }
}
