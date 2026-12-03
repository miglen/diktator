import AppKit
import Carbon.HIToolbox

struct DictationShortcut: Codable, Equatable {
    let keyCode: UInt32
    let modifiers: UInt32
    let keyName: String

    static let `default` = DictationShortcut(
        keyCode: UInt32(kVK_ANSI_D),
        modifiers: UInt32(controlKey | optionKey),
        keyName: "D"
    )

    private static let storageKey = "Diktator.dictationShortcut"

    static func load() -> DictationShortcut {
        let stored = UserDefaults.standard.data(forKey: storageKey)
            ?? UserDefaults(suiteName: "com.localscribe.offline")?.data(forKey: storageKey)
        guard let data = stored,
              let saved = try? JSONDecoder().decode(DictationShortcut.self, from: data),
              saved.isValid else { return .default }
        UserDefaults.standard.set(data, forKey: storageKey)
        return saved
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }

    var displayName: String {
        var parts: [String] = []
        if modifiers & UInt32(controlKey) != 0 { parts.append("Control") }
        if modifiers & UInt32(optionKey) != 0 { parts.append("Option") }
        if modifiers & UInt32(shiftKey) != 0 { parts.append("Shift") }
        if modifiers & UInt32(cmdKey) != 0 { parts.append("Command") }
        parts.append(keyName)
        return parts.joined(separator: " + ")
    }

    private var isValid: Bool {
        let allowed = UInt32(controlKey | optionKey | shiftKey | cmdKey)
        return keyCode <= UInt32(UInt16.max)
            && modifiers & ~allowed == 0
            && modifiers & UInt32(controlKey | optionKey | cmdKey) != 0
            && !keyName.isEmpty
    }

    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var carbonModifiers: UInt32 = 0
        if flags.contains(.control) { carbonModifiers |= UInt32(controlKey) }
        if flags.contains(.option) { carbonModifiers |= UInt32(optionKey) }
        if flags.contains(.shift) { carbonModifiers |= UInt32(shiftKey) }
        if flags.contains(.command) { carbonModifiers |= UInt32(cmdKey) }
        guard carbonModifiers & UInt32(controlKey | optionKey | cmdKey) != 0 else { return nil }

        let name: String
        switch Int(event.keyCode) {
        case kVK_Space: name = "Space"
        case kVK_Return: name = "Return"
        case kVK_Tab: name = "Tab"
        case kVK_Delete: name = "Delete"
        case kVK_ForwardDelete: name = "Forward Delete"
        case kVK_UpArrow: name = "Up Arrow"
        case kVK_DownArrow: name = "Down Arrow"
        case kVK_LeftArrow: name = "Left Arrow"
        case kVK_RightArrow: name = "Right Arrow"
        case kVK_F1: name = "F1"
        case kVK_F2: name = "F2"
        case kVK_F3: name = "F3"
        case kVK_F4: name = "F4"
        case kVK_F5: name = "F5"
        case kVK_F6: name = "F6"
        case kVK_F7: name = "F7"
        case kVK_F8: name = "F8"
        case kVK_F9: name = "F9"
        case kVK_F10: name = "F10"
        case kVK_F11: name = "F11"
        case kVK_F12: name = "F12"
        case kVK_F13: name = "F13"
        case kVK_F14: name = "F14"
        case kVK_F15: name = "F15"
        case kVK_F16: name = "F16"
        case kVK_F17: name = "F17"
        case kVK_F18: name = "F18"
        case kVK_F19: name = "F19"
        case kVK_F20: name = "F20"
        default:
            guard let characters = event.charactersIgnoringModifiers,
                  characters.unicodeScalars.count == 1,
                  let scalar = characters.unicodeScalars.first,
                  !CharacterSet.controlCharacters.contains(scalar),
                  !CharacterSet.whitespacesAndNewlines.contains(scalar) else { return nil }
            name = characters.uppercased()
        }
        self.init(keyCode: UInt32(event.keyCode), modifiers: carbonModifiers, keyName: name)
    }

    private init(keyCode: UInt32, modifiers: UInt32, keyName: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.keyName = keyName
    }
}
