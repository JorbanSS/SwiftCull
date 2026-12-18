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
