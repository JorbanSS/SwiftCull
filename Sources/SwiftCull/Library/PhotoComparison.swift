import Foundation

/// Temporary multi-photo comparison session shown inside the preview workspace.
struct PhotoComparison: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        case burst(URL)
        case visualSimilarity
        case manual
    }

    var source: Source
    /// Ordered candidates available for the session. Kept as a snapshot so deleting
    /// or cycling photos does not scramble the comparison order.
    var pool: [Photo]
    /// Two to four photos currently displayed side by side.
    var photos: [Photo]
    var pinned: URL?
    var kept: Set<URL> = []
    var cursor = 0
    var count: Int
    var candidateCount: Int { pool.count - (pinned == nil ? 0 : 1) }
}
