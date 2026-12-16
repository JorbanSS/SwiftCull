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

    static func restore(_ photo: Photo) throws -> Photo {
        let folder = photo.preview.deletingLastPathComponent()
        guard validEntry(folder) else { throw FileIssue("回收站路径无效。") }
        try validateFolder(folder.deletingLastPathComponent())
        try validateFolder(folder)
        let restored = try move(photo, to: folder.deletingLastPathComponent().deletingLastPathComponent())
        _ = rmdir(folder.path) // Only remove an empty group.
        return restored
    }

    static func delete(_ photo: Photo) throws {
        let folder = photo.preview.deletingLastPathComponent()
        guard validEntry(folder) else { throw FileIssue("回收站路径无效。") }
        try validateFolder(folder.deletingLastPathComponent())
        try validateFolder(folder)
        for file in photo.files {
            guard file.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL else {
                throw FileIssue("回收站中的文件分组无效。")
            }
        }
        for file in photo.files where fm.fileExists(atPath: file.path) {
            try FileIssue.checkFile(file)
            try fm.removeItem(at: file)
        }
        _ = rmdir(folder.path) // Only remove an empty group.
    }

    private static func move(_ photo: Photo, to folder: URL) throws -> Photo {
        let targets = photo.files.map { folder.appending(path: $0.lastPathComponent, directoryHint: .notDirectory) }
        for url in photo.files { try FileIssue.checkFile(url) }
        for url in targets where fm.fileExists(atPath: url.path) {
            throw FileIssue("已有同名文件，未覆盖 \(url.lastPathComponent)。请先在访达中改名。")
        }
        var moved: [(URL, URL)] = []
        do {
            for (source, target) in zip(photo.files, targets) {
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
        return Photo(preview: targets[0], raw: targets.count == 2 ? targets[1] : nil)
    }
}
