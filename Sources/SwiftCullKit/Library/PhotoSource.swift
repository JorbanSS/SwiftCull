import Foundation
import SQLite3

/// Single browsing/selection source shared by the sidebar, preview, quick filter,
/// export, dashboard and creation entry points.
enum PhotoSource: Hashable, Codable, Sendable {
    case allPhotos
    case localPhotos
    case photoLibrary
    case folder(URL)
    case smartFolder(SmartFolderID)
    case collection(UUID)
    case people(PeopleAlbum)
    case trash

    var isPeople: Bool {
        if case .people = self { return true }
        return false
    }

    var isTrash: Bool {
        if case .trash = self { return true }
        return false
    }

    var isPhotoLibrary: Bool {
        if case .photoLibrary = self { return true }
        return false
    }
}

enum PhotoPath {
    /// Canonical main-file path used by collections and cross-folder deduplication.
    /// Normalizes Foundation's `/private/tmp` and `/private/var` aliases without touching the disk.
    static func canonical(_ url: URL) -> String {
        canonical(url.path)
    }

    static func canonical(_ path: String) -> String {
        var value: String
        if path.hasPrefix("/"), path.count > 1, !path.hasSuffix("/"),
           !path.contains("//"),
           !path.contains("/./"), !path.hasSuffix("/."),
           !path.contains("/../"), !path.hasSuffix("/..") {
            value = path
        } else {
            value = URL(fileURLWithPath: path).standardizedFileURL.path
        }
        for prefix in ["/private/tmp", "/private/var", "/private/etc"] {
            if value == prefix || value.hasPrefix(prefix + "/") {
                value.removeFirst("/private".count)
                break
            }
        }
        return value
    }

    static func canonicalPath(for photo: Photo) -> String {
        canonical(photo.preview)
    }
}

// MARK: - Smart folders

enum SmartFolderGroup: String, CaseIterable, Identifiable, Sendable {
    case common, category, quality

    var id: String { rawValue }

    var title: String {
        switch self {
        case .common: "常用"
        case .category: "类别"
        case .quality: "质量检查"
        }
    }
}

struct SmartFolderID: RawRepresentable, Hashable, Identifiable, Codable, Sendable {
    let rawValue: String

    init(rawValue: String) {
        self.rawValue = rawValue
    }

    init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    static let fiveStar = SmartFolderID("fiveStar")
    static let fourPlus = SmartFolderID("fourPlus")
    static let picked = SmartFolderID("picked")
    static let yesterday = SmartFolderID("yesterday")
    static let lastSevenDays = SmartFolderID("lastSevenDays")
    static let onThisDay = SmartFolderID("onThisDay")
    static let unrated = SmartFolderID("unrated")
    static let exported = SmartFolderID("exported")

    static let landscape = SmartFolderID("landscape")
    static let portrait = SmartFolderID("portrait")
    static let street = SmartFolderID("street")
    static let starry = SmartFolderID("starry")
    static let architecture = SmartFolderID("architecture")
    static let night = SmartFolderID("night")
    static let food = SmartFolderID("food")
    static let pet = SmartFolderID("pet")

    static let longExposure = SmartFolderID("longExposure")
    static let wideAperture = SmartFolderID("wideAperture")
    static let rawCleanup = SmartFolderID("rawCleanup")

    static let qualityIssues = SmartFolderID("qualityIssues")
    static let qualityFolders = [qualityIssues] + QualityCheck.allCases.map(quality)

    static func quality(_ check: QualityCheck) -> SmartFolderID {
        SmartFolderID("quality:\(check.rawValue)")
    }

    var qualityCheck: QualityCheck? {
        guard rawValue.hasPrefix("quality:"), let value = Int(rawValue.dropFirst(8)) else { return nil }
        return QualityCheck(rawValue: value)
    }

    var isQuality: Bool { self == .qualityIssues || qualityCheck != nil }

    static let standardFolders: [SmartFolderID] = [
        .fiveStar, .fourPlus, .picked, .yesterday, .lastSevenDays, .onThisDay, .unrated, .exported,
        .landscape, .portrait, .street, .starry, .architecture, .night, .food, .pet,
        .longExposure, .wideAperture, .rawCleanup
    ]
    static let allCases = standardFolders + qualityFolders

    static func custom(_ id: UUID) -> SmartFolderID {
        SmartFolderID("custom:\(id.uuidString)")
    }

    var customID: UUID? {
        let prefix = "custom:"
        guard rawValue.hasPrefix(prefix) else { return nil }
        return UUID(uuidString: String(rawValue.dropFirst(prefix.count)))
    }

    var isCustom: Bool { customID != nil }
    var id: String { rawValue }

    var group: SmartFolderGroup {
        if isCustom { return .category }
        if isQuality { return .quality }
        switch rawValue {
        case Self.fiveStar.rawValue, Self.fourPlus.rawValue, Self.picked.rawValue,
             Self.yesterday.rawValue, Self.lastSevenDays.rawValue, Self.onThisDay.rawValue,
             Self.unrated.rawValue, Self.exported.rawValue,
             Self.longExposure.rawValue, Self.wideAperture.rawValue, Self.rawCleanup.rawValue:
            return .common
        case Self.landscape.rawValue, Self.portrait.rawValue, Self.street.rawValue,
             Self.starry.rawValue, Self.architecture.rawValue, Self.night.rawValue,
             Self.food.rawValue, Self.pet.rawValue:
            return .category
        default:
            return .common
        }
    }

    var title: String {
        if self == .qualityIssues { return "全部疑似问题" }
        if let qualityCheck { return qualityCheck.finding }
        return switch rawValue {
        case Self.fiveStar.rawValue: "五星级"
        case Self.fourPlus.rawValue: "四星级及以上"
        case Self.picked.rawValue: "已选取"
        case Self.yesterday.rawValue: "昨天"
        case Self.lastSevenDays.rawValue: "最近 7 天"
        case Self.onThisDay.rawValue: "那年今日"
        case Self.unrated.rawValue: "未筛选"
        case Self.exported.rawValue: "已导出"
        case Self.landscape.rawValue: "风光"
        case Self.portrait.rawValue: "人像"
        case Self.street.rawValue: "扫街"
        case Self.starry.rawValue: "星空"
        case Self.architecture.rawValue: "建筑"
        case Self.night.rawValue: "夜景"
        case Self.food.rawValue: "美食"
        case Self.pet.rawValue: "宠物"
        case Self.longExposure.rawValue: "慢门长曝光"
        case Self.wideAperture.rawValue: "大光圈"
        case Self.rawCleanup.rawValue: "待清理 RAW"
        default: "自定义类别"
        }
    }

    var systemImage: String {
        if self == .qualityIssues { return "exclamationmark.triangle" }
        if let qualityCheck { return qualityCheck.symbol }
        return switch rawValue {
        case Self.fiveStar.rawValue: "star.fill"
        case Self.fourPlus.rawValue: "star.leadinghalf.filled"
        case Self.picked.rawValue: "flag.fill"
        case Self.yesterday.rawValue: "calendar"
        case Self.lastSevenDays.rawValue: "calendar.badge.clock"
        case Self.onThisDay.rawValue: "clock.arrow.circlepath"
        case Self.unrated.rawValue: "questionmark.circle"
        case Self.exported.rawValue: "square.and.arrow.up"
        case Self.landscape.rawValue: "mountain.2"
        case Self.portrait.rawValue: "person.crop.rectangle"
        case Self.street.rawValue: "building.2.crop.circle"
        case Self.starry.rawValue: "sparkles"
        case Self.architecture.rawValue: "building.columns"
        case Self.night.rawValue: "moon.stars"
        case Self.food.rawValue: "fork.knife"
        case Self.pet.rawValue: "pawprint"
        case Self.longExposure.rawValue: "timer"
        case Self.wideAperture.rawValue: "camera.aperture"
        case Self.rawCleanup.rawValue: "internaldrive"
        default: "tag"
        }
    }

    var isCategory: Bool {
        group == .category
    }

    init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

struct SmartFolderThresholds: Equatable, Sendable {
    static let defaultLongExposureSeconds = 1.0
    static let defaultWideApertureMax = 2.0
    static let `default` = SmartFolderThresholds()

    var longExposureSeconds: Double
    var wideApertureMax: Double

    init(longExposureSeconds: Double = Self.defaultLongExposureSeconds,
         wideApertureMax: Double = Self.defaultWideApertureMax) {
        self.longExposureSeconds = Self.clampLongExposure(longExposureSeconds)
        self.wideApertureMax = Self.clampAperture(wideApertureMax)
    }

    static func clampLongExposure(_ value: Double) -> Double {
        min(max(value.isFinite ? value : defaultLongExposureSeconds, 0.01), 3600)
    }

    static func clampAperture(_ value: Double) -> Double {
        min(max(value.isFinite ? value : defaultWideApertureMax, 0.7), 64)
    }
}

enum SmartFolderPreferences {
    static let longExposureKey = "smartFolderLongExposureSeconds"
    static let wideApertureKey = "smartFolderWideApertureMax"

    static func load(defaults: UserDefaults = .standard) -> SmartFolderThresholds {
        let seconds = defaults.object(forKey: longExposureKey) == nil
            ? SmartFolderThresholds.defaultLongExposureSeconds
            : defaults.double(forKey: longExposureKey)
        let aperture = defaults.object(forKey: wideApertureKey) == nil
            ? SmartFolderThresholds.defaultWideApertureMax
            : defaults.double(forKey: wideApertureKey)
        return SmartFolderThresholds(longExposureSeconds: seconds, wideApertureMax: aperture)
    }
}

struct CustomSmartCategory: Codable, Identifiable, Equatable, Sendable {
    static let defaultIcon = "tag"

    let id: UUID
    var name: String
    var icon: String
    var includes: [String]
    var excludes: [String]
    let createdAt: Date

    init(id: UUID = UUID(), name: String, includes: [String], excludes: [String],
         icon: String = CustomSmartCategory.defaultIcon, createdAt: Date = Date()) {
        self.id = id
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.icon = icon.isEmpty ? Self.defaultIcon : icon
        self.includes = Self.normalized(includes)
        self.excludes = Self.normalized(excludes)
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, icon, includes, excludes, createdAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        icon = try container.decodeIfPresent(String.self, forKey: .icon) ?? Self.defaultIcon
        includes = try container.decodeIfPresent([String].self, forKey: .includes) ?? []
        excludes = try container.decodeIfPresent([String].self, forKey: .excludes) ?? []
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }

    static func normalized(_ terms: [String]) -> [String] {
        var seen = Set<String>()
        return terms.compactMap { term in
            let value = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { return nil }
            let key = value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            guard seen.insert(key).inserted else { return nil }
            return value
        }
    }

    var ruleSummary: String {
        let include = includes.isEmpty ? "全部照片" : includes.joined(separator: " / ")
        let exclude = excludes.isEmpty ? "无" : excludes.joined(separator: " / ")
        return "包含任意：\(include)；排除任意：\(exclude)"
    }
}

struct SmartFolderContext: Sendable {
    var ratings: [URL: Int] = [:]
    var flags: [URL: PhotoFlag] = [:]
    var captures: [URL: PhotoFilter.Capture] = [:]
    var exportedPaths: Set<String> = []
    var coordinates: [String: PhotoCoordinate] = [:]
    var addresses: [String: PhotoAddress] = [:]
    var annotations: [URL: SearchAnnotation] = [:]
    var semanticVectors: [URL: [Float]] = [:]
    var semanticPrototypes: [SmartFolderID: [Float]] = [:]
    var thresholds: SmartFolderThresholds = .default
    var customCategories: [CustomSmartCategory] = []
    var qualityFindings: [URL: Set<QualityCheck>] = [:]
    var qualityChecks: Set<QualityCheck> = []
    let yesterdayDay: String
    let recentDays: Set<String>
    let todayMonthDay: String
    let currentYear: String

    init(ratings: [URL: Int] = [:], flags: [URL: PhotoFlag] = [:],
         captures: [URL: PhotoFilter.Capture] = [:], exportedPaths: Set<String> = [],
         coordinates: [String: PhotoCoordinate] = [:], addresses: [String: PhotoAddress] = [:],
         annotations: [URL: SearchAnnotation] = [:], semanticVectors: [URL: [Float]] = [:],
         semanticPrototypes: [SmartFolderID: [Float]] = [:],
         thresholds: SmartFolderThresholds = .default,
         customCategories: [CustomSmartCategory] = [],
         qualityFindings: [URL: Set<QualityCheck>] = [:], qualityChecks: Set<QualityCheck> = [],
         now: Date = Date(), calendar: Calendar = .current) {
        self.ratings = ratings
        self.flags = flags
        self.captures = captures
        self.exportedPaths = exportedPaths
        self.coordinates = coordinates
        self.addresses = addresses
        self.annotations = annotations
        self.semanticVectors = semanticVectors
        self.semanticPrototypes = semanticPrototypes
        self.thresholds = thresholds
        self.customCategories = customCategories
        self.qualityFindings = qualityFindings
        self.qualityChecks = qualityChecks
        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        self.yesterdayDay = Self.dayString(yesterday, calendar: calendar)
        let days = (0..<7).compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
        self.recentDays = Set(days.map { Self.dayString($0, calendar: calendar) })
        let parts = calendar.dateComponents([.year, .month, .day], from: today)
        self.todayMonthDay = String(format: "%02d-%02d", parts.month ?? 0, parts.day ?? 0)
        self.currentYear = String(format: "%04d", parts.year ?? 0)
    }

    private static func dayString(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

enum SmartFolderEngine {
    static let minimumLabelConfidence: Float = 0.12
    static let minimumSemanticScore: Float = 0.15

    private static let landscapeLabels: Set<String> = [
        "landscape", "mountain", "lake", "forest", "beach", "ocean", "sea", "water",
        "river", "waterfall", "island", "desert", "canyon", "glacier", "volcano", "snow",
        "sky", "cloudy", "sunset_sunrise", "field", "hill", "valley", "coast", "park", "garden"
    ]
    private static let portraitLabels: Set<String> = [
        "people", "person", "adult", "child", "baby", "face", "portrait", "head", "smile",
        "wedding", "man", "woman", "boy", "girl", "family", "group"
    ]
    private static let streetLabels: Set<String> = [
        "street", "cityscape", "road", "sidewalk", "sign", "car", "automobile", "bicycle",
        "bus", "truck", "motorcycle", "storefront", "market", "urban", "crosswalk"
    ]
    private static let architectureLabels: Set<String> = [
        "building", "tower", "bridge", "house", "church", "castle", "skyscraper", "lighthouse",
        "statue", "column", "arch", "roof", "window", "door", "wall", "facade", "monument", "temple"
    ]
    private static let nightLabels: Set<String> = [
        "night_sky", "night", "moon", "cityscape", "street", "light", "fireworks", "lamp"
    ]
    private static let starLabels: Set<String> = [
        "night_sky", "night", "star", "stars", "milky_way", "galaxy", "constellation", "sky", "moon"
    ]
    private static let foodLabels: Set<String> = [
        "food", "cake", "coffee", "dessert", "fruit", "pizza", "hamburger", "sandwich",
        "sushi", "vegetable", "meal", "plate", "bowl", "bread", "drink", "restaurant", "kitchen"
    ]
    private static let petLabels: Set<String> = [
        "cat", "kitten", "adult_cat", "dog", "puppy", "adult_dog", "rabbit", "hamster",
        "bird", "fish", "pet", "animal"
    ]

    private static let categoryPrompts: [SmartFolderID: String] = [
        .landscape: "风光摄影，山脉、湖泊、海岸、森林或天空",
        .portrait: "人像摄影，人物肖像或人物特写",
        .street: "街头摄影，街道、城市与行人",
        .starry: "星空摄影，银河与夜空长曝光",
        .architecture: "建筑摄影，建筑物、桥梁或城市天际线",
        .night: "夜景摄影，夜间灯光与城市夜色",
        .food: "美食摄影，食物与饮品",
        .pet: "宠物摄影，猫、狗或其他宠物"
    ]

    static func semanticPrompt(for id: SmartFolderID) -> String? {
        categoryPrompts[id]
    }

    static func semanticPrompt(for category: CustomSmartCategory) -> String {
        let terms = category.includes.prefix(6).joined(separator: "、")
        if terms.isEmpty { return category.name }
        return "\(category.name)，\(terms)"
    }

    static func deduplicated(_ photos: [Photo]) -> [Photo] {
        var seen = Set<String>()
        return photos.filter { seen.insert(PhotoPath.canonicalPath(for: $0)).inserted }
    }

    private struct ResolvedCustomTerm {
        let text: String
        let tags: [String: Float]
    }

    private struct ResolvedCustomCategory {
        let category: CustomSmartCategory
        let includes: [ResolvedCustomTerm]
        let excludes: [ResolvedCustomTerm]

        init(_ category: CustomSmartCategory) {
            self.category = category
            self.includes = Self.resolve(category.includes)
            self.excludes = Self.resolve(category.excludes)
        }

        private static func resolve(_ terms: [String]) -> [ResolvedCustomTerm] {
            terms.map { term in
                // Resolve lexicon tags once per term, not once per photo.
                let tags = SearchLexicon.shared.tags(for: term).filter {
                    $0.value >= SmartFolderEngine.minimumLabelConfidence
                }
                return ResolvedCustomTerm(text: term, tags: tags)
            }
        }
    }

    static func evaluateAll(_ photos: [Photo], context: SmartFolderContext) -> [SmartFolderID: [Photo]] {
        let ids = SmartFolderID.allCases + context.customCategories.map { SmartFolderID.custom($0.id) }
        var result = Dictionary(uniqueKeysWithValues: ids.map { ($0, [Photo]()) })
        let custom = context.customCategories.map { ResolvedCustomCategory($0) }
        for (slot, photo) in deduplicated(photos).enumerated() {
            if slot.isMultiple(of: 128), Task.isCancelled { return [:] }
            for id in SmartFolderID.standardFolders where matches(id, photo: photo, context: context) {
                result[id, default: []].append(photo)
            }
            if let findings = context.qualityFindings[photo.id] {
                let enabled = findings.intersection(context.qualityChecks)
                if !enabled.isEmpty { result[.qualityIssues, default: []].append(photo) }
                for check in enabled { result[.quality(check), default: []].append(photo) }
            }
            guard !custom.isEmpty else { continue }
            let labels = labelsFor(photo, context: context)
            let haystack = customHaystack(photo: photo, context: context)
            for item in custom {
                if matches(item, photo: photo, haystack: haystack, labels: labels, context: context) {
                    result[SmartFolderID.custom(item.category.id), default: []].append(photo)
                }
            }
        }
        return result
    }

    static func matches(_ id: SmartFolderID, photo: Photo, context: SmartFolderContext) -> Bool {
        if let customID = id.customID {
            guard let category = context.customCategories.first(where: { $0.id == customID }) else { return false }
            return matchesCustom(category, photo: photo, context: context)
        }
        if id.isQuality {
            guard let findings = context.qualityFindings[photo.id] else { return false }
            if let check = id.qualityCheck { return context.qualityChecks.contains(check) && findings.contains(check) }
            return !findings.isDisjoint(with: context.qualityChecks)
        }
        let rating = context.ratings[photo.id] ?? 0
        let flag = context.flags[photo.id] ?? .unflagged
        let capture = context.captures[photo.id]
        switch id.rawValue {
        case SmartFolderID.fiveStar.rawValue:
            return rating == 5
        case SmartFolderID.fourPlus.rawValue:
            return rating >= 4
        case SmartFolderID.picked.rawValue:
            return flag == .picked
        case SmartFolderID.yesterday.rawValue:
            return capture?.day == context.yesterdayDay
        case SmartFolderID.lastSevenDays.rawValue:
            guard let day = capture?.day, !day.isEmpty else { return false }
            return context.recentDays.contains(day)
        case SmartFolderID.onThisDay.rawValue:
            guard let day = capture?.day, day.count >= 10 else { return false }
            let monthDay = String(day.dropFirst(5).prefix(5))
            let year = String(day.prefix(4))
            return monthDay == context.todayMonthDay && year != context.currentYear
        case SmartFolderID.unrated.rawValue:
            return rating == 0 && flag.rawValue == 0
        case SmartFolderID.exported.rawValue:
            if context.exportedPaths.contains(photo.id.path) { return true }
            return photo.files.contains { context.exportedPaths.contains($0.path) }
        case SmartFolderID.landscape.rawValue:
            return matchesCategory(.landscape, labels: landscapeLabels, photo: photo, context: context)
        case SmartFolderID.portrait.rawValue:
            return matchesCategory(.portrait, labels: portraitLabels, photo: photo, context: context)
        case SmartFolderID.street.rawValue:
            return matchesCategory(.street, labels: streetLabels, photo: photo, context: context)
        case SmartFolderID.architecture.rawValue:
            return matchesCategory(.architecture, labels: architectureLabels, photo: photo, context: context)
        case SmartFolderID.food.rawValue:
            return matchesCategory(.food, labels: foodLabels, photo: photo, context: context)
        case SmartFolderID.pet.rawValue:
            return matchesCategory(.pet, labels: petLabels, photo: photo, context: context)
        case SmartFolderID.night.rawValue:
            if hasLabel(photo, in: nightLabels, context: context) { return true }
            if let hour = capture?.hour, hour >= 19 || hour < 5,
               hasLabel(photo, in: streetLabels.union(architectureLabels).union(["light", "moon"]), context: context) {
                return true
            }
            return matchesSemantic(.night, photo: photo, context: context)
        case SmartFolderID.starry.rawValue:
            let labels = labelsFor(photo, context: context)
            let starSignal = labels.contains { starLabels.contains($0.key) && $0.value >= minimumLabelConfidence }
            let exposure = capture?.exposureTime ?? 0
            let iso = capture?.iso ?? 0
            let opticalNight = (exposure >= 1 || iso >= 1600) && starSignal
            if opticalNight { return true }
            if hasLabel(photo, in: ["star", "stars", "milky_way", "galaxy", "constellation"], context: context) {
                return true
            }
            return matchesSemantic(.starry, photo: photo, context: context)
        case SmartFolderID.longExposure.rawValue:
            return (capture?.exposureTime ?? 0) >= context.thresholds.longExposureSeconds
        case SmartFolderID.wideAperture.rawValue:
            // EXIF FNumber is the reciprocal aperture denominator: 1/F >= 1/threshold.
            guard let aperture = capture?.aperture, aperture > 0 else { return false }
            return aperture <= context.thresholds.wideApertureMax
        case SmartFolderID.rawCleanup.rawValue:
            guard photo.raw != nil else { return false }
            return rating <= 1 || flag == .rejected
        default:
            return false
        }
    }

    static func matchesCustom(_ category: CustomSmartCategory, photo: Photo, context: SmartFolderContext) -> Bool {
        let resolved = ResolvedCustomCategory(category)
        let labels = labelsFor(photo, context: context)
        let haystack = customHaystack(photo: photo, context: context)
        return matches(resolved, photo: photo, haystack: haystack, labels: labels, context: context)
    }

    private static func matches(_ category: ResolvedCustomCategory, photo: Photo, haystack: String,
                                labels: [String: Float], context: SmartFolderContext) -> Bool {
        func matches(_ term: ResolvedCustomTerm) -> Bool {
            if SearchMatcher.contains(haystack, term.text) { return true }
            guard !labels.isEmpty, !term.tags.isEmpty else { return false }
            return term.tags.contains { identifier, _ in
                guard let confidence = labels[identifier.lowercased()] else { return false }
                return confidence >= minimumLabelConfidence
            }
        }
        // Exclusion always wins over inclusion.
        if category.excludes.contains(where: matches) { return false }
        if category.includes.isEmpty { return !category.excludes.isEmpty }
        if category.includes.contains(where: matches) { return true }
        // When the optional SigLIP 2 model is enabled, custom categories also
        // use semantic similarity as a supplement to system scene labels.
        return matchesSemantic(.custom(category.category.id), photo: photo, context: context)
    }

    private static func customHaystack(photo: Photo, context: SmartFolderContext) -> String {
        var parts: [String] = [photo.preview.path, photo.preview.lastPathComponent,
                              photo.preview.deletingLastPathComponent().lastPathComponent]
        if let raw = photo.raw {
            parts.append(raw.lastPathComponent)
            parts.append(raw.path)
        }
        if let annotation = context.annotations[photo.id] {
            parts.append(annotation.text)
            for key in annotation.labels.keys {
                parts.append(key)
                parts.append(key.replacingOccurrences(of: "_", with: " "))
            }
        }
        if let capture = context.captures[photo.id] {
            parts.append(capture.camera)
            parts.append(capture.lens)
            parts.append(capture.location)
        }
        if let address = context.addresses[photo.id.path] {
            parts.append(address.name)
            parts.append(address.formatted)
        }
        return parts.joined(separator: "\n")
    }

    static func ruleDescription(for id: SmartFolderID,
                                thresholds: SmartFolderThresholds = .default) -> String {
        if id.isQuality { return "包含质量检查发现的疑似问题照片。" }
        switch id.rawValue {
        case SmartFolderID.fiveStar.rawValue:
            return "照片星级为 5 星。"
        case SmartFolderID.fourPlus.rawValue:
            return "照片星级为 4 星或 5 星。"
        case SmartFolderID.picked.rawValue:
            return "照片旗标为「已选取」。"
        case SmartFolderID.yesterday.rawValue:
            return "拍摄日期为昨天。"
        case SmartFolderID.lastSevenDays.rawValue:
            return "拍摄日期在最近 7 天内（含今天）。"
        case SmartFolderID.onThisDay.rawValue:
            return "拍摄日期的月日（MM-DD）与今天相同，但年份不同，用来回顾往年今日的照片。"
        case SmartFolderID.unrated.rawValue:
            return "星级为 0 且未设置选取/排除旗标。"
        case SmartFolderID.exported.rawValue:
            return "照片曾通过 SwiftCull 导出。"
        case SmartFolderID.landscape.rawValue:
            return "场景标签命中 mountain、lake、forest、beach、ocean、sky、sunset_sunrise 等（置信度 ≥ 0.12），或启用 AI 语义搜索后与「风光摄影…」语义相似度 ≥ 0.15。"
        case SmartFolderID.portrait.rawValue:
            return "场景标签命中 people、person、face、portrait、smile、child 等（置信度 ≥ 0.12），或语义匹配「人像摄影…」相似度 ≥ 0.15。"
        case SmartFolderID.street.rawValue:
            return "场景标签命中 street、cityscape、road、car、bicycle、storefront 等（置信度 ≥ 0.12），或语义匹配「街头摄影…」相似度 ≥ 0.15。"
        case SmartFolderID.architecture.rawValue:
            return "场景标签命中 building、tower、bridge、house、church、skyscraper 等（置信度 ≥ 0.12），或语义匹配「建筑摄影…」相似度 ≥ 0.15。"
        case SmartFolderID.food.rawValue:
            return "场景标签命中 food、cake、coffee、dessert、fruit、meal、plate 等（置信度 ≥ 0.12），或语义匹配「美食摄影…」相似度 ≥ 0.15。"
        case SmartFolderID.pet.rawValue:
            return "场景标签命中 cat、kitten、dog、puppy、bird、fish、pet 等（置信度 ≥ 0.12），或语义匹配「宠物摄影…」相似度 ≥ 0.15。"
        case SmartFolderID.night.rawValue:
            return "场景标签命中 night、night_sky、moon、light、fireworks 等；或拍摄时间在 19:00–05:00 且命中街景、建筑、灯光或月亮标签；或语义匹配「夜景摄影…」相似度 ≥ 0.15。"
        case SmartFolderID.starry.rawValue:
            return "场景标签命中 star、stars、milky_way、galaxy、constellation 即命中；或命中夜空/星空标签且快门 ≥ 1 秒或 ISO ≥ 1600；或语义匹配「星空摄影…」相似度 ≥ 0.15。"
        case SmartFolderID.longExposure.rawValue:
            return "EXIF 快门时间 ≥ \(thresholdText(thresholds.longExposureSeconds)) 秒（可在上方调整阈值）。"
        case SmartFolderID.wideAperture.rawValue:
            return "光圈 ≥ f/\(apertureText(thresholds.wideApertureMax)) 时归入（f/ 表示焦距与光孔直径之比，数值是倒数：f/2 就是 1/2，所以 f/1.8 大于 f/2）。从 EXIF 读取 F 值后按 1/F ≥ 1/阈值判定，可在行内调整阈值。"
        case SmartFolderID.rawCleanup.rawValue:
            return "包含 RAW 文件，且星级为 0–1 星或已标记为排除。"
        default:
            return "自定义类别：命中任一包含词且未命中任何排除词时匹配（排除优先）。关键词匹配文件名、文件夹名、OCR 文字、场景标签、相机镜头和地址；启用 AI 语义搜索后，还会用 SigLIP 2 语义相似度补充匹配。"
        }
    }

    private static func thresholdText(_ value: Double) -> String {
        value == value.rounded() ? String(format: "%.0f", value) : String(format: "%.2g", value)
    }

    private static func apertureText(_ value: Double) -> String {
        value == value.rounded() ? String(format: "%.0f", value) : String(format: "%.1f", value)
    }

    private static func labelsFor(_ photo: Photo, context: SmartFolderContext) -> [String: Float] {
        guard let labels = context.annotations[photo.id]?.labels, !labels.isEmpty else { return [:] }
        var lowered: [String: Float] = [:]
        for (key, value) in labels {
            let name = key.lowercased()
            lowered[name] = max(lowered[name] ?? 0, value)
        }
        return lowered
    }

    private static func hasLabel(_ photo: Photo, in identifiers: Set<String>, context: SmartFolderContext) -> Bool {
        let labels = labelsFor(photo, context: context)
        guard !labels.isEmpty else { return false }
        return labels.contains { identifiers.contains($0.key) && $0.value >= minimumLabelConfidence }
    }

    private static func matchesCategory(_ id: SmartFolderID, labels: Set<String>,
                                        photo: Photo, context: SmartFolderContext) -> Bool {
        if hasLabel(photo, in: labels, context: context) { return true }
        return matchesSemantic(id, photo: photo, context: context)
    }

    private static func matchesSemantic(_ id: SmartFolderID, photo: Photo, context: SmartFolderContext) -> Bool {
        guard let prototype = context.semanticPrototypes[id],
              let vector = context.semanticVectors[photo.id],
              vector.count == prototype.count, !vector.isEmpty else { return false }
        return SemanticVectors.cosine(vector, prototype) >= minimumSemanticScore
    }
}

// MARK: - Collections

struct PhotoCollection: Codable, Identifiable, Equatable, Sendable {
    static let defaultIcon = "rectangle.stack"

    let id: UUID
    var name: String
    var icon: String
    let createdAt: Date
    /// Canonical paths of each member's main file (JPEG or single RAW/raster).
    var paths: [String]

    init(id: UUID = UUID(), name: String, icon: String = PhotoCollection.defaultIcon,
         createdAt: Date = Date(), paths: [String] = []) {
        self.id = id
        self.name = name
        self.icon = icon
        self.createdAt = createdAt
        self.paths = paths
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, icon, createdAt, paths
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        icon = try container.decodeIfPresent(String.self, forKey: .icon) ?? Self.defaultIcon
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        paths = try container.decode([String].self, forKey: .paths)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(icon, forKey: .icon)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(paths, forKey: .paths)
    }
}

/// Durable many-to-many collection storage inside the shared `Edits.sqlite` database.
/// Each operation owns its connection and serializes writes with `BEGIN IMMEDIATE`.
struct CollectionDatabase: Sendable {
    let file: URL
    private let lock = NSLock()

    init(file: URL) {
        self.file = file
    }

    func load() throws -> [PhotoCollection] {
        try transaction { db in
            var result: [PhotoCollection] = []
            let query = try db.prepare("SELECT id, name, created_at FROM collections ORDER BY created_at, id")
            defer { sqlite3_finalize(query) }
            while try db.row(query) {
                guard let idText = sqlite3_column_text(query, 0),
                      let id = UUID(uuidString: String(cString: idText)),
                      let nameText = sqlite3_column_text(query, 1) else { continue }
                let name = String(cString: nameText).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                result.append(PhotoCollection(id: id, name: name,
                                              createdAt: Date(timeIntervalSince1970: sqlite3_column_double(query, 2))))
            }
            var pathsByID: [UUID: [String]] = [:]
            let items = try db.prepare("SELECT collection_id, path FROM collection_items ORDER BY rowid")
            defer { sqlite3_finalize(items) }
            while try db.row(items) {
                guard let idText = sqlite3_column_text(items, 0),
                      let id = UUID(uuidString: String(cString: idText)),
                      let pathText = sqlite3_column_text(items, 1) else { continue }
                pathsByID[id, default: []].append(String(cString: pathText))
            }
            var iconsByID: [UUID: String] = [:]
            let icons = try db.prepare("SELECT collection_id, symbol FROM collection_icons")
            defer { sqlite3_finalize(icons) }
            while try db.row(icons) {
                guard let idText = sqlite3_column_text(icons, 0),
                      let id = UUID(uuidString: String(cString: idText)),
                      let symbolText = sqlite3_column_text(icons, 1) else { continue }
                let symbol = String(cString: symbolText).trimmingCharacters(in: .whitespacesAndNewlines)
                if !symbol.isEmpty { iconsByID[id] = symbol }
            }
            for index in result.indices {
                result[index].paths = pathsByID[result[index].id] ?? []
                if let icon = iconsByID[result[index].id] { result[index].icon = icon }
            }
            return result
        }
    }

    func create(_ collection: PhotoCollection) throws {
        try transaction { db in
            let insert = try db.prepare("INSERT INTO collections(id, name, created_at) VALUES(?, ?, ?)")
            defer { sqlite3_finalize(insert) }
            sqlite3_reset(insert)
            guard sqlite3_bind_text(insert, 1, collection.id.uuidString, -1, db.transient) == SQLITE_OK,
                  sqlite3_bind_text(insert, 2, collection.name, -1, db.transient) == SQLITE_OK,
                  sqlite3_bind_double(insert, 3, collection.createdAt.timeIntervalSince1970) == SQLITE_OK else {
                throw db.failure
            }
            _ = try db.row(insert)
            try db.setIcon(collection.id, symbol: collection.icon)
            try db.addItems(collection.id, paths: collection.paths)
        }
    }

    func setIcon(_ id: UUID, symbol: String) throws {
        try transaction { db in
            try db.setIcon(id, symbol: symbol)
        }
    }

    func rename(_ id: UUID, name: String) throws {
        try transaction { db in
            let update = try db.prepare("UPDATE collections SET name = ? WHERE id = ?")
            defer { sqlite3_finalize(update) }
            guard sqlite3_bind_text(update, 1, name, -1, db.transient) == SQLITE_OK,
                  sqlite3_bind_text(update, 2, id.uuidString, -1, db.transient) == SQLITE_OK else {
                throw db.failure
            }
            _ = try db.row(update)
        }
    }

    func delete(_ id: UUID) throws {
        try transaction { db in
            let delete = try db.prepare("DELETE FROM collections WHERE id = ?")
            defer { sqlite3_finalize(delete) }
            guard sqlite3_bind_text(delete, 1, id.uuidString, -1, db.transient) == SQLITE_OK else {
                throw db.failure
            }
            _ = try db.row(delete)
        }
    }

    func addPaths(_ id: UUID, paths: [String]) throws {
        guard !paths.isEmpty else { return }
        try transaction { db in
            try db.addItems(id, paths: paths)
        }
    }

    func removePaths(_ id: UUID, paths: Set<String>) throws {
        guard !paths.isEmpty else { return }
        try transaction { db in
            let delete = try db.prepare("DELETE FROM collection_items WHERE collection_id = ? AND path = ?")
            defer { sqlite3_finalize(delete) }
            for path in paths {
                sqlite3_reset(delete)
                guard sqlite3_bind_text(delete, 1, id.uuidString, -1, db.transient) == SQLITE_OK,
                      sqlite3_bind_text(delete, 2, path, -1, db.transient) == SQLITE_OK else {
                    throw db.failure
                }
                _ = try db.row(delete)
            }
        }
    }

    func removePathsFromAll(_ paths: Set<String>) throws {
        guard !paths.isEmpty else { return }
        try transaction { db in
            let delete = try db.prepare("DELETE FROM collection_items WHERE path = ?")
            defer { sqlite3_finalize(delete) }
            for path in paths {
                sqlite3_reset(delete)
                guard sqlite3_bind_text(delete, 1, path, -1, db.transient) == SQLITE_OK else {
                    throw db.failure
                }
                _ = try db.row(delete)
            }
        }
    }

    func prune(validPaths: Set<String>) throws {
        try transaction { db in
            let query = try db.prepare("SELECT collection_id, path FROM collection_items")
            defer { sqlite3_finalize(query) }
            var invalid: [(String, String)] = []
            while try db.row(query) {
                guard let idText = sqlite3_column_text(query, 0),
                      let pathText = sqlite3_column_text(query, 1) else { continue }
                let path = String(cString: pathText)
                if !validPaths.contains(path) {
                    invalid.append((String(cString: idText), path))
                }
            }
            guard !invalid.isEmpty else { return }
            let delete = try db.prepare("DELETE FROM collection_items WHERE collection_id = ? AND path = ?")
            defer { sqlite3_finalize(delete) }
            for (id, path) in invalid {
                sqlite3_reset(delete)
                guard sqlite3_bind_text(delete, 1, id, -1, db.transient) == SQLITE_OK,
                      sqlite3_bind_text(delete, 2, path, -1, db.transient) == SQLITE_OK else {
                    throw db.failure
                }
                _ = try db.row(delete)
            }
        }
    }

    private func transaction<T>(_ body: (Connection) throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let db = try Connection(file)
        try db.execute("BEGIN IMMEDIATE")
        do {
            let result = try body(db)
            try db.execute("COMMIT")
            return result
        } catch {
            try? db.execute("ROLLBACK")
            throw error
        }
    }

    final class Connection {
        private let handle: OpaquePointer
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        var failure: FileIssue {
            FileIssue("收藏夹数据库错误。\n" + String(cString: sqlite3_errmsg(handle)))
        }

        init(_ file: URL) throws {
            var raw: OpaquePointer?
            guard sqlite3_open(file.path, &raw) == SQLITE_OK, let raw else {
                sqlite3_close(raw)
                throw FileIssue("无法打开收藏夹数据库。")
            }
            do {
                SQLiteSupport.configure(raw, busyTimeout: 5000, durable: true)
                try Self.exec(raw, "PRAGMA foreign_keys = ON")
                try Self.exec(raw, "CREATE TABLE IF NOT EXISTS collections(id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, created_at REAL NOT NULL)")
                try Self.exec(raw, "CREATE TABLE IF NOT EXISTS collection_icons(collection_id TEXT PRIMARY KEY NOT NULL REFERENCES collections(id) ON DELETE CASCADE, symbol TEXT NOT NULL)")
                try Self.exec(raw, "CREATE TABLE IF NOT EXISTS collection_items(collection_id TEXT NOT NULL REFERENCES collections(id) ON DELETE CASCADE, path TEXT NOT NULL, added_at REAL NOT NULL, PRIMARY KEY(collection_id, path))")
                try Self.exec(raw, "CREATE INDEX IF NOT EXISTS collection_items_path ON collection_items(path)")
                if SQLiteSupport.userVersion(raw) < 1 {
                    SQLiteSupport.setUserVersion(raw, 1)
                }
            } catch {
                sqlite3_close(raw)
                throw error
            }
            handle = raw
        }

        private static func exec(_ handle: OpaquePointer, _ sql: String) throws {
            guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
                throw FileIssue("收藏夹数据库错误。\n" + String(cString: sqlite3_errmsg(handle)))
            }
        }

        deinit {
            sqlite3_close(handle)
        }

        func execute(_ sql: String) throws {
            guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw failure }
        }

        func prepare(_ sql: String) throws -> OpaquePointer {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw failure
            }
            return statement
        }

        func row(_ statement: OpaquePointer) throws -> Bool {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: true
            case SQLITE_DONE: false
            default: throw failure
            }
        }

        func setIcon(_ collectionID: UUID, symbol: String) throws {
            let upsert = try prepare("INSERT INTO collection_icons(collection_id, symbol) VALUES(?, ?) ON CONFLICT(collection_id) DO UPDATE SET symbol = excluded.symbol")
            defer { sqlite3_finalize(upsert) }
            guard sqlite3_bind_text(upsert, 1, collectionID.uuidString, -1, transient) == SQLITE_OK,
                  sqlite3_bind_text(upsert, 2, symbol, -1, transient) == SQLITE_OK else { throw failure }
            _ = try row(upsert)
        }

        func addItems(_ collectionID: UUID, paths: [String]) throws {
            guard !paths.isEmpty else { return }
            let insert = try prepare("INSERT OR IGNORE INTO collection_items(collection_id, path, added_at) VALUES(?, ?, ?)")
            defer { sqlite3_finalize(insert) }
            let timestamp = Date().timeIntervalSince1970
            for path in paths {
                sqlite3_reset(insert)
                guard sqlite3_bind_text(insert, 1, collectionID.uuidString, -1, transient) == SQLITE_OK,
                      sqlite3_bind_text(insert, 2, path, -1, transient) == SQLITE_OK,
                      sqlite3_bind_double(insert, 3, timestamp) == SQLITE_OK else {
                    throw failure
                }
                _ = try row(insert)
            }
        }
    }

}

struct CollectionPrompt: Identifiable {
    enum Kind {
        case create(paths: [String], selectAfter: Bool)
        case rename(UUID)
    }
    let id = UUID()
    let kind: Kind
    let initialName: String

    var title: String {
        switch kind {
        case .create: "新建收藏夹"
        case .rename: "重命名收藏夹"
        }
    }

    var actionTitle: String {
        switch kind {
        case .create: "创建"
        case .rename: "重命名"
        }
    }
}
