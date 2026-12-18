import Foundation

struct GPXPhotoInfo: Equatable, Sendable {
    var wallTime: GPXWallTime?
    var existing: PhotoCoordinate?
    var existingLocation: String?
}

/// Reads capture wall time, camera UTC offset and embedded GPS with ExifTool.
/// Photos are processed in batches so large libraries stay below the process
/// argument limit. Runs off the main actor.
enum GPXPhotoTimingReader {
    private static let fields = [
        "-ExifIFD:DateTimeOriginal", "-ExifIFD:SubSecTimeOriginal", "-ExifIFD:OffsetTimeOriginal",
        "-ExifIFD:CreateDate", "-ExifIFD:SubSecTimeDigitized", "-ExifIFD:OffsetTimeDigitized",
        "-ExifIFD:OffsetTime", "-IFD0:ModifyDate",
        "-GPS:GPSLatitude", "-GPS:GPSLatitudeRef", "-GPS:GPSLongitude", "-GPS:GPSLongitudeRef"
    ]

    static func read(_ photos: [Photo]) throws -> [URL: GPXPhotoInfo] {
        guard !photos.isEmpty else { return [:] }
        var result: [URL: GPXPhotoInfo] = [:]
        result.reserveCapacity(photos.count)
        for start in stride(from: 0, to: photos.count, by: 96) {
            let chunk = Array(photos[start..<min(start + 96, photos.count)])
            let data = try PhotoMetadata.run(["-q", "-j", "-n", "-G1"] + fields,
                                             files: chunk.map(\.preview), allowPartial: true)
            guard let object = try? JSONSerialization.jsonObject(with: data),
                  let rows = object as? [[String: Any]] else {
                throw FileIssue("无法解析拍摄时间与位置。")
            }
            var rowByPath: [String: [String: Any]] = [:]
            for row in rows {
                guard let path = row["SourceFile"] as? String else { continue }
                rowByPath[path] = row
            }
            for photo in chunk {
                let row = rowByPath[photo.preview.path]
                var wall: GPXWallTime?
                if let row, row["Error"] == nil {
                    let date = (row["ExifIFD:DateTimeOriginal"] as? String)
                        ?? (row["ExifIFD:CreateDate"] as? String)
                        ?? (row["IFD0:ModifyDate"] as? String)
                    if let date {
                        let usesOriginal = row["ExifIFD:DateTimeOriginal"] as? String != nil
                        let subsecond = usesOriginal
                            ? row["ExifIFD:SubSecTimeOriginal"] as? String
                            : row["ExifIFD:SubSecTimeDigitized"] as? String
                        let offset = (usesOriginal ? row["ExifIFD:OffsetTimeOriginal"] : row["ExifIFD:OffsetTimeDigitized"])
                            as? String ?? row["ExifIFD:OffsetTime"] as? String
                        wall = GPXWallTime(dateString: date, subsecond: subsecond, offset: offset)
                    }
                }
                var existing: PhotoCoordinate?
                if let row, row["Error"] == nil {
                    let embedded = RatingStore.address(from: row)
                    if let latitude = embedded.latitude, let longitude = embedded.longitude {
                        existing = PhotoCoordinate(latitude: latitude, longitude: longitude)
                    }
                }
                result[photo.id] = GPXPhotoInfo(wallTime: wall, existing: existing, existingLocation: nil)
            }
        }
        return result
    }

    static func candidates(photos: [Photo], info: [URL: GPXPhotoInfo]) -> [GPXPhotoCandidate] {
        photos.map { photo in
            let value = info[photo.id]
            return GPXPhotoCandidate(photo: photo, wallTime: value?.wallTime,
                                     existing: value?.existing, existingLocation: value?.existingLocation)
        }
    }
}
