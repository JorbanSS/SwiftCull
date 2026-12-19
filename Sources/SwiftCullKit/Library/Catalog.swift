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
        var children: [URL] = []
        var hidesLightroomRemoved = false
    }

    static func scan(_ root: URL, recursive: Bool) throws -> Self {
        let result = try scan([Workspace.Folder(url: root, recursive: recursive)])
        if result.unavailable.contains(root) { throw FileIssue("无法读取 \(root.path)") }
        return result
    }

    static func scan(_ folders: [Workspace.Folder], active: URL? = nil, excluded: Set<URL> = [],
                     store: EditStore? = nil, lightroomRemoved: [String: Set<String>] = [:],
                     progress: @Sendable (Int) -> Void = { _ in }) throws -> Self {
        var result = Catalog()
        var directories: [URL: Directory] = [:]
        var order: [URL] = []
        // Walk shared directories once, while recording every imported root that includes them.
        for folder in folders {
            let follows = folder.lightroomFiles != nil
            var stack = [(folder.url, follows)]
            while let (url, followsRoot) = stack.popLast() {
                try Task.checkCancellation()
                if excluded.contains(url) { continue }
                do {
                    let key = url.resolvingSymlinksInPath()
                    if directories[key] == nil {
                        var directory = try result.readDirectory(url)
                        directory.hidesLightroomRemoved = followsRoot
                        directories[key] = directory
                        order.append(key)
                        if order.count % 32 == 1 { progress(order.count) }
                    }
                    // A manual recursive import takes precedence over a nested Lightroom folder.
                    if !followsRoot { directories[key]?.hidesLightroomRemoved = false }
                    guard let entry = directories[key] else { continue }
                    result.storage.register(entry.url, in: folder.url)
                    if folder.recursive {
                        for child in entry.children { stack.append((child, followsRoot)) }
                    }
                } catch {
                    if url == folder.url { result.unavailable.insert(folder.url) }
                    else { result.warnings.append(error.localizedDescription) }
                }
            }
        }
        let trash = try store?.trashIndex() ?? [:]
        result.storage.buildTree(roots: folders)
        var trashOrder: [URL: Int64] = [:]
        for key in order {
            guard let entry = directories[key] else { continue }
            var photos = entry.photos
            if entry.hidesLightroomRemoved, let removed = lightroomRemoved[PhotoPath.canonical(entry.url)], !removed.isEmpty {
                photos = entry.photos.compactMap { photo in
                    if Self.markOrder(photo, in: trash) != nil { return photo }
                    let files = photo.files.filter {
                        !removed.contains($0.lastPathComponent) || Self.markOrder(Photo(preview: $0), in: trash) != nil
                    }
                    if files.count == photo.files.count { return photo }
                    return files.first.map { Photo(preview: $0) }
                }
            }
            for photo in photos {
                try Task.checkCancellation()
                result.storage.scanOrder.append(photo)
                // A RAW companion and JPEG can have independent marks. Match a
                // whole group first, then check its separate files if necessary.
                if !trash.isEmpty, let raw = photo.raw, trash[TrashMark.path(raw)] != nil ||
                    (trash[TrashMark.path(photo.id)].map { $0.mark.raw == nil } ?? false) {
                    let jpeg = Photo(preview: photo.id), companion = Photo(preview: raw)
                    let jpegOrder = Self.markOrder(jpeg, in: trash)
                    let rawOrder = Self.markOrder(companion, in: trash)
                    if jpegOrder != nil || rawOrder != nil {
                        result.include(jpeg, active: active, order: jpegOrder, trashOrder: &trashOrder)
                        result.include(companion, active: active, order: rawOrder, trashOrder: &trashOrder)
                        continue
                    }
                }
                result.include(photo, active: active, order: Self.markOrder(photo, in: trash), trashOrder: &trashOrder)
            }
        }
        var timestamps: [URL: Int64] = [:]
        for photo in result.allDiscarded {
            guard let mark = trash[TrashMark.path(photo.id)]?.mark else { continue }
            timestamps[photo.id] = mark.discardedAt
        }
        let newestFirst: (Photo, Photo) -> Bool = {
            if timestamps[$0.id] != timestamps[$1.id] { return (timestamps[$0.id] ?? 0) > (timestamps[$1.id] ?? 0) }
            return (trashOrder[$0.id] ?? 0) > (trashOrder[$1.id] ?? 0)
        }
        result.discarded.sort(by: newestFirst)
        result.allDiscarded.sort(by: newestFirst)
        return result
    }

    private static func markOrder(_ photo: Photo, in trash: EditStore.TrashIndex) -> Int64? {
        guard !trash.isEmpty, let entry = trash[TrashMark.path(photo.id)], entry.mark.matches(photo) else { return nil }
        return entry.order
    }

    private mutating func include(_ photo: Photo, active: URL?, order: Int64?, trashOrder: inout [URL: Int64]) {
        let bytes = photo.files.reduce(Int64(0)) {
            $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        storage.add(photo, bytes: bytes, discarded: order != nil)
        if let order {
            trashOrder[photo.id] = order
            allDiscarded.append(photo)
            if storage.includes(photo, root: active) { discarded.append(photo) }
        } else {
            allPhotos.append(photo)
            if storage.includes(photo, root: active) { photos.append(photo) }
        }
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
                if values.isHidden != true {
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
