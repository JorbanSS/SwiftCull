import Foundation

/// Minimal MCP server over newline-delimited JSON-RPC 2.0 on stdio. It intentionally has
/// no third-party dependencies: the protocol surface needed here is small and this keeps
/// the package offline-buildable. Only protocol messages go to stdout; logs use stderr.
enum MCPServer {
    static let serverName = "swiftcull"
    static let serverVersion = "1.0.0"
    static let latestProtocolVersion = "2025-06-18"
    static let supportedProtocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]
    static let instructions = """
    SwiftCull 本地照片筛选与整理图库。默认只读；写入工具需要在 SwiftCull「设置 → 自动化」中开启写入，\
    或在启动时传 --allow-writes（环境变量 SWIFTCULL_ALLOW_WRITES=1）。\
    使用 list_folders / list_collections / list_smart_folders 探索图库，再用 list_photos / search / get_photo 读取照片。\
    照片以主文件绝对路径（path）标识。
    """

    static func run(environment: AgentEnvironment) async -> Int32 {
        let service = AgentService(environment: environment)
        log("SwiftCull MCP server 已启动（stdio，写入：\(environment.allowWrites ? "开启" : "关闭")）")
        let input = FileHandle.standardInput
        let output = FileHandle.standardOutput
        var buffer = Data()
        while true {
            let chunk = input.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                var line = buffer.subdata(in: buffer.startIndex..<newline)
                buffer.removeSubrange(buffer.startIndex...newline)
                if line.last == 0x0D { line.removeLast() }
                if line.isEmpty { continue }
                if let response = await handle(line: line, service: service, environment: environment) {
                    write(response, to: output)
                }
            }
        }
        if !buffer.isEmpty {
            if buffer.last == 0x0D { buffer.removeLast() }
            if !buffer.isEmpty, let response = await handle(line: buffer, service: service, environment: environment) {
                write(response, to: output)
            }
        }
        return 0
    }

    static func handle(line: Data, service: AgentService, environment: AgentEnvironment) async -> JSONValue? {
        guard let message = try? JSONDecoder().decode(JSONValue.self, from: line) else {
            return errorResponse(id: nil, code: -32700, message: "Parse error")
        }
        return await handle(message: message, service: service, environment: environment)
    }

    static func handle(message: JSONValue, service: AgentService,
                       environment: AgentEnvironment) async -> JSONValue? {
        guard case .object(let object) = message else {
            return errorResponse(id: nil, code: -32600, message: "Invalid Request")
        }
        let id = object["id"]
        let hasID = id != nil && id != .null
        guard object["jsonrpc"]?.stringValue == "2.0", let method = object["method"]?.stringValue else {
            return hasID ? errorResponse(id: id, code: -32600, message: "Invalid Request") : nil
        }
        let params = object["params"] ?? .object([:])

        // Notifications (including notifications/initialized and notifications/cancelled)
        // never receive a response.
        guard hasID, let id else { return nil }

        switch method {
        case "initialize":
            let requested = params["protocolVersion"]?.stringValue
            let negotiated = requested.flatMap { supportedProtocolVersions.contains($0) ? $0 : nil }
                ?? latestProtocolVersion
            let result = JSONValue.dict([
                ("protocolVersion", .string(negotiated)),
                ("capabilities", JSONValue.object(["tools": JSONValue.object(["listChanged": .bool(false)])])),
                ("serverInfo", JSONValue.object([
                    "name": .string(serverName),
                    "version": .string(serverVersion)
                ])),
                ("instructions", .string(instructions))
            ])
            return resultResponse(id: id, result: result)

        case "ping":
            return resultResponse(id: id, result: .object([:]))

        case "tools/list":
            let tools = AgentToolCatalog.available(allowWrites: environment.allowWrites).map { tool in
                JSONValue.object([
                    "name": .string(tool.name),
                    "description": .string("\(tool.summary)。\(tool.description)"),
                    "inputSchema": tool.inputSchema
                ])
            }
            return resultResponse(id: id, result: .object(["tools": .array(tools)]))

        case "tools/call":
            let name = params["name"]?.stringValue ?? ""
            guard let tool = AgentToolCatalog.tool(named: name) else {
                return errorResponse(id: id, code: -32602, message: "Unknown tool: \(name)")
            }
            let arguments = params["arguments"] ?? .object([:])
            do {
                if tool.writes && !environment.allowWrites { throw AgentError.writeDisabled }
                let input = try tool.validate(arguments)
                let output = try await service.execute(tool: tool, input: input)
                var result: [String: JSONValue] = [
                    "content": .array([.object([
                        "type": .string("text"),
                        "text": .string(AgentJSON.string(output, pretty: true))
                    ])]),
                    "isError": .bool(false)
                ]
                if case .object = output { result["structuredContent"] = output }
                return resultResponse(id: id, result: .object(result))
            } catch {
                let message = errorDescription(error)
                return resultResponse(id: id, result: .object([
                    "content": .array([.object([
                        "type": .string("text"),
                        "text": .string("错误：\(message)")
                    ])]),
                    "isError": .bool(true)
                ]))
            }

        default:
            return errorResponse(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    private static func resultResponse(id: JSONValue, result: JSONValue) -> JSONValue {
        .object(["jsonrpc": .string("2.0"), "id": id, "result": result])
    }

    private static func errorResponse(id: JSONValue?, code: Int, message: String) -> JSONValue {
        .object([
            "jsonrpc": .string("2.0"),
            "id": id ?? .null,
            "error": .object(["code": .int(code), "message": .string(message)])
        ])
    }

    private static func errorDescription(_ error: Error) -> String {
        if let described = error as? LocalizedError, let message = described.errorDescription {
            return message
        }
        return error.localizedDescription
    }

    private static func write(_ value: JSONValue, to handle: FileHandle) {
        let line = AgentJSON.string(value) + "\n"
        try? handle.write(contentsOf: Data(line.utf8))
    }

    static func log(_ message: String) {
        FileHandle.standardError.write(Data("[swiftcull-mcp] \(message)\n".utf8))
    }
}
