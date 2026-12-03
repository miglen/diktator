import Foundation

@main
struct SmokeFile {
    static func main() {
        guard CommandLine.arguments.count == 4 || CommandLine.arguments.count == 5,
              let language = SpeechLanguage(rawValue: CommandLine.arguments[3]),
              let model = SpeechModel(rawValue: CommandLine.arguments.count == 5
                                      ? CommandLine.arguments[4] : "nemotron") else {
            fputs("Usage: SmokeFile MODEL.gguf AUDIO.wav auto|en-US|bg-BG [nemotron|parakeet]\n", stderr)
            exit(2)
        }
        let modelURL = URL(fileURLWithPath: CommandLine.arguments[1])
        let audioURL = URL(fileURLWithPath: CommandLine.arguments[2])
        let runtime = SpeechRuntime()
        var transcript = ""
        var finalCount = 0
        runtime.transcribeFile(
            audioURL, modelURL: modelURL, model: model, language: language,
            onEvent: { event in
                if event.isFinal {
                    finalCount += 1
                    let piece = event.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !piece.isEmpty { transcript += (transcript.isEmpty ? "" : " ") + piece }
                    if let code = event.detectedLanguageCode {
                        fputs("Detected language: \(code)\n", stderr)
                    }
                }
            },
            onProgress: { _ in },
            onFinished: { result in
                switch result {
                case .success:
                    fputs("Final segments: \(finalCount)\n", stderr)
                    print(transcript)
                    runtime.shutdownSynchronously()
                    exit(transcript.isEmpty ? 3 : 0)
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
