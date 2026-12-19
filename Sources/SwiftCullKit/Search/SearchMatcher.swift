import Foundation

struct SearchDocument: Sendable {
    var name = ""
    var metadata = ""
    var ocr = ""
    var day = ""
    var stars = 0
    var labels: [String: Float] = [:]
}

struct SearchMatch: Equatable, Sendable {
    var constraintsOK: Bool
    var matched: Int
    var total: Int
    var score: Float

    var isComplete: Bool { constraintsOK && matched == total }
    var isPartial: Bool { constraintsOK && matched > 0 && matched < total }
}

enum SearchMatcher {
    static let minimumConfidence: Float = 0.12

    static func evaluate(_ query: SearchQuery, document: SearchDocument) -> SearchMatch {
        if let exact = query.exactRating, document.stars != exact {
            return SearchMatch(constraintsOK: false, matched: 0, total: query.requirements.count, score: 0)
        }
        if let minimum = query.minimumRating, document.stars < minimum {
            return SearchMatch(constraintsOK: false, matched: 0, total: query.requirements.count, score: 0)
        }
        if let date = query.date, !date.matches(day: document.day) {
            return SearchMatch(constraintsOK: false, matched: 0, total: query.requirements.count, score: 0)
        }

        var matched = 0
        var totalScore: Float = 0
        for requirement in query.requirements {
            let tokenScore = score(for: requirement, in: document)
            if tokenScore > 0 {
                matched += 1
                totalScore += tokenScore
            }
        }
        // Negative prompts are hard lexical exclusions; semantic negatives are
        // downweighted separately through the query vector.
        for requirement in query.negativeRequirements
        where score(for: requirement, in: document) > 0 {
            return SearchMatch(constraintsOK: false, matched: matched, total: query.requirements.count, score: 0)
        }
        return SearchMatch(constraintsOK: true, matched: matched, total: query.requirements.count, score: totalScore)
    }

    private static func score(for requirement: SearchRequirement, in document: SearchDocument) -> Float {
        var tokenScore: Float = 0
        if contains(document.name, requirement.text) { tokenScore = max(tokenScore, 1.5) }
        if contains(document.metadata, requirement.text) { tokenScore = max(tokenScore, 1.4) }
        if contains(document.ocr, requirement.text) { tokenScore = max(tokenScore, 1.7) }
        for (tag, weight) in requirement.tags {
            guard let confidence = document.labels[tag], confidence >= minimumConfidence else { continue }
            tokenScore = max(tokenScore, 1 + min(1.2, weight * confidence * 1.6))
        }
        return tokenScore
    }

    static func contains(_ text: String, _ needle: String) -> Bool {
        guard !text.isEmpty, !needle.isEmpty else { return false }
        return text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
}
