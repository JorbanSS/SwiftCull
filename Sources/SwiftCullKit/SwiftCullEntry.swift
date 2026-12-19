import Foundation

/// Single entry point for the app and CLI/MCP. Both modes share one executable:
/// the app is launched as `SwiftCull`, while CLI usage comes through the
/// `swiftcull` symlink or an explicit `--cli` argument.
public enum SwiftCullEntry {
    @MainActor
    public static func runApp() {
        SwiftCullApp.main()
    }

    public static func isCommandLineInvocation(arguments: [String] = CommandLine.arguments) -> Bool {
        let executableName = URL(fileURLWithPath: arguments.first ?? "").lastPathComponent
        if executableName == "swiftcull" || executableName == "SwiftCullCLI" {
            return true
        }
        return arguments.dropFirst().first == "--cli"
    }

    public static func runCLI(arguments: [String]? = nil) async -> Int32 {
        var arguments = arguments ?? Array(CommandLine.arguments.dropFirst())
        if arguments.first == "--cli" { arguments.removeFirst() }
        return await AgentCommandLine.run(arguments: arguments)
    }
}
