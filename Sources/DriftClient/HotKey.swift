import Carbon.HIToolbox

/// A shortcut that works whichever app is in front, and never reaches that app. Needs no permission.
final class HotKey {
    private static let signature: OSType = 0x4472_6674 // "Drft"
    private let keyCode: Int
    private let modifiers: Int
    private let onPress: () -> Void
    private var handler: EventHandlerRef?
    private var key: EventHotKeyRef?

    /// `modifiers` as Carbon counts them.
    init(keyCode: Int, modifiers: Int, onPress: @escaping () -> Void) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.onPress = onPress
    }

    /// Stays off if another app has the shortcut.
    var isOn: Bool {
        get { key != nil }
        set {
            guard newValue != isOn else { return }
            if newValue { register() } else { unregister() }
        }
    }

    private func register() {
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        // It lives as long as the handler: `unregister` removes that.
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            MainActor.assumeIsolated { Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue().onPress() }
            return noErr
        }, 1, &pressed, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard installed == noErr else { return }
        let id = EventHotKeyID(signature: Self.signature, id: 1)
        if RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), id, GetApplicationEventTarget(), 0, &key) != noErr { unregister() }
    }

    private func unregister() {
        if let key { UnregisterEventHotKey(key) }
        if let handler { RemoveEventHandler(handler) }
        (key, handler) = (nil, nil)
    }
}
