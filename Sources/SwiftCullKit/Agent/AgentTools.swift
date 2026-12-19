import Foundation

/// Validated tool arguments. Accessors assume `AgentTool.validate` has already run.
struct ToolInput: Sendable {
    let values: [String: JSONValue]

    var keys: [String] { Array(values.keys) }

    func optionalString(_ key: String) -> String? {
        values[key]?.stringValue
    }

    func requiredString(_ key: String) throws -> String {
        guard let value = optionalString(key) else {
            throw AgentError.usage("缺少必填参数：\(key)")
        }
        return value
    }

    func optionalInt(_ key: String) -> Int? {
        values[key]?.intValue
    }

    func requiredInt(_ key: String) throws -> Int {
        guard let value = optionalInt(key) else {
            throw AgentError.usage("缺少必填参数：\(key)")
        }
        return value
    }

    func optionalDouble(_ key: String) -> Double? {
        values[key]?.doubleValue
    }

    func requiredStrings(_ key: String) throws -> [String] {
        guard let array = values[key]?.arrayValue else {
            throw AgentError.usage("缺少必填参数：\(key)")
        }
        return array.compactMap(\.stringValue)
    }
}

struct ToolParam: Sendable {
    enum Kind: Sendable {
        case string, integer, number, boolean, stringArray
    }

    let name: String
    let kind: Kind
    let description: String
    var required = false
    var enumValues: [String]?
    var minimum: Double?
    var maximum: Double?

    init(_ name: String, _ kind: Kind, _ description: String, required: Bool = false,
         enumValues: [String]? = nil, minimum: Double? = nil, maximum: Double? = nil) {
        self.name = name
        self.kind = kind
        self.description = description
        self.required = required
        self.enumValues = enumValues
        self.minimum = minimum
        self.maximum = maximum
    }

    var schema: JSONValue {
        var result: [String: JSONValue] = ["description": .string(description)]
        switch kind {
        case .string: result["type"] = .string("string")
        case .integer: result["type"] = .string("integer")
        case .number: result["type"] = .string("number")
        case .boolean: result["type"] = .string("boolean")
        case .stringArray:
            result["type"] = .string("array")
            result["items"] = .object(["type": .string("string")])
        }
        if let enumValues {
            result["enum"] = .array(enumValues.map { .string($0) })
        }
        if let minimum {
            result["minimum"] = kind == .integer ? .int(Int(minimum)) : .double(minimum)
        }
        if let maximum {
            result["maximum"] = kind == .integer ? .int(Int(maximum)) : .double(maximum)
        }
        return .object(result)
    }

    func validate(_ value: JSONValue) throws {
        switch kind {
        case .string:
            guard let text = value.stringValue else {
                throw AgentError.usage("参数 \(name) 需要字符串。")
            }
            if let enumValues, !enumValues.contains(text) {
                throw AgentError.usage("参数 \(name) 只能是：\(enumValues.joined(separator: "、"))。")
            }
        case .integer:
            guard let number = value.intValue else {
                throw AgentError.usage("参数 \(name) 需要整数。")
            }
            try validateRange(Double(number))
        case .number:
            guard let number = value.doubleValue else {
                throw AgentError.usage("参数 \(name) 需要数字。")
            }
            try validateRange(number)
        case .boolean:
            guard value.boolValue != nil else {
                throw AgentError.usage("参数 \(name) 需要布尔值。")
            }
        case .stringArray:
            guard let items = value.arrayValue, items.allSatisfy({ $0.stringValue != nil }) else {
                throw AgentError.usage("参数 \(name) 需要字符串数组。")
            }
            if items.isEmpty {
                throw AgentError.usage("参数 \(name) 不能为空数组。")
            }
        }
    }

    private func validateRange(_ number: Double) throws {
        guard number.isFinite else {
            throw AgentError.usage("参数 \(name) 需要有效数字。")
        }
        if let minimum, number < minimum {
            throw AgentError.usage("参数 \(name) 不能小于 \(Self.format(minimum))。")
        }
        if let maximum, number > maximum {
            throw AgentError.usage("参数 \(name) 不能大于 \(Self.format(maximum))。")
        }
    }

    private static func format(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }
}

/// A single tool definition shared by the CLI and the MCP server.
struct AgentTool: Sendable {
    let name: String
    let summary: String
    let description: String
    let parameters: [ToolParam]
    let writes: Bool
    let handler: @Sendable (ToolInput, AgentService) async throws -> JSONValue

    var inputSchema: JSONValue {
        var properties: [String: JSONValue] = [:]
        var required: [JSONValue] = []
        for param in parameters {
            properties[param.name] = param.schema
            if param.required { required.append(.string(param.name)) }
        }
        var schema: [String: JSONValue] = [
            "type": .string("object"),
            "properties": .object(properties),
            "additionalProperties": .bool(false)
        ]
        if !required.isEmpty { schema["required"] = .array(required) }
        return .object(schema)
    }

    func validate(_ raw: JSONValue?) throws -> ToolInput {
        let value = raw ?? .object([:])
        guard case .object(let dict) = value else {
            throw AgentError.usage("参数必须是 JSON 对象。")
        }
        let byName = Dictionary(uniqueKeysWithValues: parameters.map { ($0.name, $0) })
        for key in dict.keys.sorted() where byName[key] == nil {
            throw AgentError.usage("未知参数：\(key)")
        }
        var cleaned: [String: JSONValue] = [:]
        for param in parameters {
            guard let rawValue = dict[param.name], rawValue != .null else {
                if param.required { throw AgentError.usage("缺少必填参数：\(param.name)") }
                continue
            }
            try param.validate(rawValue)
            cleaned[param.name] = rawValue
        }
        return ToolInput(values: cleaned)
    }
}

enum AgentToolCatalog {
    static let writeNote = "写入 SwiftCull 的 Edits.sqlite，不修改原片、不写 XMP 侧车。"

    private static let paths = ToolParam("paths", .stringArray,
        "照片主文件绝对路径（list_photos/search/get_photo 返回的 path，也接受 RAW 伙伴路径）。", required: true)
    private static let offset = ToolParam("offset", .integer, "跳过的条目数，默认 0。", minimum: 0)
    private static let limit = ToolParam("limit", .integer, "返回条目上限，默认 50，最大 500。", minimum: 1, maximum: 500)

    static let all: [AgentTool] = [
        AgentTool(
            name: "library_status", summary: "查看图库状态",
            description: "返回 SwiftCull 图库的目录路径、照片和文件夹数量、收藏夹数量、搜索索引占用、ExifTool 可用性与写入权限。",
            parameters: [], writes: false,
            handler: { input, service in try service.libraryStatus(input) }
        ),
        AgentTool(
            name: "list_folders", summary: "列出已导入的文件夹",
            description: "列出图库中已导入的文件夹路径、是否递归、当前激活文件夹和照片数量。",
            parameters: [], writes: false,
            handler: { input, service in try service.listFolders(input) }
        ),
        AgentTool(
            name: "list_photos", summary: "按条件列出照片",
            description: "按范围、星级、颜色标签、旗标、相机、镜头和拍摄日期筛选照片。默认返回全图库未删除照片。先用 list_folders、list_collections、list_smart_folders 获取可用的 folder、collection、smart_folder 取值。",
            parameters: [
                ToolParam("source", .string, "照片范围，默认 all。", enumValues: ["all", "trash", "folder", "collection", "smart_folder"]),
                ToolParam("folder", .string, "source=folder 时的文件夹路径。"),
                ToolParam("collection", .string, "source=collection 时的收藏夹 UUID 或名称。"),
                ToolParam("smart_folder", .string, "source=smart_folder 时的智能文件夹 ID（见 list_smart_folders）。"),
                ToolParam("rating", .integer, "精确星级 0–5。", minimum: 0, maximum: 5),
                ToolParam("min_rating", .integer, "最低星级 0–5。", minimum: 0, maximum: 5),
                ToolParam("max_rating", .integer, "最高星级 0–5。", minimum: 0, maximum: 5),
                ToolParam("label", .string, "颜色标签；none 表示无标签。", enumValues: ["red", "yellow", "green", "blue", "purple", "none"]),
                ToolParam("flag", .string, "旗标。", enumValues: ["picked", "rejected", "unflagged"]),
                ToolParam("camera", .string, "相机型号精确匹配（如 \"ILCE-7M4\"）。"),
                ToolParam("lens", .string, "镜头型号精确匹配。"),
                ToolParam("from", .string, "拍摄日期下限，YYYY-MM-DD。"),
                ToolParam("to", .string, "拍摄日期上限，YYYY-MM-DD。"),
                limit, offset
            ], writes: false,
            handler: { input, service in try service.listPhotos(input) }
        ),
        AgentTool(
            name: "get_photo", summary: "读取单张照片的完整信息",
            description: "返回单张照片的拍摄参数、星级/标签/旗标、地址与坐标、所在收藏夹、虚拟回收站状态、SQLite 编辑值和已缓存的场景标签/OCR 文本。",
            parameters: [
                ToolParam("path", .string, "照片主文件绝对路径。", required: true)
            ], writes: false,
            handler: { input, service in try service.getPhoto(input) }
        ),
        AgentTool(
            name: "search", summary: "自然语言搜索照片",
            description: "解析自然语言中的日期（年月日、季节、相对日期）、星级与场景词，结合文件名、相机/镜头、地址、OCR 文本和本机 Vision 场景标签排序匹配。场景标签与 OCR 依赖桌面应用已建立搜索索引；本工具不使用 SigLIP 2 语义向量。",
            parameters: [
                ToolParam("query", .string, "自然语言搜索词，例如 \"去年秋天的星空 4星\"。", required: true),
                ToolParam("source", .string, "搜索范围，默认 all。", enumValues: ["all", "trash", "collection"]),
                ToolParam("collection", .string, "source=collection 时的收藏夹 UUID 或名称。"),
                limit, offset
            ], writes: false,
            handler: { input, service in try service.search(input) }
        ),
        AgentTool(
            name: "find_similar", summary: "查找视觉相似照片",
            description: "使用搜索索引中已缓存的 SigLIP 2 图像向量，按余弦相似度找出与参考照片相似的照片。需要先在 SwiftCull 中启用「AI 语义搜索」并完成索引；不会自动下载模型或编码图像。",
            parameters: [
                ToolParam("path", .string, "参考照片主文件绝对路径。", required: true),
                ToolParam("limit", .integer, "返回数量上限，默认 20，最大 200。", minimum: 1, maximum: 200),
                ToolParam("threshold", .number, "相似度下限 0–1，默认 0.55。", minimum: 0, maximum: 1)
            ], writes: false,
            handler: { input, service in try service.findSimilar(input) }
        ),
        AgentTool(
            name: "library_stats", summary: "读取全图库看板统计",
            description: "返回全图库统计：空间释放漏斗、星级分布、焦段/光圈/快门/ISO 分布、镜头效率、年度与小时分布、地点统计、色彩基因、未看精选和连拍洞察。数据量较大。",
            parameters: [], writes: false,
            handler: { input, service in try await service.libraryStats(input) }
        ),
        AgentTool(
            name: "list_collections", summary: "列出收藏夹",
            description: "列出收藏夹的 UUID、名称、图标、照片数量和创建时间。UUID 或名称可用于 list_photos/search 的 collection 参数以及收藏夹写入工具。",
            parameters: [], writes: false,
            handler: { input, service in try service.listCollections(input) }
        ),
        AgentTool(
            name: "list_smart_folders", summary: "列出智能文件夹及数量",
            description: "列出内置与自定义智能文件夹的 ID、标题、分组和当前照片数量。质量检查分组基于桌面应用已缓存的本地照片检查结果。ID 可用于 list_photos 的 smart_folder 参数。",
            parameters: [], writes: false,
            handler: { input, service in try service.listSmartFolders(input) }
        ),
        AgentTool(
            name: "list_bursts", summary: "列出连拍分组",
            description: "基于拍摄时间、器材和焦段元数据把未删除照片分组为连拍组（不读取视觉特征）。",
            parameters: [
                ToolParam("limit", .integer, "返回组数上限，默认 20，最大 200。", minimum: 1, maximum: 200),
                offset
            ], writes: false,
            handler: { input, service in try service.listBursts(input) }
        ),

        // MARK: Writes

        AgentTool(
            name: "set_rating", summary: "设置照片星级",
            description: "把照片星级设为 0–5。写入 Edits.sqlite 的编辑记录，不修改原片、不写 XMP 侧车。需要启用写入权限。",
            parameters: [
                paths,
                ToolParam("rating", .integer, "星级 0–5，0 表示取消星级。", required: true, minimum: 0, maximum: 5)
            ], writes: true,
            handler: { input, service in try service.setRating(input) }
        ),
        AgentTool(
            name: "set_label", summary: "设置颜色标签",
            description: "设置红/黄/绿/蓝/紫颜色标签，或传 none 清除。写入 Edits.sqlite，不修改原片。需要启用写入权限。",
            parameters: [
                paths,
                ToolParam("label", .string, "颜色标签；none 表示清除。", required: true,
                          enumValues: ["red", "yellow", "green", "blue", "purple", "none"])
            ], writes: true,
            handler: { input, service in try service.setLabel(input) }
        ),
        AgentTool(
            name: "set_flag", summary: "设置选取/排除旗标",
            description: "把照片标记为选取（picked）、排除（rejected）或取消旗标（unflagged）。写入 Edits.sqlite，不修改原片。需要启用写入权限。",
            parameters: [
                paths,
                ToolParam("flag", .string, "旗标状态。", required: true,
                          enumValues: ["picked", "rejected", "unflagged"])
            ], writes: true,
            handler: { input, service in try service.setFlag(input) }
        ),
        AgentTool(
            name: "add_to_collection", summary: "把照片加入收藏夹",
            description: "把照片加入现有收藏夹。收藏夹可用 UUID 或名称指定。需要启用写入权限。",
            parameters: [
                ToolParam("collection", .string, "收藏夹 UUID 或名称（见 list_collections）。", required: true),
                paths
            ], writes: true,
            handler: { input, service in try service.addToCollection(input) }
        ),
        AgentTool(
            name: "remove_from_collection", summary: "把照片移出收藏夹",
            description: "从现有收藏夹移除照片（不影响原片和其他收藏夹）。需要启用写入权限。",
            parameters: [
                ToolParam("collection", .string, "收藏夹 UUID 或名称（见 list_collections）。", required: true),
                paths
            ], writes: true,
            handler: { input, service in try service.removeFromCollection(input) }
        ),
        AgentTool(
            name: "move_to_trash", summary: "把照片移入虚拟回收站",
            description: "把照片移入 SwiftCull 虚拟回收站：原片留在原目录，同时从所有收藏夹移除。不移动文件到系统废纸篓、不删除原片。需要启用写入权限。",
            parameters: [paths], writes: true,
            handler: { input, service in try service.moveToTrash(input) }
        ),
        AgentTool(
            name: "restore_from_trash", summary: "从虚拟回收站恢复照片",
            description: "撤销虚拟回收站标记，让照片重新出现在图库中。不移动文件、不修改原片。需要启用写入权限。",
            parameters: [paths], writes: true,
            handler: { input, service in try service.restoreFromTrash(input) }
        )
    ]

    static func tool(named name: String) -> AgentTool? {
        all.first { $0.name == name }
    }

    static func available(allowWrites: Bool) -> [AgentTool] {
        all.filter { allowWrites || !$0.writes }
    }
}
