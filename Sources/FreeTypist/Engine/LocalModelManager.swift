import Cocoa
import SwiftUI
import Combine
import CryptoKit

@MainActor
public final class LocalModelManager: ObservableObject {
    public static let shared = LocalModelManager()

    @Published public var availableModels: [LocalModelInfo] = LocalModelInfo.catalog
    @Published public var selectedModel: LocalModelInfo {
        didSet {
            userDefaults.set(selectedModel.id, forKey: "ft_selectedLocalModelID")
            CompletionLRUCache.shared.clear()
        }
    }
    @Published public var downloadedModelPaths: [String: String] = [:]
    @Published public var isDownloading: Bool = false
    @Published public var downloadProgress: Double = 0.0
    @Published public var downloadStatusMessage: String = ""
    @Published public private(set) var downloadError: String?

    private let modelsDirectory: URL
    private let userDefaults: UserDefaults
    private let memoryGB: Int
    private let sessionConfiguration: URLSessionConfiguration
    private var downloadTask: URLSessionDownloadTask?
    private var verificationTask: Task<Void, Error>?
    private var downloadSession: URLSession?
    private var downloadID: UUID?
    private var downloadDelegate: InternalDownloadDelegate?

    public var recommendedModel: LocalModelInfo {
        LocalModelInfo.recommended(forMemoryGB: memoryGB, models: availableModels)
    }

    public var freeTypistModelsDirectory: URL {
        let dir = modelsDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public var cotypistModelsDirectory: URL? {
        guard !AppStorage.isIsolated else { return nil }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("app.cotypist.Cotypist/Models", isDirectory: true)
        if FileManager.default.fileExists(atPath: dir.path) {
            return dir
        }
        return nil
    }

    init(models: [LocalModelInfo] = LocalModelInfo.catalog, directory: URL? = nil,
         sessionConfiguration: URLSessionConfiguration = .ephemeral, defaults: UserDefaults = AppStorage.defaults,
         memoryGB: Int = Int(ProcessInfo.processInfo.physicalMemory / (1024 * 1024 * 1024))) {
        precondition(!models.isEmpty)
        self.userDefaults = defaults
        self.memoryGB = memoryGB
        self.modelsDirectory = directory ?? AppStorage.directory.appendingPathComponent("Models", isDirectory: true)
        self.sessionConfiguration = sessionConfiguration
        self.availableModels = models
        let savedID = defaults.string(forKey: "ft_selectedLocalModelID")
        self.selectedModel = models.first { $0.id == savedID } ?? LocalModelInfo.recommended(forMemoryGB: memoryGB, models: models)
        scanLocalModels()
        if savedID == nil {
            // Older installations did not persist an untouched default. A new
            // recommendation must not strand their downloaded model and silently
            // drop them back to the basic predictor after an app update.
            if downloadedModelPaths[selectedModel.id] == nil,
               let installed = models.first(where: { $0.id == "qwen-3.5-2b" && downloadedModelPaths[$0.id] != nil })
                    ?? models.first(where: { $0.minRAMGigabytes <= memoryGB && downloadedModelPaths[$0.id] != nil }) {
                selectedModel = installed
            }
            if downloadedModelPaths[selectedModel.id] != nil {
                defaults.set(selectedModel.id, forKey: "ft_selectedLocalModelID")
            }
        }
    }

    /// Startup scans only check the header. Hash new downloads before installing them.
    public nonisolated static func isValidStandardGGUF(atPath path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        return hasGGUFHeader(handle)
    }

    private nonisolated static func hasGGUFHeader(_ handle: FileHandle) -> Bool {
        (try? handle.read(upToCount: 4)) == Data("GGUF".utf8)
    }

    enum VerificationError: String, LocalizedError {
        case invalid = "Download failed. Choose another model."
        case incomplete = "Download incomplete. Try again."
        case mismatch = "Model verification failed. Try again."

        var errorDescription: String? { rawValue }
    }

    nonisolated static func verifyDownload(at file: URL, model: LocalModelInfo) throws {
        try Task.checkCancellation()
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        guard hasGGUFHeader(handle) else { throw VerificationError.invalid }
        guard try handle.seekToEnd() == model.expectedSizeBytes else { throw VerificationError.incomplete }
        guard let expected = model.expectedSHA256 else { return }

        try handle.seek(toOffset: 0)
        var hash = SHA256()
        while true {
            try Task.checkCancellation()
            // Bound memory even when hashing a multi-GB model in a single task.
            let chunk = try autoreleasepool { try handle.read(upToCount: 1_048_576) }
            guard let chunk, !chunk.isEmpty else { break }
            hash.update(data: chunk)
        }
        let actual = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard actual == expected else { throw VerificationError.mismatch }
    }

    public func scanLocalModels() {
        var found: [String: String] = [:]
        let fm = FileManager.default

        let freeDir = freeTypistModelsDirectory
        if let files = try? fm.contentsOfDirectory(atPath: freeDir.path) {
            for file in files where file.lowercased().hasSuffix(".gguf") {
                let fullPath = freeDir.appendingPathComponent(file).path
                guard Self.isValidStandardGGUF(atPath: fullPath) else { continue }
                for model in availableModels {
                    if file.lowercased().contains(model.id) || file.lowercased() == model.filename.lowercased() {
                        found[model.id] = fullPath
                    }
                }
            }
        }

        if let coDir = cotypistModelsDirectory, let files = try? fm.contentsOfDirectory(atPath: coDir.path) {
            for file in files where file.lowercased().hasSuffix(".gguf") {
                let fullPath = coDir.appendingPathComponent(file).path
                guard Self.isValidStandardGGUF(atPath: fullPath) else { continue }
                for model in availableModels {
                    if found[model.id] == nil && file.lowercased() == model.filename.lowercased() {
                        found[model.id] = fullPath
                    }
                }
            }
        }

        self.downloadedModelPaths = found
    }

    public func isModelDownloaded(_ model: LocalModelInfo) -> Bool {
        return downloadedModelPaths[model.id] != nil
    }

    public func activeModelPath() -> String? {
        return downloadedModelPaths[selectedModel.id]
    }

    public func revealInFinder() {
        let dir = freeTypistModelsDirectory
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: dir.path)
    }

    public func startDownload(model: LocalModelInfo) {
        // Cancel any previous download so clicking Download always responds immediately
        cancelDownload()
        downloadError = nil

        guard let url = URL(string: model.downloadURLString) else {
            self.downloadStatusMessage = "Invalid model URL."
            self.downloadError = downloadStatusMessage
            return
        }

        let id = UUID()
        self.downloadID = id
        self.isDownloading = true
        self.downloadProgress = 0
        self.downloadStatusMessage = "Connecting…"

        let destination = freeTypistModelsDirectory.appendingPathComponent(model.filename)
        let delegate = InternalDownloadDelegate(
            onProgress: { [weak self] written, total in
                Task { @MainActor [weak self] in
                    guard let self, self.downloadID == id, self.verificationTask == nil else { return }
                    let expected = total > 0 ? total : model.expectedSizeBytes
                    let progress = min(Double(written) / Double(max(1, expected)), 1)
                    self.downloadProgress = progress
                    self.downloadStatusMessage = String(
                        format: "%.1f MB of %.0f MB (%.0f%%)",
                        Double(written) / 1_000_000, Double(expected) / 1_000_000, progress * 100
                    )
                }
            },
            onFinish: { [weak self] location, statusCode in
                guard (200...299).contains(statusCode) else {
                    Task { @MainActor [weak self] in
                        self?.failDownload(id: id, message: "Download failed (HTTP \(statusCode)). Try again.")
                    }
                    return
                }
                // URLSession deletes its file when the delegate returns. Stage it outside
                // the model scan, on the destination volume for an atomic installation.
                let fm = FileManager.default
                do {
                    let staging = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                             appropriateFor: destination, create: true)
                    let file = staging.appendingPathComponent("model.partial")
                    do {
                        try fm.moveItem(at: location, to: file)
                    } catch {
                        try? fm.removeItem(at: staging)
                        throw error
                    }
                    Task { @MainActor [weak self] in
                        defer { try? fm.removeItem(at: staging) }
                        await self?.verifyAndInstall(file, to: destination, model: model, id: id)
                    }
                } catch {
                    Task { @MainActor [weak self] in
                        self?.failDownload(id: id, message: "Couldn’t save the model. Check available space.")
                    }
                }
            },
            onError: { [weak self] error in
                Task { @MainActor [weak self] in
                    self?.failDownload(id: id, message: "Download failed. \(error.localizedDescription)")
                }
            }
        )

        self.downloadDelegate = delegate
        let config = sessionConfiguration.copy() as! URLSessionConfiguration
        config.timeoutIntervalForRequest = 30
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        self.downloadSession = session

        var request = URLRequest(url: url)
        request.setValue("FreeTypist/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        let task = session.downloadTask(with: request)
        self.downloadTask = task
        task.resume()
    }

    private func verifyAndInstall(_ file: URL, to destination: URL, model: LocalModelInfo, id: UUID) async {
        guard downloadID == id else { return }
        let verification = Task.detached(priority: .utility) {
            try Self.verifyDownload(at: file, model: model)
        }
        verificationTask = verification
        downloadProgress = 1
        downloadStatusMessage = "Verifying…"
        do {
            try await verification.value
            // Cancellation and starting another download both invalidate this result.
            guard downloadID == id else { return }
            let fm = FileManager.default
            if fm.fileExists(atPath: destination.path) {
                _ = try fm.replaceItemAt(destination, withItemAt: file)
            } else {
                try fm.moveItem(at: file, to: destination)
            }
            selectedModel = model
            scanLocalModels()
            downloadStatusMessage = "\(model.name) downloaded."
            finishDownloadSession()
            if AppSettings.shared.activeProvider == .localEmbedded {
                LocalInferenceService.shared.startServer(for: destination.path)
            }
        } catch {
            let message = (error as? VerificationError)?.rawValue ?? "Couldn’t save the model. Check available space."
            failDownload(id: id, message: message)
        }
    }

    private func failDownload(id: UUID, message: String) {
        guard downloadID == id else { return }
        downloadProgress = 0
        downloadStatusMessage = message
        downloadError = message
        finishDownloadSession()
    }

    private func finishDownloadSession() {
        verificationTask?.cancel()
        verificationTask = nil
        downloadSession?.finishTasksAndInvalidate()
        downloadSession = nil
        downloadTask = nil
        downloadDelegate = nil
        downloadID = nil
        isDownloading = false
    }

    public func cancelDownload() {
        downloadTask?.cancel()
        finishDownloadSession()
        downloadProgress = 0
        downloadStatusMessage = "Download cancelled."
        downloadError = nil
    }
}

// MARK: - Dedicated Download Delegate
final class InternalDownloadDelegate: NSObject, URLSessionDownloadDelegate, Sendable {
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private let onFinish: @Sendable (URL, Int) -> Void
    private let onError: @Sendable (Error) -> Void

    init(
        onProgress: @escaping @Sendable (Int64, Int64) -> Void,
        onFinish: @escaping @Sendable (URL, Int) -> Void,
        onError: @escaping @Sendable (Error) -> Void
    ) {
        self.onProgress = onProgress
        self.onFinish = onFinish
        self.onError = onError
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        onFinish(location, code)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            onError(error)
        }
    }
}
