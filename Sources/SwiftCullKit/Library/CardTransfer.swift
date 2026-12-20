import AppKit
import CoreGraphics
import ImageCaptureCore
import Observation

@Observable @MainActor
final class CardTransfer {
    struct Device: Identifiable, Sendable {
        enum Kind: Sendable { case volume, camera }
        let id: String
        let name: String
        let kind: Kind
        let volume: URL?
        let cameraID: String?
        let volumeUUID: String?

        init(id: String, name: String, kind: Kind, volume: URL?, cameraID: String?, volumeUUID: String? = nil) {
            self.id = id
            self.name = name
            self.kind = kind
            self.volume = volume
            self.cameraID = cameraID
            self.volumeUUID = volumeUUID
        }
    }

    private struct CameraOutcome {
        var bytes: Int64 = 0
        var files: [URL] = []
        var skippedFiles = 0
        var verified = 0
    }

    private(set) var volumeDevices: [Device] = []
    private(set) var cameraDevices: [Device] = []
    var devices: [Device] { Self.merged(volumes: volumeDevices, cameras: cameraDevices) }
    var onDeviceInserted: ((Device) -> Void)?
    @ObservationIgnored private var knownDeviceIDs: Set<String>?
    @ObservationIgnored private var devicesSeeded = false
    @ObservationIgnored private var cameraInitialUntil: ContinuousClock.Instant?

    static func merged(volumes: [Device], cameras: [Device]) -> [Device] {
        let volumeNames = Set(volumes.map { normalizedDeviceName($0.name) })
        return volumes + cameras.filter { !volumeNames.contains(normalizedDeviceName($0.name)) }
    }

    nonisolated static func newDevices(previous: Set<String>?, current: [Device]) -> [Device] {
        guard let previous else { return [] }
        return current.filter { !previous.contains($0.id) }
    }

    private static func normalizedDeviceName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
    }
    private(set) var sourceLabel = "选择来源"
    var onCopySuccess: ((URL) -> Void)?
    var source: URL?
    private(set) var isCamera = false
    var naming = FileNaming()
    var filter = PhotoFilter() { didSet { updateMatches() } }
    /// Automatically skip photos whose files were already copied using this ledger.
    var onlyNew = true { didSet { guard oldValue != onlyNew else { return }; updateMatches() } }
    private(set) var skippedCopied = 0
    var progress: JobProgress? {
        get { activity.progress(for: .card) }
        set { activity[.card] = newValue }
    }
    var result: String?
    var copying = false
    var verifyHash = false
    var incremental = false
    var ejectAfterCopy = false
    private(set) var failedPhotos: [Photo] = []
    private(set) var failedCameraEntries: [CameraSession.Entry] = []
    private(set) var history: [CardRecord] = []
    private(set) var previousCopies: [CardRecord] = []
    private(set) var ejectableVolume: URL?
    private(set) var matches: [Photo] = []
    private(set) var cameraMatches: [CameraSession.Entry] = []
    var matchCount: Int { isCamera ? cameraMatches.count : matches.count }
    private(set) var bytes: Int64 = 0
    private(set) var cameras: Set<String> = []
    private(set) var lenses: Set<String> = []
    private(set) var days: Set<String> = []
    private(set) var cameraEntries: [CameraSession.Entry] = []
    @ObservationIgnored private var catalog = Catalog()
    @ObservationIgnored private var captures: [URL: PhotoFilter.Capture] = [:]
    @ObservationIgnored private var fileEntries: [URL: [(name: String, size: Int64)]] = [:]
    @ObservationIgnored private let ledgerFile: URL?
    @ObservationIgnored private var ledger: CardLedger
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var metadataTask: Task<Void, Never>?
    @ObservationIgnored private var cameraSession: CameraSession?
    @ObservationIgnored private var selectedCameraID: String?
    @ObservationIgnored private let cameraThumbnails: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 40 * 1024 * 1024
        return cache
    }()
    @ObservationIgnored private let historyURL: URL
    @ObservationIgnored private var sourceIdentity: String?
    @ObservationIgnored private var sourceSignature: String?
    @ObservationIgnored private var lastDestination: URL?
    @ObservationIgnored private var photoSequences: [URL: Int] = [:]

    @ObservationIgnored let activity: BackgroundActivity
    @ObservationIgnored private var cameraSequences: [String: Int] = [:]
    @ObservationIgnored var ejectAction: @MainActor (URL) async -> (success: Bool, message: String) = { url in
        await CardTransfer.systemEject(url)
    }

    init(ledgerFile: URL? = nil, historyURL: URL = CardHistoryStore.file,
         activity: BackgroundActivity? = nil) {
        self.activity = activity ?? BackgroundActivity()
        self.ledgerFile = ledgerFile
        ledger = ledgerFile.map { CardLedger.read(from: $0) } ?? CardLedger()
        self.historyURL = historyURL
        self.history = CardHistoryStore.load(from: historyURL)
    }

    var retryCount: Int { isCamera ? failedCameraEntries.count : failedPhotos.count }
    var canRetry: Bool { !copying && progress == nil && retryCount > 0 && lastDestination != nil }
    var canEject: Bool { ejectableVolume != nil && !isCamera }
    var duplicateNotice: String? {
        guard let last = previousCopies.first else { return nil }
        let date = last.date.formatted(date: .numeric, time: .shortened)
        return "此来源已拷贝过 \(previousCopies.count) 次。最近一次：\(date) → \(last.destination.path)（拷贝 \(last.completed) 张）"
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
                                         .volumeIsLocalKey, .volumeIsRootFileSystemKey, .volumeNameKey,
                                         .volumeUUIDStringKey]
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
                          kind: .volume, volume: url, cameraID: nil, volumeUUID: info.volumeUUIDString)
        }
    }

    private func ensureCamera() -> CameraSession {
        if let cameraSession { return cameraSession }
        let session = CameraSession()
        session.onDevicesChanged = { [weak self] devices in
            guard let self else { return }
            self.cameraDevices = devices.map {
                Device(id: "camera:\($0.id)", name: $0.name, kind: .camera, volume: nil, cameraID: $0.id)
            }
            self.noteDevices()
        }
        cameraSession = session
        return session
    }

    private func noteDevices() {
        guard devicesSeeded else { return }
        let current = devices
        let inserted = Self.newDevices(previous: knownDeviceIDs, current: current)
        knownDeviceIDs = Set(current.map(\.id))
        guard let device = inserted.first else { return }
        if device.kind == .camera, let until = cameraInitialUntil, ContinuousClock.now < until { return }
        onDeviceInserted?(device)
    }

    func refreshDevices() async {
        let session = ensureCamera()
        if cameraInitialUntil == nil {
            cameraInitialUntil = ContinuousClock.now + .seconds(2)
            session.start()
        }
        volumeDevices = await Self.mounted()
        guard !Task.isCancelled else { return }
        if !devicesSeeded {
            knownDeviceIDs = Set(devices.map(\.id))
            devicesSeeded = true
        } else {
            noteDevices()
        }
    }

    func finish() {
        work?.cancel()
        metadataTask?.cancel()
        cameraSession?.stop()
        cameraSession = nil
        cameraThumbnails.removeAllObjects()
    }

    var sourceHelp: String {
        if isCamera { return "USB 相机 · \(sourceLabel)" }
        return source?.path ?? "选择已挂载的设备、USB 相机或照片文件夹。"
    }

    func cameraThumbnail(for entry: CameraSession.Entry) async -> CGImage? {
        if let ready = cameraThumbnails.object(forKey: entry.id as NSString) { return ready }
        guard isCamera, let session = cameraSession else { return nil }
        let image = await session.thumbnail(for: entry.preview)
        if let image, !Task.isCancelled, isCamera {
            cameraThumbnails.setObject(image, forKey: entry.id as NSString, cost: image.bytesPerRow * image.height)
        }
        return image
    }

    func scan(_ device: Device) {
        switch device.kind {
        case .volume:
            if let url = device.volume {
                let identity = device.volumeUUID.map { "volume:\($0)" } ?? "volume:\(url.path)"
                scan(url, identity: identity, ejectable: url)
            }
        case .camera:
            if let id = device.cameraID { scanCamera(id, name: device.name) }
        }
    }

    func scan(_ url: URL) {
        scan(url, identity: "folder:\(url.standardizedFileURL.path)", ejectable: nil)
    }

    private func scan(_ url: URL, identity: String, ejectable: URL?) {
        guard !copying else { return }
        metadataTask?.cancel()
        if let old = selectedCameraID { cameraSession?.close(cameraID: old) }
        selectedCameraID = nil
        isCamera = false
        cameraEntries = []
        cameraMatches = []
        cameraThumbnails.removeAllObjects()
        failedPhotos = []
        failedCameraEntries = []
        previousCopies = []
        photoSequences = [:]
        cameraSequences = [:]
        lastDestination = nil
        ejectableVolume = ejectable
        sourceIdentity = identity
        sourceSignature = nil
        work?.cancel()
        source = url
        let name = url.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        sourceLabel = name.isEmpty ? "存储卡" : name
        result = nil
        catalog = Catalog()
        captures = [:]; fileEntries = [:]
        cameras = []; lenses = []; days = []
        filter = PhotoFilter()
        onlyNew = true
        skippedCopied = 0
        progress = JobProgress(title: "读取存储卡")
        work = Task {
            defer { if !Task.isCancelled { progress = nil; work = nil } }
            do {
                let index = try await BackgroundTask.run(priority: .utility) {
                    try Catalog.scan(url, recursive: true)
                }
                try Task.checkCancellation()
                let photos = index.photos
                let entries = await BackgroundTask.perform(priority: .utility) {
                    var map: [URL: [(name: String, size: Int64)]] = [:]
                    for photo in photos {
                        map[photo.id] = photo.files.compactMap { file in
                            let fresh = URL(filePath: file.path, directoryHint: .notDirectory)
                            guard let size = try? fresh.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
                            return (file.lastPathComponent, Int64(size))
                        }
                    }
                    return map
                }
                try Task.checkCancellation()
                fileEntries = entries
                for start in stride(from: 0, to: photos.count, by: 96) {
                    let end = min(start + 96, photos.count)
                    let files = photos[start..<end].map(\.preview)
                    progress = JobProgress(title: "读取拍摄信息", done: start, total: photos.count)
                    let batch = try await BackgroundTask.run(priority: .utility) { try RatingStore.readBatch(files) }
                    try Task.checkCancellation()
                    captures.merge(batch.captures) { _, new in new }
                    progress = JobProgress(title: "读取拍摄信息", done: end, total: photos.count)
                }
                let signature = await BackgroundTask.perform(priority: .utility) {
                    CardTransfer.signature(for: index)
                }
                try Task.checkCancellation()
                catalog = index
                sourceSignature = signature
                cameras = Set(captures.values.map(\.camera))
                lenses = Set(captures.values.map(\.lens))
                days = Set(captures.values.map(\.day))
                updateMatches()
                updateDuplicateMatches()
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
        failedPhotos = []
        failedCameraEntries = []
        previousCopies = []
        photoSequences = [:]
        cameraSequences = [:]
        lastDestination = nil
        ejectableVolume = nil
        sourceIdentity = "camera:\(cameraID)"
        sourceSignature = nil
        catalog = Catalog()
        captures = [:]; fileEntries = [:]
        cameraEntries = []; cameraMatches = []; matches = []
        cameraThumbnails.removeAllObjects()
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
                sourceSignature = Self.signature(for: entries)
                if entries.isEmpty {
                    updateDuplicateMatches()
                    result = "相机“\(name)”中没有可读取的照片。"
                    return
                }
                rebuildCameraOptions()
                updateMatches()
                updateDuplicateMatches()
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
            let all = filter.active ? catalog.photos.filter { filter.matches(captures[$0.id], stars: 0) } : catalog.photos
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

    private nonisolated static func signature(for catalog: Catalog) -> String? {
        guard !catalog.photos.isEmpty else { return nil }
        let photos = catalog.photos.sorted { $0.id.path < $1.id.path }
        var lines = ""
        for photo in photos {
            let names = photo.files.map { $0.lastPathComponent.lowercased() }.joined(separator: "+")
            let size = catalog.storage.sizes[photo.id] ?? 0
            lines += "\(names):\(size)\n"
        }
        return FileHash.digest(lines)
    }

    private static func signature(for entries: [CameraSession.Entry]) -> String? {
        guard !entries.isEmpty else { return nil }
        let lines = entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { entry in
                let names = entry.filenames.map { $0.lowercased() }.joined(separator: "+")
                return "\(names):\(entry.bytes)\n"
            }.joined()
        return FileHash.digest(lines)
    }

    private func updateDuplicateMatches() {
        guard let identity = sourceIdentity else { previousCopies = []; return }
        let signature = sourceSignature
        previousCopies = history.filter { record in
            guard !record.cancelled, record.completed > 0 || record.skipped > 0 else { return false }
            if record.sourceIdentity == identity { return true }
            if let signature, record.sourceSignature == signature { return true }
            return false
        }
    }

    private func appendRecord(_ record: CardRecord) {
        history = CardHistoryStore.appended(record, to: history)
        try? CardHistoryStore.save(history, to: historyURL)
        updateDuplicateMatches()
    }

    func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "拷贝到这里"
        FolderPanelMemory.configure(panel)
        if panel.runModal() == .OK, let folder = panel.url {
            FolderPanelMemory.remember(folder)
            copy(to: folder)
        }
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
        photoSequences = Dictionary(uniqueKeysWithValues: photos.enumerated().map { ($1.id, $0 + 1) })
        lastDestination = destination
        startCopy(photos, to: destination, isRetry: false)
    }

    func retryFailed() {
        guard !copying, progress == nil, let destination = lastDestination else { return }
        result = nil
        if isCamera {
            let entries = failedCameraEntries
            guard !entries.isEmpty else { return }
            startCameraCopy(entries, to: destination, isRetry: true)
        } else {
            let photos = failedPhotos
            guard !photos.isEmpty else { return }
            startCopy(photos, to: destination, isRetry: true)
        }
    }

    private func startCopy(_ photos: [Photo], to destination: URL, isRetry: Bool) {
        guard !photos.isEmpty else { return }
        let naming = naming
        let captures = captures
        let sequences = photoSequences
        let verify = verifyHash
        let skipExisting = incremental
        let identity = sourceIdentity ?? "folder:\(source?.path ?? "")"
        let signature = sourceSignature
        let sourcePath = source?.path ?? ""
        let sourceName = sourceLabel
        let removable = ejectableVolume
        let eject = ejectAfterCopy
        failedPhotos = []
        copying = true
        let title = isRetry ? "重试拷卡" : "拷卡"
        progress = JobProgress(title: title, total: photos.count)
        work = Task(priority: .utility) {
            let began = ProcessInfo.processInfo.systemUptime
            let report = await PhotoExporter.run(photos, format: .originals, destination: destination,
                                                 naming: naming, captures: captures,
                                                 verifyHash: verify, skipExisting: skipExisting,
                                                 sequences: sequences,
                                                 cardProgress: { completed, bytes in
                let elapsed = max(0.001, ProcessInfo.processInfo.systemUptime - began)
                let speed = Int64(Double(bytes) / elapsed).formatted(.byteCount(style: .file))
                let copiedSize = bytes.formatted(.byteCount(style: .file))
                self.progress = JobProgress(title: title, done: completed, total: photos.count,
                                            detail: "\(speed)/秒", progressText: "\(completed.formatted()) / \(photos.count.formatted()) 张 · \(copiedSize) · \(speed)/秒")
            })
            let duration = max(0.001, ProcessInfo.processInfo.systemUptime - began)
            if report.cancelled {
                for url in report.created { try? FileManager.default.removeItem(at: url) }
                result = "已取消，已清理本次写入的文件和临时目录。"
                failedPhotos = []
                appendRecord(CardRecord(id: UUID(), date: Date(), sourceName: sourceName, sourcePath: sourcePath,
                                        sourceIdentity: identity, sourceSignature: signature,
                                        destination: destination, total: photos.count, completed: 0, skipped: 0,
                                        skippedFiles: 0, failed: 0, files: 0, bytes: 0, duration: duration,
                                        hashVerified: verify, verifiedFiles: 0, ejected: false, cancelled: true,
                                        isRetry: isRetry, failureMessages: []))
            } else {
                failedPhotos = report.failedPhotos
                let average = Int64(Double(report.bytes) / duration).formatted(.byteCount(style: .file))
                var text = "拷卡结束，已拷贝 \(report.completed) 张（\(report.files) 个文件）"
                if report.skipped > 0 { text += "，跳过已存在 \(report.skipped) 张" }
                text += "，平均 \(average)/秒。"
                if verify {
                    text += "\n已校验 \(report.verified) 个文件 SHA-256。"
                }
                if !report.failures.isEmpty {
                    text = text + "\n\(report.failures.count) 张失败\n" + report.failures.prefix(3).joined(separator: "\n")
                }
                var ejected = false
                if report.failures.isEmpty, eject, let volume = removable {
                    let outcome = await ejectAction(volume)
                    if outcome.success {
                        ejected = true
                        ejectableVolume = nil
                        text += "\n已安全推出存储卡「\(sourceName)」。"
                        await refreshDevices()
                    } else {
                        text += "\n未能推出存储卡：\(outcome.message)"
                    }
                }
                text += "\n\(destination.path)"
                result = text
                appendRecord(CardRecord(id: UUID(), date: Date(), sourceName: sourceName, sourcePath: sourcePath,
                                        sourceIdentity: identity, sourceSignature: signature,
                                        destination: destination, total: photos.count, completed: report.completed,
                                        skipped: report.skipped, skippedFiles: report.skippedFiles,
                                        failed: report.failures.count, files: report.files, bytes: report.bytes,
                                        duration: duration, hashVerified: verify, verifiedFiles: report.verified,
                                        ejected: ejected, cancelled: false, isRetry: isRetry,
                                        failureMessages: Array(report.failures.prefix(20))))
            }
            progress = nil
            copying = false
            work = nil
            if !report.cancelled {
                let completedIDs = Set(report.completedIDs)
                var added: [CardLedger.Fingerprint] = []
                for photo in photos where completedIDs.contains(photo.id) {
                    added += fingerprints(for: photo, captures: captures)
                }
                if let warning = record(added) { result = ((result ?? "") + "\n" + warning) }
                if report.completed > 0 || report.skipped > 0 { onCopySuccess?(destination) }
            }
        }
    }

    func copyCamera(_ matches: [CameraSession.Entry], to destination: URL) {
        guard progress == nil, !copying, !matches.isEmpty else { return }
        let entries = matches
        cameraSequences = Dictionary(uniqueKeysWithValues: entries.enumerated().map { ($1.id, $0 + 1) })
        lastDestination = destination
        startCameraCopy(entries, to: destination, isRetry: false)
    }

    private func startCameraCopy(_ entries: [CameraSession.Entry], to destination: URL, isRetry: Bool) {
        guard !entries.isEmpty else { return }
        let session = ensureCamera()
        let sequences = cameraSequences
        let verify = verifyHash
        let skipExisting = incremental
        let identity = sourceIdentity ?? "camera"
        let signature = sourceSignature
        let sourceName = sourceLabel
        let planNaming = naming
        result = nil
        failedCameraEntries = []
        copying = true
        let title = isRetry ? "重试拷卡" : "拷卡"
        progress = JobProgress(title: title, total: entries.count)
        work = Task {
            let began = ProcessInfo.processInfo.systemUptime
            var completed = 0, skipped = 0, skippedFiles = 0, filesWritten = 0, verified = 0
            var copiedBytes: Int64 = 0
            var failures: [String] = []
            var failedEntries: [CameraSession.Entry] = []
            var createdFiles: [URL] = []
            var copiedFingerprints: [CardLedger.Fingerprint] = []
            var cancelled = false
            for (offset, entry) in entries.enumerated() {
                if Task.isCancelled { cancelled = true; break }
                let sequence = sequences[entry.id] ?? (offset + 1)
                do {
                    let outcome = try await copyCameraEntry(entry, session: session, to: destination,
                                                            sequence: sequence, naming: planNaming,
                                                            verifyHash: verify, skipExisting: skipExisting)
                    copiedBytes += outcome.bytes
                    createdFiles.append(contentsOf: outcome.files)
                    filesWritten += outcome.files.count
                    skippedFiles += outcome.skippedFiles
                    verified += outcome.verified
                    if outcome.files.isEmpty && outcome.skippedFiles > 0 {
                        skipped += 1
                    } else {
                        completed += 1
                        copiedFingerprints += fingerprints(for: entry)
                    }
                } catch is CancellationError {
                    cancelled = true; break
                } catch {
                    if Task.isCancelled { cancelled = true; break }
                    failures.append("\(entry.name) · \(error.localizedDescription)")
                    failedEntries.append(entry)
                }
                if Task.isCancelled { cancelled = true; break }
                let elapsed = max(0.001, ProcessInfo.processInfo.systemUptime - began)
                let speed = Int64(Double(copiedBytes) / elapsed).formatted(.byteCount(style: .file))
                let copiedSize = copiedBytes.formatted(.byteCount(style: .file))
                progress = JobProgress(title: title, done: offset + 1, total: entries.count,
                                       detail: "\(speed)/秒", progressText: "\((offset + 1).formatted()) / \(entries.count.formatted()) 张 · \(copiedSize) · \(speed)/秒")
            }
            if Task.isCancelled { cancelled = true }
            let duration = max(0.001, ProcessInfo.processInfo.systemUptime - began)
            if cancelled {
                for url in createdFiles { try? FileManager.default.removeItem(at: url) }
                result = "已取消，已清理本次写入的文件和临时目录。"
                failedCameraEntries = []
                appendRecord(CardRecord(id: UUID(), date: Date(), sourceName: sourceName, sourcePath: "",
                                        sourceIdentity: identity, sourceSignature: signature,
                                        destination: destination, total: entries.count, completed: 0, skipped: 0,
                                        skippedFiles: 0, failed: 0, files: 0, bytes: 0, duration: duration,
                                        hashVerified: verify, verifiedFiles: 0, ejected: false, cancelled: true,
                                        isRetry: isRetry, failureMessages: []))
            } else {
                failedCameraEntries = failedEntries
                let average = Int64(Double(copiedBytes) / duration).formatted(.byteCount(style: .file))
                var text = "拷卡结束，已拷贝 \(completed) 张（\(filesWritten) 个文件）"
                if skipped > 0 { text += "，跳过已存在 \(skipped) 张" }
                text += "，平均 \(average)/秒。"
                if verify {
                    text += "\n已校验 \(verified) 个文件 SHA-256。"
                }
                if !failures.isEmpty {
                    text = text + "\n\(failures.count) 张失败\n" + failures.prefix(3).joined(separator: "\n")
                }
                text += "\n\(destination.path)"
                result = text
                appendRecord(CardRecord(id: UUID(), date: Date(), sourceName: sourceName, sourcePath: "",
                                        sourceIdentity: identity, sourceSignature: signature,
                                        destination: destination, total: entries.count, completed: completed,
                                        skipped: skipped, skippedFiles: skippedFiles, failed: failures.count,
                                        files: filesWritten, bytes: copiedBytes, duration: duration,
                                        hashVerified: verify, verifiedFiles: verified, ejected: false,
                                        cancelled: false, isRetry: isRetry,
                                        failureMessages: Array(failures.prefix(20))))
            }
            progress = nil
            copying = false
            work = nil
            if !cancelled {
                if completed > 0, let warning = record(copiedFingerprints) {
                    result = ((result ?? "") + "\n" + warning)
                }
                if completed > 0 || skipped > 0 { onCopySuccess?(destination) }
            }
        }
    }

    private func copyCameraEntry(_ entry: CameraSession.Entry, session: CameraSession, to folder: URL,
                                 sequence: Int, naming: FileNaming, verifyHash: Bool,
                                 skipExisting: Bool) async throws -> CameraOutcome {
        let fm = FileManager.default
        let names = entry.filenames
        guard !names.isEmpty, names.count == entry.files.count else { throw FileIssue("没有可下载的文件。") }
        let sizes = entry.files.map { Int64($0.fileSize) }
        let originalStem = URL(filePath: names[0]).deletingPathExtension().lastPathComponent
        let stem = naming.enabled
            ? naming.stem(original: originalStem, metadata: .init(capture: entry.capture), sequence: sequence)
            : originalStem
        func targets(_ suffix: Int) -> [URL] {
            let base = suffix == 1 ? stem : "\(stem) (\(suffix))"
            return names.map { name in
                let ext = URL(filePath: name).pathExtension
                return folder.appending(path: ext.isEmpty ? base : "\(base).\(ext)", directoryHint: .notDirectory)
            }
        }
        let baseTargets = targets(1)
        let baseExists = baseTargets.map { fm.fileExists(atPath: $0.path) }
        var tryIncremental = false
        if skipExisting && baseExists.contains(true) {
            var sameSizes = true
            for i in baseExists.indices where baseExists[i] {
                let existing = Int64((try? baseTargets[i].resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1)
                if existing != sizes[i] { sameSizes = false; break }
            }
            tryIncremental = sameSizes
        }
        if tryIncremental {
            let skipIndices = Set(baseExists.indices.filter { baseExists[$0] })
            let attempt = try await stageCameraEntry(entry, session: session, to: folder, names: names,
                                                     sizes: sizes, targets: baseTargets,
                                                     skipIndices: skipIndices, verifyHash: verifyHash)
            if !attempt.hashConflict { return attempt.outcome }
        }
        var suffix = 1
        if baseExists.contains(true) {
            suffix = 2
            while targets(suffix).contains(where: { fm.fileExists(atPath: $0.path) }) { suffix += 1 }
        }
        let targetList = targets(suffix)
        let attempt = try await stageCameraEntry(entry, session: session, to: folder, names: names,
                                                 sizes: sizes, targets: targetList,
                                                 skipIndices: [], verifyHash: verifyHash)
        return attempt.outcome
    }

    private func stageCameraEntry(_ entry: CameraSession.Entry, session: CameraSession, to folder: URL,
                                  names: [String], sizes: [Int64], targets: [URL], skipIndices: Set<Int>,
                                  verifyHash: Bool) async throws -> (outcome: CameraOutcome, hashConflict: Bool) {
        let fm = FileManager.default
        let staging = folder.appending(path: ".SwiftCull-camera-\(UUID())", directoryHint: .isDirectory)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        var outcome = CameraOutcome()
        var staged: [(temp: URL, target: URL, name: String, hash: String?)] = []
        for (index, file) in entry.files.enumerated() {
            try Task.checkCancellation()
            let name = names[index]
            if skipIndices.contains(index) {
                if verifyHash {
                    let downloaded = try await download(file, name: name, to: staging, session: session, expected: sizes[index])
                    let sourceHash = try FileHash.sha256(downloaded)
                    let targetURL = targets[index]
                    guard (try? FileIssue.checkFile(targetURL)) != nil else {
                        throw FileIssue("目标文件不可用：\(targetURL.lastPathComponent)")
                    }
                    let targetHash = try FileHash.sha256(targetURL)
                    if sourceHash != targetHash { return (outcome, true) }
                    outcome.verified += 1
                    try? fm.removeItem(at: downloaded)
                }
                outcome.skippedFiles += 1
                continue
            }
            let downloaded = try await download(file, name: name, to: staging, session: session, expected: sizes[index])
            var hash: String?
            if verifyHash { hash = try FileHash.sha256(downloaded) }
            outcome.bytes += sizes[index]
            staged.append((downloaded, targets[index], name, hash))
        }
        if Task.isCancelled { throw CancellationError() }
        if staged.isEmpty { return (outcome, false) }
        var committed: [URL] = []
        do {
            for item in staged {
                try Task.checkCancellation()
                try fm.moveItem(at: item.temp, to: item.target)
                committed.append(item.target)
                if let expected = item.hash {
                    let destHash = try FileHash.sha256(item.target)
                    guard destHash == expected else {
                        throw FileIssue("\(item.name) 哈希校验失败。")
                    }
                    outcome.verified += 1
                }
            }
        } catch {
            for target in committed { try? fm.removeItem(at: target) }
            throw error
        }
        outcome.files = committed
        return (outcome, false)
    }

    private func download(_ file: ICCameraFile, name: String, to staging: URL, session: CameraSession,
                          expected: Int64) async throws -> URL {
        let outcome = await session.download(file, to: staging, as: name)
        if Task.isCancelled { throw CancellationError() }
        if let error = outcome.error { throw FileIssue("\(name)：\(error)") }
        let saved = outcome.filename.map { URL(filePath: $0).lastPathComponent } ?? name
        let downloaded = staging.appending(path: saved)
        guard FileManager.default.fileExists(atPath: downloaded.path) else {
            throw FileIssue("\(name) 未生成文件。")
        }
        let actual = Int64(try downloaded.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        guard actual == expected else { throw FileIssue("\(name) 大小校验失败。") }
        return downloaded
    }

    private nonisolated static func systemEject(_ volume: URL) async -> (success: Bool, message: String) {
        await BackgroundTask.perform(priority: .utility) {
            let task = Process()
            task.executableURL = URL(filePath: "/usr/sbin/diskutil")
            task.arguments = ["eject", volume.path]
            let pipe = Pipe()
            task.standardOutput = pipe
            task.standardError = pipe
            do {
                try task.run()
            } catch {
                return (false, error.localizedDescription)
            }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            if task.terminationStatus == 0 { return (true, "") }
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return (false, text.isEmpty ? "退出码 \(task.terminationStatus)" : text)
        }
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
