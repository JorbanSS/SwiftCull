import ImageIO

/// Horizontal mirror in source space followed by clockwise quarter turns.
struct PhotoTransform: Codable, Sendable, Equatable {
    enum Action { case rotate, horizontal, vertical }
    private var turns = 0
    private var mirrored = false

    mutating func apply(_ action: Action) {
        switch action {
        case .rotate: turns = (turns + 1) % 4
        case .horizontal, .vertical:
            turns = ((action == .horizontal ? 4 : 6) - turns) % 4
            mirrored.toggle()
        }
    }

    var orientation: CGImagePropertyOrientation {
        let values: [CGImagePropertyOrientation] = mirrored
            ? [.upMirrored, .rightMirrored, .downMirrored, .leftMirrored]
            : [.up, .right, .down, .left]
        return values[turns & 3]
    }
}
