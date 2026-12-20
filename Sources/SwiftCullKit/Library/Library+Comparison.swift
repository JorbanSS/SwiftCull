import AppKit
import Foundation

extension Library {
    // MARK: - Photo comparison
    static func uniquePhotos(_ photos: [Photo]) -> [Photo] {
        var seen = Set<URL>()
        return photos.filter { seen.insert($0.id).inserted }
    }

    static func comparisonWindow(pool: [Photo], pinned: URL?, count: Int, cursor: Int) -> [Photo] {
        guard !pool.isEmpty else { return [] }
        let desired = max(2, min(4, count))
        let pin = pinned.flatMap { id in pool.firstIndex { $0.id == id } }
        let available = pool.count - (pin == nil ? 0 : 1)
        var result = pin.map { [pool[$0]] } ?? []
        for offset in 0..<min(available, desired - result.count) {
            let i = ((cursor + offset) % available + available) % available
            result.append(pool[i + (i >= (pin ?? pool.count) ? 1 : 0)])
        }
        return result
    }

    func startComparison(_ photos: [Photo], source: PhotoComparison.Source = .manual,
                         pinned: Photo? = nil, cursor: Int = 0, count requestedCount: Int = 4) {
        guard !inBin else { return }
        let pool = Self.uniquePhotos(photos)
        guard pool.count >= 2 else {
            issue = "至少需要两张照片才能对比。"
            return
        }
        if mode == .quick { mode = .preview }
        let desired = requestedCount >= 4 ? 4 : 2
        let count = min(desired, pool.count)
        let pinnedID = pinned.flatMap { candidate in
            pool.contains(where: { $0.id == candidate.id }) ? candidate.id : nil
        }
        history.reset()
        let visible = Self.comparisonWindow(pool: pool, pinned: pinnedID, count: count, cursor: cursor)
        comparison = PhotoComparison(source: source, pool: pool, photos: visible,
                                     pinned: pinnedID, kept: [], cursor: cursor, count: count)
    }

    func startBurstComparison(for photo: Photo, count: Int = 4) {
        guard !inBin, let group = burstGroup(for: photo), group.members.count >= 2 else { return }
        startComparison(group.members, source: .burst(group.id), count: count)
    }

    func startVisualComparison(pinned: Photo? = nil, count: Int = 4) {
        guard !inBin else { return }
        var pool: [Photo] = []
        if let reference = visualReference { pool.append(reference) }
        pool.append(contentsOf: visualResults)
        if let pinned, !pool.contains(where: { $0.id == pinned.id }) { pool.append(pinned) }
        let unique = Self.uniquePhotos(pool)
        guard unique.count >= 2 else {
            issue = "没有足够的相似照片可供对比。"
            return
        }
        visualAutoCompare = true
        let base = pinned ?? visualReference ?? unique.first
        startComparison(unique, source: .visualSimilarity, pinned: base, count: count)
    }

    func startMarkedComparison(count: Int = 4) {
        let selectedPhotos = currentResults.filter { marked.contains($0.id) }
        guard !selectedPhotos.isEmpty else { return }
        startComparison(selectedPhotos, source: .manual, count: count)
    }

    func compareSelection(count: Int = 4) {
        if marked.count >= 2 { startMarkedComparison(count: count); return }
        guard items.count >= 2 else { return }
        startComparison(items, cursor: index, count: count)
    }

    /// Switches the visible comparison pane count between two and four in place.
    func setComparisonCount(_ requestedCount: Int) {
        guard var state = comparison else { return }
        let desired = requestedCount >= 4 ? 4 : 2
        let count = min(desired, state.pool.count)
        guard count != state.count else { return }
        history.reset()
        state.count = count
        comparison = state
        refreshComparisonPhotos()
    }

    /// Brings a thumbnail chosen from the comparison strip into the visible window.
    func focusComparison(on photo: Photo) {
        guard var state = comparison, !state.photos.contains(photo) else { return }
        if state.pinned == photo.id { return }
        let candidates = state.pool.filter { $0.id != state.pinned }
        guard let position = candidates.firstIndex(where: { $0.id == photo.id }) else { return }
        let before = historyPosition
        state.cursor = position
        comparison = state
        refreshComparisonPhotos()
        recordStep(.select, photo: photo, from: before)
    }

    func advanceComparison(by delta: Int = 1) {
        guard var state = comparison else { return }
        let candidateCount = state.candidateCount
        guard candidateCount > 1, !delta.isMultiple(of: candidateCount) else { return }
        guard !history.isReplaying else { return }
        let before = historyPosition
        state.cursor = ((state.cursor + delta) % candidateCount + candidateCount) % candidateCount
        state.photos = Self.comparisonWindow(pool: state.pool, pinned: state.pinned,
                                             count: state.count, cursor: state.cursor)
        comparison = state.photos.count >= 2 ? state : nil
        if let candidate = state.photos.first(where: { $0.id != state.pinned }) {
            recordStep(delta < 0 ? .previous : .next, photo: candidate, from: before)
        }
    }

    func toggleComparisonPin(_ photo: Photo) {
        guard var state = comparison else { return }
        history.reset()
        if state.pinned == photo.id {
            // Keep the photo and the other visible candidates in place instead of
            // jumping the cursor back to the first photo in the folder.
            let current = state.photos.filter { $0.id != photo.id }.first
            state.pinned = nil
            if let current, let index = state.pool.firstIndex(where: { $0.id == current.id }) {
                let previous = (index + state.pool.count - 1) % state.pool.count
                state.cursor = state.pool[previous].id == photo.id ? previous : index
            } else if let index = state.pool.firstIndex(where: { $0.id == photo.id }) {
                state.cursor = index
            } else {
                state.cursor = 0
            }
        } else {
            let others = state.photos.filter { $0.id != photo.id }
            state.pinned = photo.id
            let rest = state.pool.filter { $0.id != photo.id }
            if let first = others.first, let index = rest.firstIndex(where: { $0.id == first.id }) {
                state.cursor = index
            } else {
                state.cursor = 0
            }
        }
        state.photos = Self.comparisonWindow(pool: state.pool, pinned: state.pinned,
                                             count: state.count, cursor: state.cursor)
        comparison = state.photos.count >= 2 ? state : nil
    }

    func toggleComparisonKeep(_ photo: Photo) {
        guard var state = comparison, state.photos.contains(photo) else { return }
        guard !history.isReplaying else { return }
        let before = historyPosition
        state.kept.formSymmetricDifference([photo.id])
        comparison = state
        recordStep(state.kept.contains(photo.id) ? .keep : .unkeep, photo: photo, from: before)
    }

    func discardFromComparison(_ photo: Photo) {
        guard comparison?.photos.contains(photo) == true else { return }
        discard(photo: photo)
    }

    func exitComparison() {
        history.reset()
        if comparison?.source == .visualSimilarity { visualAutoCompare = false }
        comparison = nil
        if !grid { select(index, remember: false) }
    }

    func refreshComparisonPhotos() {
        guard var state = comparison else { return }
        state.photos = Self.comparisonWindow(pool: state.pool, pinned: state.pinned,
                                             count: state.count, cursor: state.cursor)
        comparison = state.photos.count >= 2 ? state : nil
    }

    func removeComparisonPhoto(_ id: URL) {
        guard var state = comparison else { return }
        state.pool.removeAll { $0.id == id }
        state.count = min(state.count, state.pool.count)
        state.kept.remove(id)
        if state.pinned == id {
            state.pinned = nil
            state.cursor = 0
        }
        guard state.pool.count >= 2 else {
            comparison = nil
            return
        }
        let candidateCount = state.candidateCount
        if candidateCount > 0 {
            state.cursor = ((state.cursor % candidateCount) + candidateCount) % candidateCount
        }
        comparison = state
        refreshComparisonPhotos()
    }
}
