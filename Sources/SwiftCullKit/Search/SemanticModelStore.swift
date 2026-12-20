import CoreML
import CryptoKit
import Foundation
import Observation

struct InstalledSemanticModel: Sendable {
    let imageEncoderURL: URL
    let textEncoderURL: URL
    let tokenizerFolder: URL
}

enum SemanticModelError: LocalizedError {
    case httpError(Int, String)
    case checksumMismatch(String)
    case unzipFailed(String)
    case missingPackage(String)
    case incompleteDownload

    var errorDescription: String? {
        switch self {
        case .httpError(let status, let name):
            "下载 \(name) 失败（HTTP \(status)）。"
        case .checksumMismatch(let name):
            "\(name) 校验失败，文件可能已损坏，请重试。"
        case .unzipFailed(let name):
            "无法解压 \(name)。"
        case .missingPackage(let name):
            "\(name) 中缺少模型文件。"
        case .incompleteDownload:
            "下载未完成，请重试。"
        }
    }
}

/// Downloads, verifies, compiles and installs the optional semantic model under Application Support.
final class SemanticModelDownloader: @unchecked Sendable {
    static let defaultModelsDir = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appending(path: "SwiftCull", directoryHint: .isDirectory)
        .appending(path: "Models", directoryHint: .isDirectory)

    let modelsDir: URL

    init(modelsDir: URL = SemanticModelDownloader.defaultModelsDir) {
        self.modelsDir = modelsDir
    }

    func installDir(for manifest: SemanticModelManifest) -> URL {
        modelsDir.appending(path: manifest.identifier, directoryHint: .isDirectory)
    }

    func installed(for manifest: SemanticModelManifest) -> InstalledSemanticModel? {
        let dir = installDir(for: manifest)
        let image = dir.appending(path: "ImageEncoder.mlmodelc", directoryHint: .isDirectory)
        let text = dir.appending(path: "TextEncoder.mlmodelc", directoryHint: .isDirectory)
        let tokenizer = dir.appending(path: "tokenizer", directoryHint: .isDirectory)
        let fm = FileManager.default
        guard fm.fileExists(atPath: image.path),
              fm.fileExists(atPath: text.path),
              fm.fileExists(atPath: tokenizer.appending(path: "tokenizer.json").path) else { return nil }
        return InstalledSemanticModel(imageEncoderURL: image, textEncoderURL: text, tokenizerFolder: tokenizer)
    }

    func usageBytes(for manifest: SemanticModelManifest) -> Int64 {
        let dir = installDir(for: manifest)
        guard let enumerator = FileManager.default.enumerator(
            at: dir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }

    func removeInstalled(for manifest: SemanticModelManifest) throws {
        let dir = installDir(for: manifest)
        if FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
    }

    /// Idempotent. `progress` reports the download fraction across all three archives (0...1).
    func install(manifest: SemanticModelManifest,
                 baseURL: URL,
                 progress: (@Sendable (Double) -> Void)? = nil,
                 preparing: (@Sendable () -> Void)? = nil) async throws -> InstalledSemanticModel {
        if let existing = installed(for: manifest) { return existing }

        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appending(path: "SwiftCull-Model-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        let files = manifest.files.all
        let total = max(Int64(1), files.reduce(0) { $0 + $1.bytes })
        var doneBytes: Int64 = 0
        var staged: [String: URL] = [:]

        for file in files {
            try Task.checkCancellation()
            let base = Double(doneBytes)
            let destination = staging.appending(path: file.name)
            _ = try await download(baseURL.appending(path: file.name), to: destination) { fraction in
                let clamped = min(max(fraction, 0), 1)
                progress?((base + clamped * Double(file.bytes)) / Double(total))
            }
            try Task.checkCancellation()
            try Self.verify(destination, expected: file.sha256)
            let extracted = try Self.unzip(destination, in: staging)
            if file.name == manifest.files.tokenizer.name {
                guard fm.fileExists(atPath: extracted.appending(path: "tokenizer.json").path) else {
                    throw SemanticModelError.missingPackage(file.name)
                }
                staged[file.name] = extracted
            } else {
                preparing?()
                try Task.checkCancellation()
                let compiled = try await BackgroundTask.run(priority: .userInitiated) {
                    try MLModel.compileModel(at: extracted)
                }
                try Task.checkCancellation()
                let moved = staging.appending(path: file.name + ".mlmodelc", directoryHint: .isDirectory)
                try fm.moveItem(at: compiled, to: moved)
                staged[file.name] = moved
            }
            doneBytes += file.bytes
            progress?(Double(doneBytes) / Double(total))
        }

        preparing?()
        try Task.checkCancellation()
        guard let tokenizerFolder = staged[manifest.files.tokenizer.name],
              let imageModel = staged[manifest.files.imageEncoder.name],
              let textModel = staged[manifest.files.textEncoder.name] else {
            throw SemanticModelError.incompleteDownload
        }
        try await BackgroundTask.run(priority: .utility) {
            try SemanticTokenizer.prepareCache(tokenizerFolder: tokenizerFolder,
                                               contextLength: manifest.contextLength)
        }
        try Task.checkCancellation()

        let dir = installDir(for: manifest)
        try fm.createDirectory(at: modelsDir, withIntermediateDirectories: true)
        let replacement = modelsDir.appending(path: ".replacement-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: replacement, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: replacement) }
        try fm.moveItem(at: imageModel, to: replacement.appending(path: "ImageEncoder.mlmodelc", directoryHint: .isDirectory))
        try fm.moveItem(at: textModel, to: replacement.appending(path: "TextEncoder.mlmodelc", directoryHint: .isDirectory))
        try fm.moveItem(at: tokenizerFolder, to: replacement.appending(path: "tokenizer", directoryHint: .isDirectory))
        try? fm.removeItem(at: dir)
        try fm.moveItem(at: replacement, to: dir)

        guard let installed = installed(for: manifest) else {
            throw SemanticModelError.missingPackage(manifest.identifier)
        }
        return installed
    }

    // MARK: - Network

    func download(_ url: URL,
                          to destination: URL,
                          progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let operation = DownloadOperation(url: url, destination: destination, onProgress: progress)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                operation.start(continuation)
            }
        } onCancel: {
            operation.cancel()
        }
    }

    private final class DownloadOperation: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let url: URL
        private let destination: URL
        private let onProgress: @Sendable (Double) -> Void
        private let lock = NSLock()
        private var continuation: CheckedContinuation<URL, Error>?
        private var session: URLSession?
        private var task: URLSessionDownloadTask?
        private var finished = false
        private var cancelled = false
        private var retries = 0

        init(url: URL, destination: URL, onProgress: @escaping @Sendable (Double) -> Void) {
            self.url = url
            self.destination = destination
            self.onProgress = onProgress
        }

        func start(_ continuation: CheckedContinuation<URL, Error>) {
            lock.lock()
            if cancelled {
                lock.unlock()
                continuation.resume(throwing: CancellationError())
                return
            }
            self.continuation = continuation
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 60
            configuration.timeoutIntervalForResource = 3600
            configuration.waitsForConnectivity = true
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 1
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
            let task = session.downloadTask(with: url)
            self.session = session
            self.task = task
            lock.unlock()
            task.resume()
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let task = self.task
            let continuation = self.continuation
            self.continuation = nil
            self.finished = true
            lock.unlock()
            task?.cancel()
            continuation?.resume(throwing: CancellationError())
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                        totalBytesExpectedToWrite: Int64) {
            guard totalBytesExpectedToWrite > 0 else { return }
            onProgress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {
            guard let response = downloadTask.response as? HTTPURLResponse else { return }
            guard (200..<300).contains(response.statusCode) else {
                finish(.failure(SemanticModelError.httpError(response.statusCode, url.lastPathComponent)))
                return
            }
            do {
                let fm = FileManager.default
                try? fm.removeItem(at: destination)
                try fm.moveItem(at: location, to: destination)
                finish(.success(destination))
            } catch {
                finish(.failure(error))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard let error else {
                finish(.failure(SemanticModelError.incompleteDownload))
                return
            }
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled {
                finish(.failure(CancellationError()))
                return
            }
            // Large downloads over unstable links can stall mid-way; resume from the
            // URLSession resume data before surfacing an error to the user.
            lock.lock()
            if finished || cancelled {
                lock.unlock()
                return
            }
            let resumeData = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
            let shouldRetry = retries < 3
            if shouldRetry { retries += 1 }
            let nextTask: URLSessionDownloadTask?
            if shouldRetry {
                if let resumeData {
                    nextTask = session.downloadTask(withResumeData: resumeData)
                } else {
                    nextTask = session.downloadTask(with: url)
                }
            } else {
                nextTask = nil
            }
            if let nextTask { self.task = nextTask }
            lock.unlock()
            if let nextTask {
                nextTask.resume()
            } else {
                finish(.failure(error))
            }
        }

        private func finish(_ result: Result<URL, Error>) {
            lock.lock()
            guard !finished, let continuation = continuation else {
                lock.unlock()
                return
            }
            finished = true
            self.continuation = nil
            let session = self.session
            self.session = nil
            self.task = nil
            lock.unlock()
            session?.invalidateAndCancel()
            continuation.resume(with: result)
        }
    }

    // MARK: - Verification and unpacking

    static func verify(_ url: URL, expected: String) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == expected.lowercased() else {
            throw SemanticModelError.checksumMismatch(url.lastPathComponent)
        }
    }

    private static func unzip(_ zipURL: URL, in dir: URL) throws -> URL {
        let output = dir.appending(path: zipURL.deletingPathExtension().lastPathComponent + "-extracted", directoryHint: .isDirectory)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", zipURL.path, output.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw SemanticModelError.unzipFailed(zipURL.lastPathComponent)
        }
        let entries = try FileManager.default.contentsOfDirectory(at: output, includingPropertiesForKeys: nil)
            .filter { !$0.lastPathComponent.hasPrefix(".") }
        guard entries.count == 1, let entry = entries.first else {
            throw SemanticModelError.missingPackage(zipURL.lastPathComponent)
        }
        return entry
    }
}

/// App-level lifecycle for the optional semantic search model.
@MainActor @Observable
final class SemanticSearchManager {
    enum State: Equatable {
        case notInstalled
        case downloading(Double)
        case preparing
        case removing
        case installed
        case ready
        case failed(String)
    }

    static let enabledDefaultsKey = "semanticSearchEnabled"

    let manifest: SemanticModelManifest
    private let downloader: SemanticModelDownloader
    private let defaults: UserDefaults
    private(set) var state: State {
        didSet { publishActivity() }
    }
    private(set) var enabled: Bool
    private(set) var installedBytes: Int64

    @ObservationIgnored private weak var activity: BackgroundActivity?
    @ObservationIgnored private var embedder: SemanticEmbedder?
    @ObservationIgnored private var downloadTask: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored var onAvailabilityChange: (@MainActor () -> Void)?

    init(manifest: SemanticModelManifest = .siglip2,
         modelsDir: URL = SemanticModelDownloader.defaultModelsDir,
         defaults: UserDefaults = .standard) {
        self.manifest = manifest
        self.downloader = SemanticModelDownloader(modelsDir: modelsDir)
        self.defaults = defaults
        self.enabled = defaults.bool(forKey: Self.enabledDefaultsKey)
        let installed = downloader.installed(for: manifest) != nil
        self.state = installed ? .installed : .notInstalled
        self.installedBytes = installed ? downloader.usageBytes(for: manifest) : 0
    }

    func connectActivity(_ activity: BackgroundActivity) {
        self.activity = activity
        publishActivity()
    }

    private func publishActivity() {
        guard let activity else { return }
        switch state {
        case .downloading(let fraction):
            let percent = min(100, max(0, Int(fraction * 100)))
            activity[.semanticModel] = JobProgress(title: "下载语义搜索模型", done: percent, total: 100,
                                                   progressText: "\(percent)% · 约 \(downloadSizeText)")
        case .preparing:
            activity.begin(.semanticModel, "准备语义搜索模型")
        case .removing:
            activity.begin(.semanticModel, "移除语义搜索模型")
        default:
            activity.finish(.semanticModel)
        }
        if isDownloading || state == .preparing {
            activity.setCancelHandler(.semanticModel) { [weak self] in self?.cancelDownload() }
        } else {
            activity.setCancelHandler(.semanticModel, nil)
        }
    }

    var modelsDirectory: URL { downloader.modelsDir }

    var isReady: Bool { enabled && state == .ready && embedder != nil }
    var activeEmbedder: SemanticEmbedder? { isReady ? embedder : nil }
    var downloadedFraction: Double? {
        if case .downloading(let fraction) = state { return fraction }
        return nil
    }
    var hasInstalledFiles: Bool { downloader.installed(for: manifest) != nil }
    private var isDownloading: Bool {
        if case .downloading = state { return true }
        return false
    }
    var downloadSizeText: String {
        manifest.totalDownloadBytes.formatted(.byteCount(style: .file))
    }

    /// Called once at app start; never starts a network download by itself.
    func prepare() async {
        guard enabled else {
            if state == .ready || state == .preparing {
                embedder = nil
                state = hasInstalledFiles ? .installed : .notInstalled
            }
            return
        }
        guard hasInstalledFiles else {
            enabled = false
            persistEnabled()
            state = .notInstalled
            notifyAvailability()
            return
        }
        generation &+= 1
        let current = generation
        await beginLoad(generation: current)
    }

    /// Turn on semantic search for an already installed model.
    func enable() {
        guard !enabled, state != .removing else { return }
        guard hasInstalledFiles else { return }
        enabled = true
        persistEnabled()
        generation &+= 1
        let current = generation
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            await self?.beginLoad(generation: current)
        }
    }

    func disable() {
        guard enabled || isDownloading || state == .preparing || state == .ready else { return }
        enabled = false
        persistEnabled()
        generation &+= 1
        loadTask?.cancel()
        loadTask = nil
        if case .downloading = state {
            downloadTask?.cancel()
            downloadTask = nil
            state = .notInstalled
        } else if state == .preparing || state == .ready {
            embedder = nil
            state = hasInstalledFiles ? .installed : .notInstalled
        }
        embedder = nil
        notifyAvailability()
    }

    /// Start the one-time model download and enable semantic search when it becomes ready.
    func download() {
        switch state {
        case .downloading, .preparing, .removing:
            return
        case .ready, .installed:
            if !enabled { enable() }
            return
        case .notInstalled, .failed:
            break
        }
        enabled = true
        persistEnabled()
        generation &+= 1
        let current = generation
        state = .downloading(0)
        downloadTask?.cancel()
        let manifest = self.manifest
        let downloader = self.downloader
        let baseURL = SemanticModelManifest.hostedBaseURL
        downloadTask = Task { [weak self] in
            guard let self else { return }
            let manager = self
            do {
                let installed = try await BackgroundTask.run(priority: .userInitiated) {
                    try await downloader.install(manifest: manifest, baseURL: baseURL) { fraction in
                        Task { @MainActor in
                            manager.setDownloadProgress(fraction, generation: current)
                        }
                    } preparing: {
                        Task { @MainActor in
                            manager.setPreparing(generation: current)
                        }
                    }
                }
                guard manager.generation == current else { return }
                _ = installed
                manager.installedBytes = await BackgroundTask.perform(priority: .utility) {
                    downloader.usageBytes(for: manifest)
                }
                await manager.beginLoad(generation: current)
            } catch is CancellationError {
                guard manager.generation == current else { return }
                manager.finishDownloadFailure(Self.userCancelledMessage)
            } catch {
                guard manager.generation == current else { return }
                manager.finishDownloadFailure(error.localizedDescription)
            }
        }
    }

    func cancelDownload() {
        guard isDownloading || state == .preparing else { return }
        generation &+= 1
        downloadTask?.cancel()
        downloadTask = nil
        loadTask?.cancel()
        loadTask = nil
        embedder = nil
        enabled = false
        persistEnabled()
        state = hasInstalledFiles ? .installed : .notInstalled
        notifyAvailability()
    }

    func remove() async {
        guard state != .removing else { return }
        generation &+= 1
        loadTask?.cancel()
        loadTask = nil
        downloadTask?.cancel()
        downloadTask = nil
        embedder = nil
        enabled = false
        persistEnabled()
        state = .removing
        let manifest = self.manifest
        let downloader = self.downloader
        await BackgroundTask.perform(priority: .utility) {
            try? downloader.removeInstalled(for: manifest)
        }
        installedBytes = 0
        state = .notInstalled
        notifyAvailability()
    }

    private func beginLoad(generation current: Int) async {
        guard current == generation, enabled else { return }
        guard let installed = downloader.installed(for: manifest) else {
            state = hasInstalledFiles ? .installed : .notInstalled
            return
        }
        state = .preparing
        let manifest = self.manifest
        do {
            let loaded = try await BackgroundTask.run(priority: .userInitiated) {
                let model = try SemanticEmbedder(installed: installed, manifest: manifest)
                _ = try model.encode(text: "warm up")
                return model
            }
            guard current == generation, enabled else { return }
            embedder = loaded
            state = .ready
            loadTask = nil
            if installedBytes == 0 {
                let downloader = self.downloader
                installedBytes = await BackgroundTask.perform(priority: .utility) {
                    downloader.usageBytes(for: manifest)
                }
            }
            notifyAvailability()
        } catch {
            guard current == generation else { return }
            embedder = nil
            enabled = false
            persistEnabled()
            state = .failed(error.localizedDescription)
            loadTask = nil
            notifyAvailability()
        }
    }

    private func setDownloadProgress(_ fraction: Double, generation current: Int) {
        guard generation == current, case .downloading = state else { return }
        state = .downloading(fraction)
    }

    private func setPreparing(generation current: Int) {
        guard generation == current, case .downloading = state else { return }
        state = .preparing
    }

    private func finishDownloadFailure(_ message: String) {
        embedder = nil
        enabled = false
        persistEnabled()
        downloadTask = nil
        state = .failed(message)
        notifyAvailability()
    }

    private func persistEnabled() {
        defaults.set(enabled, forKey: Self.enabledDefaultsKey)
    }

    private func notifyAvailability() {
        onAvailabilityChange?()
    }

    private static let userCancelledMessage = "已取消下载。"
}
