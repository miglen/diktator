import AppKit
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @State private var search = ""
    @State private var pendingDeletion: TranscriptItem?
    @State private var isCapturingShortcut = false
    @State private var shortcutMonitor: Any?

    private var filteredItems: [TranscriptItem] {
        model.items
            .filter { item in
                search.isEmpty
                    || item.text.localizedCaseInsensitiveContains(search)
                    || item.source.localizedCaseInsensitiveContains(search)
                    || item.languageDisplayName.localizedCaseInsensitiveContains(search)
                    || item.modelDisplayName.localizedCaseInsensitiveContains(search)
            }
            .sorted { $0.createdAt > $1.createdAt }
    }

    private var selectedItem: TranscriptItem? {
        model.items.first { $0.id == model.selectedID }
    }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 245, ideal: 280, max: 360)
        } detail: {
            detail
        }
        .frame(minWidth: 850, minHeight: 580)
        .onAppear { model.refreshModelAvailability() }
        .onDisappear { stopShortcutCapture() }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Picker("Model", selection: $model.selectedModel) {
                    ForEach(SpeechModel.allCases) { choice in
                        Text(choice.displayName).tag(choice)
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 175)
                .help("Speech model used for the next recording")
                .disabled(model.isRecording || model.isDownloading || model.isDownloadingDiarization)
            }
            ToolbarItem(placement: .automatic) {
                Picker("Language", selection: $model.language) {
                    ForEach(SpeechLanguage.allCases) { language in
                        Text(language.displayName).tag(language)
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 170)
                .help(model.selectedModel == .parakeet
                    ? "Parakeet detects the spoken language automatically"
                    : "Detect language automatically or choose a language for the next recording")
                .disabled(model.isRecording || model.isDownloading || model.isDownloadingDiarization || model.selectedModel == .parakeet)
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.importAudioFile()
                } label: {
                    Label("Transcribe file", systemImage: "square.and.arrow.down")
                }
                .disabled(!model.modelReady || model.isDownloading || model.isDownloadingDiarization || model.isRecording)
                .help("Transcribe an audio file stored on this Mac")
            }
        }
        .alert("Delete transcript?", isPresented: Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        )) {
            Button("Delete", role: .destructive) {
                if let item = pendingDeletion {
                    model.delete(item)
                }
                pendingDeletion = nil
            }
            Button("Cancel", role: .cancel) {
                pendingDeletion = nil
            }
        } message: {
            Text("This removes the transcript from local history.")
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    Image(nsImage: NSApplication.shared.applicationIconImage)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 36, height: 36)

                    VStack(alignment: .leading, spacing: 1) {
                        Text("Diktator")
                            .font(.headline)
                        Text("Private speech workspace")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }

                Button {
                    model.selectedID = nil
                } label: {
                    Label("New session", systemImage: "plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.borderedProminent)

                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search transcripts", text: $search)
                        .textFieldStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
            }
            .padding(16)

            Divider()

            if filteredItems.isEmpty {
                ContentUnavailableView(
                    search.isEmpty ? "No transcripts yet" : "No matches",
                    systemImage: search.isEmpty ? "text.bubble" : "magnifyingglass",
                    description: Text(search.isEmpty
                        ? "Dictation, meeting notes, voice notes, and files will appear here."
                        : "Try another word or language.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $model.selectedID) {
                    ForEach(filteredItems) { item in
                        HistoryRow(item: item)
                            .tag(item.id)
                            .contextMenu {
                                Button("Copy text") { model.copy(item) }
                                Divider()
                                Button("Delete", role: .destructive) {
                                    pendingDeletion = item
                                }
                            }
                    }
                }
                .listStyle(.sidebar)
            }

            Divider()

            HStack(spacing: 7) {
                Image(systemName: "lock.shield")
                    .foregroundStyle(.green)
                Text("No account · No telemetry")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    private var detail: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(selectedItem == nil ? "Workspace" : "Transcript")
                        .font(.title2.weight(.semibold))
                    Text(selectedItem == nil
                        ? "Capture speech and keep every word on this Mac."
                        : "Saved locally on this Mac")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if model.modelReady {
                    Label("\(model.selectedModel.displayName) · offline ready", systemImage: "checkmark.shield.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.green)
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 18)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if let item = selectedItem {
                        transcriptDetail(item)
                    } else {
                        dashboard
                    }
                }
                .frame(maxWidth: 900, alignment: .leading)
                .padding(28)
                .frame(maxWidth: .infinity, alignment: .top)
            }

            Divider()
            statusBar
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var dashboard: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 9) {
                Text("Words, without the cloud.")
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                Text("Dictate into any app, capture a meeting, make a voice note, or transcribe a file. Compare Nemotron and Parakeet locally in English or Bulgarian.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !model.modelReady || model.isDownloading {
                modelSetupCard
            }

            HStack(alignment: .top, spacing: 14) {
                actionCard(
                    title: "Dictate into an app",
                    subtitle: model.selectedModel == .parakeet
                        ? "Speak, pause, then insert each completed utterance at the cursor."
                        : "Speak and insert the result where your cursor was.",
                    icon: "keyboard",
                    buttonTitle: model.isRecording && model.activeMode == .dictation
                        ? "Stop dictation" : "Start dictation",
                    isPrimary: true,
                    isActive: model.isRecording && model.activeMode == .dictation,
                    action: model.toggleDictation
                )

                actionCard(
                    title: "Voice note",
                    subtitle: model.selectedModel == .parakeet
                        ? "Record a note; words appear after a pause or when you stop."
                        : "Record a thought and save the transcript here.",
                    icon: "mic",
                    buttonTitle: model.isRecording && model.activeMode == .note
                        ? "Stop note" : "Start note",
                    isPrimary: false,
                    isActive: model.isRecording && model.activeMode == .note,
                    action: model.toggleNote
                )

                actionCard(
                    title: "Meeting notes",
                    subtitle: "Record microphone and computer audio. A labeled transcript appears after you stop.",
                    icon: "person.2.wave.2",
                    buttonTitle: model.isRecording && model.activeMode == .meeting
                        ? (model.isMeetingProcessing ? "Transcribing…" : "Stop meeting") : "Start meeting",
                    isPrimary: false,
                    isActive: model.isRecording && model.activeMode == .meeting,
                    action: model.toggleMeeting
                )
            }

            if model.isRecording {
                liveCard
            }

            HStack(spacing: 14) {
                Button {
                    model.importAudioFile()
                } label: {
                    Label("Transcribe an audio file", systemImage: "doc.badge.plus")
                }
                .disabled(!model.modelReady || model.isDownloading || model.isDownloadingDiarization || model.isRecording)
            }

            shortcutSettings
            speakerSettings
        }
    }

    private var speakerSettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Speaker labels for meetings", systemImage: "person.2")
                .font(.subheadline.weight(.medium))
            Text("Optional 107 MB offline model. With Nemotron, computer audio can show estimated Speaker 1, Speaker 2, and so on. Parakeet cannot keep speaker numbers stable across utterances.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if model.diarizationReady {
                Label("Speaker model ready", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            } else if model.isDownloadingDiarization {
                ProgressView(value: min(1, max(0, model.diarizationDownloadFraction)))
                Text("Downloading speaker model · \(Int(min(1, max(0, model.diarizationDownloadFraction)) * 100))%")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Button("Download speaker model") { model.downloadDiarizationModel() }
                    .disabled(model.isRecording || model.isDownloading)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
    }

    private var shortcutSettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Label("Dictation shortcut", systemImage: "keyboard")
                    .font(.subheadline.weight(.medium))
                Spacer(minLength: 8)
                Text(isCapturingShortcut ? "Press a shortcut…" :
                     model.shortcutAvailable ? model.dictationShortcut.displayName :
                     "Unavailable · \(model.dictationShortcut.displayName)")
                    .font(.subheadline.monospaced())
                    .foregroundStyle(isCapturingShortcut ? Color.accentColor : Color.secondary)
                Button(isCapturingShortcut ? "Cancel" : "Change") {
                    if isCapturingShortcut { stopShortcutCapture() }
                    else { beginShortcutCapture() }
                }
                .disabled(model.isRecording)
                if model.dictationShortcut != .default {
                    Button("Reset") { model.restoreDefaultShortcut() }
                        .disabled(isCapturingShortcut || model.isRecording)
                }
            }
            Text(isCapturingShortcut
                ? "Press Control, Option, or Command with another key. Escape cancels."
                : "Start or stop dictation while another app is focused. Diktator stays in the background and types at your cursor.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Launch Diktator at login", isOn: Binding(
                get: { model.launchAtLoginEnabled },
                set: { model.setLaunchAtLogin($0) }
            ))
            .toggleStyle(.switch)
            .font(.caption)
            Toggle("Prompt for detected meetings", isOn: Binding(
                get: { model.meetingPromptsEnabled },
                set: { model.setMeetingPromptsEnabled($0) }
            ))
                .toggleStyle(.switch)
                .font(.caption)
            Text("Meeting detection checks the active window title when Accessibility is allowed. You always choose whether to start recording.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
    }

    private func beginShortcutCapture() {
        stopShortcutCapture()
        isCapturingShortcut = true
        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { // Escape
                stopShortcutCapture()
                return nil
            }
            guard let shortcut = DictationShortcut(event: event) else {
                NSSound.beep()
                return nil
            }
            model.changeDictationShortcut(to: shortcut)
            stopShortcutCapture()
            return nil
        }
    }

    private func stopShortcutCapture() {
        if let shortcutMonitor { NSEvent.removeMonitor(shortcutMonitor) }
        shortcutMonitor = nil
        isCapturingShortcut = false
    }

    private var modelSetupCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(.tint)

                VStack(alignment: .leading, spacing: 4) {
                    Text("One-time \(model.selectedModel.displayName) setup")
                        .font(.headline)
                    Text("\(model.selectedModel.setupDescription) The one-time download comes from Hugging Face. Recognition then uses the local file without a connection.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }

            if model.isDownloading {
                ProgressView(value: min(1, max(0, model.downloadFraction)))
                Text("Downloading · \(Int(min(1, max(0, model.downloadFraction)) * 100))%")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Button("Download \(model.selectedModel.displayName)") {
                    model.downloadModel()
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isDownloadingDiarization)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.tint.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
    }

    private func actionCard(
        title: String,
        subtitle: String,
        icon: String,
        buttonTitle: String,
        isPrimary: Bool,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 24))
                .foregroundStyle(isPrimary ? Color.accentColor : Color.secondary)
                .frame(height: 32)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 42, alignment: .topLeading)
            }

            Group {
                if isPrimary {
                    Button(action: action) {
                        Label(buttonTitle, systemImage: isActive ? "stop.fill" : "record.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button(action: action) {
                        Label(buttonTitle, systemImage: isActive ? "stop.fill" : "record.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .disabled(!model.modelReady || model.isDownloading || model.isDownloadingDiarization || model.isMeetingProcessing
                || (model.isRecording && !isActive))
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(Color.primary.opacity(0.07))
        }
    }

    private var liveCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(model.isMeetingProcessing ? .orange : .red)
                    .frame(width: 8, height: 8)
                Text(model.activeMode == .dictation ? "Dictating" :
                     model.activeMode == .file ? "Transcribing file" :
                     model.activeMode == .meeting
                        ? (model.isMeetingProcessing ? "Transcribing meeting" : "Recording meeting")
                        : "Recording note")
                    .font(.headline)
                Spacer()
                Text(model.liveDetectedLanguageCode.map(SpeechLanguage.name(forCode:))
                     ?? (model.language == .automatic ? "Automatic" : model.language.displayName))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text(model.liveText.isEmpty
                 ? (model.activeMode == .meeting
                    ? (model.isMeetingProcessing
                       ? "The microphone and computer audio are being transcribed locally."
                       : "Capturing microphone and computer audio. Stop to make a transcript.")
                    : "Listening for speech…")
                 : model.liveText)
                .foregroundStyle(model.liveText.isEmpty ? .secondary : .primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
        }
        .padding(20)
        .background(.red.opacity(0.045), in: RoundedRectangle(cornerRadius: 14))
    }

    private func transcriptDetail(_ item: TranscriptItem) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.source.capitalized)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tint)
                        .textCase(.uppercase)
                    Text(item.createdAt.formatted(date: .complete, time: .shortened))
                        .font(.title2.weight(.semibold))
                    Text("\(item.modelDisplayName) · \(item.languageDisplayName)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    model.copy(item)
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                Button(role: .destructive) {
                    pendingDeletion = item
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }

            Text(item.text.isEmpty ? "No speech was detected." : item.text)
                .font(.body)
                .lineSpacing(5)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(22)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private var statusBar: some View {
        HStack(spacing: 9) {
            Image(systemName: model.isMeetingProcessing ? "ellipsis.circle" :
                  model.isRecording ? "waveform" : "checkmark.circle")
                .foregroundStyle(model.isMeetingProcessing ? Color.orange :
                                 model.isRecording ? Color.red : Color.secondary)
            Text(model.status)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Text("Stored on this Mac")
                .foregroundStyle(.secondary)
        }
        .font(.caption)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }
}

private struct HistoryRow: View {
    let item: TranscriptItem

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .frame(width: 20)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(item.source.capitalized)
                        .font(.subheadline.weight(.medium))
                    Spacer(minLength: 4)
                    Text(item.createdAt.formatted(date: .omitted, time: .shortened))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Text(item.text.isEmpty ? "No speech detected" : item.text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Text("\(item.modelDisplayName) · \(item.languageDisplayName)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 5)
    }

    private var icon: String {
        switch item.source.lowercased() {
        case "dictation": "keyboard"
        case "note": "mic"
        default: "doc.text"
        }
    }
}
