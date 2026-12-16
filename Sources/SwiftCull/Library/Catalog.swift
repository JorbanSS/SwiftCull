import Foundation

struct Catalog: Sendable {
    var photos: [Photo] = []
    /// Every imported non-discarded photo across all folders, for analytics and cross-folder visual search.
    var allPhotos: [Photo] = []
    var discarded: [Photo] = []
    /// Every imported discarded photo across all folders, for analytics and recycle-bin search.
    var allDiscarded: [Photo] = []
    var warnings: [String] = []
    var unavailable: Set<URL> = []
    var storage = StorageIndex()

    private struct Directory {
        let url: URL
        var photos: [Photo] = []
        var discarded: [Photo] = []
        var children: [URL] = []
    }

    static func scan(_ root: URL, recursive: Bool) throws -> Self {
        let result = try scan([Workspace.Folder(url: root, recursive: recursive)])
        if result.unavailable.contains(root) { throw FileIssue("无法读取 \(root.path)") }
        return result
    }

    static func scan(_ folders: [Workspace.Folder], active: URL? = nil, excluded: Set<URL> = [],
                     progress: @Sendable (Int) -> Void = { _ in }) throws -> Self {
        var result = Catalog()
        var directories: [URL: Directory] = [:]
        var order: [URL] = []
        // Walk shared directories once, while recording every imported root that includes them.
        for folder in folders {
            var stack = [folder.url]
            while let url = stack.popLast() {
                try Task.checkCancellation()
                if excluded.contains(url) { continue }
                do {
                    let key = url.resolvingSymlinksInPath()
                    if directories[key] == nil {
                        directories[key] = try result.readDirectory(url)
                        order.append(key)
                        if order.count % 32 == 1 { progress(order.count) }
                    }
                    guard let entry = directories[key] else { continue }
                    result.storage.register(entry.url, in: folder.url)
                    if folder.recursive { stack += entry.children }
                } catch {
                    if url == folder.url { result.unavailable.insert(folder.url) }
                    else { result.warnings.append(error.localizedDescription) }
                }
            }
        }
        result.storage.buildTree(roots: folders)
        for key in order {
            guard let entry = directories[key] else { continue }
            for photo in entry.photos {
                let size = photo.files.reduce(Int64(0)) {
                    $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                }
                result.storage.add(photo, bytes: size, discarded: false)
                result.allPhotos.append(photo)
                if result.storage.includes(photo, root: active) { result.photos.append(photo) }
            }
            for photo in entry.discarded {
                result.storage.add(photo, bytes: StorageIndex.size(of: photo), discarded: true)
                result.allDiscarded.append(photo)
                if result.storage.includes(photo, root: active, discarded: true) { result.discarded.append(photo) }
            }
        }
        let newestFirst: (Photo, Photo) -> Bool = {
            $0.id.deletingLastPathComponent().lastPathComponent > $1.id.deletingLastPathComponent().lastPathComponent
        }
        result.discarded.sort(by: newestFirst)
        result.allDiscarded.sort(by: newestFirst)
        return result
    }

    private mutating func readDirectory(_ folder: URL) throws -> Directory {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .isHiddenKey, .fileSizeKey]
        let items = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
        var entry = Directory(url: items.first?.deletingLastPathComponent() ?? folder)
        var files: [URL] = []
        for url in items {
            do {
                let values = try url.resourceValues(forKeys: keys)
                guard values.isSymbolicLink != true else { continue }
                if url.lastPathComponent == RecycleBin.name, values.isDirectory == true {
                    entry.discarded += try RecycleBin.contents(of: url)
                } else if values.isHidden != true {
                    if values.isRegularFile == true { files.append(url) }
                    if values.isDirectory == true, values.isPackage != true { entry.children.append(url) }
                }
            } catch { warnings.append(error.localizedDescription) }
        }
        entry.photos = Photo.grouped(files)
        entry.children.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending }
        return entry
    }
}
