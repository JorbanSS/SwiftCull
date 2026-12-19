import Foundation

/// Single entry point for every executable in the package. The app and the CLI/MCP
/// binaries share the same `SwiftCullKit` core without duplicating logic.
public enum SwiftCullEntry {
    @MainActor
    public static func runApp() {
        SwiftCullApp.main()
    }

    public static func runCLI() async -> Int32 {
        await AgentCommandLine.run(arguments: Array(CommandLine.arguments.dropFirst()))
    }
}
