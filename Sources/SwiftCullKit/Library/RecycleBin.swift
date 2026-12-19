import Foundation

/// The virtual bin leaves files in place. Only confirmed system Trash actions move them.
enum RecycleBin {
    private static var fm: FileManager { .default }

    @discardableResult
    static func trashFiles(_ files: [URL]) throws -> [URL] {
        for file in files { try FileIssue.checkFile(file) }
        var moved: [(source: URL, target: URL)] = []
        do {
            for file in files {
                var resulting: NSURL?
                try fm.trashItem(at: file, resultingItemURL: &resulting)
                if let target = resulting as URL? { moved.append((file, target)) }
            }
        } catch {
            var failed: [String] = []
            for pair in moved.reversed() {
                do { try fm.moveItem(at: pair.target, to: pair.source) }
                catch { failed.append(pair.target.path) }
            }
            if !failed.isEmpty { throw FileIssue("部分文件未能还原，请检查访达废纸篓。\n" + failed.joined(separator: "\n")) }
            throw error
        }
        return moved.map(\.target)
    }
}
