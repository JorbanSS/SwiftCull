import Foundation

/// Stable virtual identity for assets that come from the system Photos library.
/// The URL is also the on-disk location used when an original has to be materialized for
/// ExifTool, export, sharing or creation. It is never a source-of-truth copy.
enum PhotoLibraryPath {
    static let includeICloudKey = "includeICloudPhotos"

    static var includeICloud: Bool {
        get { UserDefaults.standard.bool(forKey: includeICloudKey) }
        set { UserDefaults.standard.set(newValue, forKey: includeICloudKey) }
    }

    static var root: URL {
        Workspace.supportDirectory.appending(path: "PhotoLibrary", directoryHint: .isDirectory)
    }

    static func isVirtual(_ url: URL) -> Bool {
        url.isFileURL && url.path.hasPrefix(root.path + "/")
    }

    static func token(_ identifier: String) -> String {
        Data(identifier.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func identifier(fromToken token: String) -> String? {
        var value = token
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = value.count % 4
        if remainder > 0 { value += String(repeating: "=", count: 4 - remainder) }
        guard let data = Data(base64Encoded: value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func libraryComponent(_ libraryID: String) -> String {
        libraryID.unicodeScalars.map { scalar in
            scalar.properties.isAlphabetic || scalar.properties.numericType != nil
                ? String(scalar) : "_"
        }.joined()
    }

    static func url(libraryID: String, assetID: String, filename: String) -> URL {
        let raw = filename.replacingOccurrences(of: "/", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let safe = raw.isEmpty ? "untitled.jpg" : raw
        let directory = root.appending(path: libraryComponent(libraryID), directoryHint: .isDirectory)
            .appending(path: token(assetID), directoryHint: .isDirectory)
        return directory.appending(path: safe, directoryHint: .notDirectory)
    }

    static func normalizedExtension(_ ext: String) -> String {
        let value = ext.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        return value.isEmpty ? "jpg" : value
    }

    static func assetID(from url: URL) -> String? {
        guard isVirtual(url) else { return nil }
        return identifier(fromToken: url.deletingLastPathComponent().lastPathComponent)
    }

    static func libraryID(from url: URL) -> String? {
        guard isVirtual(url) else { return nil }
        return url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
    }
}

extension Photo {
    var isPhotoLibraryAsset: Bool { PhotoLibraryPath.isVirtual(preview) }

    /// Photos library assets never have a paired RAW companion exposed by this app.
    var isVirtual: Bool { isPhotoLibraryAsset }
}
