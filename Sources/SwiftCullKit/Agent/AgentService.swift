import Foundation

/// All headless operations shared by the CLI and the MCP server. Every call reloads the
/// library snapshot from disk, so edits made by the desktop app or another agent are
/// visible on the next call without long-lived state drifting out of sync.
struct AgentService: Sendable {
    let environment: AgentEnvironment

    init(environment: AgentEnvironment) {
        self.environment = environment
    }

    func execute(tool: AgentTool, input: ToolInput) async throws -> JSONValue {
        if tool.writes && !environment.allowWrites { throw AgentError.writeDisabled }
        return try await tool.handler(input, self)
    }

    func library() throws -> AgentLibrary {
        try AgentLibrary.load(environment)
    }

    // MARK: - Read-only tools

    func libraryStatus(_ input: ToolInput) throws -> JSONValue {
        let lib = try library()
        let exiftool = PhotoMetadata.executable
        let searchUsage = lib.searchIndex.usage()
        let missingCache = lib.metas.values.filter { !$0.hasCachedMetadata }.count
        let photos: JSONValue = .dict([
            ("kept", .int(lib.catalog.allPhotos.count)),
            ("in_trash", .int(lib.catalog.allDiscarded.count)),
            ("total", .int(lib.catalog.allPhotos.count + lib.catalog.allDiscarded.count))
        ])
        return .dict([
            ("writable", .bool(environment.allowWrites)),
            ("mcp_enabled", .bool(environment.mcpEnabled)),
            ("preferences", .dict([
                ("file", .string(AgentPreferences.url(in: environment.supportDirectory).path)),
                ("mcpEnabled", .bool(AgentPreferences.load(from: environment.supportDirectory).mcpEnabled)),
                ("allowWrites", .bool(AgentPreferences.load(from: environment.supportDirectory).allowWrites))
            ])),
            ("edits_database_exists", .bool(FileManager.default.fileExists(atPath: environment.sessionFile.path))),
            ("paths", .dict([
                ("support", .string(environment.supportDirectory.path)),
                ("session", .string(environment.sessionFile.path)),
                ("cache", .string(environment.cacheDirectory.path)),
                ("metadata_cache", .string(environment.metadataCacheRoot.path)),
                ("search_index", .string(environment.searchIndexRoot.path))
            ])),
            ("exiftool", .dict([
                ("available", .bool(FileManager.default.isReadableFile(atPath: exiftool.path))),
                ("path", .string(exiftool.path))
            ])),
            ("folders", .int(lib.workspace.folders.count)),
            ("photos", photos),
            ("collections", .int(lib.collections.count)),
            ("custom_categories", .int(lib.customCategories.count)),
            ("photos_without_metadata_cache", .int(missingCache)),
            ("search_index", .dict([
                ("files", .int(searchUsage.count)),
                ("bytes", .int(Int(searchUsage.bytes)))
            ])),
            ("warnings", .array(lib.warnings.map { .string($0) }))
        ])
    }

    func listFolders(_ input: ToolInput) throws -> JSONValue {
        let lib = try library()
        let active = lib.workspace.active.map { PhotoPath.canonical($0) }
        let folders = lib.workspace.folders.map { folder -> JSONValue in
            let path = PhotoPath.canonical(folder.url)
            let prefix = path.hasSuffix("/") ? path : path + "/"
            let count = lib.catalog.allPhotos.filter { photo in
                let candidate = PhotoPath.canonical(photo.id.path)
                if folder.recursive { return candidate.hasPrefix(prefix) }
                return (candidate as NSString).deletingLastPathComponent == path
            }.count
            return .dict([
                ("path", .string(folder.url.path)),
                ("recursive", .bool(folder.recursive)),
                ("photo_count", .int(count)),
                ("active", .bool(active == path))
            ])
        }
        return .dict([
            ("total", .int(folders.count)),
            ("active", lib.workspace.active.map { .string($0.path) }),
            ("folders", .array(folders)),
            ("excluded", .array((lib.workspace.excluded ?? []).sorted { $0.path < $1.path }.map { .string($0.path) }))
        ])
    }

    func listPhotos(_ input: ToolInput) throws -> JSONValue {
        let lib = try library()
        let scoped = try resolveScope(lib, input: input)
        let rating = input.optionalInt("rating")
        let minRating = input.optionalInt("min_rating")
        let maxRating = input.optionalInt("max_rating")
        let label = input.optionalString("label")
        let flag = input.optionalString("flag")
        let camera = input.optionalString("camera")
        let lens = input.optionalString("lens")
        let from = try input.optionalString("from").map { try validateDay($0, name: "from") }
        let to = try input.optionalString("to").map { try validateDay($0, name: "to") }
        if let from, let to, from > to { throw AgentError.usage("from 不能晚于 to。") }

        let (labelFilter, flagFilter) = try parseLabelAndFlag(label: label, flag: flag)

        let filtered = scoped.filter { photo in
            let meta = lib.meta(for: photo)
            if let rating, meta.rating != rating { return false }
            if let minRating, meta.rating < minRating { return false }
            if let maxRating, meta.rating > maxRating { return false }
            if let labelFilter, meta.label != labelFilter { return false }
            if let flagFilter, (meta.flag ?? .unflagged) != flagFilter { return false }
            if let camera, meta.capture.camera != camera.trimmingCharacters(in: .whitespaces) { return false }
            if let lens, meta.capture.lens != lens.trimmingCharacters(in: .whitespaces) { return false }
            if let from {
                let day = meta.capture.day
                if day.isEmpty || day < from { return false }
            }
            if let to {
                let day = meta.capture.day
                if day.isEmpty || day > to { return false }
            }
            return true
        }

        let (offset, limit) = pagination(input)
        let slice = Array(filtered.dropFirst(offset).prefix(limit))
        return .dict([
            ("total", .int(filtered.count)),
            ("offset", .int(offset)),
            ("limit", .int(limit)),
            ("photos", .array(slice.map { photoBrief($0, meta: lib.meta(for: $0)) }))
        ])
    }

    func getPhoto(_ input: ToolInput) throws -> JSONValue {
        let lib = try library()
        let path = try input.requiredString("path")
        guard let photo = lib.photo(atPath: path) else {
            throw AgentError.notFound("找不到照片：\(path)")
        }
        let meta = lib.meta(for: photo)
        let capture = meta.capture
        let canonical = PhotoPath.canonicalPath(for: photo)
        let memberships = lib.collections.filter { collection in
            collection.paths.contains { PhotoPath.canonical($0) == canonical }
        }.map { JSONValue.dict([("id", .string($0.id.uuidString)), ("name", .string($0.name))]) }

        var captureJSON: [String: JSONValue] = [
            "camera": .string(capture.camera),
            "make": .string(capture.make),
            "lens": .string(capture.lens),
            "day": .string(capture.day),
            "taken": .string(capture.taken),
            "iso": .int(capture.iso)
        ]
        if capture.focalLength > 0 { captureJSON["focal_length_mm"] = .double(capture.focalLength) }
        if capture.aperture > 0 { captureJSON["aperture"] = .double(capture.aperture) }
        if capture.exposureTime > 0 { captureJSON["exposure_time_s"] = .double(capture.exposureTime) }
        if !capture.location.isEmpty { captureJSON["location"] = .string(capture.location) }

        var addressJSON: JSONValue?
        if let address = meta.address {
            addressJSON = .dict([
                ("name", .string(address.name)),
                ("formatted", .string(address.formatted)),
                ("latitude", address.latitude.map { .double($0) }),
                ("longitude", address.longitude.map { .double($0) })
            ])
        }
        let coordinate = meta.coordinate ?? {
            guard let address = meta.address, let lat = address.latitude, let lon = address.longitude else { return nil }
            return PhotoCoordinate(latitude: lat, longitude: lon)
        }()
        let coordinateJSON = coordinate.map {
            JSONValue.object(["latitude": .double($0.latitude), "longitude": .double($0.longitude)])
        }

        var annotationJSON: JSONValue?
        if let record = lib.searchRecord(for: photo) {
            let labels = record.labels.sorted { $0.value > $1.value }.prefix(12)
            if !record.text.isEmpty || !labels.isEmpty {
                annotationJSON = .dict([
                    ("text", record.text.isEmpty ? nil : .string(record.text)),
                    ("labels", labels.isEmpty ? nil : .object(Dictionary(uniqueKeysWithValues: labels.map {
                        ($0.key, .double(Double($0.value)))
                    }))),
                    ("has_semantic_vector", .bool(record.semanticVector != nil))
                ])
            }
        }

        var trashJSON: JSONValue?
        if let entry = lib.trash[TrashMark.path(photo.id)] {
            trashJSON = .dict([("discarded_at", .string(Self.isoString(fromMilliseconds: entry.mark.discardedAt)))])
        }

        let edit = meta.edit
        let editJSON = JSONValue.dict([
            ("values", .object(Dictionary(uniqueKeysWithValues: edit.values.map { ($0.key, JSONValue.string($0.value)) }))),
            ("pending", .array(edit.pending.sorted().map { .string($0) }))
        ])

        return .dict([
            ("path", .string(photo.id.path)),
            ("raw", photo.raw.map { .string($0.path) }),
            ("files", .array(photo.files.map { .string($0.path) })),
            ("name", .string(photo.name)),
            ("format", .string(photo.format)),
            ("rating", .int(meta.rating)),
            ("label", meta.label.map { .string($0.rawValue.lowercased()) }),
            ("flag", .string(flagName(meta.flag))),
            ("size_bytes", lib.catalog.storage.sizes[photo.id].map { .int(Int($0)) }),
            ("capture", .object(captureJSON)),
            ("address", addressJSON),
            ("coordinate", coordinateJSON),
            ("in_trash", .bool(meta.inTrash)),
            ("trash", trashJSON),
            ("collections", .array(memberships)),
            ("edit", editJSON),
            ("annotation", annotationJSON),
            ("metadata_cached", .bool(meta.hasCachedMetadata))
        ])
    }

    func search(_ input: ToolInput) throws -> JSONValue {
        let lib = try library()
        let queryText = try input.requiredString("query")
        guard let parsed = SearchQuery.parse(queryText) else {
            throw AgentError.usage("搜索词不能为空。")
        }
        let source = (input.optionalString("source") ?? "all").lowercased()
        let scoped: [Photo]
        switch source {
        case "all", "":
            scoped = lib.catalog.allPhotos
        case "trash", "bin":
            scoped = lib.catalog.allDiscarded
        case "collection":
            let name = try input.requiredString("collection")
            guard let collection = lib.collection(named: name) else {
                throw AgentError.notFound("找不到收藏夹：\(name)")
            }
            scoped = lib.photos(in: collection)
        default:
            throw AgentError.usage("未知的 source：\(source)。可用值：all、trash、collection。")
        }
        let photoSearch = PhotoSearch(scoped: scoped, filter: PhotoFilter(), query: parsed,
                                      queryVector: nil, captures: lib.captures, pending: [:],
                                      ratings: lib.ratings, annotations: lib.annotations(for: scoped),
                                      addresses: lib.workspace.addresses, semanticVectors: [:])
        let result = photoSearch.evaluate()
        let (offset, limit) = pagination(input)
        let slice = Array(result.photos.dropFirst(offset).prefix(limit))
        return .dict([
            ("query", .string(queryText)),
            ("summary", .array(parsed.summary.map { .string($0) })),
            ("summary_text", .string(parsed.summaryText)),
            ("partial", .bool(result.partial)),
            ("total", .int(result.photos.count)),
            ("offset", .int(offset)),
            ("limit", .int(limit)),
            ("photos", .array(slice.map { photoBrief($0, meta: lib.meta(for: $0)) }))
        ])
    }

    func findSimilar(_ input: ToolInput) throws -> JSONValue {
        let lib = try library()
        let path = try input.requiredString("path")
        guard let reference = lib.photo(atPath: path) else {
            throw AgentError.notFound("找不到照片：\(path)")
        }
        guard lib.catalog.allPhotos.contains(where: { $0.id == reference.id }) else {
            throw AgentError.usage("照片在回收站中，无法进行相似搜索：\(reference.id.path)")
        }
        guard let record = lib.searchRecord(for: reference), let referenceVector = record.semanticVector,
              !referenceVector.isEmpty else {
            throw AgentError.unavailable("该照片还没有 SigLIP 2 语义向量。请先在 SwiftCull 中启用「AI 语义搜索」并完成索引。")
        }
        let threshold = input.optionalDouble("threshold") ?? Double(VisualSimilarity.absoluteFloor)
        guard (0...1).contains(threshold) else {
            throw AgentError.usage("threshold 需要在 0–1 之间。")
        }
        let limit = min(max(input.optionalInt("limit") ?? 20, 1), 200)
        let scope = lib.catalog.allPhotos
        var vectors: [(url: URL, vector: [Float])] = []
        var photosByURL: [URL: Photo] = [:]
        for photo in scope {
            guard let candidate = lib.searchRecord(for: photo)?.semanticVector,
                  candidate.count == referenceVector.count, !candidate.isEmpty else { continue }
            vectors.append((photo.id, candidate))
            photosByURL[photo.id] = photo
        }
        let hits = VisualSimilarity.rank(reference: referenceVector, vectors: vectors,
                                         excluding: reference.id, floor: Float(threshold), relativeCutoff: 0)
        let page = Array(hits.prefix(limit))
        return .dict([
            ("reference", .string(reference.id.path)),
            ("threshold", .double(threshold)),
            ("available_vectors", .int(vectors.count)),
            ("total", .int(hits.count)),
            ("photos", .array(page.compactMap { hit -> JSONValue? in
                guard let photo = photosByURL[hit.url] else { return nil }
                var value = photoBrief(photo, meta: lib.meta(for: photo))
                if case .object(var dict) = value {
                    dict["score"] = .double(Double(hit.score))
                    value = .object(dict)
                }
                return value
            }))
        ])
    }

    func libraryStats(_ input: ToolInput) async throws -> JSONValue {
        let lib = try library()
        let kept = lib.catalog.allPhotos
        let discarded = lib.catalog.allDiscarded
        let snapshot = await AnalyticsBuilder.build(
            kept: kept, discarded: discarded,
            captures: lib.captures, ratings: lib.ratings, pending: [:],
            sizes: lib.catalog.storage.sizes,
            annotations: lib.annotations(for: kept + discarded),
            addresses: lib.workspace.addresses ?? [:],
            exportedPaths: lib.exportedPaths,
            ledger: lib.ledger.summary,
            binBytes: lib.catalog.storage.bin.bytes,
            binCount: lib.catalog.storage.bin.count,
            scopeTitle: "全图库",
            progress: nil
        )
        return try AgentJSON.encode(snapshot)
    }

    func listCollections(_ input: ToolInput) throws -> JSONValue {
        let lib = try library()
        let items = lib.collections.map { collection -> JSONValue in
            .dict([
                ("id", .string(collection.id.uuidString)),
                ("name", .string(collection.name)),
                ("icon", .string(collection.icon)),
                ("photo_count", .int(lib.photos(in: collection).count)),
                ("created_at", .string(Self.isoString(collection.createdAt)))
            ])
        }
        return .dict([("total", .int(items.count)), ("collections", .array(items))])
    }

    func listSmartFolders(_ input: ToolInput) throws -> JSONValue {
        let lib = try library()
        let context = lib.smartFolderContext()
        let sets = SmartFolderEngine.evaluateAll(lib.catalog.allPhotos, context: context)
        let items = lib.smartFolderIDs.map { id -> JSONValue in
            let title: String
            if id.isCustom {
                title = lib.customCategories.first { $0.id == id.customID }?.name ?? id.rawValue
            } else {
                title = id.title
            }
            return .dict([
                ("id", .string(id.rawValue)),
                ("title", .string(title)),
                ("group", .string(id.group.rawValue)),
                ("custom", .bool(id.isCustom)),
                ("count", .int(sets[id]?.count ?? 0))
            ])
        }
        return .dict([("total", .int(items.count)), ("smart_folders", .array(items))])
    }

    func listBursts(_ input: ToolInput) throws -> JSONValue {
        let lib = try library()
        let groups = BurstDetector.groups(photos: lib.catalog.allPhotos, captures: lib.captures)
        let (offset, limit) = pagination(input, defaultLimit: 20, maximumLimit: 200)
        let slice = Array(groups.dropFirst(offset).prefix(limit))
        let rendered = slice.map { group -> JSONValue in
            .dict([
                ("id", .string(group.id.path)),
                ("count", .int(group.count)),
                ("photos", .array(group.members.map { photoBrief($0, meta: lib.meta(for: $0)) }))
            ])
        }
        return .dict([
            ("total", .int(groups.count)),
            ("offset", .int(offset)),
            ("limit", .int(limit)),
            ("groups", .array(rendered))
        ])
    }

    // MARK: - Write tools

    func setRating(_ input: ToolInput) throws -> JSONValue {
        let lib = try library()
        let rating = try input.requiredInt("rating")
        guard (0...5).contains(rating) else { throw AgentError.usage("rating 需要在 0–5 之间。") }
        let photos = try resolveKept(lib, paths: input.requiredStrings("paths"))
        let failures = lib.editStore.writeBatch(photos.map { ($0, ["rating": String(rating)]) })
        return writeResult(photos: photos, failures: failures)
    }

    func setLabel(_ input: ToolInput) throws -> JSONValue {
        let lib = try library()
        let raw = try input.requiredString("label").trimmingCharacters(in: .whitespacesAndNewlines)
        let value: String
        if raw.isEmpty || raw.lowercased() == "none" {
            value = ""
        } else if let label = PhotoColorLabel(label: raw) {
            value = label.rawValue
        } else {
            throw AgentError.usage("未知的颜色标签：\(raw)。可用值：red、yellow、green、blue、purple、none。")
        }
        let photos = try resolveKept(lib, paths: input.requiredStrings("paths"))
        let failures = lib.editStore.writeBatch(photos.map { ($0, ["label": value]) })
        return writeResult(photos: photos, failures: failures)
    }

    func setFlag(_ input: ToolInput) throws -> JSONValue {
        let lib = try library()
        let raw = try input.requiredString("flag").lowercased()
        let flag: PhotoFlag
        switch raw {
        case "picked", "pick", "1": flag = .picked
        case "rejected", "reject", "-1": flag = .rejected
        case "unflagged", "none", "0": flag = .unflagged
        default: throw AgentError.usage("未知的旗标：\(raw)。可用值：picked、rejected、unflagged。")
        }
        let photos = try resolveKept(lib, paths: input.requiredStrings("paths"))
        let failures = lib.editStore.writeBatch(photos.map { ($0, ["pick": String(flag.rawValue)]) })
        return writeResult(photos: photos, failures: failures)
    }

    func addToCollection(_ input: ToolInput) throws -> JSONValue {
        let lib = try library()
        let query = try input.requiredString("collection")
        guard let collection = lib.collection(named: query) else {
            throw AgentError.notFound("找不到收藏夹：\(query)")
        }
        let photos = try resolveAny(lib, paths: input.requiredStrings("paths"))
        var seen = Set<String>()
        let paths = photos.map { PhotoPath.canonicalPath(for: $0) }.filter { seen.insert($0).inserted }
        try lib.collectionDatabase.addPaths(collection.id, paths: paths)
        return .dict([
            ("collection_id", .string(collection.id.uuidString)),
            ("collection_name", .string(collection.name)),
            ("added", .int(paths.count)),
            ("paths", .array(paths.map { .string($0) })),
            ("note", .string(Self.refreshNote))
        ])
    }

    func removeFromCollection(_ input: ToolInput) throws -> JSONValue {
        let lib = try library()
        let query = try input.requiredString("collection")
        guard let collection = lib.collection(named: query) else {
            throw AgentError.notFound("找不到收藏夹：\(query)")
        }
        let photos = try resolveAny(lib, paths: input.requiredStrings("paths"))
        var seen = Set<String>()
        let paths = photos.map { PhotoPath.canonicalPath(for: $0) }.filter { seen.insert($0).inserted }
        try lib.collectionDatabase.removePaths(collection.id, paths: Set(paths))
        return .dict([
            ("collection_id", .string(collection.id.uuidString)),
            ("collection_name", .string(collection.name)),
            ("removed", .int(paths.count)),
            ("paths", .array(paths.map { .string($0) })),
            ("note", .string(Self.refreshNote))
        ])
    }

    func moveToTrash(_ input: ToolInput) throws -> JSONValue {
        let lib = try library()
        let photos = try resolveKept(lib, paths: input.requiredStrings("paths"))
        _ = try lib.editStore.markDiscarded(photos)
        // The desktop app removes discarded photos from every collection while moving them.
        let removedPaths = Set(photos.map { PhotoPath.canonicalPath(for: $0) })
        var changedCollections = 0
        for collection in lib.collections {
            let matches = Set(collection.paths.filter { removedPaths.contains(PhotoPath.canonical($0)) })
            if !matches.isEmpty {
                try lib.collectionDatabase.removePathsFromAll(matches)
                changedCollections += 1
            }
        }
        return .dict([
            ("trashed", .array(photos.map { .string($0.id.path) })),
            ("count", .int(photos.count)),
            ("collections_updated", .int(changedCollections)),
            ("note", .string("已移入 SwiftCull 虚拟回收站，原片仍保留在原目录。可用 restore_from_trash 恢复。\(Self.refreshNote)"))
        ])
    }

    func restoreFromTrash(_ input: ToolInput) throws -> JSONValue {
        let lib = try library()
        let paths = try input.requiredStrings("paths")
        var restored: [String] = []
        var notFound: [String] = []
        var notInTrash: [String] = []
        var orders: [Int64] = []
        var seen = Set<String>()
        for raw in paths {
            let expanded = (raw as NSString).expandingTildeInPath
            guard let photo = lib.photo(atPath: expanded) else {
                notFound.append(raw)
                continue
            }
            let canonical = PhotoPath.canonicalPath(for: photo)
            guard seen.insert(canonical).inserted else { continue }
            guard lib.catalog.allDiscarded.contains(where: { $0.id == photo.id }),
                  let entry = lib.trash[TrashMark.path(photo.id)] else {
                notInTrash.append(photo.id.path)
                continue
            }
            orders.append(entry.order)
            restored.append(photo.id.path)
        }
        if !orders.isEmpty {
            try lib.editStore.removeTrashMarks(orders)
        }
        return .dict([
            ("restored", .array(restored.map { .string($0) })),
            ("not_in_trash", .array(notInTrash.map { .string($0) })),
            ("not_found", .array(notFound.map { .string($0) })),
            ("count", .int(restored.count)),
            ("note", .string(Self.refreshNote))
        ])
    }

    // MARK: - Helpers

    private static let refreshNote = "若 SwiftCull 正在运行，需要重新启动应用或重新扫描文件夹后才能看到这些改动。"
    static func isoString(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    static func isoString(fromMilliseconds value: Int64) -> String {
        isoString(Date(timeIntervalSince1970: Double(value) / 1000))
    }

    private func resolveScope(_ lib: AgentLibrary, input: ToolInput) throws -> [Photo] {
        let source = (input.optionalString("source") ?? "all")
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch source {
        case "all", "":
            return lib.catalog.allPhotos
        case "trash", "bin", "recycle_bin":
            return lib.catalog.allDiscarded
        case "folder", "directory":
            let folder = try input.requiredString("folder")
            let root = PhotoPath.canonical((folder as NSString).expandingTildeInPath)
            let prefix = root.hasSuffix("/") ? root : root + "/"
            return lib.catalog.allPhotos.filter { PhotoPath.canonical($0.id.path).hasPrefix(prefix) }
        case "collection":
            let name = try input.requiredString("collection")
            guard let collection = lib.collection(named: name) else {
                throw AgentError.notFound("找不到收藏夹：\(name)")
            }
            return lib.photos(in: collection)
        case "smart_folder", "smart":
            let idValue = try input.requiredString("smart_folder")
            let context = lib.smartFolderContext()
            let id = try lib.smartFolder(id: idValue, context: context)
            return lib.catalog.allPhotos.filter { SmartFolderEngine.matches(id, photo: $0, context: context) }
        default:
            throw AgentError.usage("未知的 source：\(source)。可用值：all、trash、folder、collection、smart_folder。")
        }
    }

    private func pagination(_ input: ToolInput, defaultLimit: Int = 50, maximumLimit: Int = 500) -> (offset: Int, limit: Int) {
        let offset = max(0, input.optionalInt("offset") ?? 0)
        let requested = input.optionalInt("limit") ?? defaultLimit
        let limit = min(max(requested, 1), maximumLimit)
        return (offset, limit)
    }

    private func parseLabelAndFlag(label: String?, flag: String?) throws -> (label: PhotoColorLabel??, flag: PhotoFlag?) {
        var labelFilter: PhotoColorLabel?? = nil
        if let label {
            let normalized = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if normalized == "none" || normalized == "null" || normalized.isEmpty {
                labelFilter = .some(nil)
            } else if let parsed = PhotoColorLabel(label: normalized) {
                labelFilter = .some(parsed)
            } else {
                throw AgentError.usage("未知的颜色标签：\(label)。可用值：red、yellow、green、blue、purple、none。")
            }
        }
        var flagFilter: PhotoFlag?
        if let flag {
            switch flag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "picked", "pick": flagFilter = .picked
            case "rejected", "reject": flagFilter = .rejected
            case "unflagged", "none": flagFilter = .unflagged
            default: throw AgentError.usage("未知的旗标：\(flag)。可用值：picked、rejected、unflagged。")
            }
        }
        return (labelFilter, flagFilter)
    }

    private func validateDay(_ value: String, name: String) throws -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "-", omittingEmptySubsequences: false)
        guard trimmed.count == 10, parts.count == 3,
              parts[0].count == 4, parts[1].count == 2,
              parts[2].count == 2,
              parts.allSatisfy({ Int($0) != nil }) else {
            throw AgentError.usage("参数 \(name) 需要 YYYY-MM-DD 格式的日期。")
        }
        return trimmed
    }

    private func resolveAny(_ lib: AgentLibrary, paths: [String]) throws -> [Photo] {
        guard !paths.isEmpty else { throw AgentError.usage("paths 不能为空。") }
        var photos: [Photo] = []
        var seen = Set<URL>()
        var missing: [String] = []
        for raw in paths {
            let expanded = (raw as NSString).expandingTildeInPath
            guard let photo = lib.photo(atPath: expanded) else {
                missing.append(raw)
                continue
            }
            if seen.insert(photo.id).inserted { photos.append(photo) }
        }
        guard missing.isEmpty else {
            throw AgentError.notFound("找不到照片：\(missing.joined(separator: "、"))")
        }
        return photos
    }

    private func resolveKept(_ lib: AgentLibrary, paths: [String]) throws -> [Photo] {
        guard !paths.isEmpty else { throw AgentError.usage("paths 不能为空。") }
        var photos: [Photo] = []
        var seen = Set<URL>()
        var missing: [String] = []
        var inTrash: [String] = []
        for raw in paths {
            let expanded = (raw as NSString).expandingTildeInPath
            guard let photo = lib.photo(atPath: expanded) else {
                missing.append(raw)
                continue
            }
            guard lib.catalog.allPhotos.contains(where: { $0.id == photo.id }) else {
                inTrash.append(photo.id.path)
                continue
            }
            if seen.insert(photo.id).inserted { photos.append(photo) }
        }
        guard missing.isEmpty else {
            throw AgentError.notFound("找不到照片：\(missing.joined(separator: "、"))")
        }
        guard inTrash.isEmpty else {
            throw AgentError.usage("以下照片在回收站中，请先恢复：\(inTrash.joined(separator: "、"))")
        }
        return photos
    }

    private func writeResult(photos: [Photo], failures: [(index: Int, message: String)]) -> JSONValue {
        let failedIndices = Set(failures.map(\.index))
        var updated: [JSONValue] = []
        for (index, photo) in photos.enumerated() where !failedIndices.contains(index) {
            updated.append(.string(photo.id.path))
        }
        let failureValues = failures.compactMap { failure -> JSONValue? in
            guard photos.indices.contains(failure.index) else { return nil }
            return .dict([
                ("path", .string(photos[failure.index].id.path)),
                ("error", .string(failure.message))
            ])
        }
        return .dict([
            ("updated", .array(updated)),
            ("updated_count", .int(updated.count)),
            ("failures", .array(failureValues)),
            ("note", .string(Self.refreshNote))
        ])
    }

    private func photoBrief(_ photo: Photo, meta: AgentPhotoMeta) -> JSONValue {
        .dict([
            ("path", .string(photo.id.path)),
            ("raw", photo.raw.map { .string($0.path) }),
            ("name", .string(photo.name)),
            ("rating", .int(meta.rating)),
            ("label", meta.label.map { .string($0.rawValue.lowercased()) }),
            ("flag", .string(flagName(meta.flag))),
            ("day", meta.capture.day.isEmpty ? nil : .string(meta.capture.day)),
            ("camera", meta.capture.camera.isEmpty ? nil : .string(meta.capture.camera)),
            ("lens", meta.capture.lens.isEmpty ? nil : .string(meta.capture.lens)),
            ("in_trash", .bool(meta.inTrash))
        ])
    }

    private func flagName(_ flag: PhotoFlag?) -> String {
        switch flag ?? .unflagged {
        case .picked: "picked"
        case .rejected: "rejected"
        case .unflagged: "unflagged"
        }
    }
}
