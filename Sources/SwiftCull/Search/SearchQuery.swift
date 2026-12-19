import Foundation
import NaturalLanguage
import Vision

/// A day-range or month-set constraint parsed from a natural language query.
struct SearchDate: Equatable, Sendable {
    var start: String?
    var end: String?
    var months: Set<Int>?
    var label: String

    func matches(day: String) -> Bool {
        guard day.count >= 10 else { return false }
        let value = String(day.prefix(10))
        if let start, value < start { return false }
        if let end, value > end { return false }
        if let months {
            guard value.count >= 7, let month = Int(value.dropFirst(5).prefix(2)) else { return false }
            guard months.contains(month) else { return false }
        }
        return true
    }
}

struct SearchRequirement: Equatable, Sendable {
    var text: String
    var tags: [String: Float]
}

/// Parsed form of what someone typed in the search field.
struct SearchQuery: Equatable, Sendable {
    var raw = ""
    var date: SearchDate?
    var exactRating: Int?
    var minimumRating: Int?
    var requirements: [SearchRequirement] = []
    var negativeRequirements: [SearchRequirement] = []
    var summary: [String] = []
    /// Natural language left after removing date, rating and `-negative` phrases.
    var semanticText = ""
    /// Negative prompt terms used for vector subtraction by the AI model.
    var negativeSemanticText = ""

    var summaryText: String { summary.joined(separator: " · ") }

    static func parse(_ input: String, now: Date = Date(), calendar: Calendar = .current,
                      lexicon: SearchLexicon = .shared) -> SearchQuery? {
        let cleaned = input.precomposedStringWithCompatibilityMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        var query = SearchQuery(raw: cleaned)
        var text = cleaned
        let negativeTerms = extractNegativeTerms(from: &text)

        extractRating(from: &text, into: &query)
        if let date = extractDate(from: &text, now: now, calendar: calendar) {
            query.date = date
            query.summary.append(date.label)
        }
        if let rating = query.exactRating {
            query.summary.append("\(rating) 星")
        } else if let rating = query.minimumRating {
            query.summary.append("≥\(rating) 星")
        }

        query.semanticText = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        query.negativeSemanticText = negativeTerms.joined(separator: " ")

        let tokens = tokenize(text)
        var seen = Set<String>()
        for token in tokens {
            let key = token.lowercased()
            guard seen.insert(key).inserted else { continue }
            query.requirements.append(SearchRequirement(text: token, tags: lexicon.tags(for: token)))
        }
        var seenNegative = Set<String>()
        for term in negativeTerms {
            let key = term.lowercased()
            guard seenNegative.insert(key).inserted else { continue }
            query.negativeRequirements.append(SearchRequirement(text: term, tags: lexicon.tags(for: term)))
        }
        if query.requirements.isEmpty && query.negativeRequirements.isEmpty
            && query.date == nil && query.minimumRating == nil && query.exactRating == nil {
            let fallback = cleaned.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
            if !fallback.isEmpty {
                query.requirements.append(SearchRequirement(text: fallback, tags: lexicon.tags(for: fallback)))
            }
        }
        query.summary.append(contentsOf: query.requirements.map(\.text))
        query.summary.append(contentsOf: query.negativeRequirements.map { "排除 \($0.text)" })
        return query
    }

    // MARK: - Negative prompts

    private static func isNegativeMarker(_ character: Character) -> Bool {
        character == "-" || character == "\u{2212}" || character == "\u{FF0D}"
    }

    private static func cleanNegativeTerm(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'\u{201C}\u{201D}\u{2018}\u{2019}`"))
    }

    /// Removes whitespace-delimited `-词` segments before date/rating extraction,
    /// so a negative term can never be interpreted as a positive constraint.
    private static func extractNegativeTerms(from text: inout String) -> [String] {
        let parts = text.split(whereSeparator: \.isWhitespace).map(String.init)
        var kept: [String] = []
        var negatives: [String] = []
        var index = 0
        while index < parts.count {
            let part = parts[index]
            if let first = part.first, isNegativeMarker(first) {
                let rest = cleanNegativeTerm(String(part.dropFirst()))
                if !rest.isEmpty {
                    negatives.append(rest)
                } else if index + 1 < parts.count {
                    let next = cleanNegativeTerm(parts[index + 1])
                    if let firstNext = next.first, !isNegativeMarker(firstNext), !next.isEmpty {
                        negatives.append(next)
                        index += 1
                    }
                }
            } else {
                kept.append(part)
            }
            index += 1
        }
        text = kept.joined(separator: " ")
        return negatives
    }

    // MARK: - Rating

    private static let chineseNumbers: [Character: Int] = [
        "零": 0, "一": 1, "二": 2, "三": 3, "四": 4, "五": 5
    ]

    private static func extractRating(from text: inout String, into query: inout SearchQuery) {
        if let value = consume(#"没有?星|未评星|无星|(?<![\d])0\s*星"#, from: &text) {
            _ = value
            query.exactRating = 0
            return
        }
        if let groups = consume(#"至少\s*([0-5一二三四五])\s*星"#, from: &text) {
            query.minimumRating = ratingValue(groups.first ?? "")
            return
        }
        if let groups = consume(#"(?<![\d])([0-5一二三四五])\s*星\s*(以上|及以上|\+)?"#, from: &text) {
            let number = ratingValue(groups.first ?? "")
            let suffix = groups.count > 1 ? groups[1] : ""
            if suffix.isEmpty { query.exactRating = number } else { query.minimumRating = number }
        }
    }

    private static func ratingValue(_ text: String) -> Int {
        if let value = Int(text) { return min(5, max(0, value)) }
        if let character = text.first, let value = chineseNumbers[character] { return value }
        return 0
    }

    // MARK: - Dates

    private static func extractDate(from text: inout String, now: Date, calendar: Calendar) -> SearchDate? {
        let today = calendar.startOfDay(for: now)
        let parts = calendar.dateComponents([.year, .month, .day], from: today)
        let year = parts.year ?? 1970
        let month = parts.month ?? 1

        // 2026-12-15, 2026年12月15日
        if let date = consumeDate(#"(?<!\d)(\d{4})\s*[-/.年]\s*(\d{1,2})\s*[-/.月]\s*(\d{1,2})\s*[日号]?"#,
                                  from: &text, handler: { groups in
            guard groups.count >= 3, let y = Int(groups[0]), let m = Int(groups[1]), let d = Int(groups[2]),
                  (1...12).contains(m), validDay(y, m, d, calendar) else { return nil }
            let value = dayString(y, m, d)
            return SearchDate(start: value, end: value, months: nil, label: "\(y)年\(m)月\(d)日")
        }) { return date }

        // 2026年12月, 2026-12
        if let date = consumeDate(#"(?<!\d)(\d{4})\s*[-/.年]\s*(\d{1,2})\s*月?(?!\d)"#,
                                  from: &text, handler: { groups in
            guard groups.count >= 2, let y = Int(groups[0]), let m = Int(groups[1]), (1...12).contains(m) else { return nil }
            return monthRange(y, m, calendar, label: "\(y)年\(m)月")
        }) { return date }

        // 2026年
        if let date = consumeDate(#"(?<!\d)(\d{4})\s*年(?![月\d])"#, from: &text, handler: { groups in
            guard let y = Int(groups.first ?? ""), (1900...2100).contains(y) else { return nil }
            return yearRange(y, label: "\(y)年")
        }) { return date }

        // 去年秋天 / 今年夏天 / 前年冬天
        if let date = consumeDate(#"(去年|今年|前年)\s*(?:的)?\s*(春天?|夏季?|夏天|秋季?|秋天|冬季?|冬天|春|夏|秋|冬)"#,
                                  from: &text, handler: { groups in
            guard groups.count >= 2, let offset = relativeYear(groups[0]), let season = seasonNumber(groups[1]) else { return nil }
            let y = year + offset
            return seasonRange(y, season, calendar, label: "\(y)年\(seasonName(season))")
        }) { return date }

        // 春天 / 夏天 / 秋天 / 冬天
        if let date = consumeDate(#"(春天|夏天|秋天|冬天|春季|夏季|秋季|冬季)"#, from: &text, handler: { groups in
            guard let season = seasonNumber(groups.first ?? "") else { return nil }
            return SearchDate(start: nil, end: nil, months: seasonMonths(season), label: seasonName(season))
        }) { return date }

        // 去年 / 今年 / 前年
        if let date = consumeDate(#"(去年|今年|前年)"#, from: &text, handler: { groups in
            guard let offset = relativeYear(groups.first ?? "") else { return nil }
            let y = year + offset
            return yearRange(y, label: "\(y)年")
        }) { return date }

        // 本月 / 上个月
        if let date = consumeDate(#"(本月|这个月|上个月|上月)"#, from: &text, handler: { groups in
            let base = groups.first ?? ""
            let offset = base == "本月" || base == "这个月" ? 0 : -1
            guard let start = date(year, month, 1, calendar),
                  let shifted = calendar.date(byAdding: .month, value: offset, to: start) else { return nil }
            let values = calendar.dateComponents([.year, .month], from: shifted)
            guard let y = values.year, let m = values.month else { return nil }
            return monthRange(y, m, calendar, label: "\(y)年\(m)月")
        }) { return date }

        // 今天 / 昨天 / 前天
        if let date = consumeDate(#"(今天|今日|昨天|昨日|前天)"#, from: &text, handler: { groups in
            let base = groups.first ?? ""
            let offset = base == "今天" || base == "今日" ? 0 : (base == "前天" ? -2 : -1)
            guard let shifted = calendar.date(byAdding: .day, value: offset, to: today) else { return nil }
            let value = dateString(shifted, calendar)
            return SearchDate(start: value, end: value, months: nil, label: base)
        }) { return date }

        // 本周 / 上周
        if let date = consumeDate(#"(本周|这周|本星期|这星期|上周|上星期)"#, from: &text, handler: { groups in
            let base = groups.first ?? ""
            let offset = base.contains("上") ? -7 : 0
            guard let range = weekRange(today, offset: offset, calendar: calendar) else { return nil }
            return SearchDate(start: range.0, end: range.1, months: nil, label: base)
        }) { return date }

        // 最近 30 天 / 过去 2 周 / 近 3 个月
        if let date = consumeDate(#"(最近|过去|近)\s*(\d+)\s*(天|日|周|星期|个月|月|年)"#,
                                  from: &text, handler: { groups in
            guard groups.count >= 3, let count = Int(groups[1]), count > 0 else { return nil }
            let unit = groups[2]
            let label = "最近\(count)\(unit)"
            return relativeRange(count: count, unit: unit, today: today, calendar: calendar, label: label)
        }) { return date }

        // last 30 days / past 2 weeks
        if let date = consumeDate(#"(?:last|past)\s+(\d+)\s+(day|days|week|weeks|month|months|year|years)"#,
                                  from: &text, handler: { groups in
            guard groups.count >= 2, let count = Int(groups[0]), count > 0 else { return nil }
            let raw = groups[1].lowercased()
            let unit = raw.hasPrefix("day") ? "天" : raw.hasPrefix("week") ? "周" : raw.hasPrefix("month") ? "个月" : "年"
            return relativeRange(count: count, unit: unit, today: today, calendar: calendar, label: "最近\(count)\(unit)")
        }) { return date }

        // May 2025 / May
        if let date = consumeDate(#"(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)(?:\s*,?\s*(\d{4}))?"#,
                                  from: &text, handler: { groups in
            guard let name = groups.first?.lowercased(), let m = englishMonth(name) else { return nil }
            if groups.count > 1, !groups[1].isEmpty, let y = Int(groups[1]), (1900...2100).contains(y) {
                return monthRange(y, m, calendar, label: "\(y)年\(m)月")
            }
            return SearchDate(start: nil, end: nil, months: [m], label: "\(m)月")
        }) { return date }

        // 12月
        if let date = consumeDate(#"(?<!\d)(\d{1,2})\s*月(?:份)?"#, from: &text, handler: { groups in
            guard let m = Int(groups.first ?? ""), (1...12).contains(m) else { return nil }
            return SearchDate(start: nil, end: nil, months: [m], label: "\(m)月")
        }) { return date }

        // Bare four digit year
        if let date = consumeDate(#"(?<![\d:])((?:19|20)\d{2})(?![\d:])"#, from: &text, handler: { groups in
            guard let y = Int(groups.first ?? "") else { return nil }
            return yearRange(y, label: "\(y)年")
        }) { return date }

        return nil
    }

    private static func relativeYear(_ text: String) -> Int? {
        switch text {
        case "去年": -1
        case "今年": 0
        case "前年": -2
        default: nil
        }
    }

    private static func seasonNumber(_ text: String) -> Int? {
        if text.hasPrefix("春") { return 1 }
        if text.hasPrefix("夏") { return 2 }
        if text.hasPrefix("秋") { return 3 }
        if text.hasPrefix("冬") { return 4 }
        return nil
    }

    private static func seasonName(_ season: Int) -> String {
        ["春", "夏", "秋", "冬"][min(3, max(0, season - 1))]
    }

    private static func seasonMonths(_ season: Int) -> Set<Int> {
        switch season {
        case 1: [3, 4, 5]
        case 2: [6, 7, 8]
        case 3: [9, 10, 11]
        default: [12, 1, 2]
        }
    }

    private static func englishMonth(_ text: String) -> Int? {
        let names = ["jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
                     "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12]
        return names[String(text.prefix(3))]
    }

    private static func validDay(_ year: Int, _ month: Int, _ day: Int, _ calendar: Calendar) -> Bool {
        guard let first = date(year, month, 1, calendar),
              let range = calendar.range(of: .day, in: .month, for: first) else { return false }
        return range.contains(day)
    }

    private static func dayString(_ year: Int, _ month: Int, _ day: Int) -> String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    private static func dateString(_ value: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: value)
        return dayString(parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private static func date(_ year: Int, _ month: Int, _ day: Int, _ calendar: Calendar) -> Date? {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = 12
        return calendar.date(from: components)
    }

    private static func monthRange(_ year: Int, _ month: Int, _ calendar: Calendar, label: String) -> SearchDate? {
        guard let first = date(year, month, 1, calendar),
              let days = calendar.range(of: .day, in: .month, for: first)?.count else { return nil }
        return SearchDate(start: dayString(year, month, 1), end: dayString(year, month, days),
                          months: nil, label: label)
    }

    private static func yearRange(_ year: Int, label: String) -> SearchDate {
        SearchDate(start: dayString(year, 1, 1), end: dayString(year, 12, 31), months: nil, label: label)
    }

    private static func seasonRange(_ year: Int, _ season: Int, _ calendar: Calendar, label: String) -> SearchDate? {
        switch season {
        case 1:
            return range(year, 3, 1, year, 5, 31, calendar, label)
        case 2:
            return range(year, 6, 1, year, 8, 31, calendar, label)
        case 3:
            return range(year, 9, 1, year, 11, 30, calendar, label)
        default:
            guard let end = monthRange(year + 1, 2, calendar, label: label) else { return nil }
            return SearchDate(start: dayString(year, 12, 1), end: end.end, months: nil, label: label)
        }
    }

    private static func range(_ y1: Int, _ m1: Int, _ d1: Int, _ y2: Int, _ m2: Int, _ d2: Int,
                              _ calendar: Calendar, _ label: String) -> SearchDate? {
        guard validDay(y1, m1, d1, calendar), validDay(y2, m2, d2, calendar) else { return nil }
        return SearchDate(start: dayString(y1, m1, d1), end: dayString(y2, m2, d2), months: nil, label: label)
    }

    private static func weekRange(_ today: Date, offset: Int, calendar: Calendar) -> (String, String)? {
        var calendar = calendar
        calendar.firstWeekday = 2
        let weekday = calendar.component(.weekday, from: today)
        let fromMonday = (weekday - 2 + 7) % 7
        guard let monday = calendar.date(byAdding: .day, value: -fromMonday + offset, to: today),
              let sunday = calendar.date(byAdding: .day, value: 6, to: monday) else { return nil }
        return (dateString(monday, calendar), dateString(sunday, calendar))
    }

    private static func relativeRange(count: Int, unit: String, today: Date, calendar: Calendar,
                                      label: String) -> SearchDate? {
        let start: Date?
        if unit == "天" || unit == "日" {
            start = calendar.date(byAdding: .day, value: -(count - 1), to: today)
        } else if unit == "周" || unit == "星期" {
            start = calendar.date(byAdding: .day, value: -(count * 7 - 1), to: today)
        } else if unit == "年" {
            start = calendar.date(byAdding: .year, value: -count, to: today)
        } else {
            start = calendar.date(byAdding: .month, value: -count, to: today)
        }
        guard let start else { return nil }
        return SearchDate(start: dateString(start, calendar), end: dateString(today, calendar),
                          months: nil, label: label)
    }

    // MARK: - Text helpers

    private static func consume(_ pattern: String, from text: inout String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let source = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: source.length)) else { return nil }
        var groups: [String] = []
        if match.numberOfRanges > 1 {
            for index in 1..<match.numberOfRanges {
                let range = match.range(at: index)
                groups.append(range.location == NSNotFound ? "" : source.substring(with: range))
            }
        }
        text = source.replacingCharacters(in: match.range, with: " ")
        return groups
    }

    private static func consumeDate(_ pattern: String, from text: inout String,
                                    handler: ([String]) -> SearchDate?) -> SearchDate? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let source = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: source.length)) else { return nil }
        var groups: [String] = []
        if match.numberOfRanges > 1 {
            for index in 1..<match.numberOfRanges {
                let range = match.range(at: index)
                groups.append(range.location == NSNotFound ? "" : source.substring(with: range))
            }
        }
        guard let value = handler(groups) else { return nil }
        text = source.replacingCharacters(in: match.range, with: " ")
        return value
    }

    private static let stopWords: Set<String> = [
        "的", "地", "得", "了", "在", "于", "是", "和", "与", "及", "或", "有", "个", "张", "每",
        "所", "把", "被", "给", "对", "从", "到", "里", "中", "时", "时候", "所拍", "拍摄", "拍的",
        "拍", "拍照", "找", "找找", "搜索", "搜", "查", "查看", "看", "帮", "帮我", "给我", "我",
        "你", "那些", "这些", "一些", "一下", "一个", "一张", "照片", "图片", "相片", "图像", "画面",
        "about", "and", "the", "a", "an", "of", "in", "on", "at", "to", "for", "with", "from", "by",
        "show", "find", "me", "photo", "photos", "picture", "pictures", "image", "images", "shot",
        "shots", "taken", "take"
    ]

    private static func tokenize(_ text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var tokens: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let token = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else { return true }
            let key = token.lowercased()
            guard !stopWords.contains(key) else { return true }
            guard token.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else { return true }
            tokens.append(token)
            return true
        }
        return tokens
    }
}

/// Maps everyday words to the fixed set of labels produced by the system image classifier.
struct SearchLexicon: Sendable {
    static let shared = SearchLexicon()

    private let entries: [String: [String: Float]]
    private let keys: [String]
    private let chineseKeys: [String]
    private let englishKeys: [String]
    private let supported: [String]
    private let embeddings: WordEmbeddings

    private final class WordEmbeddings: @unchecked Sendable {
        let chinese: NLEmbedding?
        let english: NLEmbedding?
        init(chinese: NLEmbedding?, english: NLEmbedding?) {
            self.chinese = chinese
            self.english = english
        }
    }

    init() {
        let supported = Set((try? VNClassifyImageRequest().supportedIdentifiers()) ?? [])
        let raw: [String: [String: Float]] = [
            // Places and nature
            "海边": ["beach": 1, "ocean": 0.8, "shore": 0.8],
            "海滩": ["beach": 1, "ocean": 0.8, "shore": 0.8],
            "沙滩": ["beach": 1, "shore": 0.7],
            "海滨": ["beach": 0.9, "shore": 0.8, "ocean": 0.7],
            "海岸": ["shore": 1, "beach": 0.8, "ocean": 0.7],
            "海": ["ocean": 1, "beach": 0.6, "water": 0.4],
            "大海": ["ocean": 1, "beach": 0.7],
            "海洋": ["ocean": 1],
            "海浪": ["ocean": 0.8, "water": 0.6],
            "湖": ["lake": 1],
            "湖边": ["lake": 1],
            "河": ["river": 1],
            "河流": ["river": 1],
            "瀑布": ["waterfall": 1],
            "岛": ["island": 1],
            "海岛": ["island": 1, "beach": 0.6, "ocean": 0.6],
            "山": ["mountain": 1],
            "山里": ["mountain": 1, "forest": 0.5],
            "山脉": ["mountain": 1],
            "山峰": ["mountain": 1],
            "爬山": ["mountain": 0.8],
            "雪山": ["mountain": 1, "snow": 0.8],
            "云海": ["cloudy": 0.7, "sky": 0.8, "mountain": 0.4],
            "森林": ["forest": 1, "tree": 0.6],
            "树林": ["forest": 0.9, "tree": 0.8],
            "树": ["tree": 1],
            "树木": ["tree": 1],
            "草地": ["grass": 1],
            "草原": ["grass": 1],
            "花园": ["garden": 1],
            "公园": ["park": 1, "garden": 0.5],
            "花": ["flower": 1],
            "花朵": ["flower": 1],
            "鲜花": ["flower": 1],
            "向日葵": ["sunflower": 1],
            "天空": ["sky": 1, "blue_sky": 0.8],
            "蓝天": ["blue_sky": 1, "sky": 0.8],
            "多云": ["cloudy": 1, "sky": 0.6],
            "云": ["cloudy": 0.8, "sky": 0.8],
            "日落": ["sunset_sunrise": 1, "sun": 0.5],
            "夕阳": ["sunset_sunrise": 1, "sun": 0.5],
            "晚霞": ["sunset_sunrise": 1, "sky": 0.5],
            "落日": ["sunset_sunrise": 1],
            "日出": ["sunset_sunrise": 1, "sun": 0.5],
            "朝阳": ["sunset_sunrise": 0.9, "sun": 0.4],
            "朝霞": ["sunset_sunrise": 0.9],
            "黄昏": ["sunset_sunrise": 1],
            "太阳": ["sun": 1],
            "阳光": ["sun": 0.7],
            "夜晚": ["night_sky": 1, "light": 0.3],
            "夜景": ["night_sky": 1, "cityscape": 0.5, "light": 0.4],
            "星空": ["night_sky": 1, "sky": 0.6],
            "月亮": ["moon": 1],
            "月光": ["moon": 1, "night_sky": 0.6],
            "雪": ["snow": 1],
            "下雪": ["snow": 1],
            "雪景": ["snow": 1],
            "雨天": ["storm": 0.6, "umbrella": 0.6],
            "下雨": ["storm": 0.6, "umbrella": 0.6],
            "雨": ["storm": 0.6, "umbrella": 0.6],
            "雨伞": ["umbrella": 1],
            "伞": ["umbrella": 1],
            "撑伞": ["umbrella": 1],
            "台风": ["storm": 1],
            "风暴": ["storm": 1],
            "彩虹": ["rainbow": 1],
            "闪电": ["lightning": 1],
            "烟花": ["fireworks": 1],
            "火": ["fire": 1],
            "火山": ["volcano": 1],
            "水": ["water": 1, "water_body": 0.8],
            "水下": ["underwater": 1],
            "沙漠": ["desert": 1],
            // Animals
            "猫": ["cat": 1, "kitten": 0.8, "adult_cat": 0.7],
            "猫咪": ["cat": 1, "kitten": 0.8, "adult_cat": 0.6],
            "小猫": ["kitten": 1, "cat": 0.8],
            "猫猫": ["cat": 1, "kitten": 0.7],
            "狗": ["dog": 1],
            "小狗": ["dog": 1],
            "狗狗": ["dog": 1],
            "宠物": ["cat": 0.7, "dog": 0.7],
            "鸟": ["bird": 1],
            "小鸟": ["bird": 1],
            "鱼": ["fish": 1],
            "马": ["horse": 1],
            // People
            "人": ["people": 1],
            "人物": ["people": 1],
            "人像": ["people": 1],
            "肖像": ["people": 1],
            "合影": ["people": 1],
            "小孩": ["child": 1, "baby": 0.6],
            "孩子": ["child": 1],
            "儿童": ["child": 1, "baby": 0.5],
            "宝宝": ["baby": 1, "child": 0.8],
            "婴儿": ["baby": 1],
            "婚礼": ["wedding": 1],
            "婚纱": ["wedding": 1],
            // Buildings and places
            "建筑": ["building": 1],
            "大楼": ["building": 1, "tower": 0.5],
            "城市": ["cityscape": 1, "building": 0.6],
            "街景": ["street": 1, "cityscape": 0.6],
            "街拍": ["street": 1, "cityscape": 0.6],
            "街道": ["street": 1],
            "马路": ["street": 0.8, "road": 0.8],
            "道路": ["road": 1],
            "桥": ["bridge": 1],
            "桥梁": ["bridge": 1],
            "塔": ["tower": 1],
            "灯塔": ["lighthouse": 1],
            "雕像": ["statue": 1],
            "喷泉": ["fountain": 1],
            "码头": ["pier": 1],
            "港口": ["pier": 0.8, "boat": 0.4],
            "餐厅": ["restaurant": 1],
            "厨房": ["kitchen": 1],
            "卧室": ["bedroom": 1],
            "浴室": ["bathroom": 1],
            "牌匾": ["sign": 0.8],
            "招牌": ["sign": 1],
            "路牌": ["sign": 0.8, "street_sign": 0.7],
            "标牌": ["sign": 1],
            // Food
            "美食": ["food": 1],
            "食物": ["food": 1],
            "吃的": ["food": 1],
            "饭": ["food": 0.8],
            "咖啡": ["coffee": 1],
            "咖啡店": ["coffee": 1, "restaurant": 0.4],
            "蛋糕": ["cake": 1],
            "甜点": ["dessert": 1, "cake": 0.6],
            "甜食": ["dessert": 1],
            "水果": ["fruit": 1],
            "西瓜": ["watermelon": 1],
            // Vehicles and objects
            "汽车": ["car": 1, "automobile": 0.8, "vehicle": 0.6],
            "车": ["car": 0.9, "vehicle": 0.8, "automobile": 0.6],
            "轿车": ["car": 1, "automobile": 0.8],
            "自行车": ["bicycle": 1],
            "单车": ["bicycle": 1],
            "摩托车": ["motorcycle": 1],
            "公交车": ["bus": 1],
            "卡车": ["truck": 1],
            "火车": ["train": 1, "train_real": 0.7],
            "飞机": ["airplane": 1, "aircraft": 0.9],
            "船": ["boat": 1, "watercraft": 0.7],
            "帆船": ["sailboat": 1],
            "书": ["book": 1],
            "书本": ["book": 1],
            "文档": ["document": 1],
            "文件": ["document": 0.8],
            "音乐会": ["concert": 1],
            "演唱会": ["concert": 1],
            "演出": ["concert": 0.8],
            "运动": ["sport": 1],
            "比赛": ["sport": 0.8],
            "圣诞树": ["christmas_tree": 1],
            "圣诞": ["christmas_tree": 0.8],
            // English fallbacks for mixed or English queries
            "beach": ["beach": 1, "ocean": 0.7, "shore": 0.7],
            "seashore": ["beach": 0.9, "shore": 0.8],
            "shore": ["shore": 1, "beach": 0.7],
            "coast": ["shore": 1, "beach": 0.7, "ocean": 0.6],
            "ocean": ["ocean": 1, "beach": 0.5],
            "sea": ["ocean": 1, "beach": 0.6],
            "sunset": ["sunset_sunrise": 1, "sun": 0.5],
            "sunrise": ["sunset_sunrise": 1, "sun": 0.5],
            "dusk": ["sunset_sunrise": 0.9],
            "twilight": ["sunset_sunrise": 0.8],
            "cat": ["cat": 1, "kitten": 0.7, "adult_cat": 0.5],
            "kitten": ["kitten": 1, "cat": 0.8],
            "dog": ["dog": 1],
            "puppy": ["dog": 1],
            "person": ["people": 1],
            "people": ["people": 1],
            "portrait": ["people": 1],
            "child": ["child": 1],
            "baby": ["baby": 1, "child": 0.6],
            "mountain": ["mountain": 1],
            "snow": ["snow": 1],
            "rain": ["storm": 0.6, "umbrella": 0.6],
            "umbrella": ["umbrella": 1],
            "food": ["food": 1],
            "coffee": ["coffee": 1],
            "cake": ["cake": 1],
            "dessert": ["dessert": 1, "cake": 0.6],
            "flower": ["flower": 1],
            "forest": ["forest": 1],
            "tree": ["tree": 1],
            "lake": ["lake": 1],
            "river": ["river": 1],
            "waterfall": ["waterfall": 1],
            "building": ["building": 1],
            "city": ["cityscape": 1],
            "street": ["street": 1],
            "road": ["road": 1],
            "car": ["car": 1, "automobile": 0.8],
            "bicycle": ["bicycle": 1],
            "bike": ["bicycle": 1],
            "airplane": ["airplane": 1, "aircraft": 0.8],
            "train": ["train": 1],
            "boat": ["boat": 1],
            "ship": ["boat": 0.8],
            "bird": ["bird": 1],
            "night": ["night_sky": 1],
            "moon": ["moon": 1],
            "fireworks": ["fireworks": 1],
            "garden": ["garden": 1],
            "park": ["park": 1],
            "wedding": ["wedding": 1],
            "concert": ["concert": 1],
            "sport": ["sport": 1],
            "sports": ["sport": 1],
            "document": ["document": 1],
            "text": ["document": 1],
            "sign": ["sign": 1]
        ]
        var filtered: [String: [String: Float]] = [:]
        for (key, value) in raw {
            let kept = value.filter { supported.isEmpty || supported.contains($0.key) }
            if !kept.isEmpty { filtered[key.lowercased()] = kept }
        }
        self.entries = filtered
        self.keys = filtered.keys.sorted { $0.count > $1.count }
        self.chineseKeys = filtered.keys.filter { Self.isChinese($0) }
        self.englishKeys = filtered.keys.filter { !Self.isChinese($0) }
        self.supported = supported.sorted()
        self.embeddings = WordEmbeddings(chinese: NLEmbedding.wordEmbedding(for: .simplifiedChinese),
                                         english: NLEmbedding.wordEmbedding(for: .english))
    }

    func tags(for token: String) -> [String: Float] {
        let key = token.lowercased()
        guard !key.isEmpty else { return [:] }
        if let direct = entries[key] { return direct }
        if key.count > 3, key.hasSuffix("es"), let direct = entries[String(key.dropLast(2))] { return direct }
        if key.count > 2, key.hasSuffix("s"), let direct = entries[String(key.dropLast())] { return direct }
        if supported.contains(key) { return [key: 1] }
        let underscored = key.replacingOccurrences(of: " ", with: "_")
        if supported.contains(underscored) { return [underscored: 1] }

        if Self.isChinese(key) {
            if let contained = keys.first(where: { $0.count >= 2 && Self.isChinese($0) && key.contains($0) }),
               let value = entries[contained] {
                return value
            }
            if key.count >= 2, let embedding = embeddings.chinese, embedding.vector(for: key) != nil {
                var best: (String, Double)?
                for candidate in chineseKeys where candidate.count >= 2 {
                    guard embedding.vector(for: candidate) != nil else { continue }
                    let distance = embedding.distance(between: key, and: candidate)
                    if distance < 0.82, best == nil || distance < best!.1 { best = (candidate, distance) }
                }
                if let best, let value = entries[best.0] { return value }
            }
        } else if key.count >= 3, let embedding = embeddings.english, embedding.vector(for: key) != nil {
            var best: (String, Double)?
            for candidate in englishKeys where candidate != key {
                guard embedding.vector(for: candidate) != nil else { continue }
                let distance = embedding.distance(between: key, and: candidate)
                if distance < 0.7, best == nil || distance < best!.1 { best = (candidate, distance) }
            }
            if let best, let value = entries[best.0] { return value }
            var bestIdentifier: (String, Double)?
            for identifier in supported {
                guard embedding.vector(for: identifier) != nil else { continue }
                let distance = embedding.distance(between: key, and: identifier)
                if distance < 0.62, bestIdentifier == nil || distance < bestIdentifier!.1 {
                    bestIdentifier = (identifier, distance)
                }
            }
            if let bestIdentifier { return [bestIdentifier.0: 0.8] }
        }
        return [:]
    }

    private static func isChinese(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
    }
}
