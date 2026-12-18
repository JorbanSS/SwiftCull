import Foundation

struct GPXPhotoInfo: Equatable, Sendable {
    var wallTime: GPXWallTime?
    var existing: PhotoCoordinate?
    var existingLocation: String?
}

/// Reads capture wall time, camera UTC offset and embedded GPS with a single ExifTool
/// pass. Runs off the main actor.
enum GPXPhotoTimingReader {
    static func read(_ photos: [Photo]) throws -> [URL: GPXPhotoInfo] {
        guard !photos.isEmpty else { return [:] }
        let files = photos.map(\.preview)
        let fields = [
            "-ExifIFD:DateTimeOriginal", "-ExifIFD:SubSecTimeOriginal", "-ExifIFD:OffsetTimeOriginal",
            "-ExifIFD:CreateDate", "-ExifIFD:SubSecTimeDigitized", "-ExifIFD:OffsetTimeDigitized",
            "-ExifIFD:OffsetTime", "-IFD0:ModifyDate",
            "-GPS:GPSLatitude", "-GPS:GPSLatitudeRef", "-GPS:GPSLongitude", "-GPS:GPSLongitudeRef"
        ]
        let data = try PhotoMetadata.run(["-q", "-j", "-n", "-G1"] + fields, files: files, allowPartial: true)
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw FileIssue("无法解析拍摄时间与位置。")
        }
        var rowByPath: [String: [String: Any]] = [:]
        for row in rows {
            guard let path = row["SourceFile"] as? String else { continue }
            rowByPath[path] = row
        }
        var result: [URL: GPXPhotoInfo] = [:]
        for photo in photos {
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
