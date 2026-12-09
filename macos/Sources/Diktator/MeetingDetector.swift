import AppKit
import ApplicationServices

struct MeetingCandidate {
    let app: NSRunningApplication
    let title: String
    let service: String

    var key: String { "\(app.processIdentifier):\(title.lowercased())" }

    static func frontmost() -> MeetingCandidate? {
        // Reading another app's focused window title requires Accessibility.
        // Never request that permission just to watch for meetings.
        guard AXIsProcessTrusted(),
              let app = NSWorkspace.shared.frontmostApplication,
              let bundleID = app.bundleIdentifier,
              let title = focusedWindowTitle(of: app.processIdentifier) else { return nil }
        return match(app: app, bundleID: bundleID, title: title)
    }

    private static func focusedWindowTitle(of pid: pid_t) -> String? {
        let application = AXUIElementCreateApplication(pid)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXFocusedWindowAttribute as CFString,
                                            &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        var value: CFTypeRef?
        let window = unsafeBitCast(focused, to: AXUIElement.self)
        guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString,
                                            &value) == .success,
              let title = value as? String else { return nil }
        return title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func match(app: NSRunningApplication, bundleID: String,
                              title: String) -> MeetingCandidate? {
        let bundle = bundleID.lowercased()
        let name = title.lowercased()
        guard !name.isEmpty else { return nil }
        let browser = bundle.contains("safari") || bundle.contains("chrome") ||
            bundle.contains("firefox") || bundle.contains("edgemac") ||
            bundle.contains("brave") || bundle.contains("thebrowser")

        let service: String?
        if bundle.contains("zoom") &&
            (name.contains("zoom meeting") || name.contains("zoom webinar") ||
             name.contains("meeting in progress")) {
            service = "Zoom"
        } else if bundle.contains("microsoft.teams") &&
                    (name.contains("meeting in progress") || name.contains("meeting |") ||
                     name.contains("| meeting") || name.contains("call with")) {
            service = "Teams"
        } else if browser &&
                    (name.hasPrefix("meet - ") || name.hasPrefix("meet – ") ||
                     name.hasPrefix("meet — ") || name.contains("meet.google.com")) {
            service = "Google Meet"
        } else if browser && (name.contains("zoom meeting") || name.contains("zoom webinar")) {
            service = "Zoom"
        } else if browser &&
                    (name.contains("meeting | microsoft teams") ||
                     name.contains("meeting - microsoft teams")) {
            service = "Teams"
        } else if name.contains("webex meeting") && name != "webex meetings" {
            service = "Webex"
        } else if name.contains("jitsi meet") && name != "jitsi meet" {
            service = "Jitsi Meet"
        } else if name.contains("huddle") && bundle.contains("slack") {
            service = "Slack Huddle"
        } else {
            service = nil
        }
        return service.map { MeetingCandidate(app: app, title: title, service: $0) }
    }
}
