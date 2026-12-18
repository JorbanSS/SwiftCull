import Foundation

// Keep each group on its original volume, including when the source is an external drive.
enum RecycleBin {
    static let name = ".SwiftCull-Trash"
    private static var fm: FileManager { .default }

    static func contents(of bin: URL) throws -> [Photo] {
        try validateFolder(bin)
        var result: [Photo] = []
        for folder in try fm.contentsOfDirectory(at: bin, includingPropertiesForKeys: nil) {
            guard validEntry(folder) else { continue }
            try validateFolder(folder)
            let urls = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            for url in urls { try FileIssue.checkFile(url) }
            result += Photo.grouped(urls)
        }
        return result
    }

    private static func validateFolder(_ folder: URL) throws {
        let info = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard info.isDirectory == true, info.isSymbolicLink != true else {
            throw FileIssue("无法使用回收站目录 \(folder.path)")
        }
    }

    private static func validEntry(_ folder: URL) -> Bool {
        folder.deletingLastPathComponent().lastPathComponent == name &&
        UUID(uuidString: String(folder.lastPathComponent.suffix(36))) != nil
    }

    /// A move into our bin preserves the inode, size and modification time. Keep the original
    /// path component of cache keys too, without changing how files are opened or validated.
    static func cachePath(for url: URL) -> String {
        let path = url.path
        guard path.contains("/\(name)/") else { return path }
        let folder = url.deletingLastPathComponent()
        guard validEntry(folder) else { return path }
        return folder.deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: url.lastPathComponent, directoryHint: .notDirectory).path
    }

    static func discard(_ photo: Photo) throws -> Photo {
        let bin = photo.preview.deletingLastPathComponent().appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try validateFolder(bin)
        let timestamp = Int64(Date.now.timeIntervalSince1970 * 1000)
        let folder = bin.appending(path: "\(timestamp)-\(UUID())", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        do { return try move(photo, to: folder) }
        catch {
            _ = rmdir(folder.path)
            throw error
        }
    }

    /// Move only the RAW companion to the bin; the JPEG stays in its folder.
    static func discardRAW(_ photo: Photo) throws -> (remaining: Photo, discarded: Photo)? {
        guard let raw = photo.raw else { return nil }
        try FileIssue.checkFile(raw)
        let bin = raw.deletingLastPathComponent().appending(path: name, directoryHint: .isDirectory)
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try validateFolder(bin)
        let timestamp = Int64(Date.now.timeIntervalSince1970 * 1000)
        let folder = bin.appending(path: "\(timestamp)-\(UUID())", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let target = folder.appending(path: raw.lastPathComponent, directoryHint: .notDirectory)
        do {
            try fm.moveItem(at: raw, to: target)
        } catch {
            _ = rmdir(folder.path)
            throw error
        }
        return (Photo(preview: photo.preview), Photo(preview: target))
    }

    static func restore(_ photo: Photo) throws -> Photo {
        let folder = photo.preview.deletingLastPathComponent()
        guard validEntry(folder) else { throw FileIssue("回收站路径无效。") }
        try validateFolder(folder.deletingLastPathComponent())
        try validateFolder(folder)
        let restored = try move(photo, to: folder.deletingLastPathComponent().deletingLastPathComponent())
        _ = rmdir(folder.path) // Only remove an empty group.
        return restored
    }

    private static func sidecarURL(for photo: Photo) -> URL? {
        SidecarStore.existingURL(for: photo.raw ?? photo.preview)
    }

    @discardableResult
    static func delete(_ photo: Photo) throws -> [URL] {
        let folder = photo.preview.deletingLastPathComponent()
        guard validEntry(folder) else { throw FileIssue("回收站路径无效。") }
        try validateFolder(folder.deletingLastPathComponent())
        try validateFolder(folder)
        var all = photo.files
        if let sidecar = sidecarURL(for: photo) { all.append(sidecar) }
        for file in all {
            guard file.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL else {
                throw FileIssue("回收站中的文件分组无效。")
            }
        }
        // Deleting from the in-app bin hands the files to the macOS system Trash,
        // so the last step stays recoverable in Finder.
        var trashed: [URL] = []
        for file in all where fm.fileExists(atPath: file.path) {
            try FileIssue.checkFile(file)
            var resulting: NSURL?
            try fm.trashItem(at: file, resultingItemURL: &resulting)
            if let resulting = resulting as URL? { trashed.append(resulting) }
        }
        _ = rmdir(folder.path) // Only remove an empty group.
        return trashed
    }

    private static func move(_ photo: Photo, to folder: URL) throws -> Photo {
        var sources = photo.files
        if let sidecar = sidecarURL(for: photo) { sources.append(sidecar) }
        let targets = sources.map { folder.appending(path: $0.lastPathComponent, directoryHint: .notDirectory) }
        for url in sources { try FileIssue.checkFile(url) }
        for url in targets where fm.fileExists(atPath: url.path) {
            throw FileIssue("已有同名文件，未覆盖 \(url.lastPathComponent)。请先在访达中改名。")
        }
        var moved: [(URL, URL)] = []
        do {
            for (source, target) in zip(sources, targets) {
                try fm.moveItem(at: source, to: target)
                moved.append((source, target))
            }
        } catch {
            for (source, target) in moved.reversed() {
                do { try fm.moveItem(at: target, to: source) }
                catch { throw FileIssue("无法回滚移动，请检查 \(target.path) 和 \(source.path)") }
            }
            throw error
        }
        return Photo(preview: targets[0], raw: targets.count >= 2 && !Photo.rawTypes.contains(targets[1].pathExtension.lowercased()) ? nil
            : (photo.raw == nil ? nil : targets[1]))
    }
}
