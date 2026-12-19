import Foundation

/// Command-line front end for the shared tool catalog. Each tool is addressed by name and
/// accepts its schema parameters as `--name value` flags (plus `--input` for raw JSON).
enum AgentCommandLine {
    struct GlobalOptions {
        var home: String?
        var cache: String?
        var allowWrites = false
        var json = false
        var exiftool: String?
    }

    static func run(arguments: [String]) async -> Int32 {
        do {
            return try await execute(arguments: arguments)
        } catch {
            writeStderr("错误：\(errorDescription(error))\n")
            if case AgentError.usage = error { return 2 }
            if case AgentError.writeDisabled = error { return 2 }
            return 1
        }
    }

    static func execute(arguments: [String]) async throws -> Int32 {
        var options = GlobalOptions()
        var index = 0
        var command: String?
        var rest: [String] = []

        while index < arguments.count {
            let arg = arguments[index]
            if arg == "--help" || arg == "-h" {
                printGeneralHelp()
                return 0
            }
            if try consumeGlobal(arguments, index: &index, options: &options) { continue }
            if arg.hasPrefix("-") {
                throw AgentError.usage("未知选项：\(arg)")
            }
            command = arg
            rest = Array(arguments[(index + 1)...])
            break
        }

        applyEnvironmentOverrides(options)

        guard let command else {
            printGeneralHelp()
            return 0
        }

        switch command {
        case "help":
            if let name = rest.first(where: { !$0.hasPrefix("-") }) {
                guard let tool = AgentToolCatalog.tool(named: name) else {
                    throw AgentError.usage("未知工具：\(name)")
                }
                printToolHelp(tool)
            } else {
                printGeneralHelp()
            }
            return 0

        case "tools":
            var toolOptions = options
            var toolIndex = 0
            while toolIndex < rest.count {
                if rest[toolIndex] == "--help" || rest[toolIndex] == "-h" {
                    printGeneralHelp()
                    return 0
                }
                if try consumeGlobal(rest, index: &toolIndex, options: &toolOptions) { continue }
                throw AgentError.usage("tools 不支持参数：\(rest[toolIndex])")
            }
            let tools = AgentToolCatalog.available(allowWrites: toolOptions.allowWrites)
            if toolOptions.json {
                let payload = JSONValue.object(["tools": .array(tools.map { tool in
                    .dict([
                        ("name", .string(tool.name)),
                        ("summary", .string(tool.summary)),
                        ("writes", .bool(tool.writes))
                    ])
                })])
                print(AgentJSON.string(payload, pretty: true))
            } else {
                for tool in tools {
                    print("\(tool.name) — \(tool.summary)\(tool.writes ? "（写入）" : "")")
                }
            }
            return 0

        case "mcp":
            var mcpOptions = options
            var mcpIndex = 0
            while mcpIndex < rest.count {
                let arg = rest[mcpIndex]
                if arg == "--help" || arg == "-h" {
                    printMCPHelp()
                    return 0
                }
                if try consumeGlobal(rest, index: &mcpIndex, options: &mcpOptions) { continue }
                throw AgentError.usage("mcp 不支持参数：\(arg)")
            }
            applyEnvironmentOverrides(mcpOptions)
            let environment = AgentEnvironment.resolve(home: mcpOptions.home, cache: mcpOptions.cache,
                                                       allowWrites: mcpOptions.allowWrites)
            guard environment.mcpEnabled else {
                throw AgentError.unavailable("MCP 服务已关闭。请在 SwiftCull「设置 → 自动化」中打开「启用 MCP 服务」后重试。")
            }
            return await MCPServer.run(environment: environment)

        default:
            break
        }

        guard let tool = AgentToolCatalog.tool(named: command) else {
            let names = AgentToolCatalog.all.map(\.name).joined(separator: "、")
            throw AgentError.usage("未知命令：\(command)。可用命令：tools、help、mcp、\(names)")
        }

        let parsed = try parseToolArguments(rest, tool: tool, options: &options)
        applyEnvironmentOverrides(options)
        if parsed.help {
            printToolHelp(tool)
            return 0
        }
        let environment = AgentEnvironment.resolve(home: options.home, cache: options.cache,
                                                   allowWrites: options.allowWrites)
        let service = AgentService(environment: environment)
        let raw: JSONValue = .object(parsed.values)
        let input = try tool.validate(raw)
        let output = try await service.execute(tool: tool, input: input)
        if options.json {
            print(AgentJSON.string(output, pretty: true))
        } else {
            print(renderHuman(tool: tool.name, output: output))
        }
        return 0
    }

    // MARK: - Argument parsing

    private struct ParsedToolArguments {
        var values: [String: JSONValue]
        var help: Bool
    }

    private static func parseToolArguments(_ arguments: [String], tool: AgentTool,
                                           options: inout GlobalOptions) throws -> ParsedToolArguments {
        var values: [String: JSONValue] = [:]
        var help = false
        var index = 0
        let parameterNames = Set(tool.parameters.map(\.name))

        while index < arguments.count {
            let arg = arguments[index]
            if arg == "--help" || arg == "-h" {
                help = true
                index += 1
                continue
            }
            if arg == "--input" || arg.hasPrefix("--input=") {
                guard let raw = try consumeValue(arguments, index: &index, name: "--input") else {
                    throw AgentError.usage("选项 --input 需要一个 JSON 对象。")
                }
                let parsed = try AgentJSON.parse(raw)
                guard case .object(let dict) = parsed else {
                    throw AgentError.usage("--input 需要 JSON 对象。")
                }
                for (key, value) in dict {
                    guard parameterNames.contains(key) else {
                        throw AgentError.usage("--input 中包含未知参数：\(key)")
                    }
                    values[key] = value
                }
                continue
            }

            let body = arg.hasPrefix("--") ? String(arg.dropFirst(2)) : ""
            let flagName: String
            let inline: String?
            if let eq = body.firstIndex(of: "=") {
                flagName = String(body[..<eq])
                inline = String(body[body.index(after: eq)...])
            } else {
                flagName = body
                inline = nil
            }

            if !parameterNames.contains(flagName) {
                if try consumeGlobal(arguments, index: &index, options: &options) { continue }
                if arg.hasPrefix("--") {
                    throw AgentError.usage("未知选项：\(arg)。可用选项：\(tool.parameters.map { "--" + $0.name }.joined(separator: "、"))")
                }
                throw AgentError.usage("无法识别的参数：\(arg)（请使用 --参数名 值 的形式）")
            }

            guard let param = tool.parameters.first(where: { $0.name == flagName }) else { continue }
            switch param.kind {
            case .boolean:
                var value = "true"
                if let inline {
                    value = inline
                    index += 1
                } else if index + 1 < arguments.count,
                          arguments[index + 1].lowercased() == "true" || arguments[index + 1].lowercased() == "false" {
                    value = arguments[index + 1]
                    index += 2
                } else {
                    index += 1
                }
                values[flagName] = try coerce(value, kind: .boolean, name: flagName)
            case .stringArray:
                let raw: String
                if let inline {
                    raw = inline
                    index += 1
                } else {
                    guard index + 1 < arguments.count else {
                        throw AgentError.usage("选项 --\(flagName) 需要一个值。")
                    }
                    raw = arguments[index + 1]
                    index += 2
                }
                var array = values[flagName]?.arrayValue ?? []
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix("[") {
                    let parsed = try AgentJSON.parse(trimmed)
                    guard let items = parsed.arrayValue, items.allSatisfy({ $0.stringValue != nil }) else {
                        throw AgentError.usage("参数 --\(flagName) 需要字符串数组。")
                    }
                    array.append(contentsOf: items)
                } else {
                    array.append(.string(raw))
                }
                values[flagName] = .array(array)
            default:
                let raw: String
                if let inline {
                    raw = inline
                    index += 1
                } else {
                    guard index + 1 < arguments.count else {
                        throw AgentError.usage("选项 --\(flagName) 需要一个值。")
                    }
                    raw = arguments[index + 1]
                    index += 2
                }
                values[flagName] = try coerce(raw, kind: param.kind, name: flagName)
            }
        }
        return ParsedToolArguments(values: values, help: help)
    }

    private static func consumeGlobal(_ arguments: [String], index: inout Int,
                                      options: inout GlobalOptions) throws -> Bool {
        let arg = arguments[index]
        if arg == "--json" {
            options.json = true
            index += 1
            return true
        }
        if arg == "--allow-writes" {
            options.allowWrites = true
            index += 1
            return true
        }
        if let value = try consumeValue(arguments, index: &index, name: "--home") {
            options.home = value
            return true
        }
        if let value = try consumeValue(arguments, index: &index, name: "--cache") {
            options.cache = value
            return true
        }
        if let value = try consumeValue(arguments, index: &index, name: "--exiftool") {
            options.exiftool = value
            return true
        }
        return false
    }

    private static func consumeValue(_ arguments: [String], index: inout Int, name: String) throws -> String? {
        let arg = arguments[index]
        if arg == name {
            guard index + 1 < arguments.count else {
                throw AgentError.usage("选项 \(name) 需要一个值。")
            }
            let value = arguments[index + 1]
            index += 2
            return value
        }
        let prefix = name + "="
        if arg.hasPrefix(prefix) {
            let value = String(arg.dropFirst(prefix.count))
            index += 1
            return value
        }
        return nil
    }

    private static func coerce(_ raw: String, kind: ToolParam.Kind, name: String) throws -> JSONValue {
        switch kind {
        case .string:
            return .string(raw)
        case .integer:
            guard let value = Int(raw) else {
                throw AgentError.usage("参数 --\(name) 需要整数：\(raw)")
            }
            return .int(value)
        case .number:
            guard let value = Double(raw) else {
                throw AgentError.usage("参数 --\(name) 需要数字：\(raw)")
            }
            return .double(value)
        case .boolean:
            switch raw.lowercased() {
            case "true", "1", "yes": return .bool(true)
            case "false", "0", "no": return .bool(false)
            default: throw AgentError.usage("参数 --\(name) 需要 true 或 false：\(raw)")
            }
        case .stringArray:
            return .string(raw)
        }
    }

    private static func applyEnvironmentOverrides(_ options: GlobalOptions) {
        if let exiftool = options.exiftool {
            let expanded = (exiftool as NSString).expandingTildeInPath
            setenv("SWIFTCULL_EXIFTOOL", expanded, 1)
        }
    }

    // MARK: - Output

    private static func renderHuman(tool: String, output: JSONValue) -> String {
        switch tool {
        case "list_photos", "search":
            let total = output["total"]?.intValue ?? 0
            let photos = output["photos"]?.arrayValue ?? []
            var lines = ["共 \(total) 张，显示 \(photos.count) 条"]
            lines.append(contentsOf: photos.map(photoLine))
            return lines.joined(separator: "\n")
        case "find_similar":
            let photos = output["photos"]?.arrayValue ?? []
            var lines = ["找到 \(output["total"]?.intValue ?? photos.count) 张相似照片，显示 \(photos.count) 张"]
            for photo in photos {
                let score = photo["score"]?.doubleValue.map { String(format: " 相似度 %.3f", $0) } ?? ""
                lines.append(photoLine(photo) + score)
            }
            return lines.joined(separator: "\n")
        case "list_bursts":
            let groups = output["groups"]?.arrayValue ?? []
            var lines = ["共 \(output["total"]?.intValue ?? groups.count) 个连拍组，显示 \(groups.count) 组"]
            for group in groups {
                let members = group["photos"]?.arrayValue ?? []
                let names = members.compactMap { $0["name"]?.stringValue }.joined(separator: "、")
                lines.append("· \(members.count) 张：\(names)")
            }
            return lines.joined(separator: "\n")
        default:
            return AgentJSON.string(output, pretty: true)
        }
    }

    private static func photoLine(_ photo: JSONValue) -> String {
        let rating = photo["rating"]?.intValue ?? 0
        let stars = String(repeating: "★", count: rating) + String(repeating: "☆", count: max(0, 5 - rating))
        var detail = ""
        if let label = photo["label"]?.stringValue { detail += " [\(label)]" }
        if let flag = photo["flag"]?.stringValue, flag != "unflagged" { detail += " [\(flag)]" }
        let day = photo["day"]?.stringValue ?? "----------"
        let name = photo["name"]?.stringValue ?? ""
        let path = photo["path"]?.stringValue ?? ""
        return "\(stars) \(day) \(name)\(detail)  \(path)"
    }

    private static func writeStderr(_ text: String) {
        FileHandle.standardError.write(Data(text.utf8))
    }

    private static func errorDescription(_ error: Error) -> String {
        if let described = error as? LocalizedError, let message = described.errorDescription {
            return message
        }
        return error.localizedDescription
    }

    // MARK: - Help

    private static func printGeneralHelp() {
        print("""
        SwiftCull CLI — 与 macOS 应用同源的图库命令行接口

        用法：
          swiftcull <工具> [选项] [--json]
          swiftcull tools [--allow-writes] [--json]
          swiftcull help [工具]
          swiftcull mcp [--allow-writes] [--home <目录>] [--cache <目录>]

        工具：
        \(AgentToolCatalog.all.map { "  \($0.name.padding(toLength: 24, withPad: " ", startingAt: 0))\($0.summary)" }.joined(separator: "\n"))

        全局选项：
          --json              以 JSON 输出（默认人类可读）
          --allow-writes      强制启用写入工具（默认读取「设置 → 自动化」开关）
          --home <目录>       图库数据目录（默认 ~/Library/Application Support/SwiftCull）
          --cache <目录>      缓存目录（默认 ~/Library/Caches/SwiftCull）
          --exiftool <路径>   指定 ExifTool 可执行文件
          -h, --help          显示帮助

        环境变量：SWIFTCULL_HOME、SWIFTCULL_CACHE、SWIFTCULL_ALLOW_WRITES=1、SWIFTCULL_EXIFTOOL
        """)
    }

    private static func printMCPHelp() {
        print("""
        用法：swiftcull mcp [选项]

        以 MCP Server（stdio，换行分隔 JSON-RPC 2.0）运行，供 Claude Desktop、Cursor、Claude Code 等客户端调用。
        需要先在 SwiftCull「设置 → 自动化」中打开「启用 MCP 服务」。
        工具定义与命令行共用同一来源。写入权限默认读取同一页的「允许写入」开关，
        也可用 --allow-writes 强制开启，或设 SWIFTCULL_ALLOW_WRITES=0/1 覆盖。

        选项：
          --allow-writes     强制启用写入工具（set_rating、set_label、set_flag、收藏夹、虚拟回收站）
          --home <目录>      图库数据目录
          --cache <目录>     缓存目录
          --exiftool <路径>  指定 ExifTool 可执行文件
        """)
    }

    private static func printToolHelp(_ tool: AgentTool) {
        var lines: [String] = []
        lines.append("用法：swiftcull \(tool.name) [选项]")
        lines.append("")
        lines.append("\(tool.summary)\(tool.writes ? "（写入操作，需 --allow-writes）" : "")")
        lines.append(tool.description)
        lines.append("")
        lines.append("选项：")
        if tool.parameters.isEmpty {
            lines.append("  （无可选参数）")
        }
        for param in tool.parameters {
            let typeName: String
            switch param.kind {
            case .string: typeName = param.enumValues.map { $0.joined(separator: "|") } ?? "string"
            case .integer: typeName = "int"
            case .number: typeName = "number"
            case .boolean: typeName = "bool"
            case .stringArray: typeName = "string[]（可重复；或 JSON 数组）"
            }
            lines.append("  --\(param.name) <\(typeName)>\(param.required ? " [必填]" : "")  \(param.description)")
        }
        lines.append("  --input <json>        用 JSON 对象传入全部参数")
        lines.append("  --json                以 JSON 输出")
        if tool.writes {
            lines.append("  --allow-writes        启用写入")
        }
        lines.append("  --home <目录> / --cache <目录> / --exiftool <路径>")
        lines.append("  -h, --help            显示帮助")
        print(lines.joined(separator: "\n"))
    }
}
