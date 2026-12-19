import Foundation

/// Small on-disk snapshot of the Photos library metadata so the previous list can be
/// shown immediately on launch while PhotoKit refreshes incrementally in the background.
struct PhotoLibraryAssetRecord: Codable, Sendable {
    var identifier: String
    var filename: String
    var creationDate: Date?
    var modificationDate: Date?
    var burstIdentifier: String?
    var pixelWidth: Int
    var pixelHeight: Int
    var estimatedBytes: Int64
    var latitude: Double?
    var longitude: Double?

    init(_ asset: PhotoLibraryAsset) {
        identifier = asset.identifier
        filename = asset.filename
        creationDate = asset.creationDate
        modificationDate = asset.modificationDate
        burstIdentifier = asset.burstIdentifier
        pixelWidth = asset.pixelWidth
        pixelHeight = asset.pixelHeight
        estimatedBytes = asset.estimatedBytes
        latitude = asset.latitude
        longitude = asset.longitude
    }

    func asset(libraryID: String) -> PhotoLibraryAsset {
        let url = PhotoLibraryPath.url(libraryID: libraryID, assetID: identifier, filename: filename)
        return PhotoLibraryAsset(photo: Photo(preview: url), identifier: identifier,
                                 filename: filename, creationDate: creationDate,
                                 burstIdentifier: burstIdentifier,
                                 pixelWidth: pixelWidth, pixelHeight: pixelHeight,
                                 estimatedBytes: estimatedBytes,
                                 latitude: latitude, longitude: longitude,
                                 modificationDate: modificationDate)
    }
}

struct PhotoLibraryCatalogFile: Codable, Sendable {
    var libraryID: String
    var assets: [PhotoLibraryAssetRecord]
}

struct PhotoLibraryCatalogStore: Sendable {
    let file: URL

    init(file: URL) {
        self.file = file
    }

    func load() -> PhotoLibraryCatalogFile? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? PropertyListDecoder().decode(PhotoLibraryCatalogFile.self, from: data)
    }

    func save(libraryID: String, records: [PhotoLibraryAssetRecord]) {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            let data = try encoder.encode(PhotoLibraryCatalogFile(libraryID: libraryID, assets: records))
            try data.write(to: file, options: .atomic)
        } catch {
            NSLog("SwiftCull photo library cache: %@", error.localizedDescription)
        }
    }
}
