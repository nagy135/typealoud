import AppKit
import ApplicationServices

@MainActor
struct Destination {
    let app: NSRunningApplication
    private let originalField: AXUIElement?

    static func capture() -> Destination? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              app.bundleIdentifier != "com.raycast.macos",
              app.activationPolicy == .regular else { return nil }
        return Destination(app: app, originalField: AXIsProcessTrusted() ? focusedField(app) : nil)
    }

    private static func focusedField(_ app: NSRunningApplication) -> AXUIElement? {
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.15)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    func paste(_ text: String) async throws {
        guard !app.isTerminated else { throw AppError("The original app closed. Copy the text instead.") }
        app.activate(options: [])
        for _ in 0..<30 {
            if app.isActive { break }
            try await Task.sleep(for: .milliseconds(40))
        }
        try await Task.sleep(for: .milliseconds(100))
        let field = Self.focusedField(app)
        if let originalField {
            guard let field, CFEqual(originalField, field) else {
                throw AppError("The original field changed. Copy the text instead.")
            }
        }
        if let field {
            var role: CFTypeRef?
            AXUIElementCopyAttributeValue(field, kAXSubroleAttribute as CFString, &role)
            if role as? String == kAXSecureTextFieldSubrole {
                throw AppError("Cannot paste into a password field.")
            }
        }
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: false) else {
            throw AppError("Could not send Paste. Copy the text instead.")
        }
        try await Clipboard.withText(text) {
            guard app.isActive, !app.isTerminated, AXIsProcessTrusted() else {
                throw AppError("Cannot reach the original app. Copy the text instead.")
            }
            for event in [down, up] {
                event.flags = .maskCommand
                event.postToPid(app.processIdentifier)
            }
        }
    }
}

@MainActor
enum Clipboard {
    static func withText(_ text: String, on board: NSPasteboard = .general, send: () throws -> Void) async throws {
        let initial = board.changeCount
        let saved = (board.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
        try Task.checkCancellation()
        guard board.changeCount == initial else {
            throw AppError("The clipboard changed. Copy the text instead.")
        }
        board.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data(), forType: .init("org.nspasteboard.TransientType"))
        let written = board.writeObjects([item])
        let version = board.changeCount
        defer {
            if board.changeCount == version {
                board.clearContents()
                if !saved.isEmpty { board.writeObjects(saved) }
            }
        }
        guard written else { throw AppError("Could not write to the clipboard.") }
        try send()
        // The receiving process reads the clipboard asynchronously after Cmd-V.
        try? await Task.sleep(for: .milliseconds(450))
    }
}
