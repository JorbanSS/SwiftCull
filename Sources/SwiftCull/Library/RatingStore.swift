import Foundation

enum RatingStore {
    static var executable: URL { PhotoMetadata.executable }

    static func read(_ files: [URL], verify expected: Int? = nil) throws -> [URL: Int] {
        try readBatch(files, verify: expected).ratings
    }

    static func readBatch(_ files: [URL], verify expected: Int? = nil) throws
        -> (ratings: [URL: Int], captures: [URL: PhotoFilter.Capture]) {
        let fields = ["-IFD0:Make", "-IFD0:Model", "-ExifIFD:LensModel", "-XMP-aux:Lens",
                      "-ExifIFD:DateTimeOriginal", "-ExifIFD:SubSecTimeOriginal", "-ExifIFD:CreateDate", "-IFD0:ModifyDate",
                      "-ExifIFD:FocalLength", "-ExifIFD:FNumber", "-ExifIFD:ExposureTime", "-ExifIFD:ISOSpeedRatings",
                      "-XMP-iptcCore:Location"]
        let data = try PhotoMetadata.run(["-q", "-j", "-n", "-G1", "-IFD0:Rating", "-XMP-xmp:Rating"] + (expected == nil ? fields : []),
                                         files: files, allowPartial: expected == nil)
        // The entire batch may have moved to the recycle bin during a background read.
        if data.isEmpty && expected == nil && files.allSatisfy({ !FileManager.default.fileExists(atPath: $0.path) }) {
            return ([:], [:])
        }
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw FileIssue("无法解析照片星级。")
        }
        var ratings: [URL: Int] = [:]
        var captures: [URL: PhotoFilter.Capture] = [:]
        let lookup = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0) })
        for row in rows {
            guard let path = row["SourceFile"] as? String, let file = lookup[path], row["Error"] == nil else { continue }
            captures[file] = PhotoFilter.Capture(row: row)
            let exif = row["IFD0:Rating"] as? Int
            let xmp = row["XMP-xmp:Rating"] as? Int
            if let expected, exif != expected || xmp != expected {
                throw FileIssue("\(file.lastPathComponent) 未通过星级校验。")
            }
            ratings[file] = min(5, max(0, exif ?? xmp ?? 0))
        }
        if expected != nil, ratings.count != files.count { throw FileIssue("无法验证所有文件，已取消写入。") }
        return (ratings, captures)
    }

    static func write(_ stars: Int, to photo: Photo) throws {
        guard (0...5).contains(stars) else { throw FileIssue("无效的星级。") }
        let percent = [0, 1, 25, 50, 75, 99][stars]
        try PhotoMetadata.edit(photo, arguments: [
            "-overwrite_original_in_place", "-IFD0:Rating=\(stars)",
            "-IFD0:RatingPercent=\(percent)", "-XMP-xmp:Rating=\(stars)"
        ]) { copies in
            _ = try read(copies, verify: stars)
        }
    }
}
