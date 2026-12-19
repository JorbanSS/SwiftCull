import Foundation
import Observation

enum SlideshowPreferences {
    static let shuffleKey = "slideshowShuffle"
    static let intervalKey = "slideshowInterval"
    static let intervals: [Double] = [3, 5, 8, 15]
    static let defaultInterval: Double = 5

    static func normalizedInterval(_ value: Double) -> Double {
        intervals.contains(value) ? value : defaultInterval
    }
}

/// Deterministic SplitMix64 generator so shuffled order can be tested and replayed.
struct SlideshowRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

/// Playback state for a slideshow over a fixed snapshot of photos.
/// Pure logic: no views, no disk access. The view owns preview loading and the full-screen window.
@Observable @MainActor
final class SlideshowSession {
    /// Photos in the source order captured when the slideshow started.
    let photos: [Photo]
    private(set) var order: [Photo]
    private(set) var position: Int
    private(set) var isShuffled: Bool
    private(set) var isPlaying = false
    private(set) var isFinished = false
    private(set) var interval: Double

    @ObservationIgnored private var advanceTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    /// - Parameter startingAt: When set, playback begins at that photo. Sequential order keeps the
    ///   surrounding list; shuffled order puts the photo first and shuffles the rest (and is not a
    ///   "from the beginning" start).
    init(photos: [Photo], shuffled: Bool = false,
         interval: Double = SlideshowPreferences.defaultInterval,
         startingAt id: URL? = nil, seed: UInt64? = nil) {
        self.photos = photos
        self.isShuffled = shuffled
        self.interval = max(0.02, interval)
        let current = id.flatMap { target in photos.first { $0.id == target } }
        if shuffled {
            if let current {
                let rest = photos.filter { $0.id != current.id }
                self.order = [current] + Self.shuffled(rest, seed: seed)
            } else {
                self.order = Self.shuffled(photos, seed: seed)
            }
            self.position = 0
        } else {
            self.order = photos
            if let current, let index = photos.firstIndex(where: { $0.id == current.id }) {
                self.position = index
            } else {
                self.position = 0
            }
        }
    }

    private static func shuffled(_ photos: [Photo], seed: UInt64?) -> [Photo] {
        if let seed {
            var generator = SlideshowRandom(seed: seed)
            return photos.shuffled(using: &generator)
        }
        var generator = SystemRandomNumberGenerator()
        return photos.shuffled(using: &generator)
    }

    var count: Int { order.count }

    var current: Photo? {
        order.indices.contains(position) ? order[position] : nil
    }

    var canGoBack: Bool { position > 0 }
    var canGoForward: Bool { position + 1 < order.count }

    /// Photos that may appear next, nearest first, for preview prefetching.
    var upcoming: [Photo] {
        guard position + 1 < order.count else { return [] }
        return Array(order[(position + 1)...].prefix(2))
    }

    func play() {
        guard !order.isEmpty else { return }
        if isFinished { restart() }
        guard !isPlaying else { return }
        isPlaying = true
        scheduleAdvance()
    }

    func pause() {
        guard isPlaying else { return }
        isPlaying = false
        cancelAdvance()
    }

    func togglePlay() {
        if isPlaying { pause() } else { play() }
    }

    func next() {
        guard canGoForward else { return }
        position += 1
        isFinished = false
        if isPlaying { scheduleAdvance() }
    }

    func previous() {
        guard canGoBack else { return }
        position -= 1
        isFinished = false
        if isPlaying { scheduleAdvance() }
    }

    /// Advances by one photo for the timer (or tests); stops at the end without looping.
    func advance() {
        guard canGoForward else {
            finish()
            return
        }
        position += 1
        if isPlaying { scheduleAdvance() }
    }

    func replay() {
        restart()
        play()
    }

    private func restart() {
        cancelAdvance()
        position = 0
        isFinished = false
    }

    private func finish() {
        cancelAdvance()
        isPlaying = false
        isFinished = true
    }

    /// Reorders without changing the photo currently on screen.
    func setShuffled(_ value: Bool, seed: UInt64? = nil) {
        guard value != isShuffled else { return }
        let current = current
        isShuffled = value
        if value {
            var reordered = Self.shuffled(photos, seed: seed)
            let target = min(position, max(0, reordered.count - 1))
            if let current, let from = reordered.firstIndex(where: { $0.id == current.id }), from != target {
                reordered.swapAt(from, target)
            }
            order = reordered
            position = target
        } else {
            order = photos
            if let current, let natural = photos.firstIndex(where: { $0.id == current.id }) {
                position = natural
            } else {
                position = 0
            }
        }
        isFinished = false
        if isPlaying { scheduleAdvance() }
    }

    func setInterval(_ value: Double) {
        let next = max(0.02, value)
        guard next != interval else { return }
        interval = next
        if isPlaying { scheduleAdvance() }
    }

    func stop() {
        isPlaying = false
        cancelAdvance()
    }

    private func cancelAdvance() {
        generation &+= 1
        advanceTask?.cancel()
        advanceTask = nil
    }

    private func scheduleAdvance() {
        cancelAdvance()
        guard isPlaying, !isFinished, !order.isEmpty else { return }
        let token = generation
        let delay = interval
        advanceTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
            guard !Task.isCancelled, let self, self.generation == token, self.isPlaying else { return }
            self.advance()
        }
    }
}
