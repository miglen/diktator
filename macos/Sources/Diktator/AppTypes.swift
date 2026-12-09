import Foundation

enum SpeechLanguage: String, CaseIterable, Codable, Identifiable {
    case automatic = "auto"
    case english = "en-US"
    case bulgarian = "bg-BG"

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .automatic: "Detect automatically"
        case .english: "English"
        case .bulgarian: "Български"
        }
    }

    static func name(forCode code: String) -> String {
        let primary = code.split(separator: "-").first.map(String.init)?.lowercased() ?? code.lowercased()
        return switch primary {
        case "en": "English"
        case "bg": "Български"
        case "mixed": "Mixed languages"
        default: code
        }
    }
}

enum SpeechModel: String, CaseIterable, Codable, Identifiable {
    case nemotron
    case parakeet

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .nemotron: "Nemotron 3.5"
        case .parakeet: "Parakeet TDT v3"
        }
    }
    var setupDescription: String {
        switch self {
        case .nemotron:
            "Download NVIDIA Nemotron 3.5 for live English and Bulgarian dictation."
        case .parakeet:
            "Download NVIDIA Parakeet TDT v3 for whole-utterance English and Bulgarian transcription."
        }
    }
    var supportsLivePartials: Bool { self == .nemotron }
}

enum CaptureMode: Equatable {
    case dictation
    case note
    case file
    case meeting
}

struct TranscriptItem: Identifiable, Codable, Hashable {
    let id: UUID
    let createdAt: Date
    let language: SpeechLanguage
    let detectedLanguageCode: String?
    let model: SpeechModel?
    let source: String
    let text: String

    var languageDisplayName: String {
        if let detectedLanguageCode, !detectedLanguageCode.isEmpty {
            return SpeechLanguage.name(forCode: detectedLanguageCode)
        }
        return language == .automatic ? "Automatic · not reported" : language.displayName
    }

    var modelDisplayName: String { (model ?? .nemotron).displayName }

    init(language: SpeechLanguage, detectedLanguageCode: String? = nil,
         model: SpeechModel = .nemotron, source: String, text: String) {
        self.id = UUID()
        self.createdAt = Date()
        self.language = language
        self.detectedLanguageCode = detectedLanguageCode
        self.model = model
        self.source = source
        self.text = text
    }
}

enum LocalData {
    static let directory: URL = {
        if let override = ProcessInfo.processInfo.environment["DIKTATOR_DATA_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return resolveDirectory(in: support)
    }()

    static func resolveDirectory(in support: URL) -> URL {
        let current = support.appendingPathComponent("Diktator", isDirectory: true)
        let previous = support.appendingPathComponent("LocalScribe", isDirectory: true)
        var previousIsDirectory: ObjCBool = false
        if !FileManager.default.fileExists(atPath: current.path),
           FileManager.default.fileExists(atPath: previous.path, isDirectory: &previousIsDirectory),
           previousIsDirectory.boolValue {
            // Move existing models and history once. Keep using the old path if the move fails.
            do {
                try FileManager.default.moveItem(at: previous, to: current)
            } catch {
                return previous
            }
        }
        return current
    }

    static var historyURL: URL { directory.appendingPathComponent("history.json") }

    static func loadHistory() throws -> [TranscriptItem] {
        guard FileManager.default.fileExists(atPath: historyURL.path) else { return [] }
        return try JSONDecoder().decode([TranscriptItem].self, from: Data(contentsOf: historyURL))
    }

    static func saveHistory(_ items: [TranscriptItem]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(items)
        try data.write(to: historyURL, options: .atomic)
    }
}
