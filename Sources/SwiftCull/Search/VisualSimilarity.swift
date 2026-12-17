import Foundation

struct VisualSimilarityHit: Equatable, Sendable {
    let url: URL
    let score: Float
}

/// Ranks photos by cosine similarity between SigLIP 2 image embeddings.
enum VisualSimilarity {
    static let absoluteFloor: Float = 0.55
    static let relativeCutoff: Float = 0.70
    static let minimumThreshold: Float = absoluteFloor
    static let maximumThreshold: Float = 1

    /// Maps a 0...1 slider position onto a logarithmic similarity threshold.
    static func threshold(atPosition position: Double) -> Float {
        let position = min(1, max(0, position))
        let lower = Double(minimumThreshold)
        let upper = Double(maximumThreshold)
        return Float(lower * pow(upper / lower, position))
    }

    /// Inverse of `threshold(atPosition:)`, clamped to the supported range.
    static func position(forThreshold threshold: Float) -> Double {
        let clamped = Double(min(maximumThreshold, max(minimumThreshold, threshold)))
        let lower = Double(minimumThreshold)
        let upper = Double(maximumThreshold)
        return log(clamped / lower) / log(upper / lower)
    }

    static func cutoff(top: Float,
                       floor: Float = absoluteFloor,
                       relativeCutoff: Float = relativeCutoff) -> Float? {
        guard top.isFinite, top >= floor else { return nil }
        return max(floor, top * relativeCutoff)
    }

    @concurrent
    static func search(photos: [Photo], vectors: [URL: [Float]], reference: URL,
                       vector: [Float], threshold: Float) async -> [VisualSimilarityHit] {
        searchSync(photos: photos, vectors: vectors, reference: reference, vector: vector, threshold: threshold)
    }

    static func searchSync(photos: [Photo], vectors: [URL: [Float]], reference: URL,
                           vector: [Float], threshold: Float) -> [VisualSimilarityHit] {
        var candidates: [(URL, [Float])] = []
        candidates.reserveCapacity(photos.count)
        for photo in photos {
            guard !Task.isCancelled else { return [] }
            if photo.id != reference, let candidate = vectors[photo.id], candidate.count == vector.count {
                candidates.append((photo.id, candidate))
            }
        }
        return rank(reference: vector, vectors: candidates, excluding: reference,
                    floor: threshold, relativeCutoff: 0)
    }

    /// Returns matches in descending score order. The reference and vector dimensions
    /// that do not match are ignored. Ties retain the supplied candidate order.
    static func rank(reference: [Float],
                     vectors: [(url: URL, vector: [Float])],
                     excluding: URL? = nil,
                     floor: Float = absoluteFloor,
                     relativeCutoff: Float = relativeCutoff) -> [VisualSimilarityHit] {
        guard !reference.isEmpty, reference.allSatisfy(\.isFinite) else { return [] }
        var scored: [(url: URL, score: Float, order: Int)] = []
        scored.reserveCapacity(vectors.count)
        var top: Float = -.greatestFiniteMagnitude
        for (order, entry) in vectors.enumerated() {
            if order.isMultiple(of: 128), Task.isCancelled { return [] }
            if let excluding, entry.url == excluding { continue }
            guard entry.vector.count == reference.count,
                  entry.vector.allSatisfy(\.isFinite) else { continue }
            let score = SemanticVectors.cosine(reference, entry.vector)
            guard score.isFinite else { continue }
            top = max(top, score)
            scored.append((entry.url, score, order))
        }
        guard let cutoff = cutoff(top: top, floor: floor, relativeCutoff: relativeCutoff) else {
            return []
        }
        return scored
            .filter { $0.score >= cutoff }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.order < $1.order }
            .map { VisualSimilarityHit(url: $0.url, score: $0.score) }
    }
}
