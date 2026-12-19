import Foundation

/// 只读地把机身快门次数从 MakerNotes 读出来。
enum ShutterCountStore {
    /// 一次调用取齐所有支持机型需要的标签。
    ///
    /// - Sony 的 `ShutterCount` / `ShutterCount2` 带 `Condition`，依赖
    ///   `FlashStatus`、`Model` 与 `Software`，必须同时请求。
    /// - Pentax 的 `ShutterCount` 由 `Date` / `Time` 参与解密，必须同时请求。
    /// - Canon 的 `ImageCount` 会在格式化存储卡后清零，不请求也不参与统计。
    static let requestedTags: [String] = [
        "-IFD0:Make", "-IFD0:Model", "-IFD0:Software",
        "-ExifIFD:SerialNumber", "-ExifIFD:DateTimeOriginal",
        "-Nikon:ShutterCount", "-Nikon:MechanicalShutterCount", "-Nikon:SerialNumber",
        "-Canon:ShutterCount", "-Canon:SerialNumber", "-Canon:InternalSerialNumber",
        "-Sony:ShutterCount", "-Sony:ShutterCount2", "-Sony:ShutterCount3",
        "-Sony:FlashStatus", "-Sony:SerialNumber", "-Sony:InternalSerialNumber",
        "-Pentax:ShutterCount", "-Pentax:Date", "-Pentax:Time",
        "-Pentax:SerialNumber", "-Pentax:InternalSerialNumber",
        "-FujiFilm:ImageCount", "-FujiFilm:InternalSerialNumber"
    ]

    /// 一次读取请求：`target` 是实际读取的 RAW 或预览文件，`preview` 是照片 id 与缓存键。
    struct Request: Sendable, Equatable {
        let target: URL
        let preview: URL
    }

    struct Outcome: Sendable {
        /// 键为 `preview`；缺失表示该机身不提供可用读数。
        var readings: [URL: ShutterReading] = [:]
        var serials: [URL: String] = [:]
        var fingerprints: [URL: FileFingerprint] = [:]
    }

    static func readBatch(_ requests: [Request]) throws -> Outcome {
        guard !requests.isEmpty else { return Outcome() }
        let data = try PhotoMetadata.run(["-q", "-j", "-n", "-G1"] + requestedTags,
                                         files: requests.map(\.target), allowPartial: true)
        if data.isEmpty, requests.allSatisfy({ !FileManager.default.fileExists(atPath: $0.target.path) }) {
            return Outcome()
        }
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw FileIssue("无法解析快门次数信息。")
        }
        var outcome = Outcome()
        let lookup = Dictionary(uniqueKeysWithValues: requests.map { ($0.target.path, $0.preview) })
        for row in rows {
            guard let path = row["SourceFile"] as? String, let preview = lookup[path],
                  row["Error"] == nil else { continue }
            if let serial = serial(in: row) { outcome.serials[preview] = serial }
            if let reading = reading(in: row) { outcome.readings[preview] = reading }
        }
        for request in requests {
            if let fingerprint = FileFingerprint.read(request.preview) {
                outcome.fingerprints[request.preview] = fingerprint
            }
        }
        return outcome
    }

    /// 解析 ExifTool 单行 JSON。值已经是 `-n` 后的数字或字符串。
    static func reading(in row: [String: Any]) -> ShutterReading? {
        let make = text(row["IFD0:Make"]) ?? ""
        let model = text(row["IFD0:Model"]) ?? make
        guard !model.isEmpty else { return nil }

        var count: Int?
        var tag = ""
        var isReference = false
        for name in ["ShutterCount", "ShutterCount2", "ShutterCount3"] {
            if let entry = entry(in: row, named: name), let value = number(entry.value),
               let sanitized = sanitize(value) {
                count = sanitized
                tag = entry.key
                break
            }
        }
        if count == nil, let entry = entry(in: row, named: "ImageCount"),
           let value = number(entry.value), let sanitized = sanitize(value) {
            // 只请求了 FujiFilm:ImageCount；它在固件升级后可能清零，因此只作参考。
            count = sanitized
            tag = entry.key
            isReference = true
        }
        let mechanical = entry(in: row, named: "MechanicalShutterCount")
            .flatMap { number($0.value) }
            .flatMap(sanitize)
        if count == nil, let mechanical {
            count = mechanical
            tag = entry(in: row, named: "MechanicalShutterCount")?.key ?? "MechanicalShutterCount"
        }
        guard let total = count else { return nil }

        var electronic: Int?
        if let mechanical, total > mechanical { electronic = total - mechanical }

        let serial = serial(in: row)
        let capturedAt = text(row["ExifIFD:DateTimeOriginal"]) ?? ""

        return ShutterReading(count: total, mechanical: mechanical, electronic: electronic,
                              tag: tag, isReference: isReference, make: make, camera: model,
                              serial: serial, capturedAt: capturedAt)
    }

    static func serial(in row: [String: Any]) -> String? {
        text(row["ExifIFD:SerialNumber"])
            ?? entry(in: row, named: "SerialNumber").flatMap { text($0.value) }
            ?? entry(in: row, named: "InternalSerialNumber").flatMap { text($0.value) }
    }

    /// 过滤哨兵值、零与明显异常的读数。
    static func sanitize(_ raw: Double) -> Int? {
        guard raw.isFinite else { return nil }
        let value = Int(raw.rounded())
        guard value > 0, value <= 20_000_000 else { return nil }
        return value
    }

    /// 每个机身（机型 + 序列号）选拍摄时间最新的一张，并统计图库内数量与日期范围。
    static func cameraGroups(photos: [Photo], captures: [URL: PhotoFilter.Capture]) -> [ShutterCameraGroup] {
        struct Key: Hashable {
            let camera: String
            let serial: String
        }
        struct Accumulator {
            var count = 0
            var firstDay = ""
            var lastDay = ""
            var photo: Photo
            var stamp = ""
        }
        var groups: [Key: Accumulator] = [:]
        for photo in photos {
            if Task.isCancelled { break }
            guard let capture = captures[photo.id], !capture.camera.isEmpty else { continue }
            let serial = capture.serial.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = Key(camera: capture.camera, serial: serial)
            let stamp = capture.taken.isEmpty ? capture.day : capture.taken
            if var current = groups[key] {
                current.count += 1
                if !capture.day.isEmpty {
                    if current.firstDay.isEmpty || capture.day < current.firstDay { current.firstDay = capture.day }
                    if capture.day > current.lastDay { current.lastDay = capture.day }
                }
                if stamp > current.stamp || (stamp == current.stamp && photo.name > current.photo.name) {
                    current.stamp = stamp
                    current.photo = photo
                }
                groups[key] = current
            } else {
                groups[key] = Accumulator(count: 1, firstDay: capture.day, lastDay: capture.day,
                                          photo: photo, stamp: stamp)
            }
        }
        return groups.map { key, value in
            ShutterCameraGroup(camera: key.camera, serial: key.serial.isEmpty ? nil : key.serial,
                               photo: value.photo, photoCount: value.count,
                               firstDay: value.firstDay, lastDay: value.lastDay)
        }.sorted {
            let order = $0.camera.localizedStandardCompare($1.camera)
            if order == .orderedSame {
                return ($0.serial ?? "").localizedStandardCompare($1.serial ?? "") == .orderedAscending
            }
            return order == .orderedAscending
        }
    }

    private static func entry(in row: [String: Any], named name: String) -> (key: String, value: Any)? {
        let suffix = ":" + name
        for (key, value) in row where key.hasSuffix(suffix) {
            return (key, value)
        }
        return nil
    }

    private static func number(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let number = value as? Int { return Double(number) }
        if let number = value as? Double { return number }
        if let text = value as? String {
            return Double(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let list = value as? [Any] {
            return list.lazy.compactMap { number($0) }.first
        }
        return nil
    }

    private static func text(_ value: Any?) -> String? {
        guard let value else { return nil }
        let text: String
        if let string = value as? String {
            text = string
        } else if let number = value as? NSNumber {
            text = number.stringValue
        } else {
            text = String(describing: value)
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

struct ShutterCameraGroup: Sendable, Equatable {
    let camera: String
    let serial: String?
    let photo: Photo
    let photoCount: Int
    let firstDay: String
    let lastDay: String
}
