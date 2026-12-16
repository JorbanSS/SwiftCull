import AppKit
import CoreGraphics
import Observation

struct JobProgress: Sendable {
    let title: String
    var done = 0
    var total = 0
    var detail = ""
    var fraction: Double? { total > 0 ? min(1, Double(done) / Double(total)) : nil }
}

@Observable @MainActor
final class CardTransfer {
    struct Device: Identifiable, Sendable {
        enum Kind: Sendable { case volume, camera }
        let id: String
        let name: String
        let kind: Kind
        let volume: URL?
        let cameraID: String?
    }

    private(set) var volumeDevices: [Device] = []
    private(set) var cameraDevices: [Device] = []
    var devices: [Device] { volumeDevices + cameraDevices }
    private(set) var sourceLabel = "选择来源"
    var onCopySuccess: ((URL) -> Void)?
    var source: URL?
    private(set) var isCamera = false
    var naming = FileNaming()
    var filter = PhotoFilter() { didSet { updateMatches() } }
    /// Automatically skip photos whose files were already copied using this ledger.
    var onlyNew = true { didSet { guard oldValue != onlyNew else { return }; updateMatches() } }
    private(set) var skippedCopied = 0
    var progress: JobProgress?
    var result: String?
    var copying = false
    private(set) var matches: [Photo] = []
    private(set) var cameraMatches: [CameraSession.Entry] = []
    var matchCount: Int { isCamera ? cameraMatches.count : matches.count }
    private(set) var bytes: Int64 = 0
    private(set) var cameras: Set<String> = []
    private(set) var lenses: Set<String> = []
    private(set) var days: Set<String> = []
    private(set) var cameraEntries: [CameraSession.Entry] = []
    @ObservationIgnored private var catalog = Catalog()
    @ObservationIgnored private var ratings: [URL: Int] = [:]
    @ObservationIgnored private var captures: [URL: PhotoFilter.Capture] = [:]
    @ObservationIgnored private var fileEntries: [URL: [(name: String, size: Int64)]] = [:]
    @ObservationIgnored private let ledgerFile: URL?
    @ObservationIgnored private var ledger: CardLedger
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var metadataTask: Task<Void, Never>?
    @ObservationIgnored private var cameraSession: CameraSession?
    @ObservationIgnored private var selectedCameraID: String?
    @ObservationIgnored private var cameraThumbnails: [String: CGImage] = [:]

    init(ledgerFile: URL? = nil) {
        self.ledgerFile = ledgerFile
        ledger = ledgerFile.map { CardLedger.read(from: $0) } ?? CardLedger()
    }

    private static nonisolated func volumeFields(_ volume: URL) -> [String: Any] {
        let task = Process()
        task.executableURL = URL(filePath: "/usr/sbin/diskutil")
        task.arguments = ["info", "-plist", volume.path]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return [:] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        return (try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]) ?? [:]
    }

    @concurrent static func mounted() async -> [Device] {
        let keys: Set<URLResourceKey> = [.volumeIsInternalKey, .volumeIsRemovableKey, .volumeIsEjectableKey,
                                         .volumeIsLocalKey, .volumeIsRootFileSystemKey, .volumeNameKey]
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys),
                                                            options: [.skipHiddenVolumes]) ?? []
        return volumes.compactMap { url in
            guard url.path != "/", let info = try? url.resourceValues(forKeys: keys),
                  info.volumeIsLocal == true, info.volumeIsRootFileSystem != true else { return nil }
            let fields = volumeFields(url)
            let bus = fields["BusProtocol"] as? String ?? ""
            guard bus != "Disk Image" else { return nil }
            // Built-in SD readers can report Internal=true while exposing removable media.
            let removable = info.volumeIsRemovable == true || info.volumeIsEjectable == true
                || info.volumeIsInternal == false
                || fields["RemovableMediaOrExternalDevice"] as? Bool == true
                || fields["RemovableMedia"] as? Bool == true
                || bus == "Secure Digital" || bus.hasPrefix("USB")
            guard removable else { return nil }
            return Device(id: "volume:\(url.path)", name: info.volumeName ?? url.lastPathComponent,
                          kind: .volume, volume: url, cameraID: nil)
        }
    }

    private func ensureCamera() -> CameraSession {
        if let cameraSession { return cameraSession }
        let session = CameraSession()
        session.onDevicesChanged = { [weak self] devices in
            self?.cameraDevices = devices.map {
                Device(id: "camera:\($0.id)", name: $0.name, kind: .camera, volume: nil, cameraID: $0.id)
            }
        }
        cameraSession = session
        return session
    }

    func refreshDevices() async {
        let session = ensureCamera()
        session.start()
        volumeDevices = await Self.mounted()
    }

    func finish() {
        work?.cancel()
        metadataTask?.cancel()
        cameraSession?.stop()
        cameraSession = nil
        cameraThumbnails = [:]
    }

    var sourceHelp: String {
        if isCamera { return "USB 相机 · \(sourceLabel)" }
        return source?.path ?? "选择已挂载的设备、USB 相机或照片文件夹。"
    }

    func cameraThumbnail(for entry: CameraSession.Entry) async -> CGImage? {
        if let ready = cameraThumbnails[entry.id] { return ready }
        guard isCamera, let session = cameraSession else { return nil }
        let image = await session.thumbnail(for: entry.preview)
        if let image { cameraThumbnails[entry.id] = image }
        return image
    }

    func scan(_ device: Device) {
        switch device.kind {
        case .volume:
            if let url = device.volume { scan(url) }
        case .camera:
            if let id = device.cameraID { scanCamera(id, name: device.name) }
        }
    }

    func scan(_ url: URL) {
        guard !copying else { return }
        metadataTask?.cancel()
        if let old = selectedCameraID { cameraSession?.close(cameraID: old) }
        selectedCameraID = nil
        isCamera = false
        cameraEntries = []
        cameraMatches = []
        cameraThumbnails = [:]
        work?.cancel()
        source = url
        let name = url.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        sourceLabel = name.isEmpty ? "存储卡" : name
        result = nil
        catalog = Catalog()
        captures = [:]; ratings = [:]; fileEntries = [:]
        cameras = []; lenses = []; days = []
        filter = PhotoFilter()
        onlyNew = true
        skippedCopied = 0
        progress = JobProgress(title: "读取存储卡")
        work = Task {
            defer { if !Task.isCancelled { progress = nil; work = nil } }
            do {
                let worker = Task.detached(priority: .utility) { try Catalog.scan(url, recursive: true) }
                let index = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                let photos = index.photos
                let entries = await Task.detached(priority: .utility) {
                    var map: [URL: [(name: String, size: Int64)]] = [:]
                    for photo in photos {
                        map[photo.id] = photo.files.compactMap { file in
                            let fresh = URL(filePath: file.path, directoryHint: .notDirectory)
                            guard let size = try? fresh.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
                            return (file.lastPathComponent, Int64(size))
                        }
                    }
                    return map
                }.value
                try Task.checkCancellation()
                fileEntries = entries
                for start in stride(from: 0, to: photos.count, by: 96) {
                    let end = min(start + 96, photos.count)
                    let files = photos[start..<end].map(\.preview)
                    progress = JobProgress(title: "读取拍摄信息", done: start, total: photos.count)
                    let batch = try await Task.detached(priority: .utility) { try RatingStore.readBatch(files) }.value
                    try Task.checkCancellation()
                    ratings.merge(batch.ratings) { _, new in new }
                    captures.merge(batch.captures) { _, new in new }
                    progress = JobProgress(title: "读取拍摄信息", done: end, total: photos.count)
                }
                catalog = index
                cameras = Set(captures.values.map(\.camera))
                lenses = Set(captures.values.map(\.lens))
                days = Set(captures.values.map(\.day))
                updateMatches()
                if !index.warnings.isEmpty { result = index.warnings.prefix(3).joined(separator: "\n") }
                else if photos.isEmpty {
                    let name = url.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
                    let values = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey])
                    let total = Int64(values?.volumeTotalCapacity ?? 0)
                    let free = Int64(values?.volumeAvailableCapacity ?? 0)
                    let used = max(0, total - free)
                    result = "已识别“\(name)”，但可见目录中没有找到支持的照片。"
                        + (used > 0 ? "\n该卷已使用 \(used.formatted(.byteCount(style: .file)))，其余数据可能位于隐藏目录或废纸篓。" : "")
                }
            } catch { if !Task.isCancelled { result = error.localizedDescription } }
        }
    }

    private func scanCamera(_ cameraID: String, name: String) {
        guard !copying else { return }
        metadataTask?.cancel()
        if let old = selectedCameraID, old != cameraID { cameraSession?.close(cameraID: old) }
        work?.cancel()
        selectedCameraID = cameraID
        isCamera = true
        source = nil
        sourceLabel = name
        result = nil
        catalog = Catalog()
        captures = [:]; ratings = [:]; fileEntries = [:]
        cameraEntries = []; cameraMatches = []; matches = []
        cameraThumbnails = [:]
        cameras = []; lenses = []; days = []
        filter = PhotoFilter()
        onlyNew = true
        skippedCopied = 0
        progress = JobProgress(title: "读取相机")
        let session = ensureCamera()
        session.start()
        work = Task {
            defer { if !Task.isCancelled { progress = nil; work = nil } }
            do {
                let entries = try await session.entries(cameraID: cameraID)
                try Task.checkCancellation()
                guard selectedCameraID == cameraID else { return }
                cameraEntries = entries
                if entries.isEmpty {
                    result = "相机“\(name)”中没有可读取的照片。"
                    return
                }
                rebuildCameraOptions()
                updateMatches()
                progress = nil
                startMetadataLoad(entries, cameraID: cameraID, session: session)
            } catch {
                if !Task.isCancelled { result = error.localizedDescription }
            }
        }
    }

    private func startMetadataLoad(_ entries: [CameraSession.Entry], cameraID: String, session: CameraSession) {
        metadataTask = Task { [weak self] in
            for (index, entry) in entries.enumerated() {
                if Task.isCancelled { return }
                guard let self, self.isCamera, self.selectedCameraID == cameraID else { return }
                if let capture = await session.capture(for: entry.preview) {
                    guard !Task.isCancelled, self.isCamera, self.selectedCameraID == cameraID else { return }
                    entry.capture = entry.capture.merging(capture)
                    if index % 4 == 0 || index + 1 == entries.count {
                        self.rebuildCameraOptions()
                        self.updateMatches()
                    }
                }
            }
        }
    }

    private func rebuildCameraOptions() {
        let values = cameraEntries.map(\.capture)
        cameras = Set(values.map(\.camera).filter { !$0.isEmpty })
        lenses = Set(values.map(\.lens).filter { !$0.isEmpty })
        days = Set(values.map(\.day).filter { !$0.isEmpty })
        if let camera = filter.camera { cameras.insert(camera) }
        if let lens = filter.lens { lenses.insert(lens) }
        days.formUnion(filter.dates)
    }

    private func updateMatches() {
        if isCamera {
            let all = filter.active ? cameraEntries.filter { filter.matches($0.capture, stars: 0) } : cameraEntries
            if onlyNew {
                let fresh = all.filter { !ledger.contains(all: fingerprints(for: $0)) }
                skippedCopied = all.count - fresh.count
                cameraMatches = fresh
            } else {
                skippedCopied = 0
                cameraMatches = all
            }
            matches = []
            bytes = cameraMatches.reduce(0) { $0 + $1.bytes }
        } else {
            let all = filter.active ? catalog.photos.filter { filter.matches(captures[$0.id], stars: ratings[$0.id]) } : catalog.photos
            if onlyNew {
                let fresh = all.filter { !ledger.contains(all: fingerprints(for: $0, captures: captures)) }
                skippedCopied = all.count - fresh.count
                matches = fresh
            } else {
                skippedCopied = 0
                matches = all
            }
            cameraMatches = []
            bytes = matches.reduce(0) { $0 + (catalog.storage.sizes[$1.id] ?? 0) }
        }
    }

    private func fingerprints(for photo: Photo, captures: [URL: PhotoFilter.Capture]) -> [CardLedger.Fingerprint] {
        let timestamp = CardLedger.timestamp(for: captures[photo.id])
        let files: [(name: String, size: Int64)]
        if let ready = fileEntries[photo.id] {
            files = ready
        } else {
            files = photo.files.compactMap { file in
                let fresh = URL(filePath: file.path, directoryHint: .notDirectory)
                guard let size = try? fresh.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
                return (file.lastPathComponent, Int64(size))
            }
        }
        return files.map { CardLedger.Fingerprint(timestamp: timestamp, name: $0.name, size: $0.size) }
    }

    private func fingerprints(for entry: CameraSession.Entry) -> [CardLedger.Fingerprint] {
        let timestamp = CardLedger.timestamp(for: entry.capture)
        return zip(entry.files, entry.filenames).map { file, name in
            CardLedger.Fingerprint(timestamp: timestamp, name: name, size: Int64(file.fileSize))
        }
    }

    @discardableResult
    private func record(_ list: [CardLedger.Fingerprint]) -> String? {
        guard !list.isEmpty else { return nil }
        ledger.insert(list)
        guard let ledgerFile else { return nil }
        do {
            try ledger.save(to: ledgerFile)
            return nil
        } catch {
            return "已拷贝，但无法保存防重记录：\(error.localizedDescription)"
        }
    }

    func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "拷贝到这里"
        if panel.runModal() == .OK, let folder = panel.url { copy(to: folder) }
    }

    func copy(to destination: URL) {
        guard progress == nil, !copying, matchCount > 0 else { return }
        if isCamera {
            copyCamera(cameraMatches, to: destination)
            return
        }
        guard let source, !matches.isEmpty else { return }
        guard !destination.resolvingSymlinksInPath().pathComponents.starts(with: source.resolvingSymlinksInPath().pathComponents) else {
            result = "请选择来源目录以外的位置。"; return
        }
        result = nil
        let photos = matches
        let naming = naming
        let captures = captures
        copying = true
        progress = JobProgress(title: "拷卡", total: photos.count)
        work = Task(priority: .utility) {
            let began = ProcessInfo.processInfo.systemUptime
            let report = await PhotoExporter.run(photos, format: .originals, destination: destination,
                                                 naming: naming, captures: captures, cardProgress: { completed, bytes in
                let elapsed = max(0.001, ProcessInfo.processInfo.systemUptime - began)
                let speed = Int64(Double(bytes) / elapsed).formatted(.byteCount(style: .file))
                self.progress = JobProgress(title: "拷卡", done: completed, total: photos.count, detail: "\(speed)/秒")
            })
            var completedCopy = false
            if report.cancelled {
                for url in report.created { try? FileManager.default.removeItem(at: url) }
                result = "已取消，已清理本次写入的文件和临时目录。"
            } else {
                let duration = max(0.001, ProcessInfo.processInfo.systemUptime - began)
                let average = Int64(Double(report.bytes) / duration).formatted(.byteCount(style: .file))
                result = "拷卡结束，已拷贝 \(report.completed) 张（\(report.files) 个文件），平均 \(average)/秒。\n\(destination.path)"
                if !report.failures.isEmpty {
                    result = (result ?? "") + "\n\(report.failures.count) 张失败\n" + report.failures.prefix(3).joined(separator: "\n")
                }
                completedCopy = report.completed > 0
            }
            progress = nil
            copying = false
            work = nil
            if completedCopy {
                let completedIDs = Set(report.completedPhotos)
                var added: [CardLedger.Fingerprint] = []
                for photo in photos where completedIDs.contains(photo.id) {
                    added += fingerprints(for: photo, captures: captures)
                }
                if let warning = record(added) { result = ((result ?? "") + "\n" + warning) }
                onCopySuccess?(destination)
            }
        }
    }

    func copyCamera(_ matches: [CameraSession.Entry], to destination: URL) {
        guard progress == nil, !copying, !matches.isEmpty else { return }
        let entries = matches
        let session = ensureCamera()
        result = nil
        copying = true
        progress = JobProgress(title: "拷卡", total: entries.count)
        work = Task {
            let began = ProcessInfo.processInfo.systemUptime
            var completed = 0, files = 0
            var copiedBytes: Int64 = 0
            var failures: [String] = []
            var createdFiles: [URL] = []
            var copiedFingerprints: [CardLedger.Fingerprint] = []
            var cancelled = false
            for (index, entry) in entries.enumerated() {
                if Task.isCancelled { cancelled = true; break }
                do {
                    let outcome = try await copyCameraEntry(entry, session: session, to: destination, sequence: index + 1)
                    copiedBytes += outcome.bytes
                    createdFiles.append(contentsOf: outcome.files)
                    completed += 1
                    files += entry.files.count
                    copiedFingerprints += fingerprints(for: entry)
                } catch is CancellationError {
                    cancelled = true; break
                } catch {
                    if Task.isCancelled { cancelled = true; break }
                    failures.append("\(entry.name) · \(error.localizedDescription)")
                }
                if Task.isCancelled { cancelled = true; break }
                let elapsed = max(0.001, ProcessInfo.processInfo.systemUptime - began)
                let speed = Int64(Double(copiedBytes) / elapsed).formatted(.byteCount(style: .file))
                progress = JobProgress(title: "拷卡", done: index + 1, total: entries.count, detail: "\(speed)/秒")
            }
            if Task.isCancelled { cancelled = true }
            var completedCopy = false
            if cancelled {
                for url in createdFiles { try? FileManager.default.removeItem(at: url) }
                result = "已取消，已清理本次写入的文件和临时目录。"
            } else {
                let duration = max(0.001, ProcessInfo.processInfo.systemUptime - began)
                let average = Int64(Double(copiedBytes) / duration).formatted(.byteCount(style: .file))
                result = "拷卡结束，已拷贝 \(completed) 张（\(files) 个文件），平均 \(average)/秒。\n\(destination.path)"
                if !failures.isEmpty {
                    result = (result ?? "") + "\n\(failures.count) 张失败\n" + failures.prefix(3).joined(separator: "\n")
                }
                completedCopy = completed > 0
            }
            progress = nil
            copying = false
            work = nil
            if completedCopy {
                if let warning = record(copiedFingerprints) { result = ((result ?? "") + "\n" + warning) }
                onCopySuccess?(destination)
            }
        }
    }

    private func copyCameraEntry(_ entry: CameraSession.Entry, session: CameraSession, to folder: URL,
                                 sequence: Int) async throws -> (bytes: Int64, files: [URL]) {
        let fm = FileManager.default
        let names = entry.filenames
        guard !names.isEmpty else { throw FileIssue("没有可下载的文件。") }
        let originalStem = URL(filePath: names[0]).deletingPathExtension().lastPathComponent
        let stem = naming.enabled
            ? naming.stem(original: originalStem, metadata: .init(capture: entry.capture), sequence: sequence)
            : originalStem
        var suffix = 1
        var targets: [URL]
        repeat {
            let base = suffix == 1 ? stem : "\(stem) (\(suffix))"
            targets = names.map { name in
                let ext = URL(filePath: name).pathExtension
                return folder.appending(path: ext.isEmpty ? base : "\(base).\(ext)", directoryHint: .notDirectory)
            }
            suffix += 1
        } while targets.contains { fm.fileExists(atPath: $0.path) }

        let staging = folder.appending(path: ".SwiftCull-camera-\(UUID())", directoryHint: .isDirectory)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        var staged: [(URL, URL)] = []
        var total: Int64 = 0
        for (index, file) in entry.files.enumerated() {
            try Task.checkCancellation()
            let name = names[index]
            let outcome = await session.download(file, to: staging, as: name)
            if Task.isCancelled { throw CancellationError() }
            if let error = outcome.error { throw FileIssue("\(name)：\(error)") }
            let saved = outcome.filename.map { URL(filePath: $0).lastPathComponent } ?? name
            let downloaded = staging.appending(path: saved)
            guard fm.fileExists(atPath: downloaded.path) else { throw FileIssue("\(name) 未生成文件。") }
            let actual = Int64(try downloaded.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            guard actual == Int64(file.fileSize) else { throw FileIssue("\(name) 大小校验失败。") }
            total += actual
            staged.append((downloaded, targets[index]))
        }
        var committed: [URL] = []
        do {
            for (temp, target) in staged {
                try Task.checkCancellation()
                try fm.moveItem(at: temp, to: target)
                committed.append(target)
            }
        } catch {
            for target in committed { try? fm.removeItem(at: target) }
            throw error
        }
        return (total, committed)
    }

    var namingExample: String? {
        guard naming.enabled else { return nil }
        if isCamera, let entry = cameraMatches.first {
            let original = URL(filePath: entry.filenames.first ?? entry.name)
            return naming.filename(for: original, metadata: .init(capture: entry.capture), sequence: 1)
        }
        if let photo = matches.first {
            let fallbackDate = try? photo.preview.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate
            let metadata = FileNaming.Metadata(capture: captures[photo.id], fallbackDate: fallbackDate)
            return naming.filename(for: photo.preview, metadata: metadata, sequence: 1)
        }
        return nil
    }

    func stop() {
        work?.cancel()
        metadataTask?.cancel()
        cameraSession?.cancelDownload()
        if !copying { progress = nil; work = nil; result = "已停止。" }
    }
}
