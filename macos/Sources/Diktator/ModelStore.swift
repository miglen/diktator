import CryptoKit
import Darwin
import Foundation

struct ModelSpecification {
    let sourceURL: URL
    let filename: String
    let expectedSize: Int64
    let expectedSHA256: String
}

enum ModelStore {
    static func specification(for model: SpeechModel) -> ModelSpecification {
        switch model {
        case .nemotron:
            ModelSpecification(
                sourceURL: URL(string: "https://huggingface.co/nvidia/nemotron-3.5-asr-streaming-0.6b/resolve/ea30d66debe3740a08b573244286791d423d6b3e/nemotron-3.5-asr-streaming-0.6b.q8_0.gguf")!,
                filename: "nemotron-3.5-asr-streaming-0.6b.q8_0.gguf",
                expectedSize: 742_090_464,
                expectedSHA256: "3fc991d3badad7277c11030a7519832cddaf2057aafed6d4b25147e953a070b1"
            )
        case .parakeet:
            ModelSpecification(
                sourceURL: URL(string: "https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3/resolve/541d1f99c6b0c3cd0b11a95167540bb8edefd82b/parakeet-tdt-0.6b-v3.q8_0.gguf")!,
                filename: "parakeet-tdt-0.6b-v3.q8_0.gguf",
                expectedSize: 713_975_456,
                expectedSHA256: "e3880d0aaaaf2c308ea2c35016b2b895c423eb3fda924c1b463d1c19b7f4d32e"
            )
        }
    }

    static func modelURL(for model: SpeechModel) -> URL {
        let overrideName = model == .nemotron ? "DIKTATOR_MODEL_PATH" : "DIKTATOR_PARAKEET_MODEL_PATH"
        if let path = ProcessInfo.processInfo.environment[overrideName], !path.isEmpty {
            return URL(fileURLWithPath: path).standardizedFileURL
        }
        return LocalData.directory
            .appendingPathComponent("Models", isDirectory: true)
            .appendingPathComponent(specification(for: model).filename)
    }

    static func isInstalled(_ model: SpeechModel) -> Bool {
        guard let values = try? modelURL(for: model).resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let size = values.fileSize else {
            return false
        }
        return Int64(size) == specification(for: model).expectedSize
    }

    // Keep the original API available to existing local test harnesses.
    static let modelURL = modelURL(for: .nemotron)
    static var isInstalled: Bool { isInstalled(.nemotron) }
    static let expectedSize: Int64 = 742_090_464
    static let expectedSHA256 = "3fc991d3badad7277c11030a7519832cddaf2057aafed6d4b25147e953a070b1"
}

private enum ModelDownloadError: LocalizedError {
    case alreadyRunning
    case invalidResponse
    case httpStatus(Int)
    case untrustedRedirect
    case invalidSize(Int64)
    case hashMismatch

    var errorDescription: String? {
        switch self {
        case .alreadyRunning:
            "A model download is already running."
        case .invalidResponse:
            "The model server returned an invalid response."
        case .httpStatus(let status):
            "The model server returned HTTP \(status)."
        case .untrustedRedirect:
            "The model download redirected to an untrusted host."
        case .invalidSize(let size):
            "The downloaded model has an unexpected size (\(size) bytes)."
        case .hashMismatch:
            "The downloaded model failed SHA-256 verification."
        }
    }
}

final class ModelDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let model: SpeechModel
    private let specification: ModelSpecification
    private let verificationQueue = DispatchQueue(label: "Diktator.ModelVerification", qos: .utility)
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var operationID: UUID?
    private var progressCallback: ((Double) -> Void)?
    private var completionCallback: ((Result<URL, Error>) -> Void)?

    init(model: SpeechModel = .nemotron) {
        self.model = model
        self.specification = ModelStore.specification(for: model)
        super.init()
    }

    func start(progress: @escaping (Double) -> Void,
               completion: @escaping (Result<URL, Error>) -> Void) {
        precondition(Thread.isMainThread, "ModelDownloader.start must be called on the main thread")

        guard operationID == nil else {
            completion(.failure(ModelDownloadError.alreadyRunning))
            return
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never

        operationID = UUID()
        progressCallback = progress
        completionCallback = completion

        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
        self.session = session
        let task = session.downloadTask(with: specification.sourceURL)
        self.task = task
        progress(0)
        // The progress callback may cancel or start another request synchronously.
        guard self.task === task else { return }
        task.resume()
    }

    func cancel() {
        precondition(Thread.isMainThread, "ModelDownloader.cancel must be called on the main thread")
        guard operationID != nil else { return }
        task?.cancel()
        finish(.failure(URLError(.cancelled)))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard task === self.task, let url = request.url,
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              host == "huggingface.co" || host.hasSuffix(".hf.co"),
              url.port == nil || url.port == 443 else {
            completionHandler(nil)
            if task === self.task { finish(.failure(ModelDownloadError.untrustedRedirect)) }
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard downloadTask === task, totalBytesExpectedToWrite > 0 else { return }
        let fraction = min(1, max(0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
        progressCallback?(fraction)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard downloadTask === task, let id = operationID else { return }
        guard let response = downloadTask.response as? HTTPURLResponse else {
            finish(.failure(ModelDownloadError.invalidResponse))
            return
        }
        guard response.statusCode == 200 else {
            finish(.failure(ModelDownloadError.httpStatus(response.statusCode)))
            return
        }

        let destination = ModelStore.modelURL(for: model)
        let directory = destination.deletingLastPathComponent()
        let staged = directory.appendingPathComponent(".\(destination.lastPathComponent).\(id.uuidString).download")

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: location, to: staged)
            let attributes = try FileManager.default.attributesOfItem(atPath: staged.path)
            let size = (attributes[.size] as? NSNumber)?.int64Value ?? -1
            guard size == specification.expectedSize else {
                throw ModelDownloadError.invalidSize(size)
            }
        } catch {
            try? FileManager.default.removeItem(at: staged)
            finish(.failure(error))
            return
        }

        verificationQueue.async {
            let verification: Result<Void, Error>
            do {
                guard try Self.sha256Hex(of: staged) == self.specification.expectedSHA256 else {
                    throw ModelDownloadError.hashMismatch
                }
                verification = .success(())
            } catch {
                verification = .failure(error)
            }

            DispatchQueue.main.async {
                guard self.operationID == id else {
                    try? FileManager.default.removeItem(at: staged)
                    return
                }
                switch verification {
                case .failure(let error):
                    try? FileManager.default.removeItem(at: staged)
                    self.finish(.failure(error))
                case .success:
                    do {
                        try Self.installVerifiedFile(at: staged, to: destination)
                        self.finish(.success(destination))
                    } catch {
                        try? FileManager.default.removeItem(at: staged)
                        self.finish(.failure(error))
                    }
                }
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        guard task === self.task, let error else { return }
        finish(.failure(error))
    }

    private func finish(_ result: Result<URL, Error>) {
        let completion = completionCallback
        completionCallback = nil
        progressCallback = nil
        operationID = nil
        task = nil
        session?.invalidateAndCancel()
        session = nil
        completion?(result)
    }

    private static func sha256Hex(of url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var digest = SHA256()
        while let chunk = try file.read(upToCount: 1_048_576), !chunk.isEmpty {
            digest.update(data: chunk)
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func installVerifiedFile(at staged: URL, to destination: URL) throws {
        // Both paths are in the same directory, so rename replaces an old model atomically.
        let result = staged.path.withCString { source in
            destination.path.withCString { target in
                Darwin.rename(source, target)
            }
        }
        guard result == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
