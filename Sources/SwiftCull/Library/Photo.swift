import Foundation

struct Photo: Identifiable, Hashable, Sendable {
    let preview: URL
    var raw: URL?
    var id: URL { preview }
    var files: [URL] { [preview] + [raw].compactMap { $0 } }
    var rawSource: URL? { raw ?? (Self.rawTypes.contains(preview.pathExtension.lowercased()) ? preview : nil) }
    var hasJPEG: Bool { Self.jpegTypes.contains(preview.pathExtension.lowercased()) }
    var name: String { (raw ?? preview).lastPathComponent }
    var format: String {
        raw == nil ? preview.pathExtension.uppercased() : "\(raw?.pathExtension.uppercased() ?? "RAW") + JPEG"
    }

    static let jpegTypes: Set<String> = ["jpg", "jpeg", "jpe"]
    static let rasterTypes: Set<String> = ["png", "heic", "heif", "tif", "tiff", "webp", "bmp", "avif"]
    static let rawTypes: Set<String> = [
        "nef", "nrw", "cr2", "cr3", "arw", "sr2", "srf", "dng", "raf", "orf",
        "rw2", "pef", "srw", "rwl", "3fr", "iiq", "fff", "erf", "mos", "mrw", "dcr"
    ]

    static func grouped(_ urls: [URL]) -> [Photo] {
        let supported = urls.filter {
            let ext = $0.pathExtension.lowercased()
            return jpegTypes.contains(ext) || rawTypes.contains(ext) || rasterTypes.contains(ext)
        }
        // The caller supplies one directory at a time. Never guess on ambiguous pairs.
        let separate = supported.filter { rasterTypes.contains($0.pathExtension.lowercased()) }
        let groups = Dictionary(grouping: supported.filter { !rasterTypes.contains($0.pathExtension.lowercased()) }) { $0.deletingPathExtension().lastPathComponent.lowercased() }
        let pairs: [Photo] = groups.values.flatMap { files -> [Photo] in
            if files.count == 2,
               let jpg = files.first(where: { jpegTypes.contains($0.pathExtension.lowercased()) }),
               let raw = files.first(where: { rawTypes.contains($0.pathExtension.lowercased()) }) {
                return [Photo(preview: jpg, raw: raw)]
            }
            return files.map { Photo(preview: $0) }
        }
        return (pairs + separate.map { Photo(preview: $0) }).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
