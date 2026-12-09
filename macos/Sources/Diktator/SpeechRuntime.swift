import AVFoundation
import Foundation
import DiktatorSpeechBridge

struct SpeechWord {
    let text: String
    let speakerTag: Int // 1-based; 0 means untagged.
    let startTimeMs: Int32
    let endTimeMs: Int32
}

struct SpeechEvent {
    let text: String
    let isFinal: Bool
    let detectedLanguageCode: String?
    let words: [SpeechWord]

    init(text: String, isFinal: Bool, detectedLanguageCode: String?,
         words: [SpeechWord] = []) {
        self.text = text
        self.isFinal = isFinal
        self.detectedLanguageCode = detectedLanguageCode
        self.words = words
    }
}

private struct SpeechFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

// All calls into the native recognizer are serialized by SpeechRuntime's queue.
private final class SpeechBridge {
    private let handle: OpaquePointer
    let model: SpeechModel

    init(modelURL: URL, model: SpeechModel, language: SpeechLanguage,
         diarizationURL: URL? = nil) throws {
        self.model = model
        guard let value = modelURL.path.withCString({ path in
            language.rawValue.withCString { code in
                if let diarizationURL {
                    return diarizationURL.path.withCString { diarizationPath in
                        model == .parakeet
                            ? ls_engine_create_batch_with_diarization(path, code, diarizationPath)
                            : ls_engine_create_with_diarization(path, code, diarizationPath)
                    }
                }
                return model == .parakeet
                    ? ls_engine_create_batch(path, code)
                    : ls_engine_create(path, code)
            }
        }) else {
            throw SpeechFailure(message: String(cString: ls_last_error()))
        }
        handle = value
    }

    func reset(language: SpeechLanguage) throws {
        let result = language.rawValue.withCString { ls_engine_reset_stream(handle, $0) }
        guard result == 0 else { throw SpeechFailure(message: String(cString: ls_last_error())) }
    }

    func push(_ samples: [Float], sampleRate: Int32) throws -> [SpeechEvent] {
        let result = samples.withUnsafeBufferPointer {
            ls_engine_push(handle, $0.baseAddress, $0.count, sampleRate)
        }
        guard result == 0 else { throw SpeechFailure(message: String(cString: ls_last_error())) }
        return try drain()
    }

    func recognize(_ samples: [Float], sampleRate: Int32) throws -> SpeechEvent {
        var text: UnsafeMutablePointer<CChar>?
        var languageCode: UnsafeMutablePointer<CChar>?
        var nativeWords: UnsafeMutablePointer<ls_word>?
        var wordCount = 0
        let result = samples.withUnsafeBufferPointer {
            ls_engine_recognize_batch_with_words(handle, $0.baseAddress, $0.count, sampleRate,
                                                 &text, &languageCode, &nativeWords, &wordCount)
        }
        defer {
            if let text { ls_string_free(text) }
            if let languageCode { ls_string_free(languageCode) }
            ls_words_free(nativeWords, wordCount)
        }
        guard result == 0 else { throw SpeechFailure(message: String(cString: ls_last_error())) }
        return SpeechEvent(text: text.map { String(cString: $0) } ?? "", isFinal: true,
                           detectedLanguageCode: languageCode.map { String(cString: $0) },
                           words: Self.copyWords(nativeWords, count: wordCount))
    }

    func finish() throws -> [SpeechEvent] {
        guard ls_engine_finish(handle) == 0 else {
            throw SpeechFailure(message: String(cString: ls_last_error()))
        }
        return try drain()
    }

    private func drain() throws -> [SpeechEvent] {
        var events: [SpeechEvent] = []
        while true {
            var value: UnsafeMutablePointer<CChar>?
            var languageCode: UnsafeMutablePointer<CChar>?
            var nativeWords: UnsafeMutablePointer<ls_word>?
            var wordCount = 0
            var final: Int32 = 0
            let result = ls_engine_next_with_words(handle, &value, &final, &languageCode,
                                                   &nativeWords, &wordCount)
            defer {
                if let value { ls_string_free(value) }
                if let languageCode { ls_string_free(languageCode) }
                ls_words_free(nativeWords, wordCount)
            }
            if result == 0 { return events }
            guard result > 0 else { throw SpeechFailure(message: String(cString: ls_last_error())) }
            if let value {
                events.append(SpeechEvent(text: String(cString: value), isFinal: final != 0,
                                          detectedLanguageCode: languageCode.map { String(cString: $0) },
                                          words: Self.copyWords(nativeWords, count: wordCount)))
            }
        }
    }

    private static func copyWords(_ native: UnsafeMutablePointer<ls_word>?,
                                  count: Int) -> [SpeechWord] {
        guard let native, count > 0 else { return [] }
        return (0..<count).map { index in
            let word = native[index]
            return SpeechWord(text: word.text.map { String(cString: $0) } ?? "",
                              speakerTag: Int(word.speaker_tag),
                              startTimeMs: word.start_time_ms,
                              endTimeMs: word.end_time_ms)
        }
    }

    deinit { ls_engine_destroy(handle) }
}

private final class MicrophoneCapture {
    private let engine = AVAudioEngine()
    private var hasTap = false

    func start(onAudio: @escaping ([Float], Int32) -> Void) throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.commonFormat == .pcmFormatFloat32,
              format.sampleRate >= 8_000, format.sampleRate <= 96_000,
              format.channelCount > 0 else {
            throw SpeechFailure(message: "The microphone format is unsupported. Choose a standard input device in macOS Sound settings.")
        }
        let sampleRate = Int32(format.sampleRate.rounded())
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { return }
            let count = Int(buffer.frameLength)
            let channelCount = Int(buffer.format.channelCount)
            var samples = [Float](repeating: 0, count: count)
            for channel in 0..<channelCount {
                let data = channels[channel]
                for index in 0..<count { samples[index] += data[index] }
            }
            if channelCount > 1 {
                let scale = Float(1.0 / Double(channelCount))
                for index in 0..<count { samples[index] *= scale }
            }
            onAudio(samples, sampleRate)
        }
        hasTap = true
        engine.prepare()
        do {
            try engine.start()
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        if hasTap {
            engine.inputNode.removeTap(onBus: 0)
            hasTap = false
        }
        engine.stop()
    }

    deinit { stop() }
}

private struct SpeechSegment {
    let samples: [Float]
    let sampleRate: Int32
}

// Parakeet TDT only accepts complete utterances. A low energy threshold and
// 300 ms of lead-in avoid clipping normal speech; silence closes each segment.
// This is intentionally local and independent of a downloadable VAD model.
private final class SpeechSegmenter {
    private let threshold: Double = 0.002
    private var sampleRate: Int32?
    private var frameSize = 0
    private var frame: [Float] = []
    private var leadIn: [Float] = []
    private var utterance: [Float] = []
    private var voicedSamples = 0
    private var silentSamples = 0
    private var isSpeaking = false

    func push(_ samples: [Float], sampleRate: Int32) throws -> [SpeechSegment] {
        guard sampleRate >= 8_000, sampleRate <= 96_000 else {
            throw SpeechFailure(message: "Unsupported audio sample rate")
        }
        if let configured = self.sampleRate, configured != sampleRate {
            throw SpeechFailure(message: "The audio sample rate changed during recording")
        }
        if self.sampleRate == nil {
            self.sampleRate = sampleRate
            frameSize = max(1, Int(sampleRate) / 50) // 20 ms frames
            frame.reserveCapacity(frameSize)
        }

        var completed: [SpeechSegment] = []
        var offset = 0
        while offset < samples.count {
            let end = min(samples.count, offset + frameSize - frame.count)
            frame.append(contentsOf: samples[offset..<end])
            offset = end
            if frame.count == frameSize {
                if let segment = acceptFrame(frame) { completed.append(segment) }
                frame.removeAll(keepingCapacity: true)
            }
        }
        return completed
    }

    func finish() -> [SpeechSegment] {
        var completed: [SpeechSegment] = []
        if !frame.isEmpty {
            if let segment = acceptFrame(frame) { completed.append(segment) }
            frame.removeAll(keepingCapacity: true)
        }
        if isSpeaking, let segment = closeUtterance() { completed.append(segment) }
        return completed
    }

    private func acceptFrame(_ samples: [Float]) -> SpeechSegment? {
        guard let sampleRate else { return nil }
        let energy = samples.reduce(0.0) { $0 + Double($1) * Double($1) }
        let voiced = sqrt(energy / Double(samples.count)) >= threshold
        let leadInLimit = Int(sampleRate) * 3 / 10

        if !isSpeaking {
            leadIn.append(contentsOf: samples)
            if leadIn.count > leadInLimit { leadIn.removeFirst(leadIn.count - leadInLimit) }
            guard voiced else { return nil }
            isSpeaking = true
            utterance = leadIn
            leadIn.removeAll(keepingCapacity: true)
            voicedSamples = samples.count
            silentSamples = 0
            return nil
        }

        utterance.append(contentsOf: samples)
        if voiced {
            voicedSamples += samples.count
            silentSamples = 0
        } else {
            silentSamples += samples.count
        }
        if silentSamples >= Int(sampleRate) * 7 / 10 ||
            utterance.count >= Int(sampleRate) * 30 {
            return closeUtterance()
        }
        return nil
    }

    private func closeUtterance() -> SpeechSegment? {
        guard let sampleRate else { return nil }
        let leadInLimit = Int(sampleRate) * 3 / 10
        let carry = min(leadInLimit, silentSamples)
        let tail = carry > 0 ? Array(utterance.suffix(carry)) : []
        let trailingKeep = min(Int(sampleRate) / 5, silentSamples) // 200 ms
        let trim = max(0, silentSamples - trailingKeep)
        let count = max(0, utterance.count - trim)
        let segment = voicedSamples >= Int(sampleRate) / 12 && count > 0
            ? SpeechSegment(samples: Array(utterance.prefix(count)), sampleRate: sampleRate)
            : nil
        utterance.removeAll(keepingCapacity: true)
        leadIn = tail
        voicedSamples = 0
        silentSamples = 0
        isSpeaking = false
        return segment
    }
}

// Keeps the selected model loaded between sessions, so subsequent starts are fast.
final class SpeechRuntime {
    private let queue = DispatchQueue(label: "Diktator.inference", qos: .userInitiated)
    private let shutdownLock = NSLock()
    private var shutdownRequested = false // shutdownLock only
    private var bridge: SpeechBridge? // queue only
    private var loadedModelURL: URL? // queue only
    private var loadedModel: SpeechModel? // queue only
    private var loadedDiarizationURL: URL? // queue only
    private var batchSegmenter: SpeechSegmenter? // queue only
    private var activeMicrophoneID: UUID? // queue only
    private var capture: MicrophoneCapture? // main thread only
    private var requestID: UUID? // main thread only

    func shutdownSynchronously() {
        shutdownLock.lock()
        shutdownRequested = true
        shutdownLock.unlock()
        requestID = nil
        capture?.stop()
        capture = nil
        queue.sync {
            activeMicrophoneID = nil
            batchSegmenter = nil
            bridge = nil
            loadedModelURL = nil
            loadedModel = nil
            loadedDiarizationURL = nil
        }
    }

    private func isShutdownRequested() -> Bool {
        shutdownLock.lock()
        let requested = shutdownRequested
        shutdownLock.unlock()
        return requested
    }

    private func checkNotShuttingDown() throws {
        if isShutdownRequested() {
            throw SpeechFailure(message: "Transcription stopped because Diktator is closing")
        }
    }

    private func recognizer(modelURL: URL, model: SpeechModel,
                            language: SpeechLanguage,
                            diarizationURL: URL? = nil) throws -> SpeechBridge {
        if let bridge, loadedModelURL == modelURL, loadedModel == model,
           loadedDiarizationURL == diarizationURL {
            try bridge.reset(language: language)
            return bridge
        }
        // Release the previous model before loading another 700 MB checkpoint.
        bridge = nil
        loadedModelURL = nil
        loadedModel = nil
        loadedDiarizationURL = nil
        let created = try SpeechBridge(modelURL: modelURL, model: model,
                                       language: language, diarizationURL: diarizationURL)
        bridge = created
        loadedModelURL = modelURL
        loadedModel = model
        loadedDiarizationURL = diarizationURL
        return created
    }

    func startMicrophone(
        modelURL: URL,
        model: SpeechModel,
        language: SpeechLanguage,
        onStarted: @escaping () -> Void,
        onEvent: @escaping (SpeechEvent) -> Void,
        onFinished: @escaping (Result<Void, Error>) -> Void
    ) {
        let id = UUID()
        requestID = id
        queue.async {
            do {
                try self.checkNotShuttingDown()
                let recognizer = try self.recognizer(modelURL: modelURL, model: model,
                                                     language: language)
                try self.checkNotShuttingDown()
                self.activeMicrophoneID = id
                self.batchSegmenter = model == .parakeet ? SpeechSegmenter() : nil
                DispatchQueue.main.async {
                    guard self.requestID == id else { return }
                    do {
                        let mic = MicrophoneCapture()
                        try mic.start { samples, rate in
                            self.queue.async {
                                guard self.activeMicrophoneID == id else { return }
                                if self.isShutdownRequested() {
                                    self.activeMicrophoneID = nil
                                    return
                                }
                                do {
                                    let events: [SpeechEvent]
                                    if let segmenter = self.batchSegmenter {
                                        events = try segmenter.push(samples, sampleRate: rate)
                                            .map { try recognizer.recognize($0.samples, sampleRate: $0.sampleRate) }
                                    } else {
                                        events = try recognizer.push(samples, sampleRate: rate)
                                    }
                                    for event in events {
                                        DispatchQueue.main.async { onEvent(event) }
                                    }
                                } catch {
                                    self.activeMicrophoneID = nil
                                    self.batchSegmenter = nil
                                    DispatchQueue.main.async {
                                        guard self.requestID == id else { return }
                                        self.requestID = nil
                                        self.capture?.stop()
                                        self.capture = nil
                                        onFinished(.failure(error))
                                    }
                                }
                            }
                        }
                        self.capture = mic
                        onStarted()
                    } catch {
                        self.requestID = nil
                        self.queue.async {
                            if self.activeMicrophoneID == id {
                                self.activeMicrophoneID = nil
                                self.batchSegmenter = nil
                            }
                        }
                        onFinished(.failure(error))
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    guard self.requestID == id else { return }
                    self.requestID = nil
                    onFinished(.failure(error))
                }
            }
        }
    }

    func stopMicrophone(
        onEvent: @escaping (SpeechEvent) -> Void,
        onFinished: @escaping (Result<Void, Error>) -> Void
    ) {
        requestID = nil
        capture?.stop()
        capture = nil
        queue.async {
            self.activeMicrophoneID = nil
            do {
                try self.checkNotShuttingDown()
                let events: [SpeechEvent]
                if let segmenter = self.batchSegmenter, let bridge = self.bridge {
                    events = try segmenter.finish()
                        .map { try bridge.recognize($0.samples, sampleRate: $0.sampleRate) }
                } else {
                    events = try self.bridge?.finish() ?? []
                }
                self.batchSegmenter = nil
                for event in events { DispatchQueue.main.async { onEvent(event) } }
                DispatchQueue.main.async { onFinished(.success(())) }
            } catch {
                self.batchSegmenter = nil
                DispatchQueue.main.async { onFinished(.failure(error)) }
            }
        }
    }

    func transcribeFile(
        _ fileURL: URL,
        modelURL: URL,
        model: SpeechModel,
        language: SpeechLanguage,
        diarizationURL: URL? = nil,
        onEvent: @escaping (SpeechEvent) -> Void,
        onProgress: @escaping (Double) -> Void,
        onFinished: @escaping (Result<Void, Error>) -> Void
    ) {
        queue.async {
            do {
                try self.checkNotShuttingDown()
                self.activeMicrophoneID = nil
                self.batchSegmenter = nil
                let recognizer = try self.recognizer(modelURL: modelURL, model: model,
                                                     language: language,
                                                     diarizationURL: diarizationURL)
                try self.checkNotShuttingDown()
                let segmenter = model == .parakeet ? SpeechSegmenter() : nil
                let file = try AVAudioFile(forReading: fileURL)
                let format = file.processingFormat
                guard format.commonFormat == .pcmFormatFloat32,
                      format.sampleRate >= 8_000, format.sampleRate <= 96_000,
                      format.channelCount > 0 else {
                    throw SpeechFailure(message: "This audio format cannot be decoded locally. Convert it to WAV or M4A first.")
                }
                let rate = Int32(format.sampleRate.rounded())
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192) else {
                    throw SpeechFailure(message: "Could not allocate an audio buffer")
                }
                while file.framePosition < file.length {
                    try self.checkNotShuttingDown()
                    try file.read(into: buffer, frameCount: 8192)
                    let count = Int(buffer.frameLength)
                    if count == 0 { break }
                    guard let channels = buffer.floatChannelData else {
                        throw SpeechFailure(message: "Could not read the audio samples")
                    }
                    let channelCount = Int(format.channelCount)
                    var samples = [Float](repeating: 0, count: count)
                    for channel in 0..<channelCount {
                        let data = channels[channel]
                        for index in 0..<count { samples[index] += data[index] }
                    }
                    if channelCount > 1 {
                        let scale = Float(1.0 / Double(channelCount))
                        for index in 0..<count { samples[index] *= scale }
                    }
                    let events: [SpeechEvent]
                    if let segmenter {
                        events = try segmenter.push(samples, sampleRate: rate)
                            .map { try recognizer.recognize($0.samples, sampleRate: $0.sampleRate) }
                    } else {
                        events = try recognizer.push(samples, sampleRate: rate)
                    }
                    try self.checkNotShuttingDown()
                    for event in events { DispatchQueue.main.async { onEvent(event) } }
                    let progress = Double(file.framePosition) / Double(max(1, file.length))
                    DispatchQueue.main.async { onProgress(progress) }
                }
                try self.checkNotShuttingDown()
                let finalEvents: [SpeechEvent]
                if let segmenter {
                    finalEvents = try segmenter.finish()
                        .map { try recognizer.recognize($0.samples, sampleRate: $0.sampleRate) }
                } else {
                    finalEvents = try recognizer.finish()
                }
                for event in finalEvents { DispatchQueue.main.async { onEvent(event) } }
                DispatchQueue.main.async { onFinished(.success(())) }
            } catch {
                DispatchQueue.main.async { onFinished(.failure(error)) }
            }
        }
    }
}
