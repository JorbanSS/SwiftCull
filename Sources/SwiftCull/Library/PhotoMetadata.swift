import Foundation

enum PhotoMetadata {
    private static var fm: FileManager { .default }

    static var executable: URL {
        if Bundle.main.bundleURL.pathExtension == "app" {
            return Bundle.main.bundleURL.appending(path: "Contents/Resources/ExifTool/exiftool")
        }
        return URL(filePath: fm.currentDirectoryPath).appending(path: ".build/vendor/Image-ExifTool-13.68/exiftool")
    }

    static func run(_ arguments: [String], files: [URL], allowPartial: Bool = false) throws -> Data {
        try runCommands([(arguments, files)], allowPartial: allowPartial)
    }

    /// Runs multiple ExifTool commands in one Perl process using -execute, saving process startup per file.
    static func runCommands(_ commands: [(arguments: [String], files: [URL])],
                            allowPartial: Bool = false) throws -> Data {
        guard !commands.isEmpty else { return Data() }
        guard fm.isReadableFile(atPath: executable.path) else {
            throw FileIssue("未找到 ExifTool，请运行 Scripts/build.sh 重新打包。")
        }
        var arguments: [String] = []
        for (index, command) in commands.enumerated() {
            if index > 0 { arguments.append("-execute") }
            arguments.append(contentsOf: command.arguments)
            arguments.append(contentsOf: command.files.map(\.path))
        }
        let task = Process()
        task.executableURL = URL(filePath: "/usr/bin/perl")
        task.arguments = [executable.path, "-config", "", "-charset", "filename=UTF8"] + arguments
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

    private static func fingerprint(_ file: URL) throws -> [AnyHashable] {
        try FileIssue.checkFile(file)
        let attr = try fm.attributesOfItem(atPath: file.path)
        return [attr[.systemFileNumber], attr[.modificationDate], attr[.size]].compactMap { $0 as? AnyHashable }
    }

    static func edit(_ photo: Photo, arguments: [String], verify: ([URL]) throws -> Void) throws {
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
        _ = try run(arguments, files: copies)
        try verify(copies)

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
