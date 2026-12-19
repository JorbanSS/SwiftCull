import Foundation

struct DiskUsage: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let mountPath: String
    let totalBytes: Int64
    let availableBytes: Int64
    let isRoot: Bool
    let isRemovable: Bool

    var usedBytes: Int64 { max(0, totalBytes - availableBytes) }

    var usedFraction: Double {
        totalBytes > 0 ? min(1, max(0, Double(usedBytes) / Double(totalBytes))) : 0
    }

    var availableFraction: Double {
        totalBytes > 0 ? min(1, max(0, Double(availableBytes) / Double(totalBytes))) : 0
    }

    var usedPercentText: String {
        "\(Int((usedFraction * 100).rounded()))%"
    }
}

enum AppStoragePart: String, CaseIterable, Identifiable, Sendable {
    case thumbnails
    case previews
    case searchIndex
    case metadataCache
    case model
    case database
    case backups
    case settings
    case otherCache

    var id: String { rawValue }

    var title: String {
        switch self {
        case .thumbnails: "缩略图缓存"
        case .previews: "预览缓存"
        case .searchIndex: "搜索索引"
        case .metadataCache: "元数据缓存"
        case .model: "AI 模型"
        case .database: "图库数据库"
        case .backups: "数据库备份"
        case .settings: "设置与记录"
        case .otherCache: "其他缓存"
        }
    }

    var detail: String {
        switch self {
        case .thumbnails: "网格浏览使用的缩略图，可重新生成"
        case .previews: "预览与快筛使用的大图缓存，可重新生成"
        case .searchIndex: "场景标签、OCR 文字、视觉特征与 AI 语义向量"
        case .metadataCache: "拍摄参数、拍摄时间与位置的本地缓存"
        case .model: "SigLIP 2 与 SFace 本地模型文件，可在 AI 设置中管理"
        case .database: "编辑、收藏夹与浏览位置（Edits.sqlite）"
        case .backups: "每天首次启动自动备份，保留最近 3 份"
        case .settings: "拷卡记录、账本、轨迹、水印与同步记录"
        case .otherCache: "缓存目录中的其他文件"
        }
    }

    var isClearable: Bool {
        switch self {
        case .thumbnails, .previews, .searchIndex: true
        default: false
        }
    }
}

struct AppStorageComponent: Identifiable, Equatable, Sendable {
    let part: AppStoragePart
    let bytes: Int64
    let fileCount: Int

    var id: String { part.rawValue }
}

struct AppStorageSnapshot: Equatable, Sendable {
    static let empty = AppStorageSnapshot(components: [])

    let components: [AppStorageComponent]

    var totalBytes: Int64 {
        components.reduce(Int64(0)) { $0 + $1.bytes }
    }

    var totalFiles: Int {
        components.reduce(0) { $0 + $1.fileCount }
    }

    func component(_ part: AppStoragePart) -> AppStorageComponent? {
        components.first { $0.part == part }
    }

    func bytes(_ part: AppStoragePart) -> Int64 {
        component(part)?.bytes ?? 0
    }
}

struct StorageLocations: Sendable {
    let cacheRoot: URL
    let searchRoot: URL
    let supportDirectory: URL
    let databaseFile: URL
    let modelsDirectory: URL
}

enum StorageMonitor {
    /// Mounted local disks, including external volumes and storage cards.
    static func disks() -> [DiskUsage] {
        let keys: Set<URLResourceKey> = [
            .volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey, .volumeIsLocalKey,
            .volumeIsRemovableKey, .volumeIsRootFileSystemKey, .volumeUUIDStringKey
        ]
        let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes]) ?? []
        var seen = Set<String>()
        var result: [DiskUsage] = []
        for url in urls {
            try? Task.checkCancellation()
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.volumeIsLocal != false,
                  let totalValue = values.volumeTotalCapacity else { continue }
            let total = Int64(totalValue)
            guard total > 0 else { continue }
            let regular = Int64(values.volumeAvailableCapacity ?? 0)
            let important = values.volumeAvailableCapacityForImportantUsage ?? 0
            let available = min(total, max(0, important > 0 ? important : regular))
            let id = values.volumeUUIDString ?? PhotoPath.canonical(url)
            guard seen.insert(id).inserted else { continue }
            let name = values.volumeName ?? url.lastPathComponent
            result.append(DiskUsage(
                id: id,
                name: name,
                mountPath: url.path,
                totalBytes: total,
                availableBytes: available,
                isRoot: values.volumeIsRootFileSystem == true,
                isRemovable: values.volumeIsRemovable == true))
        }
        return result.sorted { left, right in
            if left.isRoot != right.isRoot { return left.isRoot }
            let order = left.name.localizedStandardCompare(right.name)
            if order != .orderedSame { return order == .orderedAscending }
            return left.mountPath < right.mountPath
        }
    }

    /// Sizes every SwiftCull-owned store without double counting. Imported photo
    /// originals are intentionally excluded because SwiftCull does not own them.
    static func appStorage(_ locations: StorageLocations) -> AppStorageSnapshot {
        let cacheRoot = locations.cacheRoot
        let thumbnailsDirectory = cacheRoot.appending(path: DiskCache.Kind.thumbnails.rawValue,
                                                       directoryHint: .isDirectory)
        let previewsDirectory = cacheRoot.appending(path: DiskCache.Kind.previews.rawValue,
                                                     directoryHint: .isDirectory)
        let metadataDirectory = cacheRoot.appending(path: "Metadata", directoryHint: .isDirectory)
        let backupsDirectory = WorkspaceBackup.directory(for: locations.databaseFile)
        let databaseFiles = [
            locations.databaseFile,
            locations.databaseFile.deletingLastPathComponent()
                .appending(path: locations.databaseFile.lastPathComponent + "-wal", directoryHint: .notDirectory),
            locations.databaseFile.deletingLastPathComponent()
                .appending(path: locations.databaseFile.lastPathComponent + "-shm", directoryHint: .notDirectory)
        ]

        let thumbnails = measure(thumbnailsDirectory)
        let previews = measure(previewsDirectory)
        let search = measure(locations.searchRoot)
        let metadata = measure(metadataDirectory)
        let model = measure(locations.modelsDirectory)
        let database = databaseFiles.reduce(into: Measurement()) { result, file in
            let value = measureFile(file)
            result.bytes += value.bytes
            result.files += value.files
        }
        let backups = measure(backupsDirectory)
        let settings = measureDirectory(
            locations.supportDirectory,
            excluding: [locations.modelsDirectory] + databaseFiles + [backupsDirectory])
        let otherCache = measureDirectory(
            cacheRoot,
            excluding: [thumbnailsDirectory, previewsDirectory, metadataDirectory, locations.searchRoot])

        let values: [AppStoragePart: Measurement] = [
            .thumbnails: thumbnails,
            .previews: previews,
            .searchIndex: search,
            .metadataCache: metadata,
            .model: model,
            .database: database,
            .backups: backups,
            .settings: settings,
            .otherCache: otherCache
        ]
        let components = AppStoragePart.allCases.map { part in
            let value = values[part] ?? Measurement()
            return AppStorageComponent(part: part, bytes: value.bytes, fileCount: value.files)
        }
        return AppStorageSnapshot(components: components)
    }

    /// Distributes SwiftCull's overall footprint across mounted disks so each
    /// disk bar can show how much of its used capacity belongs to SwiftCull.
    static func appFootprint(snapshot: AppStorageSnapshot, locations: StorageLocations,
                             disks: [DiskUsage]) -> [String: Int64] {
        var result: [String: Int64] = [:]
        func add(_ bytes: Int64, at url: URL) {
            guard bytes > 0, let disk = disk(containing: url, in: disks) else { return }
            result[disk.id, default: 0] += bytes
        }
        add(snapshot.bytes(.thumbnails) + snapshot.bytes(.previews)
            + snapshot.bytes(.metadataCache) + snapshot.bytes(.otherCache),
            at: locations.cacheRoot)
        add(snapshot.bytes(.searchIndex), at: locations.searchRoot)
        add(snapshot.bytes(.model), at: locations.modelsDirectory)
        add(snapshot.bytes(.database) + snapshot.bytes(.backups) + snapshot.bytes(.settings),
            at: locations.supportDirectory)
        return result
    }

    private static func disk(containing url: URL, in disks: [DiskUsage]) -> DiskUsage? {
        let path = PhotoPath.canonical(url)
        return disks.filter { disk in
            let mount = PhotoPath.canonical(disk.mountPath)
            if mount == "/" { return path.hasPrefix("/") }
            return path == mount || path.hasPrefix(mount + "/")
        }.max { $0.mountPath.count < $1.mountPath.count }
    }

    private struct Measurement {
        var bytes: Int64 = 0
        var files: Int = 0
    }

    private static func measureFile(_ url: URL) -> Measurement {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true else { return Measurement() }
        return Measurement(bytes: Int64(values.fileSize ?? 0), files: 1)
    }

    private static func measure(_ url: URL) -> Measurement {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return Measurement()
        }
        if !isDirectory.boolValue { return measureFile(url) }
        return measureDirectory(url, excluding: [])
    }

    private static func measureDirectory(_ url: URL, excluding excluded: [URL]) -> Measurement {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return Measurement()
        }
        let blocked = excluded.map { PhotoPath.canonical($0) }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]
        guard let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: Array(keys),
                                             options: [.skipsHiddenFiles]) else { return Measurement() }
        var result = Measurement()
        for case let child as URL in enumerator {
            if Task.isCancelled { break }
            let path = PhotoPath.canonical(child)
            if blocked.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
                enumerator.skipDescendants()
                continue
            }
            guard let values = try? child.resourceValues(forKeys: keys),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true else { continue }
            result.bytes += Int64(values.fileSize ?? 0)
            result.files += 1
        }
        return result
    }
}
