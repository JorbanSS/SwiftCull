import Foundation

/// Copies a folder tree into the backup destination. Files already recorded in the manifest
/// with the same size and modification time (and still present in the destination) are skipped.
/// The source folder is never modified; files removed from the source stay in the backup.
enum BackupEngine {
    struct Outcome: Sendable {
        var copied = 0
        var skipped = 0
        var bytes: Int64 = 0
        var total = 0
        var cancelled = false
        var failures: [String] = []
        var manifest: [String: BackupFileStamp] = [:]
    }

    struct SourceFile: Sendable {
        let relative: String
        let url: URL
        let stamp: BackupFileStamp
    }

    /// Destination directory for a folder, disambiguating equal folder names with a stable suffix.
    static func folderDirectory(folder: URL, root: URL, records: [String: FolderBackupRecord]) -> URL {
        let photos = DataBackup.photosDirectory(root: root)
        let folderKey = folder.path
        let name = folder.lastPathComponent.isEmpty ? "根目录" : folder.lastPathComponent
        let candidate = photos.appending(path: name, directoryHint: .isDirectory)
        let taken = records.contains { key, record in
            key != folderKey && record.photosDirectory == candidate.path
        }
        guard taken else { return candidate }
        let suffix = stableHash(folderKey)
        return photos.appending(path: "\(name)-\(suffix)", directoryHint: .isDirectory)
    }

    static func stableHash(_ value: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16).suffix(6).description
    }

    struct Enumeration {
        var files: [SourceFile] = []
        var failures: [String] = []
    }

    /// Lists regular files under the folder, skipping hidden files and any backup destination
    /// nested inside the folder.
    static func enumerate(folder: URL, skipping destination: URL?) -> Enumeration {
        let fm = FileManager.default
        let source = folder.standardizedFileURL
        let prefix = source.path.hasSuffix("/") ? source.path : source.path + "/"
        let skipPath = destination?.standardizedFileURL.path
        var result = Enumeration()
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey,
                                      .fileSizeKey, .contentModificationDateKey]
        guard let enumerator = fm.enumerator(at: source, includingPropertiesForKeys: keys,
                                             options: [.skipsHiddenFiles],
                                             errorHandler: { url, error in
            result.failures.append("无法读取 \(url.lastPathComponent)：\(error.localizedDescription)")
            return true
        }) else {
            result.failures.append("无法读取文件夹 \(source.lastPathComponent)。")
            return result
        }
        for case let url as URL in enumerator {
            if Task.isCancelled { break }
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true {
                if let skipPath, url.standardizedFileURL.path == skipPath {
                    enumerator.skipDescendants()
                }
                continue
            }
            guard values?.isRegularFile == true, values?.isSymbolicLink != true,
                  let size = values?.fileSize, let modified = values?.contentModificationDate else { continue }
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(prefix) else { continue }
            let relative = String(path.dropFirst(prefix.count))
            guard !relative.isEmpty else { continue }
            result.files.append(SourceFile(relative: relative, url: url,
                                           stamp: BackupFileStamp.stamp(size: Int64(size), modified: modified)))
        }
        result.files.sort { $0.relative.localizedStandardCompare($1.relative) == .orderedAscending }
        return result
    }

    private static func remoteMatches(_ target: URL, stamp: BackupFileStamp) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: target.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = (attributes[.size] as? NSNumber)?.int64Value else {
            return false
        }
        return size == stamp.size
    }

    /// Counts files that are new, changed, missing from the backup or changed on disk.
    static func pendingChanges(folder: URL, destination: URL, manifest: [String: BackupFileStamp]) -> Int {
        let enumeration = enumerate(folder: folder, skipping: destination)
        var pending = 0
        for file in enumeration.files where manifest[file.relative] != file.stamp {
            pending += 1
        }
        for file in enumeration.files where manifest[file.relative] == file.stamp {
            let target = destination.appending(path: file.relative)
            if !remoteMatches(target, stamp: file.stamp) { pending += 1 }
        }
        return pending + enumeration.failures.count
    }

    @concurrent
    static func run(folder: URL, destination: URL,
                    manifest: [String: BackupFileStamp],
                    progress: @escaping @MainActor @Sendable (Int, Int) -> Void) async -> Outcome {
        let fm = FileManager.default
        let source = folder.standardizedFileURL
        let destRoot = destination.standardizedFileURL
        var outcome = Outcome(manifest: manifest)
        outcome.failures = []
        do {
            try fm.createDirectory(at: destRoot, withIntermediateDirectories: true)
        } catch {
            outcome.failures.append("无法创建备份文件夹 \(destRoot.path)：\(error.localizedDescription)")
            return outcome
        }

        let enumeration = enumerate(folder: source, skipping: destRoot)
        let files = enumeration.files
        outcome.failures = enumeration.failures
        outcome.total = files.count
        if Task.isCancelled {
            outcome.cancelled = true
            return outcome
        }

        var pending: [SourceFile] = []
        var needed: Int64 = 0
        for file in files {
            if Task.isCancelled {
                outcome.cancelled = true
                break
            }
            if manifest[file.relative] == file.stamp,
               remoteMatches(destRoot.appending(path: file.relative), stamp: file.stamp) {
                continue
            }
            pending.append(file)
            needed += file.stamp.size
        }
        if outcome.cancelled { return outcome }

        if needed > 0,
           let values = try? destRoot.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let available = values.volumeAvailableCapacityForImportantUsage, available > 0,
           needed > available {
            let need = needed.formatted(.byteCount(style: .file))
            let free = available.formatted(.byteCount(style: .file))
            outcome.failures.append("备份位置空间不足：需要 \(need)，可用 \(free)。")
            return outcome
        }

        let pendingPaths = Set(pending.map(\.relative))
        let clock = ContinuousClock()
        var lastReport = clock.now
        var done = 0
        for file in files {
            if Task.isCancelled {
                outcome.cancelled = true
                break
            }
            done += 1
            if pendingPaths.contains(file.relative) {
                do {
                    let target = destRoot.appending(path: file.relative)
                    try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    let temp = target.deletingLastPathComponent()
                        .appending(path: ".swiftcull-part-\(UUID().uuidString)")
                    do {
                        try fm.copyItem(at: file.url, to: temp)
                        let copiedSize = (try fm.attributesOfItem(atPath: temp.path)[.size] as? NSNumber)?.int64Value ?? -1
                        guard copiedSize == file.stamp.size else {
                            throw FileIssue("复制大小与原文件不一致。")
                        }
                        if fm.fileExists(atPath: target.path) {
                            try fm.removeItem(at: target)
                        }
                        try fm.moveItem(at: temp, to: target)
                    } catch {
                        try? fm.removeItem(at: temp)
                        throw error
                    }
                    outcome.manifest[file.relative] = file.stamp
                    outcome.copied += 1
                    outcome.bytes += file.stamp.size
                } catch {
                    outcome.manifest.removeValue(forKey: file.relative)
                    outcome.failures.append("\(file.relative)：\(error.localizedDescription)")
                }
            } else {
                outcome.skipped += 1
            }
            if clock.now - lastReport >= .milliseconds(180) || done == files.count {
                lastReport = clock.now
                await progress(done, outcome.total)
            }
        }
        return outcome
    }
}
