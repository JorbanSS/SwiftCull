import Foundation

/// 从照片 MakerNotes 读取到的机身快门计数。
struct ShutterReading: Codable, Sendable, Equatable {
    /// 累计总快门次数。
    var count: Int
    /// 机械快门次数（相机分别记录时存在）。
    var mechanical: Int?
    /// 电子快门次数（总次数减去机械次数可推算时存在）。
    var electronic: Int?
    /// 读数来源的 ExifTool 标签（如 `Nikon:ShutterCount`）。
    var tag: String
    /// 固件升级可能清零的参考值（富士 `ImageCount`），不计入统计。
    var isReference: Bool
    var make: String
    var camera: String
    var serial: String?
    /// 拍摄时间原文，用于按机型挑选最新照片。
    var capturedAt: String

    var displayCount: String {
        count.formatted(.number.grouping(.automatic))
    }

    var breakdownText: String? {
        var parts: [String] = []
        if let mechanical { parts.append("机械 \(mechanical.formatted(.number.grouping(.automatic)))") }
        if let electronic, electronic > 0 { parts.append("电子 \(electronic.formatted(.number.grouping(.automatic)))") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// 单个机身（机型 + 序列号）的快门统计，按拍摄时间最新的照片读数。
struct ShutterBody: Identifiable, Codable, Sendable, Equatable {
    let camera: String
    let serial: String?
    let reading: ShutterReading
    let photoCount: Int
    let firstDay: String
    let lastDay: String

    var id: String { "\(camera)\u{1F}\(serial ?? "")" }

    var displaySerial: String? {
        guard let serial, !serial.isEmpty else { return nil }
        return serial
    }

    /// 图库照片数占累计快门数的比例，上限 100%。
    var coverage: Double? {
        guard reading.count > 0 else { return nil }
        return min(1, Double(photoCount) / Double(reading.count))
    }

    /// 合并同一机身（机型 + 序列号）的分组，旧缓存与新读取的序列号可能先分成两组。
    static func merged(_ bodies: [ShutterBody]) -> [ShutterBody] {
        var byID: [String: ShutterBody] = [:]
        for body in bodies {
            guard var existing = byID[body.id] else {
                byID[body.id] = body
                continue
            }
            let days = [existing.firstDay, body.firstDay].filter { !$0.isEmpty }
            let lastDays = [existing.lastDay, body.lastDay].filter { !$0.isEmpty }
            let reading = newer(body.reading, than: existing.reading)
            existing = ShutterBody(camera: existing.camera, serial: existing.serial,
                                   reading: reading,
                                   photoCount: existing.photoCount + body.photoCount,
                                   firstDay: days.min() ?? "",
                                   lastDay: lastDays.max() ?? "")
            byID[body.id] = existing
        }
        return byID.values.sorted {
            let order = $0.camera.localizedStandardCompare($1.camera)
            if order == .orderedSame {
                return ($0.serial ?? "").localizedStandardCompare($1.serial ?? "") == .orderedAscending
            }
            return order == .orderedAscending
        }
    }

    private static func newer(_ a: ShutterReading, than b: ShutterReading) -> ShutterReading {
        if a.capturedAt != b.capturedAt { return a.capturedAt > b.capturedAt ? a : b }
        return a.count >= b.count ? a : b
    }
}

/// 持久化的机身快门快照，下次打开弹窗时先显示上次结果，再在后台更新。
struct ShutterSnapshot: Codable, Sendable {
    var bodies: [ShutterBody]
    var skippedCount: Int
}

/// 检查器里单张照片的快门读取状态。
enum ShutterStatus: Equatable, Sendable {
    case idle
    case loading
    case reading(ShutterReading)
    case unsupported
    case failed(String)
}
