import Carbon.HIToolbox

// Register only this combination, without monitoring other apps' keystrokes.
@MainActor
final class Shortcut {
    private nonisolated static let signature: OSType = 0x5459414C // TYAL
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let perform: () -> Void

    init(perform: @escaping () -> Void) {
        self.perform = perform
    }

    isolated deinit { unregister() }

    func register() -> OSStatus {
        guard key == nil else { return noErr }
        let target = GetApplicationEventTarget()
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(target, { _, event, context in
            var id = EventHotKeyID()
            guard let context,
                  GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == Shortcut.signature, id.id == 1 else { return OSStatus(eventNotHandledErr) }
            let shortcut = Unmanaged<Shortcut>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { shortcut.perform() }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { return status }
        let id = EventHotKeyID(signature: Self.signature, id: 1)
        let result = RegisterEventHotKey(UInt32(kVK_ANSI_S), UInt32(cmdKey | optionKey | shiftKey),
                                         id, target, OptionBits(kEventHotKeyExclusive), &key)
        if result != noErr { unregister() }
        return result
    }

    func unregister() {
        if let key { UnregisterEventHotKey(key) }
        if let handler { RemoveEventHandler(handler) }
        key = nil
        handler = nil
    }
}
