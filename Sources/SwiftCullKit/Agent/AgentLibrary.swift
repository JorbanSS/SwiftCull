import Foundation

/// Merged, read-only view of one photo: durable edits in `Edits.sqlite` override the
/// rebuildable metadata cache and the original ExifTool values, mirroring
/// `Library.loadRatings` in the desktop app.
struct AgentPhotoMeta: Sendable {
    var capture: PhotoFilter.Capture
    var rating: Int
    var label: PhotoColorLabel?
    var flag: PhotoFlag?
    var address: PhotoAddress?
    var coordinate: PhotoCoordinate?
    var edit: CatalogEdit
    var inTrash: Bool
    var hasCachedMetadata: Bool
}

/// Headless snapshot assembled from the same stores the app uses: Workspace, Catalog,
/// EditStore, MetadataCacheStore and SearchIndexStore. Nothing here depends on AppKit,
/// SwiftUI or a running `Library` instance.
struct AgentLibrary: Sendable {
    let environment: AgentEnvironment
    let workspace: Workspace
    let catalog: Catalog
    let collections: [PhotoCollection]
    let customCategories: [CustomSmartCategory]
    let trash: EditStore.TrashIndex
    let metas: [URL: AgentPhotoMeta]
    let exportedPaths: Set<String>
    let ledger: StatsLedger
    let warnings: [String]
    let editStore: EditStore
    let collectionDatabase: CollectionDatabase
    let searchIndex: SearchIndexStore

    /// Lookup by canonical main-file path (collection membership and write targets).
    private let byCanonicalPath: [String: Photo]
    /// Lookup by canonical main-file or RAW companion path (agent supplied arguments).
    private let byAnyPath: [String: Photo]

    static let emptyCapture = PhotoFilter.Capture(camera: "", lens: "", day: "")

    /// All known photos, kept first then recycle bin.
    var universe: [Photo] { catalog.allPhotos + catalog.allDiscarded }

    static func load(_ environment: AgentEnvironment) throws -> AgentLibrary {
        let fm = FileManager.default
        let session = environment.sessionFile
        let hasDatabase = fm.fileExists(atPath: session.path)
        let editStore = EditStore(session: session)
        let collectionDatabase = CollectionDatabase(file: session)
        var warnings: [String] = []

        var workspace = Workspace()
        var edits: [EditStore.Key: CatalogEdit] = [:]
        var trash: EditStore.TrashIndex = [:]
        var collections: [PhotoCollection] = []
        var customCategories: [CustomSmartCategory] = []
        if hasDatabase {
            do { workspace = try Workspace.read(from: session) }
            catch { warnings.append("读取图库工作区失败：\(error.localizedDescription)") }
            do { edits = try editStore.load() }
            catch { warnings.append("读取编辑记录失败：\(error.localizedDescription)") }
            do { trash = try editStore.trashIndex() }
            catch { warnings.append("读取回收站记录失败：\(error.localizedDescription)") }
            do { collections = try collectionDatabase.load() }
            catch { warnings.append("读取收藏夹失败：\(error.localizedDescription)") }
            do { customCategories = try CustomSmartCategoryDatabase(file: session).load() }
            catch { warnings.append("读取自定义类别失败：\(error.localizedDescription)") }
        }

        let catalog: Catalog
        if workspace.folders.isEmpty {
            catalog = Catalog()
        } else {
            do {
                catalog = try Catalog.scan(workspace.folders, active: workspace.active,
                                           excluded: workspace.excluded ?? [],
                                           store: hasDatabase ? editStore : nil,
                                           lightroomRemoved: workspace.lightroomRemoved ?? [:])
            } catch {
                throw AgentError.failed("扫描图库失败：\(error.localizedDescription)")
            }
        }
        warnings.append(contentsOf: catalog.warnings)

        let metadataCache = MetadataCacheStore(root: environment.metadataCacheRoot)
        let records = metadataCache.load()
        let searchIndex = SearchIndexStore(root: environment.searchIndexRoot)

        var byCanonicalPath: [String: Photo] = [:]
        var byAnyPath: [String: Photo] = [:]
        for photo in catalog.allPhotos + catalog.allDiscarded {
            let canonical = PhotoPath.canonicalPath(for: photo)
            byCanonicalPath[canonical] = photo
            byAnyPath[canonical] = photo
            for file in photo.files { byAnyPath[PhotoPath.canonical(file)] = photo }
        }

        var metas: [URL: AgentPhotoMeta] = [:]
        metas.reserveCapacity(catalog.allPhotos.count + catalog.allDiscarded.count)
        var cacheMisses: [Photo] = []

        for photo in catalog.allPhotos + catalog.allDiscarded {
            let keyPath = photo.preview.path.precomposedStringWithCanonicalMapping
            let fingerprint = FileFingerprint.read(photo.preview)
            let edit = fingerprint.flatMap { edits[EditStore.Key(path: keyPath, inode: $0.inode)] } ?? CatalogEdit()
            let inTrash = trash[TrashMark.path(photo.id)] != nil

            guard let fingerprint, let record = records[photo.preview.path],
                  record.fingerprint == fingerprint, record.coordinatesChecked == true else {
                cacheMisses.append(photo)
                continue
            }
            let values = edit.applying()
            var rating = record.rating
            var label = record.label
            var flag = record.flag
            var latitude = record.latitude
            var longitude = record.longitude
            if let value = values.rating { rating = value }
            if edit.values["label"] != nil { label = values.colorLabel }
            if edit.values["pick"] != nil { flag = values.flag }
            if edit.values["gps"] != nil {
                latitude = values.latitude
                longitude = values.longitude
            }
            rating = min(5, max(0, rating))
            var coordinate: PhotoCoordinate?
            if let latitude, let longitude, let value = PhotoCoordinate(latitude: latitude, longitude: longitude) {
                coordinate = value
            }
            var address = workspace.addresses?[photo.id.path]
            if edit.values["location"] != nil || edit.values["gps"] != nil {
                let text = edit.values["location"] ?? address?.formatted ?? ""
                if text.isEmpty {
                    address = nil
                } else {
                    let name = address?.formatted == text ? address?.name ?? "" : ""
                    address = PhotoAddress(name: name, formatted: text, latitude: latitude, longitude: longitude)
                }
            }
            let capture = PhotoDateTime.capture(record.capture, dateTime: values.dateTime)
            metas[photo.id] = AgentPhotoMeta(capture: capture, rating: rating, label: label,
                                             flag: flag == .unflagged ? nil : flag, address: address,
                                             coordinate: coordinate, edit: edit, inTrash: inTrash,
                                             hasCachedMetadata: true)
        }

        // Photos without a valid metadata cache entry fall back to ExifTool, exactly like the app.
        if !cacheMisses.isEmpty {
            let canRead = fm.isReadableFile(atPath: PhotoMetadata.executable.path)
            if !canRead {
                warnings.append("未找到 ExifTool，\(cacheMisses.count) 张照片缺少拍摄元数据。")
            }
            var failed = !canRead
            var index = 0
            while !failed && index < cacheMisses.count {
                let chunk = Array(cacheMisses[index..<min(index + 96, cacheMisses.count)])
                index += chunk.count
                do {
                    let batch = try RatingStore.readBatch(chunk.map(\.preview))
                    for photo in chunk {
                        let source = photo.id
                        let sourceMeta = batch.addresses[source]
                        let sidecar = SidecarMetadata(location: sourceMeta?.location,
                                                      latitude: sourceMeta?.latitude,
                                                      longitude: sourceMeta?.longitude)
                        let edit = lookupEdit(edits, photo: photo)
                        let meta = edit.applying(to: sidecar)
                        metas[photo.id] = makeMeta(photo, meta: meta, edit: edit, batchCapture: batch.captures[source],
                                                   workspace: workspace, trash: trash)
                    }
                } catch {
                    failed = true
                    warnings.append("ExifTool 读取拍摄元数据失败：\(error.localizedDescription)")
                }
            }
            if failed {
                for photo in cacheMisses where metas[photo.id] == nil {
                    let edit = lookupEdit(edits, photo: photo)
                    metas[photo.id] = makeMeta(photo, meta: edit.applying(), edit: edit, batchCapture: nil,
                                               workspace: workspace, trash: trash)
                }
            }
        }

        var exported: Set<String> = []
        if let data = try? Data(contentsOf: environment.exportedFile),
           let list = try? JSONDecoder().decode([String].self, from: data) {
            exported = Set(list)
        }
        let ledger = StatsLedger.load(from: environment.ledgerFile)

        return AgentLibrary(environment: environment, workspace: workspace, catalog: catalog,
                            collections: collections, customCategories: customCategories,
                            trash: trash, metas: metas, exportedPaths: exported, ledger: ledger,
                            warnings: warnings,
                            editStore: editStore, collectionDatabase: collectionDatabase,
                            searchIndex: searchIndex,
                            byCanonicalPath: byCanonicalPath, byAnyPath: byAnyPath)
    }

    private static func lookupEdit(_ edits: [EditStore.Key: CatalogEdit], photo: Photo) -> CatalogEdit {
        guard let fingerprint = FileFingerprint.read(photo.preview) else { return CatalogEdit() }
        let path = photo.preview.path.precomposedStringWithCanonicalMapping
        return edits[EditStore.Key(path: path, inode: fingerprint.inode)] ?? CatalogEdit()
    }

    /// Edit-only metadata when ExifTool is unavailable; durable user edits still win.
    private static func makeMeta(_ photo: Photo, meta: SidecarMetadata, edit: CatalogEdit,
                                 batchCapture: PhotoFilter.Capture?, workspace: Workspace,
                                 trash: EditStore.TrashIndex) -> AgentPhotoMeta {
        let rating = min(5, max(0, meta.rating ?? 0))
        var coordinate: PhotoCoordinate?
        if let latitude = meta.latitude, let longitude = meta.longitude,
           let value = PhotoCoordinate(latitude: latitude, longitude: longitude) {
            coordinate = value
        } else if let stored = workspace.coordinates?[photo.id.path] {
            coordinate = stored
        }
        var address = workspace.addresses?[photo.id.path]
        if edit.values["location"] != nil {
            if let location = meta.location, !location.isEmpty {
                let name = address?.formatted == location ? address?.name ?? "" : ""
                address = PhotoAddress(name: name, formatted: location,
                                       latitude: meta.latitude, longitude: meta.longitude)
            } else {
                address = nil
            }
        }
        let capture = PhotoDateTime.capture(batchCapture ?? emptyCapture, dateTime: meta.dateTime)
        return AgentPhotoMeta(capture: capture, rating: rating,
                              label: meta.colorLabel,
                              flag: meta.flag == .unflagged ? nil : meta.flag,
                              address: address, coordinate: coordinate, edit: edit,
                              inTrash: trash[TrashMark.path(photo.id)] != nil,
                              hasCachedMetadata: false)
    }

    // MARK: - Lookup

    func photo(atPath path: String) -> Photo? {
        let expanded = (path as NSString).expandingTildeInPath
        let canonical = PhotoPath.canonical(expanded)
        if let photo = byAnyPath[canonical] { return photo }
        // Also try the precomposed form used by EditStore keys.
        let precomposed = PhotoPath.canonical(expanded.precomposedStringWithCanonicalMapping)
        return byAnyPath[precomposed]
    }

    func meta(for photo: Photo) -> AgentPhotoMeta {
        metas[photo.id] ?? AgentPhotoMeta(capture: Self.emptyCapture, rating: 0, label: nil, flag: nil,
                                          address: nil, coordinate: nil, edit: CatalogEdit(), inTrash: false,
                                          hasCachedMetadata: false)
    }

    func keptPhoto(atPath path: String) throws -> Photo {
        guard let photo = photo(atPath: path) else {
            throw AgentError.notFound("找不到照片：\(path)")
        }
        guard catalog.allPhotos.contains(where: { $0.id == photo.id }) else {
            throw AgentError.usage("照片在回收站中，无法编辑：\(photo.id.path)")
        }
        return photo
    }

    // MARK: - Captures

    var captures: [URL: PhotoFilter.Capture] {
        var result: [URL: PhotoFilter.Capture] = [:]
        result.reserveCapacity(metas.count)
        for (id, meta) in metas { result[id] = meta.capture }
        return result
    }

    var ratings: [URL: Int] {
        var result: [URL: Int] = [:]
        result.reserveCapacity(metas.count)
        for (id, meta) in metas { result[id] = meta.rating }
        return result
    }

    var flags: [URL: PhotoFlag] {
        var result: [URL: PhotoFlag] = [:]
        for (id, meta) in metas {
            if let flag = meta.flag { result[id] = flag }
        }
        return result
    }

    // MARK: - Search index records

    func searchRecord(for photo: Photo) -> SearchIndexStore.Record? {
        guard let key = SearchIndexStore.key(for: photo.id) else { return nil }
        return searchIndex.load(key)
    }

    func annotations(for photos: [Photo]) -> [URL: SearchAnnotation] {
        var result: [URL: SearchAnnotation] = [:]
        for photo in photos {
            if let record = searchRecord(for: photo) { result[photo.id] = record.annotation }
        }
        return result
    }

    // MARK: - Scopes

    func collection(named query: String) -> PhotoCollection? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let uuid = UUID(uuidString: trimmed),
           let match = collections.first(where: { $0.id == uuid }) { return match }
        return collections.first { $0.name == trimmed }
            ?? collections.first { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }
    }

    func photos(in collection: PhotoCollection) -> [Photo] {
        var seen = Set<String>()
        return collection.paths.compactMap { rawPath -> Photo? in
            let canonical = PhotoPath.canonical(rawPath)
            guard seen.insert(canonical).inserted else { return nil }
            return byCanonicalPath[canonical]
        }
    }

    var smartFolderIDs: [SmartFolderID] {
        SmartFolderID.allCases + customCategories.map { SmartFolderID.custom($0.id) }
    }

    func smartFolderContext() -> SmartFolderContext {
        let kept = catalog.allPhotos
        var ratings: [URL: Int] = [:]
        var flags: [URL: PhotoFlag] = [:]
        var captures: [URL: PhotoFilter.Capture] = [:]
        for photo in kept {
            let meta = meta(for: photo)
            ratings[photo.id] = meta.rating
            if let flag = meta.flag { flags[photo.id] = flag }
            captures[photo.id] = meta.capture
        }
        let qualityChecks = QualityCheck.selected(QualityCheck.mask())
        var qualityFindings: [URL: Set<QualityCheck>] = [:]
        if !qualityChecks.isEmpty {
            let root = PhotoQualityAnalyzer.cacheRoot(environment.cacheDirectory)
            for photo in kept {
                let transform = workspace.transforms?[photo.id.path] ?? .init()
                if let findings = PhotoQualityAnalyzer.cachedFindings(photo.id, transform: transform, root: root), !findings.isEmpty {
                    qualityFindings[photo.id] = findings
                }
            }
        }
        return SmartFolderContext(ratings: ratings, flags: flags, captures: captures,
                                  exportedPaths: exportedPaths,
                                  coordinates: workspace.coordinates ?? [:],
                                  addresses: workspace.addresses ?? [:],
                                  annotations: annotations(for: kept),
                                  thresholds: SmartFolderThresholds.default,
                                  customCategories: customCategories, qualityFindings: qualityFindings, qualityChecks: qualityChecks)
    }

    func smartFolder(id: String, context: SmartFolderContext) throws -> SmartFolderID {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = smartFolderIDs.first(where: { $0.rawValue == trimmed }) else {
            let names = smartFolderIDs.map(\.rawValue).joined(separator: "、")
            throw AgentError.usage("未知的智能文件夹：\(id)。可用值：\(names)")
        }
        return match
    }
}
