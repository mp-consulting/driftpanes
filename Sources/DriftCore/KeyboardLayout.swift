import Carbon

/// Finds which key types a character in a keyboard layout.
///
/// Shortcuts need this: Command-A on a French keyboard is the key that means Command-Q on a US one.
public struct KeyboardLayout: Sendable {
    /// Main typing area, without Return, Tab and Space.
    private static let keyCodes = (UInt16(0)...50).filter { ![36, 48, 49].contains($0) }
    private let keys: [Character: UInt16]

    /// A key with what has to be held down for a character.
    public struct Stroke: Sendable, Equatable {
        public var keyCode: UInt16
        public var modifiers: CGEventFlags
    }
    private let strokes: [Character: Stroke]

    @MainActor
    public static func current() -> KeyboardLayout? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return nil }
        return KeyboardLayout(source)
    }

    /// `id` is a system layout ID such as `com.apple.keylayout.French`.
    @MainActor
    public static func named(_ id: String) -> KeyboardLayout? {
        let filter = [kTISPropertyInputSourceID as String: id] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource],
              let source = list.first else { return nil }
        return KeyboardLayout(source)
    }

    private init?(_ source: TISInputSource) {
        guard let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var keys: [Character: UInt16] = [:], strokes: [Character: Stroke] = [" ": Stroke(keyCode: 49, modifiers: [])]
        data.withUnsafeBytes { bytes in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return }
            // The simplest way to type each character first.
            for (state, modifiers) in [(UInt32(0), CGEventFlags()), (2, .maskShift), (8, .maskAlternate), (10, [.maskShift, .maskAlternate])] {
            for code in Self.keyCodes {
                var deadKeys: UInt32 = 0
                var length = 0
                var characters = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), state, UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys, 4, &length, &characters)
                guard status == noErr, length > 0,
                      let character = String(utf16CodeUnits: characters, count: length).first else { continue }
                if strokes[character] == nil { strokes[character] = Stroke(keyCode: code, modifiers: modifiers) }
                if state == 0, keys[character] == nil { keys[character] = code }
            }
            }
        }
        self.keys = keys
        self.strokes = strokes
    }

    /// `nil` for what no single key types.
    public func stroke(for character: Character) -> Stroke? { strokes[character] }

    public func keyCode(for characters: String) -> UInt16? {
        guard let character = characters.lowercased().first else { return nil }
        return keys[character]
    }
}
