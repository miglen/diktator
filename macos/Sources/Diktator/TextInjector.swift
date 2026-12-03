import AppKit
import ApplicationServices

enum TextInjector {
    static func hasAccessibilityAccess(prompt: Bool) -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    static func insert(_ text: String, into processID: pid_t) {
        guard !text.isEmpty else { return }
        let source = CGEventSource(stateID: .privateState)
        let units = Array(text.utf16)
        // Address the original app, even if the Diktator window receives focus while stopping.
        var offset = 0
        while offset < units.count {
            var end = min(offset + 32, units.count)
            if end < units.count, (0xD800...0xDBFF).contains(units[end - 1]) {
                end -= 1 // Keep a UTF-16 surrogate pair in the same keyboard event.
            }
            let slice = Array(units[offset..<end])
            slice.withUnsafeBufferPointer { characters in
                guard let pointer = characters.baseAddress,
                      let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                      let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else { return }
                down.flags = []
                up.flags = []
                down.keyboardSetUnicodeString(stringLength: characters.count, unicodeString: pointer)
                up.keyboardSetUnicodeString(stringLength: characters.count, unicodeString: pointer)
                down.postToPid(processID)
                up.postToPid(processID)
            }
            offset = end
        }
    }
}
