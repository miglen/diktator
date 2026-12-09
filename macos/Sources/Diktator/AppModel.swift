import AppKit
import AVFoundation
import Foundation
import ServiceManagement
import UniformTypeIdentifiers

@MainActor
final class AppModel: ObservableObject {
    private static let selectedModelKey = "Diktator.selectedModel"
    private static let meetingPromptsKey = "Diktator.meetingPromptsEnabled"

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
    @Published private(set) var diarizationReady = ModelStore.isDiarizationInstalled
    @Published private(set) var isDownloadingDiarization = false
    @Published private(set) var diarizationDownloadFraction = 0.0
    @Published var liveDetectedLanguageCode: String?
    @Published private(set) var isMeetingProcessing = false
    @Published private(set) var dictationShortcut = DictationShortcut.load()
    @Published private(set) var shortcutAvailable = false
    @Published private(set) var launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
    @Published private(set) var meetingPromptsEnabled: Bool =
        UserDefaults.standard.object(forKey: meetingPromptsKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(meetingPromptsEnabled, forKey: Self.meetingPromptsKey) }
    }

    var shortcutRegistrar: ((DictationShortcut) -> OSStatus)?

    private let runtime = SpeechRuntime()
    private var downloader: ModelDownloader?
    private var diarizationDownloader: DiarizationModelDownloader?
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
    private var meetingCapture: MeetingCapture?
    private var meetingService = "Meeting"
    private var meetingStarting = false
    private var meetingTimer: Timer?
    private var promptedMeetings: [String: Date] = [:]
    private var meetingQuitCompletion: ((Bool) -> Void)?
    private var stopMeetingWhenStartedForQuit = false
    private var unsavedMeeting = false

    var hasActiveMeeting: Bool { isRecording && activeMode == .meeting }
    var hasUnsavedMeeting: Bool { unsavedMeeting }
    var isStartingMeeting: Bool { meetingStarting }
    var isWaitingToQuitAfterMeeting: Bool { meetingQuitCompletion != nil }

    init() {
        MeetingCapture.removeAbandonedTemporaryAudio()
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
        meetingTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.checkForMeeting() }
        }
    }

    func downloadModel() {
        guard !isDownloading, !isDownloadingDiarization, !modelReady else { return }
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
        guard !isRecording, !isDownloading, !isDownloadingDiarization else { return }
        diarizationReady = ModelStore.isDiarizationInstalled
        let ready = ModelStore.isInstalled(selectedModel)
        guard ready != modelReady else { return }
        modelReady = ready
        status = ready ? "\(selectedModel.displayName) · offline ready"
                       : "Download \(selectedModel.displayName) to begin"
    }

    func downloadDiarizationModel() {
        guard !isRecording, !isDownloading, !isDownloadingDiarization,
              !ModelStore.isDiarizationInstalled else { return }
        isDownloadingDiarization = true
        diarizationDownloadFraction = 0
        status = "Downloading optional speaker model from Hugging Face…"
        let service = DiarizationModelDownloader()
        diarizationDownloader = service
        service.start(progress: { [weak self] fraction in
            self?.diarizationDownloadFraction = fraction
        }, completion: { [weak self] result in
            guard let self else { return }
            self.diarizationDownloader = nil
            self.isDownloadingDiarization = false
            switch result {
            case .success:
                self.diarizationReady = ModelStore.isDiarizationInstalled
                self.status = "Speaker model verified · offline ready"
            case .failure(let error):
                self.status = "Speaker model download failed: \(error.localizedDescription)"
            }
        })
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

    func toggleMeeting() {
        if isRecording {
            if activeMode == .meeting { stopCapture() }
        } else {
            promptForMeeting()
        }
    }

    func finishMeetingForQuit(_ completion: @escaping (Bool) -> Void) {
        if unsavedMeeting && !hasActiveMeeting {
            let saved: Bool
            do {
                try LocalData.saveHistory(items)
                unsavedMeeting = false
                status = "Meeting transcript saved on this Mac"
                saved = true
            } catch {
                status = "Meeting transcript is still unsaved: \(error.localizedDescription)"
                saved = false
            }
            DispatchQueue.main.async { completion(saved) }
            return
        }
        guard hasActiveMeeting else {
            completion(false)
            return
        }
        meetingQuitCompletion = completion
        if meetingStarting {
            stopMeetingWhenStartedForQuit = true
            return
        }
        if !isMeetingProcessing { stopMeetingNotes() }
    }

    func discardMeetingForQuit() {
        captureID = nil
        meetingQuitCompletion = nil
        stopMeetingWhenStartedForQuit = false
        unsavedMeeting = false
        meetingCapture?.cleanup()
        meetingCapture = nil
        isRecording = false
        activeMode = nil
        isMeetingProcessing = false
        stopping = false
    }

    func setMeetingPromptsEnabled(_ enabled: Bool) {
        meetingPromptsEnabled = enabled
        if enabled && !TextInjector.hasAccessibilityAccess(prompt: true) {
            status = "Allow Diktator in Accessibility settings to detect active meeting windows. Manual meeting notes still work."
        }
    }

    private func checkForMeeting() {
        guard meetingPromptsEnabled, modelReady, !isRecording, !isDownloading,
              !isDownloadingDiarization,
              let candidate = MeetingCandidate.frontmost() else { return }
        let now = Date()
        promptedMeetings = promptedMeetings.filter { now.timeIntervalSince($0.value) < 2 * 60 * 60 }
        guard promptedMeetings[candidate.key] == nil else { return }
        promptedMeetings[candidate.key] = now
        presentMeetingPrompt(for: candidate)
    }

    private func promptForMeeting() {
        guard modelReady, !isRecording, !isDownloading, !isDownloadingDiarization else { return }
        presentMeetingPrompt(for: nil)
    }

    private func presentMeetingPrompt(for candidate: MeetingCandidate?) {
        let alert = NSAlert()
        alert.messageText = candidate.map { "Take notes for this \($0.service) meeting?" }
            ?? "Start meeting notes?"
        alert.informativeText = "Diktator will capture your microphone and computer audio, then transcribe them locally after you stop. Computer audio may include other browser tabs or apps if macOS cannot isolate the meeting. Temporary audio is deleted after transcription."
        alert.addButton(withTitle: "Start meeting notes")
        alert.addButton(withTitle: "Not now")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        startMeetingNotes(capturing: candidate?.app, service: candidate?.service ?? "Meeting")
    }

    private func startMeetingNotes(capturing app: NSRunningApplication?, service: String) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            beginMeetingNotes(capturing: app, service: service)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if granted { self.beginMeetingNotes(capturing: app, service: service) }
                    else { self.status = "Allow Microphone access in System Settings to capture meeting notes." }
                }
            }
        default:
            status = "Allow Microphone access in System Settings to capture meeting notes."
        }
    }

    private func beginMeetingNotes(capturing app: NSRunningApplication?, service: String) {
        guard modelReady, !isRecording, !isDownloading, !isDownloadingDiarization else { return }
        let capture = MeetingCapture()
        meetingCapture = capture
        meetingService = service
        meetingStarting = true
        isMeetingProcessing = false
        isRecording = true
        activeMode = .meeting
        stopping = false
        liveText = ""
        selectedID = nil
        captureLanguage = .automatic
        captureModel = selectedModel
        let id = UUID()
        captureID = id
        status = "Requesting computer audio access…"
        Task {
            do {
                try await capture.start(capturing: app)
                guard captureID == id else {
                    await capture.cancel()
                    return
                }
                meetingStarting = false
                status = "Recording meeting · microphone and computer audio · press Stop meeting"
                if stopMeetingWhenStartedForQuit {
                    stopMeetingWhenStartedForQuit = false
                    stopMeetingNotes()
                }
            } catch {
                guard captureID == id else { return }
                meetingStarting = false
                stopMeetingWhenStartedForQuit = false
                meetingCapture = nil
                captureID = nil
                isRecording = false
                activeMode = nil
                status = "Meeting capture could not start: \(error.localizedDescription). Allow this Diktator.app under System Settings → Privacy & Security → Screen & System Audio Recording. If already on, remove the old Diktator entry, add this app, then reopen it."
                if let completion = meetingQuitCompletion {
                    meetingQuitCompletion = nil
                    completion(false)
                }
            }
        }
    }

    private func stopMeetingNotes() {
        guard isRecording, activeMode == .meeting, !stopping,
              let capture = meetingCapture, let id = captureID else { return }
        guard !meetingStarting else {
            status = "Wait for macOS to finish the computer audio permission prompt."
            return
        }
        stopping = true
        isMeetingProcessing = true
        status = "Stopping meeting capture…"
        let model = captureModel
        let service = meetingService
        Task {
            defer { capture.cleanup() }
            let files = await capture.stop()
            guard captureID == id else { return }
            var microphone = MeetingTrackResult()
            var computer = MeetingTrackResult()
            if let file = files.microphone {
                microphone = await transcribeMeetingTrack(file, label: "microphone",
                                                          model: model, identifySpeakers: false)
            }
            if let file = files.computer {
                computer = await transcribeMeetingTrack(file, label: "computer audio",
                                                        model: model,
                                                        identifySpeakers: model == .nemotron &&
                                                            ModelStore.isDiarizationInstalled)
            }
            guard captureID == id else { return }
            let hasSpeech = !microphone.text.isEmpty || !computer.text.isEmpty
            var saveError: String?
            if hasSpeech {
                let sections = [
                    "You (microphone)\n\(microphone.displayText)",
                    "Computer audio\n\(computer.displayText)"
                ]
                let codes = microphone.languageCodes.union(computer.languageCodes)
                let item = TranscriptItem(
                    language: .automatic,
                    detectedLanguageCode: codes.count > 1 ? "mixed" : codes.first,
                    model: model,
                    source: "Meeting · \(service)",
                    text: sections.joined(separator: "\n\n")
                )
                items.insert(item, at: 0)
                selectedID = item.id
                do {
                    try LocalData.saveHistory(items)
                    unsavedMeeting = false
                } catch {
                    saveError = error.localizedDescription
                    unsavedMeeting = true
                }
            }
            meetingCapture = nil
            captureID = nil
            isRecording = false
            activeMode = nil
            stopping = false
            isMeetingProcessing = false
            let problems = [files.microphoneCaptureError, files.computerCaptureError,
                            microphone.error, computer.error].compactMap { $0 }
            let problem = problems.isEmpty ? nil : problems.joined(separator: " ")
            if let saveError {
                status = "Meeting transcribed, but saving failed: \(saveError)"
            } else if let problem {
                status = hasSpeech ? "Meeting transcript saved; one audio track had a problem: \(problem)"
                                   : "Meeting capture failed: \(problem)"
            } else {
                status = hasSpeech ? "Meeting transcript saved on this Mac" : "No speech was detected in the meeting"
            }
            if let completion = meetingQuitCompletion {
                meetingQuitCompletion = nil
                completion(saveError == nil && (hasSpeech || problem == nil))
            }
        }
    }

    private func transcribeMeetingTrack(_ file: URL, label: String,
                                        model: SpeechModel,
                                        identifySpeakers: Bool) async -> MeetingTrackResult {
        await withCheckedContinuation { continuation in
            var result = MeetingTrackResult()
            result.speakerLabelsEnabled = identifySpeakers
            runtime.transcribeFile(
                file, modelURL: ModelStore.modelURL(for: model),
                model: model, language: .automatic,
                diarizationURL: identifySpeakers ? ModelStore.diarizationModelURL : nil,
                onEvent: { event in
                    guard event.isFinal else { return }
                    let piece = event.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !piece.isEmpty {
                        result.text += (result.text.isEmpty ? "" : " ") + piece
                    }
                    if let code = event.detectedLanguageCode,
                       !code.isEmpty, code != "auto" { result.languageCodes.insert(code) }
                    if identifySpeakers { result.appendSpeakerWords(event.words, fallback: piece) }
                },
                onProgress: { [weak self] progress in
                    self?.status = "Transcribing \(label) locally · \(Int(progress * 100))%"
                },
                onFinished: { outcome in
                    if case .failure(let error) = outcome { result.error = error.localizedDescription }
                    continuation.resume(returning: result)
                }
            )
        }
    }

    private func startCapture(_ mode: CaptureMode) {
        guard modelReady, !isRecording, !isDownloading, !isDownloadingDiarization else { return }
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
        if activeMode == .meeting {
            stopMeetingNotes()
            return
        }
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
        guard modelReady, !isRecording, !isDownloading, !isDownloadingDiarization else { return }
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
                unsavedMeeting = false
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
            unsavedMeeting = false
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
        diarizationDownloader?.cancel()
        meetingTimer?.invalidate()
        if let meetingCapture {
            meetingCapture.cleanup()
            Task { await meetingCapture.cancel() }
        }
        runtime.shutdownSynchronously()
    }
}

private struct MeetingTrackResult {
    var text = ""
    var languageCodes = Set<String>()
    var error: String?
    var speakerLabelsEnabled = false
    var speakerTurns: [MeetingSpeakerTurn] = []

    mutating func appendSpeakerWords(_ words: [SpeechWord], fallback: String) {
        if words.isEmpty {
            appendSpeakerText(fallback, tag: 0)
            return
        }
        for word in words { appendSpeakerText(word.text, tag: word.speakerTag) }
    }

    private mutating func appendSpeakerText(_ value: String, tag: Int) {
        let token = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return }
        if speakerTurns.last?.tag != tag { speakerTurns.append(MeetingSpeakerTurn(tag: tag, text: "")) }
        speakerTurns[speakerTurns.count - 1].append(token)
    }

    var displayText: String {
        if speakerLabelsEnabled && speakerTurns.contains(where: { $0.tag > 0 }) {
            return speakerTurns.map { turn in
                let label = turn.tag > 0 ? "Speaker \(turn.tag) (estimated)" : "Speaker unknown"
                return "\(label): \(turn.text)"
            }.joined(separator: "\n")
        }
        if !text.isEmpty { return text }
        if let error { return "Transcription unavailable: \(error)" }
        return "No speech detected"
    }
}

private struct MeetingSpeakerTurn {
    let tag: Int
    var text: String

    mutating func append(_ token: String) {
        let punctuation = ",.!?;:%)]}»”"
        let noSpace = token.first.map { punctuation.contains($0) } ?? false
        text += (text.isEmpty || noSpace ? "" : " ") + token
    }
}
