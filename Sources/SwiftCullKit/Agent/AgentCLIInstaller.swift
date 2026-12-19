import Foundation

/// Installs the bundled command-line helper (`SwiftCull.app/Contents/Helpers/swiftcull`)
/// as a symlink in `/usr/local/bin`. Uninstall removes only that symlink.
enum AgentCLIInstaller {
    static let installPath = "/usr/local/bin/swiftcull"

    enum Status: Equatable, Sendable {
        /// Not running from a packaged app or the helper is missing from the bundle.
        case bundledMissing
        case notInstalled
        /// A symlink created by SwiftCull. `current` is false when it points to another copy.
        case installed(current: Bool, target: String)
        /// Something else already occupies `/usr/local/bin/swiftcull`.
        case conflict(String)
    }

    static var bundledExecutable: URL? {
        let bundle = Bundle.main.bundleURL
        guard bundle.pathExtension == "app" else { return nil }
        let url = bundle.appending(path: "Contents/Helpers/swiftcull", directoryHint: .notDirectory)
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    static func status() -> Status {
        let fm = FileManager.default
        guard let bundled = bundledExecutable else { return .bundledMissing }
        if let target = try? fm.destinationOfSymbolicLink(atPath: installPath) {
            guard isManagedTarget(target) else { return .conflict(target) }
            return .installed(current: target == bundled.path, target: target)
        }
        if fm.fileExists(atPath: installPath) { return .conflict(installPath) }
        return .notInstalled
    }

    static func install() throws {
        guard let bundled = bundledExecutable else {
            throw AgentError.unavailable("找不到应用内的命令行工具，请通过打包后的 SwiftCull.app 运行。")
        }
        let fm = FileManager.default
        if let target = try? fm.destinationOfSymbolicLink(atPath: installPath) {
            guard isManagedTarget(target) else {
                throw AgentError.failed("\(installPath) 已指向其他文件，未覆盖。")
            }
        } else if fm.fileExists(atPath: installPath) {
            throw AgentError.failed("\(installPath) 已存在同名文件，未覆盖。")
        }
        do {
            if (try? fm.destinationOfSymbolicLink(atPath: installPath)) != nil {
                try fm.removeItem(atPath: installPath)
            }
            try fm.createSymbolicLink(atPath: installPath, withDestinationPath: bundled.path)
        } catch {
            // /usr/local/bin may be root-owned or missing; ask for administrator privileges once.
            try runAdminShell("mkdir -p /usr/local/bin && ln -sfn \(shellQuote(bundled.path)) \(shellQuote(installPath))")
        }
    }

    static func uninstall() throws {
        let fm = FileManager.default
        if let target = try? fm.destinationOfSymbolicLink(atPath: installPath) {
            guard isManagedTarget(target) else {
                throw AgentError.failed("\(installPath) 不是由 SwiftCull 创建，未移除。")
            }
            do {
                try fm.removeItem(atPath: installPath)
            } catch {
                try runAdminShell("rm -f \(shellQuote(installPath))")
            }
        } else if fm.fileExists(atPath: installPath) {
            throw AgentError.failed("\(installPath) 不是 SwiftCull 创建的符号链接，未移除。")
        }
    }

    private static func isManagedTarget(_ path: String) -> Bool {
        path.hasSuffix("/Contents/Helpers/swiftcull") && path.contains("SwiftCull.app")
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func runAdminShell(_ command: String) throws {
        let escaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "do shell script \"\(escaped)\" with administrator privileges"
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let output = String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if output.contains("-128") || output.localizedCaseInsensitiveContains("cancel") {
                throw AgentError.failed("已取消授权，未修改命令行工具。")
            }
            throw AgentError.failed(output.isEmpty ? "安装命令行工具失败。" : output)
        }
    }
}
