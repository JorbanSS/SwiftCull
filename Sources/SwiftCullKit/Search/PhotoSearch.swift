import Foundation

/// Immutable inputs for one pass. A large query must not read observable state per photo.
struct PhotoSearch: Sendable {
    let scoped: [Photo]
    let filter: PhotoFilter
    let query: SearchQuery?
    let queryVector: [Float]?
    let captures: [URL: PhotoFilter.Capture]
    let pending: [URL: Int]
    let ratings: [URL: Int]
    let annotations: [URL: SearchAnnotation]
    let addresses: [String: PhotoAddress]?
    let semanticVectors: [URL: [Float]]

    @concurrent
    func run() async -> (photos: [Photo], partial: Bool) { evaluate() }

    func evaluate() -> (photos: [Photo], partial: Bool) {
        guard let query else {
            guard filter.active else { return (scoped, false) }
            var results: [Photo] = []
            for (slot, photo) in scoped.enumerated() {
                if slot.isMultiple(of: 256), Task.isCancelled { return ([], false) }
                if filter.matches(captures[photo.id], stars: pending[photo.id] ?? ratings[photo.id]) {
                    results.append(photo)
                }
            }
            return (results, false)
        }
        struct Candidate {
            let slot: Int
            let photo: Photo
            let match: SearchMatch
            let semantic: Float?
        }
        var candidates: [Candidate] = []
        var topSemantic: Float = -.greatestFiniteMagnitude
        for (slot, photo) in scoped.enumerated() {
            if slot.isMultiple(of: 128), Task.isCancelled { return ([], false) }
            let capture = captures[photo.id]
            let stars = pending[photo.id] ?? ratings[photo.id] ?? 0
            guard filter.matches(capture, stars: stars) else { continue }
            let document = query.requirements.isEmpty && query.negativeRequirements.isEmpty
                ? SearchDocument(day: capture?.day ?? "", stars: stars)
                : document(for: photo, capture: capture, stars: stars)
            let match = SearchMatcher.evaluate(query, document: document)
            guard match.constraintsOK else { continue }
            var semanticScore: Float?
            if let queryVector, let vector = semanticVectors[photo.id], vector.count == queryVector.count {
                let score = SemanticVectors.dot(queryVector, vector)
                semanticScore = score
                topSemantic = max(topSemantic, score)
            }
            candidates.append(Candidate(slot: slot, photo: photo, match: match, semantic: semanticScore))
        }
        let semanticEngaged = queryVector != nil && !query.semanticText.isEmpty
        let cutoff = queryVector == nil || topSemantic == -.greatestFiniteMagnitude
            ? nil : SemanticVectors.cutoff(top: topSemantic)
        var strict: [(slot: Int, score: Float, photo: Photo)] = []
        var partial: [(slot: Int, score: Float, photo: Photo)] = []
        for candidate in candidates {
            let semanticScore = candidate.semantic ?? 0
            let semanticHit = cutoff.map { semanticScore >= $0 } ?? false
            // With no lexical keywords, a semantic query should only return semantic hits;
            // date/rating-only queries keep returning every photo in the filtered range.
            let lexicalComplete = query.requirements.isEmpty ? !semanticEngaged : candidate.match.isComplete
            if lexicalComplete || semanticHit {
                let bonus: Float = semanticHit ? max(0, semanticScore) * 7 + 0.4 : 0
                strict.append((candidate.slot, candidate.match.score + bonus, candidate.photo))
            } else if candidate.match.isPartial {
                partial.append((candidate.slot, candidate.match.score, candidate.photo))
            }
        }
        let usePartial = strict.isEmpty && !partial.isEmpty && query.requirements.count > 1
        let chosen = usePartial ? partial : strict
        if query.requirements.isEmpty && !semanticEngaged { return (chosen.map(\.photo), false) }
        let sorted = chosen.sorted {
            $0.score != $1.score ? $0.score > $1.score : $0.slot < $1.slot
        }.map(\.photo)
        return (sorted, usePartial)
    }

    private func document(for photo: Photo, capture: PhotoFilter.Capture?, stars: Int) -> SearchDocument {
        let annotation = annotations[photo.id]
        let address = addresses?[photo.id.path]
        var metadata: [String] = []
        if let capture {
            metadata.append(capture.camera)
            metadata.append(capture.lens)
            metadata.append(capture.taken)
        }
        if let address {
            metadata.append(address.name)
            metadata.append(address.formatted)
        }
        let folder = photo.preview.deletingLastPathComponent().lastPathComponent
        var names = [photo.preview.lastPathComponent, folder]
        if let raw = photo.raw { names.append(raw.lastPathComponent) }
        return SearchDocument(name: names.joined(separator: " "),
                              metadata: metadata.joined(separator: " "),
                              ocr: annotation?.text ?? "",
                              day: capture?.day ?? "",
                              stars: stars,
                              labels: annotation?.labels ?? [:])
    }
}
