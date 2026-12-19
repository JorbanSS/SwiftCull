import Foundation

struct DuplicateFileGroup: Identifiable, Equatable, Sendable {
    let sha256: String
    let byteCount: Int64
    let files: [URL]

    var id: String { sha256 }

    var reclaimableBytes: Int64 {
        Int64(max(0, files.count - 1)) * byteCount
    }
}

struct DuplicateScanResult: Equatable, Sendable {
    static let empty = DuplicateScanResult(groups: [], scannedFiles: 0, hashedFiles: 0)

    let groups: [DuplicateFileGroup]
    /// Unique files in the scanned set.
    let scannedFiles: Int
    /// Files that shared a size with another file and were hashed.
    let hashedFiles: Int

    var duplicateFileCount: Int {
        groups.reduce(0) { $0 + $1.files.count - 1 }
    }

    var reclaimableBytes: Int64 {
        groups.reduce(0) { $0 + $1.reclaimableBytes }
    }
}

enum DuplicateScanner {
    /// Finds byte-identical files. Files are first bucketed by exact byte size so
    /// only same-size candidates are read, then every candidate is confirmed by
    /// streaming SHA-256. Unreadable files are ignored.
    static func scan(files: [URL],
                     progress: @Sendable (Int, Int, String) -> Void = { _, _, _ in }) throws -> DuplicateScanResult {
        var unique: [String: URL] = [:]
        unique.reserveCapacity(files.count)
        for file in files {
            let key = PhotoPath.canonical(file)
            if unique[key] == nil { unique[key] = file }
        }
        let ordered = unique.values.sorted {
            $0.path.localizedStandardCompare($1.path) == .orderedAscending
        }

        var buckets: [Int64: [(url: URL, size: Int64)]] = [:]
        for file in ordered {
            try Task.checkCancellation()
            guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize else { continue }
            buckets[Int64(size), default: []].append((file, Int64(size)))
        }

        let candidates = buckets.values
            .filter { $0.count >= 2 }
            .flatMap { $0 }
            .sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
        let total = candidates.count
        guard total > 0 else {
            return DuplicateScanResult(groups: [], scannedFiles: ordered.count, hashedFiles: 0)
        }
        progress(0, total, "已按文件大小筛出 \(total) 个候选文件，正在计算 SHA-256")

        struct HashedFile {
            let url: URL
            let size: Int64
        }
        var byHash: [String: [HashedFile]] = [:]
        var done = 0
        for entry in candidates {
            try Task.checkCancellation()
            let hash: String
            do {
                hash = try FileHash.sha256(entry.url)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                done += 1
                if done.isMultiple(of: 8) || done == total {
                    progress(done, total, "正在计算 SHA-256（\(done) / \(total)）")
                }
                continue
            }
            byHash[hash, default: []].append(HashedFile(url: entry.url, size: entry.size))
            done += 1
            if done.isMultiple(of: 8) || done == total {
                progress(done, total, "正在计算 SHA-256（\(done) / \(total)）")
            }
        }
        try Task.checkCancellation()

        var groups: [DuplicateFileGroup] = []
        for (hash, entries) in byHash where entries.count >= 2 {
            let files = entries.map(\.url).sorted {
                $0.path.localizedStandardCompare($1.path) == .orderedAscending
            }
            groups.append(DuplicateFileGroup(sha256: hash, byteCount: entries[0].size, files: files))
        }
        groups.sort { left, right in
            if left.reclaimableBytes != right.reclaimableBytes {
                return left.reclaimableBytes > right.reclaimableBytes
            }
            return (left.files.first?.path ?? "").localizedStandardCompare(right.files.first?.path ?? "") == .orderedAscending
        }
        progress(total, total, groups.isEmpty ? "未发现重复照片" : "发现 \(groups.count) 组重复照片")
        return DuplicateScanResult(groups: groups, scannedFiles: ordered.count, hashedFiles: total)
    }
}
