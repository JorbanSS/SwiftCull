import Foundation

struct AnalyticsSignature: Equatable, Sendable {
    let revision: Int
    let photos: Int
    let discarded: Int
    let addresses: Int
    let ledger: Int
    let ledgerBytes: Int64
    let binBytes: Int64
}

struct AnalyticsCacheEntry: Sendable {
    let signature: AnalyticsSignature
    let snapshot: AnalyticsSnapshot
}

struct GeoPlace: Sendable, Equatable {
    let country: String
    let province: String?
    let city: String?
}

enum GeoAddressParser {
    private static let municipalities = ["北京市", "天津市", "上海市", "重庆市"]
    private static let provincePattern = "([\\u4e00-\\u9fa5]{2,10}(?:省|自治区|特别行政区))"
    private static let cityPattern = "([\\u4e00-\\u9fa5]{2,10}?(?:市|自治州|地区|盟))"
    private static let countries = ["中华人民共和国", "中国", "日本", "韩国", "美国", "加拿大", "英国",
                                    "法国", "德国", "意大利", "西班牙", "澳大利亚", "新西兰", "新加坡",
                                    "泰国", "马来西亚", "越南", "印度尼西亚", "印度", "瑞士", "荷兰",
                                    "比利时", "奥地利", "挪威", "瑞典", "丹麦", "芬兰", "冰岛", "葡萄牙",
                                    "希腊", "土耳其", "阿联酋", "埃及", "南非", "巴西", "墨西哥", "阿根廷", "俄罗斯"]

    static func parse(_ raw: String) -> GeoPlace? {
        let cleaned = raw.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        var working = cleaned
        var country: String?

        if let hit = countries.first(where: { cleaned.hasPrefix($0) }) {
            country = hit == "中华人民共和国" ? "中国" : hit
            working = String(cleaned.dropFirst(hit.count)).trimmingCharacters(in: .whitespaces)
        } else if let range = cleaned.range(of: "中国") {
            let prefix = cleaned[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            if prefix.isEmpty {
                country = "中国"
                working = String(cleaned[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            }
        }

        var province: String?
        var city: String?
        if let municipality = municipalities.first(where: { working.contains($0) }) {
            if country == nil { country = "中国" }
            province = municipality
            city = municipality
        } else if let match = firstMatch(working, provincePattern) {
            if country == nil { country = "中国" }
            province = match
            if let range = working.range(of: match) {
                let rest = String(working[range.upperBound...])
                city = firstMatch(rest, "^\\s*" + cityPattern)
            }
        } else {
            city = firstMatch(working, cityPattern)
            if country == nil && city != nil { country = "中国" }
        }

        if country == nil && province == nil && city == nil {
            let parts = cleaned.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if parts.count >= 2, let last = parts.last, !last.contains(where: \.isNumber) {
                country = last
                if parts.count >= 3 {
                    let rawProvince = parts[parts.count - 2]
                        .replacingOccurrences(of: "\\s*\\d{3,}.*$", with: "", options: .regularExpression)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    province = rawProvince.isEmpty ? nil : rawProvince
                    let rawCity = parts[parts.count - 3]
                    city = rawCity.isEmpty ? nil : rawCity
                }
            }
        }

        guard country != nil || province != nil || city != nil else { return nil }
        return GeoPlace(country: country ?? "其他", province: province, city: city)
    }

    private static func firstMatch(_ text: String, _ pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range]).trimmingCharacters(in: .whitespaces)
    }
}

struct AnalyticsSnapshot: Sendable, Equatable {
    struct Funnel: Sendable, Equatable {
        let totalCount: Int
        let totalBytes: Int64
        let keptCount: Int
        let keptBytes: Int64
        let premiumCount: Int
        let premiumBytes: Int64
        var retention: Double { totalCount > 0 ? Double(keptCount) / Double(totalCount) : 0 }
        var premiumRate: Double { totalCount > 0 ? Double(premiumCount) / Double(totalCount) : 0 }
    }

    struct CountItem: Identifiable, Sendable, Equatable {
        let label: String
        let count: Int
        let share: Double
        var id: String { label }
    }

    struct FocalItem: Identifiable, Sendable, Equatable {
        let label: String
        let shortLabel: String
        let count: Int
        let share: Double
        let personality: String
        var id: String { shortLabel }
    }

    struct LensStat: Identifiable, Sendable, Equatable {
        let name: String
        let count: Int
        let share: Double
        /// Share of this lens's shots that survived culling.
        let survival: Double
        /// Share of this lens's shots that survived and were rated 3★ or higher.
        let hitRate: Double
        let avgStars: Double
        var id: String { name }
    }

    struct DayStat: Identifiable, Sendable, Equatable {
        let day: String
        let count: Int
        let bytes: Int64
        let topPhoto: URL?
        let topStars: Int
        var id: String { day }
    }

    struct HourStat: Identifiable, Sendable, Equatable {
        let hour: Int
        let count: Int
        var id: Int { hour }
    }

    struct GeoStat: Identifiable, Sendable, Equatable {
        let name: String
        let count: Int
        let share: Double
        var id: String { name }
    }

    let funnel: Funnel
    let days: [DayStat]
    let hours: [HourStat]
    let focal: [FocalItem]
    let topFocal: FocalItem?
    let lenses: [LensStat]
    let aperture: [CountItem]
    let shutter: [CountItem]
    let iso: [CountItem]
    let stars: [CountItem]
    let countries: [GeoStat]
    let provinces: [GeoStat]
    let cities: [GeoStat]
    let locatedCount: Int
    let topPicks: [URL]
    let capturedCount: Int
    let totalBytes: Int64
    let ledger: StatsLedger.Summary
    let binBytes: Int64
    let binCount: Int
    let scopeTitle: String
}

enum AnalyticsBuilder {
    struct FocalBucket: Sendable {
        let label: String
        let shortLabel: String
        let upper: Double
        let personality: String
    }

    static let focalBuckets: [FocalBucket] = [
        FocalBucket(label: "≤16mm", shortLabel: "16", upper: 16,
                    personality: "超广视野，把天地装进一帧"),
        FocalBucket(label: "24mm", shortLabel: "24", upper: 28,
                    personality: "广角叙事，环境与人都在场"),
        FocalBucket(label: "35mm", shortLabel: "35", upper: 42,
                    personality: "经典人文视角，进可攻退可守"),
        FocalBucket(label: "50mm", shortLabel: "50", upper: 65,
                    personality: "标准之眼，所见即所拍"),
        FocalBucket(label: "85mm", shortLabel: "85", upper: 105,
                    personality: "人像焦段，专注情绪与轮廓"),
        FocalBucket(label: "135mm", shortLabel: "135", upper: 160,
                    personality: "长焦压缩，把喧嚣留在画外"),
        FocalBucket(label: "200mm", shortLabel: "200", upper: 250,
                    personality: "远摄猎手，隔空取景"),
        FocalBucket(label: "300mm+", shortLabel: "300+", upper: .infinity,
                    personality: "超长焦狙击，专打不可接近的瞬间")
    ]

    static let apertureLabels = ["ƒ≤1.8", "ƒ2.0–2.8", "ƒ3.2–4", "ƒ4.5–8", "ƒ>8"]
    static let shutterLabels = ["≥1/500s", "1/500–1/125", "1/125–1/30", "1/30–1/4", "<1/4s"]
    static let isoLabels = ["ISO≤200", "201–400", "401–800", "801–1600", "1601–3200", "3200+"]

    static func personality(for shortLabel: String) -> String {
        focalBuckets.first { $0.shortLabel == shortLabel }?.personality ?? ""
    }

    @concurrent
    static func build(kept: [Photo], discarded: [Photo],
                      captures: [URL: PhotoFilter.Capture],
                      ratings: [URL: Int], pending: [URL: Int],
                      sizes: [URL: Int64],
                      annotations: [URL: SearchAnnotation],
                      addresses: [String: PhotoAddress] = [:],
                      ledger: StatsLedger.Summary, binBytes: Int64, binCount: Int,
                      scopeTitle: String) async -> AnalyticsSnapshot {
        let keptIDs = Set(kept.map(\.id))
        let all = kept + discarded
        let totalCount = all.count
        let totalBytes = all.reduce(Int64(0)) { $0 + (sizes[$1.id] ?? 0) }
        let keptBytes = kept.reduce(Int64(0)) { $0 + (sizes[$1.id] ?? 0) }
        let starsOf: (URL) -> Int = { pending[$0] ?? ratings[$0] ?? 0 }

        var premiumCount = 0
        var premiumBytes: Int64 = 0
        var starCounts = Array(repeating: 0, count: 6)
        for photo in kept {
            let stars = max(0, min(5, starsOf(photo.id)))
            starCounts[stars] += 1
            if stars >= 3 {
                premiumCount += 1
                premiumBytes += sizes[photo.id] ?? 0
            }
        }

        let funnel = AnalyticsSnapshot.Funnel(totalCount: totalCount, totalBytes: totalBytes,
                                              keptCount: kept.count, keptBytes: keptBytes,
                                              premiumCount: premiumCount, premiumBytes: premiumBytes)

        // AI annotation richness acts as a gentle tie-breaker for representative picks.
        var aiScore: [URL: Double] = [:]
        for photo in kept {
            if let annotation = annotations[photo.id] {
                let labels = annotation.labels.values.reduce(0.0) { $0 + Double($1) }
                let text = min(1.0, Double(annotation.text.count) / 120.0)
                aiScore[photo.id] = labels + text
            }
        }

        var focalCounts = Array(repeating: 0, count: focalBuckets.count)
        var apertureCounts = Array(repeating: 0, count: apertureLabels.count)
        var shutterCounts = Array(repeating: 0, count: shutterLabels.count)
        var isoCounts = Array(repeating: 0, count: isoLabels.count)
        var hourCounts = Array(repeating: 0, count: 24)
        var dayCounts: [String: Int] = [:]
        var dayBytes: [String: Int64] = [:]
        var dayTop: [String: (url: URL, stars: Int, ai: Double, bytes: Int64)] = [:]
        var lensCounts: [String: Int] = [:]
        var lensSurvived: [String: Int] = [:]
        var lensHit: [String: Int] = [:]
        var lensStars: [String: Int] = [:]
        var captured = 0

        for photo in all {
            guard let capture = captures[photo.id] else { continue }
            let bytes = sizes[photo.id] ?? 0
            let isKept = keptIDs.contains(photo.id)
            let stars = starsOf(photo.id)

            if !capture.lens.isEmpty {
                lensCounts[capture.lens, default: 0] += 1
                if isKept {
                    lensSurvived[capture.lens, default: 0] += 1
                    lensStars[capture.lens, default: 0] += stars
                    if stars >= 3 { lensHit[capture.lens, default: 0] += 1 }
                }
            }

            if capture.focalLength > 0 {
                let value = capture.focalLength
                let index = focalBuckets.firstIndex { value < $0.upper } ?? (focalBuckets.count - 1)
                focalCounts[index] += 1
            }
            if capture.aperture > 0 {
                let value = capture.aperture
                let index = value <= 1.8 ? 0 : value <= 2.8 ? 1 : value <= 4 ? 2 : value <= 8 ? 3 : 4
                apertureCounts[index] += 1
            }
            if capture.exposureTime > 0 {
                let value = capture.exposureTime
                let index = value <= 1.0 / 500 ? 0 : value <= 1.0 / 125 ? 1 : value <= 1.0 / 30 ? 2
                    : value <= 0.25 ? 3 : 4
                shutterCounts[index] += 1
            }
            if capture.iso > 0 {
                let value = capture.iso
                let index = value <= 200 ? 0 : value <= 400 ? 1 : value <= 800 ? 2
                    : value <= 1600 ? 3 : value <= 3200 ? 4 : 5
                isoCounts[index] += 1
            }
            if let hour = capture.hour { hourCounts[hour] += 1 }
            if !capture.day.isEmpty {
                dayCounts[capture.day, default: 0] += 1
                dayBytes[capture.day, default: 0] += bytes
                if isKept {
                    let score = aiScore[photo.id] ?? 0
                    let current = dayTop[capture.day]
                    let better = current.map { candidate in
                        stars != candidate.stars ? stars > candidate.stars
                            : score != candidate.ai ? score > candidate.ai
                            : bytes > candidate.bytes
                    } ?? true
                    if better {
                        dayTop[capture.day] = (photo.id, stars, score, bytes)
                    }
                }
            }
            if !capture.camera.isEmpty || !capture.lens.isEmpty || !capture.day.isEmpty {
                captured += 1
            }
        }

        let focalTotal = max(1, focalCounts.reduce(0, +))
        let focal: [AnalyticsSnapshot.FocalItem] = zip(focalBuckets, focalCounts).map { bucket, count in
            AnalyticsSnapshot.FocalItem(label: bucket.label, shortLabel: bucket.shortLabel,
                                        count: count, share: Double(count) / Double(focalTotal),
                                        personality: bucket.personality)
        }
        let topFocal = focal.max { $0.count < $1.count }.flatMap { $0.count > 0 ? $0 : nil }

        var countryCounts: [String: Int] = [:]
        var provinceCounts: [String: Int] = [:]
        var cityCounts: [String: Int] = [:]
        var locatedCount = 0
        for photo in all {
            let addressText = addresses[photo.id.path]?.formatted
            let raw = (addressText?.isEmpty == false ? addressText : nil) ?? captures[photo.id]?.location
            guard let raw, let place = GeoAddressParser.parse(raw) else { continue }
            locatedCount += 1
            countryCounts[place.country, default: 0] += 1
            if let province = place.province, !province.isEmpty {
                provinceCounts[province, default: 0] += 1
            }
            if let city = place.city, !city.isEmpty {
                cityCounts[city, default: 0] += 1
            }
        }
        func geoItems(_ counts: [String: Int]) -> [AnalyticsSnapshot.GeoStat] {
            let denominator = max(1, locatedCount)
            return counts.map {
                AnalyticsSnapshot.GeoStat(name: $0.key, count: $0.value,
                                          share: Double($0.value) / Double(denominator))
            }.sorted {
                $0.count != $1.count ? $0.count > $1.count
                    : $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }
        let countries = geoItems(countryCounts)
        let provinces = geoItems(provinceCounts)
        let cities = geoItems(cityCounts)

        let days: [AnalyticsSnapshot.DayStat] = dayCounts.keys.sorted().map { day in
            let top = dayTop[day]
            return AnalyticsSnapshot.DayStat(day: day, count: dayCounts[day] ?? 0,
                                             bytes: dayBytes[day] ?? 0,
                                             topPhoto: top?.url, topStars: top?.stars ?? 0)
        }
        let hours = (0..<24).map { AnalyticsSnapshot.HourStat(hour: $0, count: hourCounts[$0]) }

        let lensDenominator = max(1, all.count)
        let lenses: [AnalyticsSnapshot.LensStat] = lensCounts.map { name, count in
            let survived = lensSurvived[name] ?? 0
            let survivedDenominator = max(1, survived)
            return AnalyticsSnapshot.LensStat(name: name, count: count,
                                              share: Double(count) / Double(lensDenominator),
                                              survival: Double(survived) / Double(max(1, count)),
                                              hitRate: Double(lensHit[name] ?? 0) / Double(max(1, count)),
                                              avgStars: Double(lensStars[name] ?? 0) / Double(survivedDenominator))
        }.sorted {
            $0.count != $1.count ? $0.count > $1.count : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }

        func items(_ labels: [String], _ counts: [Int]) -> [AnalyticsSnapshot.CountItem] {
            let total = max(1, counts.reduce(0, +))
            return zip(labels, counts).map {
                AnalyticsSnapshot.CountItem(label: $0, count: $1, share: Double($1) / Double(total))
            }
        }

        let picks = kept.sorted { lhs, rhs in
            let ls = starsOf(lhs.id), rs = starsOf(rhs.id)
            if ls != rs { return ls > rs }
            let la = aiScore[lhs.id] ?? 0, ra = aiScore[rhs.id] ?? 0
            if la != ra { return la > ra }
            let lb = sizes[lhs.id] ?? 0, rb = sizes[rhs.id] ?? 0
            if lb != rb { return lb > rb }
            return lhs.id.path < rhs.id.path
        }.prefix(3)

        return AnalyticsSnapshot(
            funnel: funnel,
            days: days,
            hours: hours,
            focal: focal,
            topFocal: topFocal,
            lenses: Array(lenses.prefix(8)),
            aperture: items(apertureLabels, apertureCounts),
            shutter: items(shutterLabels, shutterCounts),
            iso: items(isoLabels, isoCounts),
            stars: zip(0...5, starCounts).map { star, count in
                AnalyticsSnapshot.CountItem(label: star == 0 ? "未评星" : "\(star)★", count: count,
                                            share: Double(count) / Double(max(1, kept.count)))
            },
            countries: Array(countries.prefix(5)),
            provinces: Array(provinces.prefix(5)),
            cities: Array(cities.prefix(5)),
            locatedCount: locatedCount,
            topPicks: picks.map(\.id),
            capturedCount: captured,
            totalBytes: totalBytes,
            ledger: ledger,
            binBytes: binBytes,
            binCount: binCount,
            scopeTitle: scopeTitle
        )
    }
}
