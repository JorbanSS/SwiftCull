import Foundation
import Testing
@testable import SwiftCullKit

private func negativeTestCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
}

private func negativeTestDate(_ year: Int, _ month: Int, _ day: Int, calendar: Calendar) -> Date {
    var components = DateComponents()
    components.year = year
    components.month = month
    components.day = day
    components.hour = 12
    return calendar.date(from: components)!
}

@Test func negativePromptParsingSeparatesExclusions() throws {
    let query = try #require(SearchQuery.parse("海边 日落 -人"))
    #expect(query.requirements.map(\.text) == ["海边", "日落"])
    #expect(query.negativeRequirements.map(\.text) == ["人"])
    #expect(query.negativeRequirements.first?.tags["people"] != nil)
    #expect(query.semanticText == "海边 日落")
    #expect(query.negativeSemanticText == "人")
    #expect(query.summaryText.contains("排除 人"))

    let calendar = negativeTestCalendar()
    let now = negativeTestDate(2026, 12, 16, calendar: calendar)
    let dated = try #require(SearchQuery.parse("街拍 -汽车 2025年", now: now, calendar: calendar))
    #expect(dated.date?.start == "2025-01-01" && dated.date?.end == "2025-12-31")
    #expect(dated.requirements.map(\.text) == ["街拍"])
    #expect(dated.negativeRequirements.map(\.text) == ["汽车"])
    #expect(dated.negativeRequirements.first?.tags["car"] != nil)
    #expect(dated.semanticText == "街拍")
    #expect(dated.negativeSemanticText == "汽车")

    let spaced = try #require(SearchQuery.parse("海边 - 人"))
    #expect(spaced.negativeRequirements.map(\.text) == ["人"])
    #expect(spaced.requirements.map(\.text) == ["海边"])

    let fullWidth = try #require(SearchQuery.parse("海边 \u{FF0D}人"))
    #expect(fullWidth.negativeRequirements.map(\.text) == ["人"])

    let negativeOnly = try #require(SearchQuery.parse("-人"))
    #expect(negativeOnly.requirements.isEmpty)
    #expect(negativeOnly.negativeRequirements.map(\.text) == ["人"])
    #expect(negativeOnly.semanticText.isEmpty)
}

@Test func negativePromptExcludesMatchingLabelsAndMetadata() throws {
    let query = try #require(SearchQuery.parse("海边 -人"))
    var document = SearchDocument(labels: ["beach": 0.9, "people": 0.8])
    #expect(!SearchMatcher.evaluate(query, document: document).constraintsOK)
    document.labels.removeValue(forKey: "people")
    #expect(SearchMatcher.evaluate(query, document: document).isComplete)

    let carQuery = try #require(SearchQuery.parse("街拍 -汽车"))
    let carDocument = SearchDocument(name: "car.jpg", labels: ["street": 0.9, "car": 0.7])
    #expect(!SearchMatcher.evaluate(carQuery, document: carDocument).constraintsOK)
    let cleanDocument = SearchDocument(name: "street.jpg", labels: ["street": 0.9])
    #expect(SearchMatcher.evaluate(carQuery, document: cleanDocument).isComplete)
}

@Test func negativePromptVectorSubtractionDownranksNegativeImages() throws {
    let combined = SemanticVectors.subtract([1, 0], [0, 1])
    #expect(combined.count == 2)
    #expect(abs(SemanticVectors.dot(combined, combined) - 1) < 0.0001)
    #expect(SemanticVectors.dot(combined, [1, 0]) > SemanticVectors.dot(combined, [0, 1]))
    #expect(combined[1] < 0)

    let query = try #require(SearchQuery.parse("海边 -人"))
    let clean = Photo(preview: URL(filePath: "/tmp/clean-beach.jpg"))
    let crowded = Photo(preview: URL(filePath: "/tmp/crowded-beach.jpg"))
    let search = PhotoSearch(
        scoped: [clean, crowded],
        filter: PhotoFilter(),
        query: query,
        queryVector: combined,
        captures: [:],
        pending: [:],
        ratings: [:],
        annotations: [:],
        addresses: nil,
        semanticVectors: [
            clean.id: [0.95, 0.3],
            crowded.id: [0.7, 0.7]
        ])
    let result = search.evaluate()
    #expect(result.photos.map(\.id) == [clean.id])
}

@Test func negativeOnlyQueryFiltersPeopleLexically() throws {
    let query = try #require(SearchQuery.parse("-人"))
    let people = Photo(preview: URL(filePath: "/tmp/people.jpg"))
    let clean = Photo(preview: URL(filePath: "/tmp/clean.jpg"))
    let search = PhotoSearch(
        scoped: [people, clean],
        filter: PhotoFilter(),
        query: query,
        queryVector: nil,
        captures: [:],
        pending: [:],
        ratings: [:],
        annotations: [
            people.id: SearchAnnotation(labels: ["people": 0.9]),
            clean.id: SearchAnnotation(labels: ["beach": 0.9])
        ],
        addresses: nil,
        semanticVectors: [:])
    #expect(search.evaluate().photos.map(\.id) == [clean.id])
}
