import AppKit
import SwiftUI

/// 设置 → 自动化：MCP 与写入开关、命令行工具安装、客户端配置与全部工具列表。
struct AgentPreferencesView: View {
    let supportDirectory: URL

    @ViewState private var preferences = AgentPreferences()
    @ViewState private var loaded = false
    @ViewState private var client: Client = .claudeDesktop
    @ViewState private var copied: String?
    @ViewState private var saveError: String?
    @ViewState private var installStatus: AgentCLIInstaller.Status = .bundledMissing
    @ViewState private var installing = false
    @ViewState private var installMessage: String?
    @ViewState private var installMessageIsError = false

    enum Client: String, CaseIterable, Identifiable {
        case claudeDesktop, cursor, claudeCode

        var id: String { rawValue }

        var title: String {
            switch self {
            case .claudeDesktop: "Claude Desktop"
            case .cursor: "Cursor"
            case .claudeCode: "Claude Code"
            }
        }

        var target: String {
            switch self {
            case .claudeDesktop:
                "把配置合并到 ~/Library/Application Support/Claude/claude_desktop_config.json，然后重启 Claude Desktop。"
            case .cursor:
                "把配置写入 ~/.cursor/mcp.json（或项目内的 .cursor/mcp.json），然后在 Cursor 的 MCP 设置中启用。"
            case .claudeCode:
                "在终端运行下面的命令，然后重启 Claude Code。"
            }
        }
    }

    /// The command-line helper lives inside the app bundle at Contents/Helpers/swiftcull.
    private var cliPath: String {
        if let bundled = AgentCLIInstaller.bundledExecutable { return bundled.path }
        return Bundle.main.bundleURL.appending(path: "Contents/Helpers/swiftcull").path
    }

    private var configText: String {
        switch client {
        case .claudeDesktop, .cursor:
            return """
            {
              "mcpServers": {
                "swiftcull": {
                  "command": "\(cliPath)",
                  "args": ["mcp"]
                }
              }
            }
            """
        case .claudeCode:
            return "claude mcp add swiftcull -- \"\(cliPath)\" mcp"
        }
    }

    private var cliExamples: String {
        """
        swiftcull library_status
        swiftcull list_photos --min_rating 4 --json
        swiftcull search --query "去年秋天的星空 4星"
        swiftcull --allow-writes set_rating --paths /照片/IMG_0001.NEF --rating 5
        """
    }

    private var examples: [(prompt: String, note: String?)] {
        [
            ("用 swiftcull 看看图库有多少张照片、导入了哪些文件夹", nil),
            ("用 swiftcull 列出 4 星以上的照片", nil),
            ("用 swiftcull 搜索去年秋天的星空照片", nil),
            ("用 swiftcull 把 /照片/IMG_0001.NEF 评为 5 星并标为红色", "需要打开上方写入开关")
        ]
    }

    private let sampleOutput = """
    共 2 张，显示 2 条
    ★★★★☆ 2026-09-18 DSC_0042.NEF  /照片/2026/DSC_0042.NEF
    ★★★★★ 2026-09-21 DSC_0108.NEF  /照片/2026/DSC_0108.NEF
    """

    var body: some View {
        Form {
            Section {
                Toggle("启用 MCP 服务", isOn: Binding(
                    get: { preferences.mcpEnabled },
                    set: { value in update { $0.mcpEnabled = value } }
                ))
                Toggle("允许命令行与 MCP 写入图库", isOn: Binding(
                    get: { preferences.allowWrites },
                    set: { value in update { $0.allowWrites = value } }
                ))
            } header: {
                Text("自动化")
            } footer: {
                Text("MCP 服务通过标准输入输出运行（swiftcull mcp）；关闭后服务会拒绝启动。写入开关控制星级、颜色标签、旗标、收藏夹和虚拟回收站，只写入 Edits.sqlite，不修改原片、不写 XMP。修改后需要重启 swiftcull 命令或 MCP 客户端。")
            }
            if let saveError { Text(saveError).foregroundStyle(.red) }

            Section {
                LabeledContent("安装状态") {
                    Text(installStatusText)
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 12) {
                    Button("安装命令行工具") { installCLI() }
                        .disabled(!canInstall || installing)
                    Button("卸载", role: .destructive) { uninstallCLI() }
                        .disabled(!canUninstall || installing)
                        .accessibilityLabel("卸载命令行工具")
                    if installing { ProgressView().controlSize(.small) }
                    Spacer(minLength: 0)
                }
                if let installMessage {
                    Text(installMessage)
                        .font(.callout)
                        .foregroundStyle(installMessageIsError ? Color.red : Color.secondary)
                }
            } header: {
                Text("命令行工具")
            } footer: {
                Text("安装会在 /usr/local/bin/swiftcull 创建指向应用内命令行工具的符号链接，之后可在终端直接运行 swiftcull（必要时会请求管理员权限）。卸载只移除该链接，不删除应用或图库数据。")
            }

            Section {
                Picker("客户端", selection: $client) {
                    ForEach(Client.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text(client.target)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                codeBlock(configText)
                Button(copied == "config" ? "已复制" : "复制配置") {
                    copy(configText, label: "config")
                }
            } header: {
                Text("配置 MCP 客户端")
            } footer: {
                Text("配置前请先打开上方「启用 MCP 服务」；args 保持 [\"mcp\"] 即可，写入权限由设置里的开关统一控制。修改开关后需要重启客户端。")
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(examples, id: \.prompt) { example in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("“\(example.prompt)”")
                                .font(.callout)
                                .textSelection(.enabled)
                            if let note = example.note {
                                Text(note)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                codeBlock(cliExamples)
                Button(copied == "cli" ? "已复制" : "复制示例命令") {
                    copy(cliExamples, label: "cli")
                }
            } header: {
                Text("配置演示")
            } footer: {
                Text("在客户端里用上面的句子就能触发工具调用。终端里运行示例命令可得到与 MCP 相同的 JSON 结果，例如 list_photos 的输出：\n\(sampleOutput)")
            }

            toolSection(title: "读取工具（\(readTools.count) 个）", tools: readTools,
                        footer: "点击任一项展开说明与参数；带「必填」标记的参数必须提供。")

            toolSection(title: "写入工具（\(writeTools.count) 个）· 需要打开上方写入开关", tools: writeTools,
                        footer: "写入只改 Edits.sqlite 与收藏夹表，不修改原片、不写 XMP，也不提供系统回收站或彻底删除。")
        }
        .formStyle(.grouped)
        .task {
            if !loaded {
                preferences = AgentPreferences.load(from: supportDirectory)
                loaded = true
            }
            refreshInstallStatus()
        }
    }

    // MARK: - Sections

    @ViewBuilder
    private func toolSection(title: String, tools: [AgentTool], footer: String) -> some View {
        Section {
            ForEach(tools, id: \.name) { tool in
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(tool.description)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        ForEach(tool.parameters, id: \.name) { parameter in
                            LabeledContent {
                                Text(parameter.description)
                                    .foregroundStyle(.secondary)
                            } label: {
                                Text(parameter.name + (parameter.required ? "（必填）" : ""))
                                    .font(.system(.callout, design: .monospaced))
                            }
                        }
                    }
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(tool.name)
                            .font(.system(.body, design: .monospaced))
                        Spacer(minLength: 12)
                        Text(tool.summary)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .help(tool.description)
            }
        } header: {
            Text(title)
        } footer: {
            Text(footer)
        }
    }

    private func codeBlock(_ text: String) -> some View {
        Text(text)
            .font(.system(.callout, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
    }

    // MARK: - Preferences

    private var readTools: [AgentTool] { AgentToolCatalog.all.filter { !$0.writes } }
    private var writeTools: [AgentTool] { AgentToolCatalog.all.filter { $0.writes } }

    private func update(_ change: (inout AgentPreferences) -> Void) {
        var next = AgentPreferences.load(from: supportDirectory)
        change(&next)
        preferences = next
        do {
            try next.save(to: supportDirectory)
            saveError = nil
        } catch {
            saveError = "无法保存设置：\(error.localizedDescription)"
        }
    }

    private func copy(_ text: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = label
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            if copied == label { copied = nil }
        }
    }

    // MARK: - CLI install

    private var installStatusText: String {
        switch installStatus {
        case .bundledMissing:
            "未找到应用内的命令行工具"
        case .notInstalled:
            "未安装"
        case .installed(let current, let target):
            current ? "已安装 · \(AgentCLIInstaller.installPath)" : "已安装（指向其他位置：\(target)）"
        case .conflict(let path):
            "\(path) 已存在，未改动"
        }
    }

    private var canInstall: Bool {
        switch installStatus {
        case .bundledMissing, .conflict:
            false
        case .notInstalled:
            true
        case .installed(let current, _):
            !current
        }
    }

    private var canUninstall: Bool {
        switch installStatus {
        case .installed:
            true
        default:
            false
        }
    }

    private func refreshInstallStatus() {
        installStatus = AgentCLIInstaller.status()
    }

    private func installCLI() {
        installing = true
        installMessage = nil
        Task { @MainActor in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try AgentCLIInstaller.install()
                }.value
                installMessage = "已安装到 \(AgentCLIInstaller.installPath)，现在可以在终端运行 swiftcull。"
                installMessageIsError = false
            } catch {
                installMessage = error.localizedDescription
                installMessageIsError = true
            }
            refreshInstallStatus()
            installing = false
        }
    }

    private func uninstallCLI() {
        installing = true
        installMessage = nil
        Task { @MainActor in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try AgentCLIInstaller.uninstall()
                }.value
                installMessage = "已移除 \(AgentCLIInstaller.installPath)。"
                installMessageIsError = false
            } catch {
                installMessage = error.localizedDescription
                installMessageIsError = true
            }
            refreshInstallStatus()
            installing = false
        }
    }
}
