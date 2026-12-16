import Foundation

struct VisualSimilarityHit: Equatable, Sendable {
    let url: URL
    let score: Float
}

/// Ranks photos by cosine similarity between SigLIP 2 image embeddings.
enum VisualSimilarity {
    static let absoluteFloor: Float = 0.55
    static let relativeCutoff: Float = 0.70

    static func cutoff(top: Float,
                       floor: Float = absoluteFloor,
                       relativeCutoff: Float = relativeCutoff) -> Float? {
        guard top.isFinite, top >= floor else { return nil }
        return max(floor, top * relativeCutoff)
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
