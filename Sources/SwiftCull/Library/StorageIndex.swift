import Foundation

struct StorageIndex: Sendable {
    struct Usage: Sendable {
        var count = 0
        var bytes: Int64 = 0
        var summary: String { "\(count) 张 · \(bytes.formatted(.byteCount(style: .file)))" }

        mutating func change(_ number: Int, _ size: Int64) {
            count += number
            bytes += size
        }
    }

    var total = Usage()
    var bin = Usage()
    var folders: [URL: Usage] = [:]
    var sizes: [URL: Int64] = [:]
    /// Indexed during the catalog walk so edits can resolve the current JPEG/RAW pair by ID.
    private(set) var kept: [URL: Photo] = [:]
    private var owners: [URL: Set<URL>] = [:]
    private(set) var children: [URL?: [URL]] = [:]
    private var oldestFirst: [URL?: [URL]] = [:]
    private var newestFirst: [URL?: [URL]] = [:]

    func children(of folder: URL?, sortedBy order: FolderSortOrder) -> [URL] {
        if order.field == .modified {
            return (order.descending ? newestFirst : oldestFirst)[folder] ?? []
        }
        let names = children[folder] ?? []
        return order.descending ? Array(names.reversed()) : names
    }

    // Reuse the catalog walk. A nested directory can be browsed without adding a new import.
    mutating func buildTree(roots: [Workspace.Folder]) {
        let imported = Set(roots.map(\.id))
        let directories = imported.union(owners.keys)
        var links: [URL?: [URL]] = [:]
        var parents: [URL: URL] = [:]
        for directory in directories {
            var parent: URL?
            var ancestor = directory
            while ancestor.path != "/" {
                let next = ancestor.deletingLastPathComponent()
                guard next != ancestor else { break }
                ancestor = next
                if directories.contains(ancestor) {
                    parent = ancestor
                    break
                }
            }
            parents[directory] = parent
            links[parent, default: []].append(directory)
        }
        // Folder rows are redrawn when the selection changes. Resolve dates once per scan.
        children = links.mapValues { FolderSortOrder().sorted($0) }
        var dates: [URL: Date] = [:]
        for siblings in links.values where siblings.count > 1 {
            for folder in siblings {
                dates[folder] = try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            }
        }
        oldestFirst = links.mapValues { FolderSortOrder(field: .modified).sorted($0, dates: dates) }
        newestFirst = links.mapValues { FolderSortOrder(field: .modified, descending: true).sorted($0, dates: dates) }
        for directory in Array(owners.keys) {
            var current: URL? = directory
            while let folder = current {
                if !imported.contains(folder) { owners[directory]?.insert(folder) }
                current = parents[folder]
            }
        }
    }

    mutating func register(_ directory: URL, in root: URL) {
        owners[directory, default: []].insert(root)
    }

    func includes(_ photo: Photo, root: URL?, discarded: Bool = false) -> Bool {
        guard let root else { return true }
        return owners[Self.parent(photo, discarded)]?.contains(root) == true
    }

    static func parent(_ photo: Photo, _ discarded: Bool) -> URL {
        let directory = photo.preview.deletingLastPathComponent()
        return discarded ? directory.deletingLastPathComponent().deletingLastPathComponent() : directory
    }

    static func size(of photo: Photo) -> Int64 {
        photo.files.reduce(0) { sum, file in
            // A URL obtained from an enumeration can have a cached size from before a rating write.
            let fresh = URL(filePath: file.path, directoryHint: .notDirectory)
            return sum + Int64((try? fresh.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    mutating func add(_ photo: Photo, bytes: Int64, discarded: Bool) {
        sizes[photo.id] = bytes
        if discarded { bin.change(1, bytes) }
        else { update(photo, count: 1, bytes: bytes) }
    }

    mutating func move(_ photo: Photo, to result: Photo, restoring: Bool) {
        let size = sizes.removeValue(forKey: photo.id) ?? 0
        sizes[result.id] = size
        let delta = restoring ? 1 : -1
        bin.change(-delta, Int64(-delta) * size)
        update(restoring ? result : photo, count: delta, bytes: Int64(delta) * size)
    }

    mutating func resize(_ photo: Photo, bytes: Int64) {
        let previous = sizes.updateValue(bytes, forKey: photo.id) ?? 0
        update(photo, count: 0, bytes: bytes - previous)
    }

    mutating func remove(_ photo: Photo, discarded: Bool) {
        let size = sizes.removeValue(forKey: photo.id) ?? 0
        if discarded {
            bin.change(-1, -size)
        } else {
            update(photo, count: -1, bytes: -size)
        }
    }

    /// Remove only the RAW companion of a paired photo, keeping the JPEG in place.
    mutating func detachRAW(from original: Photo, remaining: Photo, discarded: Photo) {
        kept[remaining.id] = remaining
        let previous = sizes[original.id] ?? 0
        let rawSize = StorageIndex.size(of: discarded)
        let remainingSize = StorageIndex.size(of: remaining)
        sizes[remaining.id] = remainingSize
        sizes[discarded.id] = rawSize
        update(remaining, count: 0, bytes: remainingSize - previous)
        bin.change(1, rawSize)
    }

    /// Re-attach a RAW restored from the bin to its surviving JPEG companion.
    mutating func mergeRestoredRAW(_ merged: Photo, previous: Photo, discarded: Photo) {
        kept[merged.id] = merged
        let previousSize = sizes[previous.id] ?? 0
        let rawSize = sizes[discarded.id] ?? merged.raw.map { StorageIndex.size(of: Photo(preview: $0)) } ?? 0
        let mergedSize = StorageIndex.size(of: merged)
        sizes[merged.id] = mergedSize
        sizes.removeValue(forKey: discarded.id)
        update(merged, count: 0, bytes: mergedSize - previousSize)
        bin.change(-1, -rawSize)
    }

    private mutating func update(_ photo: Photo, count: Int, bytes: Int64) {
        if count > 0 { kept[photo.id] = photo }
        if count < 0 { kept.removeValue(forKey: photo.id) }
        total.change(count, bytes)
        for root in owners[Self.parent(photo, false)] ?? [] {
            folders[root, default: Usage()].change(count, bytes)
        }
    }
}
