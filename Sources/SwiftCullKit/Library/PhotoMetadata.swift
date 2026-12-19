import Foundation

enum PhotoMetadata {
    private static var fm: FileManager { .default }

    static var executable: URL {
        let environment = ProcessInfo.processInfo.environment
        if let override = environment["SWIFTCULL_EXIFTOOL"], !override.isEmpty {
            return URL(filePath: (override as NSString).expandingTildeInPath)
        }
        if Bundle.main.bundleURL.pathExtension == "app" {
            return Bundle.main.bundleURL.appending(path: "Contents/Resources/ExifTool/exiftool")
        }
        // The CLI helper lives inside SwiftCull.app (Contents/Helpers/swiftcull) and may be
        // started through a /usr/local/bin symlink, so resolve the real executable location.
        let executableURL = (Bundle.main.executableURL ?? URL(filePath: CommandLine.arguments.first ?? ""))
            .resolvingSymlinksInPath()
        let directory = executableURL.deletingLastPathComponent()
        let appCandidates = [
            // Contents/Helpers/swiftcull or Contents/MacOS/SwiftCull → Contents/Resources
            directory.deletingLastPathComponent().appending(path: "Resources/ExifTool/exiftool"),
            directory.appending(path: "ExifTool/exiftool"),
            // Legacy layout: dist/swiftcull next to dist/SwiftCull.app
            directory.appending(path: "SwiftCull.app/Contents/Resources/ExifTool/exiftool")
        ]
        if let bundled = appCandidates.first(where: { fm.isReadableFile(atPath: $0.path) }) {
            return bundled
        }
        return URL(filePath: fm.currentDirectoryPath).appending(path: ".build/vendor/Image-ExifTool-13.68/exiftool")
    }

    static func run(_ arguments: [String], files: [URL], allowPartial: Bool = false) throws -> Data {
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

}
