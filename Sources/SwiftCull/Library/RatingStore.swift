import Foundation

enum RatingStore {
    private static var fm: FileManager { .default }

    static var executable: URL {
        if Bundle.main.bundleURL.pathExtension == "app" {
            return Bundle.main.bundleURL.appending(path: "Contents/Resources/ExifTool/exiftool")
        }
        return URL(filePath: fm.currentDirectoryPath).appending(path: ".build/vendor/Image-ExifTool-13.68/exiftool")
    }

    private static func run(_ arguments: [String], files: [URL], allowPartial: Bool = false) throws -> Data {
        guard fm.isReadableFile(atPath: executable.path) else {
            throw FileIssue("未找到 ExifTool，请运行 Scripts/build.sh 重新打包。")
        }
        let task = Process()
        task.executableURL = URL(filePath: "/usr/bin/perl")
        task.arguments = [executable.path, "-config", "", "-charset", "filename=UTF8"] + arguments + files.map(\.path)
        task.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        let output = Pipe()
        task.standardOutput = output
        task.standardError = allowPartial ? FileHandle.nullDevice : output.fileHandleForWriting
        try task.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        if !allowPartial && task.terminationStatus != 0 {
            throw FileIssue(String(decoding: data.prefix(1024), as: UTF8.self))
        }
        return data
    }

    static func read(_ files: [URL], verify expected: Int? = nil) throws -> [URL: Int] {
        let data = try run(["-q", "-j", "-n", "-G1", "-IFD0:Rating", "-XMP-xmp:Rating"],
                           files: files, allowPartial: expected == nil)
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw FileIssue("无法解析照片星级。")
        }
        var ratings: [URL: Int] = [:]
        let lookup = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0) })
        for row in rows {
            guard let path = row["SourceFile"] as? String, let file = lookup[path], row["Error"] == nil else { continue }
            let exif = row["IFD0:Rating"] as? Int
            let xmp = row["XMP-xmp:Rating"] as? Int
            if let expected, exif != expected || xmp != expected {
                throw FileIssue("\(file.lastPathComponent) 未通过星级校验。")
            }
            ratings[file] = min(5, max(0, exif ?? xmp ?? 0))
        }
        if expected != nil, ratings.count != files.count { throw FileIssue("无法验证所有文件，已取消写入。") }
        return ratings
    }

    private static func fingerprint(_ file: URL) throws -> [AnyHashable] {
        try FileIssue.checkFile(file)
        let attr = try fm.attributesOfItem(atPath: file.path)
        return [attr[.systemFileNumber], attr[.modificationDate], attr[.size]].compactMap { $0 as? AnyHashable }
    }

    static func write(_ stars: Int, to photo: Photo) throws {
        guard (0...5).contains(stars) else { throw FileIssue("无效的星级。") }
        let originals = photo.files
        let initial = try originals.map(fingerprint)
        let folder = photo.preview.deletingLastPathComponent()
            .appending(path: ".SwiftCull-edit-\(UUID())", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        var keepBackup = false
        defer { if !keepBackup { try? fm.removeItem(at: folder) } }

        let copies = try originals.map { file in
            let copy = folder.appending(path: file.lastPathComponent, directoryHint: .notDirectory)
            try fm.copyItem(at: file, to: copy)
            return copy
        }
        let percent = [0, 1, 25, 50, 75, 99][stars]
        _ = try run(["-overwrite_original_in_place", "-IFD0:Rating=\(stars)",
                     "-IFD0:RatingPercent=\(percent)", "-XMP-xmp:Rating=\(stars)"], files: copies)
        _ = try read(copies, verify: stars)

        // Atomic per-file swaps leave the old bytes in the staging directory until both commit.
        var swapped: [(URL, URL)] = []
        do {
            for index in originals.indices {
                let source = originals[index], copy = copies[index]
                guard try fingerprint(source) == initial[index] else {
                    throw FileIssue("文件已被其他程序修改，请重新导入。")
                }
                guard renamex_np(source.path, copy.path, UInt32(RENAME_SWAP)) == 0 else {
                    throw FileIssue("无法安全替换 \(source.lastPathComponent)。\(String(cString: strerror(errno)))")
                }
                swapped.append((source, copy))
            }
        } catch {
            for (source, copy) in swapped.reversed() {
                if renamex_np(source.path, copy.path, UInt32(RENAME_SWAP)) != 0 {
                    keepBackup = true
                    throw FileIssue("回滚未完成，原始文件保存在 \(folder.path)。")
                }
            }
            throw error
        }
    }
}
