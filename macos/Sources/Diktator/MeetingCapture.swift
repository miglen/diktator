import AppKit
import AVFoundation
import CoreMedia
import ScreenCaptureKit

struct MeetingAudioFiles {
    let microphone: URL?
    let computer: URL?
    let microphoneCaptureError: String?
    let computerCaptureError: String?
}

/// Keeps the two audio sources separate so a transcript can label them honestly.
/// No video frames are received or written, even though ScreenCaptureKit uses a
/// display filter to select the audio source.
// AVAudioEngine is touched on the main actor; writer state is confined to
// outputQueue after capture starts.
final class MeetingCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("DiktatorMeeting-\(UUID().uuidString)", isDirectory: true)
    private let microphoneEngine = AVAudioEngine()
    private let microphoneWriteLock = NSLock()
    private let outputQueue = DispatchQueue(label: "Diktator.MeetingComputerAudio")
    private var microphoneFile: AVAudioFile?
    private var microphoneWriteError: Error?
    private var microphoneStopped = false
    private var microphoneTapInstalled = false
    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var writerInput: AVAssetWriterInput?
    private var writerError: Error?
    private var receivedComputerAudio = false

    private var microphoneURL: URL { directory.appendingPathComponent("microphone.caf") }
    private var computerURL: URL { directory.appendingPathComponent("computer.m4a") }

    static func removeAbandonedTemporaryAudio() {
        let temporary = FileManager.default.temporaryDirectory
        let active = Set(NSRunningApplication.runningApplications(
            withBundleIdentifier: Bundle.main.bundleIdentifier ?? "com.miglen.diktator"
        ).map(\.processIdentifier))
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: temporary, includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]) else { return }
        for entry in entries where entry.lastPathComponent.hasPrefix("DiktatorMeeting-") {
            guard (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            let ownerFile = entry.appendingPathComponent("owner.pid")
            let owner = (try? String(contentsOf: ownerFile, encoding: .utf8))
                .flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            if let owner, active.contains(owner) { continue }
            try? FileManager.default.removeItem(at: entry)
        }
    }

    @MainActor
    func start(capturing app: NSRunningApplication?) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            try String(ProcessInfo.processInfo.processIdentifier)
                .write(to: directory.appendingPathComponent("owner.pid"),
                       atomically: true, encoding: .utf8)
            let content = try await SCShareableContent.excludingDesktopWindows(
                true, onScreenWindowsOnly: true)
            let appWindow = app.flatMap { target in
                content.windows.first { $0.owningApplication?.processID == target.processIdentifier }
            }
            let display = appWindow.flatMap { window in
                content.displays.max { left, right in
                    let leftArea = left.frame.intersection(window.frame)
                    let rightArea = right.frame.intersection(window.frame)
                    return leftArea.width * leftArea.height < rightArea.width * rightArea.height
                }
            } ?? content.displays.first
            guard let display else {
                throw MeetingCaptureError.noDisplay
            }
            let filter: SCContentFilter
            if let app,
               let source = content.applications.first(where: { $0.processID == app.processIdentifier }) {
                filter = SCContentFilter(display: display, including: [source], exceptingWindows: [])
            } else {
                let excluded = content.applications.filter {
                    $0.bundleIdentifier == Bundle.main.bundleIdentifier
                }
                filter = SCContentFilter(display: display,
                                         excludingApplications: excluded, exceptingWindows: [])
            }
            let configuration = SCStreamConfiguration()
            configuration.capturesAudio = true
            configuration.excludesCurrentProcessAudio = true
            configuration.sampleRate = 48_000
            configuration.channelCount = 2
            configuration.width = 320
            configuration.height = 180
            configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)

            let writer = try AVAssetWriter(outputURL: computerURL, fileType: .m4a)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 128_000
            ])
            input.expectsMediaDataInRealTime = true
            writer.add(input)
            self.writer = writer
            writerInput = input

            let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: outputQueue)
            self.stream = stream
            try await stream.startCapture()
            try startMicrophone()
        } catch {
            await cancel()
            throw error
        }
    }

    @MainActor
    private func startMicrophone() throws {
        let input = microphoneEngine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.commonFormat == .pcmFormatFloat32,
              (8_000...96_000).contains(format.sampleRate), format.channelCount > 0 else {
            throw MeetingCaptureError.unsupportedMicrophone
        }
        let file = try AVAudioFile(forWriting: microphoneURL, settings: format.settings)
        microphoneFile = file
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            self.microphoneWriteLock.lock()
            defer { self.microphoneWriteLock.unlock() }
            guard !self.microphoneStopped else { return }
            do { try file.write(from: buffer) }
            catch { if self.microphoneWriteError == nil { self.microphoneWriteError = error } }
        }
        microphoneTapInstalled = true
        microphoneEngine.prepare()
        try microphoneEngine.start()
    }

    @MainActor
    func stop() async -> MeetingAudioFiles {
        stopMicrophone()
        var captureError: String?
        if let stream {
            do { try await stream.stopCapture() }
            catch { captureError = error.localizedDescription }
            self.stream = nil
        }
        let computerResult: Result<URL?, Error> = await withCheckedContinuation { continuation in
            outputQueue.async {
                if let writerError = self.writerError {
                    continuation.resume(returning: .failure(writerError))
                    return
                }
                guard self.receivedComputerAudio,
                      let writer = self.writer, let input = self.writerInput else {
                    self.writer?.cancelWriting()
                    continuation.resume(returning: .success(nil))
                    return
                }
                guard writer.status == .writing else {
                    continuation.resume(returning: .failure(writer.error ?? MeetingCaptureError.writeFailed))
                    return
                }
                input.markAsFinished()
                writer.finishWriting {
                    if writer.status == .completed {
                        continuation.resume(returning: .success(self.computerURL))
                    } else {
                        continuation.resume(returning: .failure(writer.error ?? MeetingCaptureError.writeFailed))
                    }
                }
            }
        }
        let mic = (try? AVAudioFile(forReading: microphoneURL)).flatMap { $0.length > 0 ? microphoneURL : nil }
        let micWriteError = microphoneWriteLock.withLock { microphoneWriteError }
        let micCaptureError = micWriteError?.localizedDescription ?? (mic == nil
            ? "No microphone audio was captured. Check the microphone permission and input device."
            : nil)
        switch computerResult {
        case .success(let computer):
            return MeetingAudioFiles(microphone: mic, computer: computer,
                                     microphoneCaptureError: micCaptureError,
                                     computerCaptureError: computer == nil
                                        ? (captureError ?? "No computer audio was captured. Check Screen Recording permission and the meeting app's audio output.")
                                        : captureError)
        case .failure(let error):
            return MeetingAudioFiles(microphone: mic, computer: nil,
                                     microphoneCaptureError: micCaptureError,
                                     computerCaptureError: error.localizedDescription)
        }
    }

    @MainActor
    func cancel() async {
        stopMicrophone()
        if let stream { try? await stream.stopCapture() }
        stream = nil
        outputQueue.sync { writer?.cancelWriting() }
        cleanup()
    }

    @MainActor
    func cleanup() {
        try? FileManager.default.removeItem(at: directory)
    }

    @MainActor
    private func stopMicrophone() {
        microphoneWriteLock.lock()
        microphoneStopped = true
        microphoneWriteLock.unlock()
        if microphoneTapInstalled {
            microphoneEngine.inputNode.removeTap(onBus: 0)
            microphoneTapInstalled = false
        }
        microphoneEngine.stop()
        microphoneFile = nil
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of outputType: SCStreamOutputType) {
        guard outputType == .audio, sampleBuffer.isValid,
              let writer, let input = writerInput, writerError == nil else { return }
        if writer.status == .unknown {
            guard writer.startWriting() else {
                writerError = writer.error ?? MeetingCaptureError.writeFailed
                return
            }
            writer.startSession(atSourceTime: sampleBuffer.presentationTimeStamp)
        }
        guard writer.status == .writing else { return }
        if input.isReadyForMoreMediaData {
            if input.append(sampleBuffer) { receivedComputerAudio = true }
            else { writerError = writer.error ?? MeetingCaptureError.writeFailed }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        outputQueue.async { self.writerError = error }
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

private enum MeetingCaptureError: LocalizedError {
    case noDisplay, unsupportedMicrophone, writeFailed

    var errorDescription: String? {
        switch self {
        case .noDisplay: "No display is available for computer audio capture."
        case .unsupportedMicrophone: "Choose a standard microphone input in macOS Sound settings."
        case .writeFailed: "Computer audio could not be saved for local transcription."
        }
    }
}
