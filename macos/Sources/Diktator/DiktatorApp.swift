import AppKit
import Carbon.HIToolbox
import SwiftUI

private func diktatorHotKeyHandler(
    _ nextHandler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let userData else { return noErr }
    let delegate = Unmanaged<DiktatorDelegate>.fromOpaque(userData).takeUnretainedValue()
    DispatchQueue.main.async { delegate.model?.toggleDictation() }
    return noErr
}

final class DiktatorDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?
    private var hotKey: EventHotKeyRef?
    private var hotKeyHandler: EventHandlerRef?
    private var hotKeyError: String?
    private var registeredShortcut: DictationShortcut?

    @MainActor func attach(_ model: AppModel) {
        self.model = model
        let install = ensureHotKeyHandler()
        guard install == noErr else {
            model.shortcutRegistrationFailed("Could not install the global shortcut (error \(install)). Use the app controls.")
            return
        }
        model.shortcutRegistrar = { [weak self] shortcut in
            self?.registerShortcut(shortcut) ?? OSStatus(paramErr)
        }
        if hotKey == nil {
            let saved = model.dictationShortcut
            let result = registerShortcut(saved)
            if result == noErr {
                model.shortcutRegistrationSucceeded()
            } else if saved != .default && registerShortcut(.default) == noErr {
                model.changeDictationShortcut(to: .default)
                model.status = "The saved shortcut is unavailable (error \(result)); using Control + Option + D."
            } else {
                model.shortcutRegistrationFailed("\(saved.displayName) is unavailable (error \(result)). Choose another shortcut in Diktator.")
            }
        }
        if let hotKeyError { model.status = hotKeyError }
    }

    private func registerShortcut(_ shortcut: DictationShortcut) -> OSStatus {
        if registeredShortcut == shortcut && hotKey != nil { return noErr }
        guard hotKeyHandler != nil else { return OSStatus(paramErr) }
        let id = EventHotKeyID(signature: 0x4449_4B54, id: 1) // DIKT
        var replacement: EventHotKeyRef?
        let result = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, id,
                                         GetApplicationEventTarget(), 0, &replacement)
        guard result == noErr else { return result }
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = replacement
        registeredShortcut = shortcut
        hotKeyError = nil
        return noErr
    }

    private func reportHotKeyError(_ message: String) {
        hotKeyError = message
        DispatchQueue.main.async { [weak self] in self?.model?.status = message }
    }

    private func ensureHotKeyHandler() -> OSStatus {
        if hotKeyHandler != nil { return noErr }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        var installed: EventHandlerRef?
        let result = InstallEventHandler(
            GetApplicationEventTarget(), diktatorHotKeyHandler, 1, &type,
            Unmanaged.passUnretained(self).toOpaque(), &installed
        )
        if result == noErr { hotKeyHandler = installed }
        return result
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let install = ensureHotKeyHandler()
        guard install == noErr else {
            reportHotKeyError("Could not install the global shortcut (error \(install)). Use the app controls.")
            return
        }
        Task { @MainActor [weak self] in
            guard let self, let model = self.model else { return }
            self.attach(model)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model?.shutdown()
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let hotKeyHandler { RemoveEventHandler(hotKeyHandler) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, model.hasActiveMeeting || model.hasUnsavedMeeting else { return .terminateNow }
        if model.isWaitingToQuitAfterMeeting { return .terminateLater }

        let alert = NSAlert()
        alert.messageText = model.hasUnsavedMeeting && !model.hasActiveMeeting
            ? "Meeting transcript has not been saved"
            : model.isMeetingProcessing
            ? "Meeting transcript is still being prepared"
            : model.isStartingMeeting ? "Meeting capture is starting"
            : "Meeting audio is still recording"
        alert.informativeText = "Save the local meeting transcript before quitting, keep Diktator open, or explicitly discard this meeting."
        alert.addButton(withTitle: model.hasUnsavedMeeting && !model.hasActiveMeeting
            ? "Retry save and quit" : model.isMeetingProcessing || model.isStartingMeeting
            ? "Wait and quit" : "Stop, save, and quit")
        alert.addButton(withTitle: "Keep Diktator open")
        alert.addButton(withTitle: "Discard and quit")
        sender.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            model.finishMeetingForQuit { saved in
                sender.reply(toApplicationShouldTerminate: saved)
            }
            return .terminateLater
        case .alertThirdButtonReturn:
            model.discardMeetingForQuit()
            return .terminateNow
        default:
            return .terminateCancel
        }
    }
}

@main
struct DiktatorApp: App {
    @NSApplicationDelegateAdaptor(DiktatorDelegate.self) private var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup(id: "main") {
            ContentView()
                .environmentObject(model)
                .onAppear { delegate.attach(model) }
        }
        .defaultSize(width: 1050, height: 700)

        MenuBarExtra("Diktator", systemImage: "waveform") {
            MenuBarControls(model: model)
        }
    }
}

private struct MenuBarControls: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(model.isRecording && model.activeMode == .dictation ? "Stop Dictation" : "Start Dictation") {
            model.toggleDictation()
        }
        .disabled(!model.modelReady || model.isDownloadingDiarization ||
                  (model.isRecording && model.activeMode != .dictation))
        Text("Shortcut: \(model.dictationShortcut.displayName)")
            .font(.caption)

        Button(model.isRecording && model.activeMode == .note ? "Stop Note" : "Start Note") {
            model.toggleNote()
        }
        .disabled(!model.modelReady || model.isDownloadingDiarization ||
                  (model.isRecording && model.activeMode != .note))

        Button(model.isRecording && model.activeMode == .meeting ? "Stop Meeting" : "Start Meeting Notes") {
            model.toggleMeeting()
        }
        .disabled(!model.modelReady || model.isDownloadingDiarization || model.isMeetingProcessing ||
                  (model.isRecording && model.activeMode != .meeting))

        Divider()
        Button("Show Transcripts") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Text(model.status)
            .font(.caption)
        Divider()
        Button("Quit Diktator") { NSApp.terminate(nil) }
    }
}
