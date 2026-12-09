import Foundation

@main
struct SmokeFile {
    static func main() {
        guard (4...6).contains(CommandLine.arguments.count),
              let language = SpeechLanguage(rawValue: CommandLine.arguments[3]),
              let model = SpeechModel(rawValue: CommandLine.arguments.count >= 5
                                      ? CommandLine.arguments[4] : "nemotron") else {
            fputs("Usage: SmokeFile MODEL.gguf AUDIO.wav auto|en-US|bg-BG [nemotron|parakeet] [DIARIZATION.gguf]\n", stderr)
            exit(2)
        }
        let modelURL = URL(fileURLWithPath: CommandLine.arguments[1])
        let audioURL = URL(fileURLWithPath: CommandLine.arguments[2])
        let diarizationURL = CommandLine.arguments.count == 6
            ? URL(fileURLWithPath: CommandLine.arguments[5]) : nil
        let runtime = SpeechRuntime()
        var transcript = ""
        var finalCount = 0
        var speakerTags = Set<Int>()
        var firstWordTime: (Int32, Int32)?
        runtime.transcribeFile(
            audioURL, modelURL: modelURL, model: model, language: language,
            diarizationURL: diarizationURL,
            onEvent: { event in
                if event.isFinal {
                    finalCount += 1
                    let piece = event.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !piece.isEmpty { transcript += (transcript.isEmpty ? "" : " ") + piece }
                    if let code = event.detectedLanguageCode {
                        fputs("Detected language: \(code)\n", stderr)
                    }
                    for word in event.words where word.speakerTag > 0 {
                        speakerTags.insert(word.speakerTag)
                        if firstWordTime == nil {
                            firstWordTime = (word.startTimeMs, word.endTimeMs)
                        }
                    }
                }
            },
            onProgress: { _ in },
            onFinished: { result in
                switch result {
                case .success:
                    fputs("Final segments: \(finalCount)\n", stderr)
                    if diarizationURL != nil {
                        fputs("Speaker tags: \(speakerTags.sorted())\n", stderr)
                        if let firstWordTime {
                            fputs("First word time (ms): \(firstWordTime.0)-\(firstWordTime.1)\n", stderr)
                        }
                    }
                    print(transcript)
                    runtime.shutdownSynchronously()
                    exit(transcript.isEmpty ? 3 : diarizationURL != nil && speakerTags.isEmpty ? 4 : 0)
                case .failure(let error):
                    fputs("Transcription failed: \(error.localizedDescription)\n", stderr)
                    runtime.shutdownSynchronously()
                    exit(1)
                }
            }
        )
        RunLoop.main.run()
    }
}
