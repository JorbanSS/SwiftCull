import Foundation

enum MetadataConflictField: String, Codable, CaseIterable, Sendable {
    case rating, label, flag

    var title: String {
        switch self {
        case .rating: "星级"
        case .label: "颜色标签"
        case .flag: "旗标"
        }
    }
}

enum MetadataConflictChoice: Equatable, Sendable {
    case sidecar, embedded
}

struct MetadataConflictValue<Value: Equatable & Sendable>: Equatable, Sendable {
    let sidecar: Value
    let embedded: Value
}

struct MetadataConflict: Identifiable, Equatable, Sendable {
    let photo: Photo
    var rating: MetadataConflictValue<Int>?
    var label: MetadataConflictValue<PhotoColorLabel>?
    var flag: MetadataConflictValue<PhotoFlag>?

    var id: URL { photo.id }
    var signature: String {
        var parts = [photo.id.path]
        if let rating { parts.append("r:\(rating.sidecar)|\(rating.embedded)") }
        if let label { parts.append("l:\(label.sidecar.rawValue)|\(label.embedded.rawValue)") }
        if let flag { parts.append("f:\(flag.sidecar.rawValue)|\(flag.embedded.rawValue)") }
        return parts.joined(separator: ";")
    }
    var fields: [MetadataConflictField] {
        var result: [MetadataConflictField] = []
        if rating != nil { result.append(.rating) }
        if label != nil { result.append(.label) }
        if flag != nil { result.append(.flag) }
        return result
    }
}

/// Signatures acknowledged by the user when they keep the sidecar value over an embedded value.
struct MetadataResolution: Codable, Equatable, Sendable {
    var rating: String?
    var label: String?
    var flag: String?
}

enum MetadataConflictDetector {
    /// Lightroom stores xmp:Rating=-1 for rejected photos; all other negative ratings read as no stars.
    static func effectiveRating(_ metadata: SidecarMetadata) -> Int? {
        guard let raw = metadata.rating else { return nil }
        if raw < 0 { return 0 }
        return min(5, raw)
    }

    static func explicitFlag(_ metadata: SidecarMetadata) -> PhotoFlag? {
        if let pick = metadata.pick {
            if pick < 0 { return .rejected }
            if pick > 0 { return .picked }
            return .unflagged
        }
        return metadata.rating == -1 ? .rejected : nil
    }

    static func ratingSignature(_ sidecar: Int, _ embedded: Int) -> String {
        "\(sidecar)|\(embedded)"
    }

    static func labelSignature(_ sidecar: PhotoColorLabel, _ embedded: PhotoColorLabel) -> String {
        "\(sidecar.rawValue)|\(embedded.rawValue)"
    }

    static func flagSignature(_ sidecar: PhotoFlag, _ embedded: PhotoFlag) -> String {
        "\(sidecar.rawValue)|\(embedded.rawValue)"
    }

    static func detect(photo: Photo, sidecar: SidecarMetadata, embedded: SidecarMetadata,
                       resolution: MetadataResolution? = nil) -> MetadataConflict? {
        var conflict = MetadataConflict(photo: photo)
        if let sidecarRating = effectiveRating(sidecar),
           let embeddedRating = effectiveRating(embedded), sidecarRating != embeddedRating,
           resolution?.rating != ratingSignature(sidecarRating, embeddedRating) {
            conflict.rating = MetadataConflictValue(sidecar: sidecarRating, embedded: embeddedRating)
        }
        if let sidecarLabel = sidecar.colorLabel,
           let embeddedLabel = embedded.colorLabel, sidecarLabel != embeddedLabel,
           resolution?.label != labelSignature(sidecarLabel, embeddedLabel) {
            conflict.label = MetadataConflictValue(sidecar: sidecarLabel, embedded: embeddedLabel)
        }
        if let sidecarFlag = explicitFlag(sidecar),
           let embeddedFlag = explicitFlag(embedded), sidecarFlag != embeddedFlag,
           resolution?.flag != flagSignature(sidecarFlag, embeddedFlag) {
            conflict.flag = MetadataConflictValue(sidecar: sidecarFlag, embedded: embeddedFlag)
        }
        return conflict.fields.isEmpty ? nil : conflict
    }

    static func valueTitle(_ field: MetadataConflictField, rating: Int? = nil,
                           label: PhotoColorLabel? = nil, flag: PhotoFlag? = nil) -> String {
        switch field {
        case .rating:
            let stars = rating ?? 0
            return stars == 0 ? "无星级" : "\(stars) 星"
        case .label:
            return label?.title ?? "无颜色标签"
        case .flag:
            return flag?.title ?? "未标旗"
        }
    }
}
