import AppKit
import AVFoundation
import Foundation
import ServiceManagement
import UniformTypeIdentifiers

@MainActor
final class AppModel: ObservableObject {
    private static let selectedModelKey = "Diktator.selectedModel"

    @Published var selectedModel: SpeechModel = .nemotron {
        didSet {
            guard selectedModel != oldValue else { return }
            if selectedModel == .parakeet { language = .automatic }
            modelReady = ModelStore.isInstalled(selectedModel)
            UserDefaults.standard.set(selectedModel.rawValue, forKey: Self.selectedModelKey)
            status = modelReady
                ? "\(selectedModel.displayName) · offline ready"
                : "Download \(selectedModel.displayName) to begin"
        }
    }
    @Published var language: SpeechLanguage = .automatic
    @Published var items: [TranscriptItem] = []
    @Published var selectedID: UUID?
    @Published var liveText = ""
    @Published var status = "Ready"
    @Published var isRecording = false
    @Published var activeMode: CaptureMode?
    @Published var modelReady = false
    @Published var isDownloading = false
    @Published var downloadFraction = 0.0
    @Published var liveDetectedLanguageCode: String?
    @Published private(set) var dictationShortcut = DictationShortcut.load()
    @Published private(set) var shortcutAvailable = false
    @Published private(set) var launchAtLoginEnabled = SMAppService.mainApp.status == .enabled

    var shortcutRegistrar: ((DictationShortcut) -> OSStatus)?

    private let runtime = SpeechRuntime()
    private var downloader: ModelDownloader?
    private var committedText = ""
    private var interimText = ""
    private var lastExternalApp: NSRunningApplication?
    private var targetApp: NSRunningApplication?
    private var captureLanguage: SpeechLanguage = .automatic
    private var captureModel: SpeechModel = .nemotron
    private var detectedLanguageCodes = Set<String>()
    private var captureID: UUID?
    private var activationObserver: NSObjectProtocol?
    private var stopping = false
    private var awaitingAccessibility = false

    init() {
        let storedModel = UserDefaults.standard.string(forKey: Self.selectedModelKey)
            ?? UserDefaults(suiteName: "com.localscribe.offline")?.string(forKey: "LocalScribe.selectedModel")
        if let stored = storedModel,
           let previous = SpeechModel(rawValue: stored) {
            selectedModel = previous
            UserDefaults.standard.set(previous.rawValue, forKey: Self.selectedModelKey)
        }
        modelReady = ModelStore.isInstalled(selectedModel)
        var historyLoadError: String?
        do {
            items = try LocalData.loadHistory()
        } catch {
            historyLoadError = "Could not read local history: \(error.localizedDescription)"
        }
        status = historyLoadError ?? (modelReady
            ? "\(selectedModel.displayName) · offline ready"
            : "Download \(selectedModel.displayName) to begin")

        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if app.processIdentifier == ProcessInfo.processInfo.processIdentifier {
                    let loginEnabled = SMAppService.mainApp.status == .enabled
                    if loginEnabled != self.launchAtLoginEnabled {
                        self.launchAtLoginEnabled = loginEnabled
                        self.status = loginEnabled ? "Launch at login is ready." : "Launch at login is off."
                    }
                    if self.awaitingAccessibility && TextInjector.hasAccessibilityAccess(prompt: false) {
                        self.awaitingAccessibility = false
                        self.status = "Accessibility is ready. Start dictation again."
                    }
                } else {
                    self.lastExternalApp = app
                }
            }
        }
    }

    func downloadModel() {
        guard !isDownloading, !modelReady else { return }
        isDownloading = true
        downloadFraction = 0
        let chosenModel = selectedModel
        status = "Downloading \(chosenModel.displayName) from Hugging Face…"
        let service = ModelDownloader(model: chosenModel)
        downloader = service
        service.start(progress: { [weak self] fraction in
            self?.downloadFraction = fraction
        }, completion: { [weak self] result in
            guard let self else { return }
            self.isDownloading = false
            self.downloader = nil
            switch result {
            case .success:
                self.modelReady = ModelStore.isInstalled(chosenModel)
                self.status = "\(chosenModel.displayName) verified · offline ready"
            case .failure(let error):
                self.status = "\(chosenModel.displayName) download failed: \(error.localizedDescription)"
            }
        })
    }

    func refreshModelAvailability() {
        guard !isRecording, !isDownloading else { return }
        let ready = ModelStore.isInstalled(selectedModel)
        guard ready != modelReady else { return }
        modelReady = ready
        status = ready ? "\(selectedModel.displayName) · offline ready"
                       : "Download \(selectedModel.displayName) to begin"
    }

    func toggleDictation() {
        if isRecording {
            if activeMode == .dictation { stopCapture() }
        } else {
            startCapture(.dictation)
        }
    }

    @discardableResult
    func changeDictationShortcut(to candidate: DictationShortcut) -> Bool {
        if candidate == dictationShortcut && shortcutAvailable { return true }
        guard let shortcutRegistrar else {
            status = "The global shortcut is not ready yet. Try again after the window opens."
            return false
        }
        let result = shortcutRegistrar(candidate)
        guard result == 0 else {
            status = "\(candidate.displayName) is unavailable (error \(result)). The previous shortcut still works."
            return false
        }
        dictationShortcut = candidate
        shortcutAvailable = true
        candidate.save()
        status = "Dictation shortcut set to \(candidate.displayName)."
        return true
    }

    func restoreDefaultShortcut() {
        changeDictationShortcut(to: .default)
    }

    func shortcutRegistrationSucceeded() {
        shortcutAvailable = true
    }

    func shortcutRegistrationFailed(_ message: String) {
        shortcutAvailable = false
        status = message
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            let current = SMAppService.mainApp.status
            launchAtLoginEnabled = current == .enabled
            if current == .requiresApproval {
                status = "Allow Diktator under System Settings → General → Login Items & Extensions."
            } else {
                status = launchAtLoginEnabled ? "Diktator will open when you log in." : "Launch at login is off."
            }
        } catch {
            launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
            status = "Could not change launch at login: \(error.localizedDescription)"
        }
    }

    func toggleNote() {
        if isRecording {
            if activeMode == .note { stopCapture() }
        } else {
            startCapture(.note)
        }
    }

    private func startCapture(_ mode: CaptureMode) {
        guard modelReady, !isRecording, !isDownloading else { return }
        if mode == .dictation {
            guard TextInjector.hasAccessibilityAccess(prompt: true) else {
                awaitingAccessibility = true
                status = "Enable Diktator in Accessibility settings. If it is already enabled, remove the old entry, add this Diktator.app, and reopen the app."
                return
            }
            awaitingAccessibility = false
            let front = NSWorkspace.shared.frontmostApplication
            targetApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? lastExternalApp : front
            guard targetApp != nil else {
                status = "Focus the app you want to dictate into, then press \(dictationShortcut.displayName)."
                return
            }
        } else {
            targetApp = nil
        }

        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            beginMicrophone(mode)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if granted { self.beginMicrophone(mode) }
                    else { self.status = "Microphone permission was denied. Allow it in System Settings." }
                }
            }
        default:
            status = "Microphone access is required. Allow Diktator in System Settings."
        }
    }

    private func beginMicrophone(_ mode: CaptureMode) {
        guard !isRecording else { return }
        committedText = ""
        interimText = ""
        liveText = ""
        liveDetectedLanguageCode = nil
        detectedLanguageCodes.removeAll()
        selectedID = nil
        isRecording = true
        activeMode = mode
        stopping = false
        let id = UUID()
        captureID = id
        status = "Loading local speech model…"
        let selectedLanguage = language
        let chosenModel = selectedModel
        captureLanguage = selectedLanguage
        captureModel = chosenModel
        runtime.startMicrophone(
            modelURL: ModelStore.modelURL(for: chosenModel),
            model: chosenModel,
            language: selectedLanguage,
            onStarted: { [weak self] in
                guard let self, self.captureID == id else { return }
                self.status = mode == .dictation
                    ? "Listening with \(chosenModel.displayName) · dictating into the focused app"
                    : "Listening with \(chosenModel.displayName) · recording local note"
                if mode == .dictation,
                   self.targetApp?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                    _ = self.targetApp?.activate(options: [])
                }
            },
            onEvent: { [weak self] event in
                guard let self, self.captureID == id else { return }
                self.receive(event)
            },
            onFinished: { [weak self] result in
                guard let self, self.captureID == id else { return }
                self.finishCapture(result: result, source: mode == .dictation ? "Dictation" : "Note",
                                   language: selectedLanguage, model: chosenModel)
            }
        )
    }

    private func stopCapture() {
        guard isRecording, activeMode != .file, !stopping, let id = captureID else { return }
        stopping = true
        status = "Finishing transcription…"
        runtime.stopMicrophone(
            onEvent: { [weak self] event in
                guard let self, self.captureID == id else { return }
                self.receive(event)
            },
            onFinished: { [weak self] result in
                guard let self, self.captureID == id else { return }
                self.finishCapture(result: result, source: self.activeMode == .dictation ? "Dictation" : "Note",
                                   language: self.captureLanguage, model: self.captureModel)
            }
        )
    }

    func importAudioFile() {
        guard modelReady, !isRecording, !isDownloading else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Transcribe"
        guard panel.runModal() == .OK, let fileURL = panel.url else { return }

        committedText = ""
        interimText = ""
        liveText = ""
        liveDetectedLanguageCode = nil
        detectedLanguageCodes.removeAll()
        selectedID = nil
        isRecording = true
        activeMode = .file
        stopping = false
        let id = UUID()
        captureID = id
        status = "Loading local speech model for \(fileURL.lastPathComponent)…"
        let selectedLanguage = language
        let chosenModel = selectedModel
        captureLanguage = selectedLanguage
        captureModel = chosenModel
        runtime.transcribeFile(
            fileURL,
            modelURL: ModelStore.modelURL(for: chosenModel),
            model: chosenModel,
            language: selectedLanguage,
            onEvent: { [weak self] event in
                guard let self, self.captureID == id else { return }
                self.receive(event)
            },
            onProgress: { [weak self] progress in
                guard let self, self.captureID == id else { return }
                self.status = "Transcribing locally · \(Int(progress * 100))%"
            },
            onFinished: { [weak self] result in
                guard let self, self.captureID == id else { return }
                self.finishCapture(result: result, source: "File: \(fileURL.lastPathComponent)",
                                   language: selectedLanguage, model: chosenModel)
            }
        )
    }

    private func receive(_ event: SpeechEvent) {
        guard isRecording else { return }
        if let code = event.detectedLanguageCode?.trimmingCharacters(in: .whitespacesAndNewlines),
           !code.isEmpty, code.lowercased() != "auto" {
            let primary = code.split(separator: "-").first.map(String.init)?.lowercased() ?? code.lowercased()
            detectedLanguageCodes.insert(primary)
            liveDetectedLanguageCode = detectedLanguageCodes.count > 1 ? "mixed" : code
        }
        let value = event.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if event.isFinal {
            if !value.isEmpty {
                committedText += (committedText.isEmpty ? "" : " ") + value
                if activeMode == .dictation, let targetApp, !targetApp.isTerminated {
                    TextInjector.insert(value + " ", into: targetApp.processIdentifier)
                }
            }
            interimText = ""
        } else {
            interimText = value
        }
        liveText = committedText + (interimText.isEmpty ? "" : (committedText.isEmpty ? "" : " ") + interimText)
    }

    private func finishCapture(result: Result<Void, Error>, source: String,
                               language: SpeechLanguage, model: SpeechModel) {
        captureID = nil
        isRecording = false
        activeMode = nil
        stopping = false
        targetApp = nil
        // The native API sends a final on finish; keep an interim as a recovery path on errors.
        if !interimText.isEmpty, committedText.isEmpty { committedText = interimText }
        let text = committedText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
            let detectedCode = detectedLanguageCodes.count > 1 ? "mixed" : detectedLanguageCodes.first
            let item = TranscriptItem(language: language, detectedLanguageCode: detectedCode,
                                      model: model, source: source, text: text)
            items.insert(item, at: 0)
            selectedID = item.id
            do {
                try LocalData.saveHistory(items)
            } catch {
                status = "Transcript captured, but saving failed: \(error.localizedDescription)"
                return
            }
        }
        switch result {
        case .success:
            status = text.isEmpty ? "No speech was detected" : "Transcript saved on this Mac"
        case .failure(let error):
            status = "Transcription stopped: \(error.localizedDescription)"
        }
    }

    func delete(_ item: TranscriptItem) {
        let remaining = items.filter { $0.id != item.id }
        do {
            try LocalData.saveHistory(remaining)
            items = remaining
            if selectedID == item.id { selectedID = nil }
            status = "Transcript deleted locally"
        } catch {
            status = "Could not save history: \(error.localizedDescription)"
        }
    }

    func copy(_ item: TranscriptItem) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.text, forType: .string)
        status = "Transcript copied"
    }

    func shutdown() {
        downloader?.cancel()
        runtime.shutdownSynchronously()
    }
}
