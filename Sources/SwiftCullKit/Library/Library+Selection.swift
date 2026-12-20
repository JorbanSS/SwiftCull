import AppKit
import Foundation

extension Library {
    func rebuild(keeping id: URL?, fallback: Int, replacingQuery: Bool = false) {
        if replacingQuery { history.reset() }
        matchTask?.cancel()
        matchTask = nil
        refreshMatchesAfterPass = false
        _ = updateBurstVisibility()
        anchor = nil
        guard filter.active || searchActive else {
            matching = false
            filtered = []
            searchFallback = false
            select(restoredIndex(id, fallback: fallback, in: items), remember: false)
            return
        }
        let search = PhotoSearch(scoped: visualSearchActive ? visualResults : source,
                                 filter: filter, query: visualSearchActive ? nil : parsedSearch,
                                 queryVector: semanticQuery?.vector, captures: captures,
                                 pending: pending, ratings: ratings, annotations: annotations,
                                 addresses: workspace.addresses, semanticVectors: semanticVectors)
        guard search.scoped.count >= 1_000, !visualSearchActive else {
            publishMatches(search.evaluate(), keeping: id, fallback: fallback)
            return
        }
        matching = true
        if replacingQuery {
            // Targets from an earlier query must not be actionable while the new one runs.
            filtered = []
            searchFallback = false
        }
        let initial = selected?.id
        matchTask = Task { [weak self] in
            let result = await search.run()
            guard let self, !Task.isCancelled else { return }
            let navigated = selected?.id != initial
            publishMatches(result, keeping: navigated ? selected?.id : id, fallback: navigated ? index : fallback)
            if refreshMatchesAfterPass { updateMatches() }
        }
    }

    func publishMatches(_ result: (photos: [Photo], partial: Bool), keeping id: URL?, fallback: Int) {
        matchTask = nil
        matching = false
        filtered = result.photos
        searchFallback = result.partial
        if !marked.isEmpty { marked.formIntersection(filtered.lazy.map(\.id)) }
        select(restoredIndex(id, fallback: fallback, in: items), remember: false)
    }

    func updateMatches() {
        if filter.active || searchActive { rebuild(keeping: selected?.id, fallback: index) }
    }

    // Let an in-flight pass finish even when the indexer produces batches faster
    // than a full search. At most one more pass is needed for the latest snapshot.
    func indexContentsChanged() {
        if matching { refreshMatchesAfterPass = true }
        else { updateMatches() }
    }

    /// Jumps to the grid/preview page with the supplied photos marked for follow-up actions.
    func showPhotos(_ ids: [URL], grid: Bool) {
        guard !busy, !exporting, !importing, !ids.isEmpty else { return }
        showsFootprintMap = false
        let wanted = Set(ids)
        guard let first = allPhotos.first(where: { wanted.contains($0.id) }) else { return }
        if inBin { toggleBin() }
        searchQuery = ""
        filter = PhotoFilter()
        if workspace.active != nil || currentSource != .allPhotos { browse(nil) }
        mode = .preview
        self.grid = grid
        if let index = items.firstIndex(where: { $0.id == first.id }) {
            select(index, remember: false)
        }
        if grid {
            selecting = true
            anchor = index
            marked = Set(currentResults.filter { wanted.contains($0.id) }.map(\.id))
        } else {
            endSelection()
        }
    }

    func rememberSelection() {
        guard !importing else { return }
        var current = index
        if !inBin && (filter.active || searchActive || !hiddenBursts.isEmpty) {
            guard let id = selected?.id else { return }
            if photoPositions == nil {
                photoPositions = Dictionary(uniqueKeysWithValues: photos.enumerated().map { ($0.element.id, $0.offset) })
            }
            guard let original = photoPositions?[id] else { return }
            current = original
        }
        let normal = inBin ? lastPosition : current
        var position = browsePosition
        position.index = normal
        position.photo = photos.indices.contains(normal) ? photos[normal].id : nil
        position.inBin = inBin
        if inBin {
            position.discarded = selected?.id
            position.binIndex = current
        }
        browsePosition = position
        schedulePositionSave()
    }

    func select(_ position: Int, remember: Bool = true, preserveBrowseUndo: Bool = false) {
        let before = !preserveBrowseUndo && remember && !inBin && !selecting ? historyPosition : nil
        if quickFinished { quickFinished = false }
        if decision != nil { decision = nil }
        let visible = items
        let previous = visible.indices.contains(index) ? visible[index].id : nil
        let target = max(0, min(visible.count - 1, position))
        if index != target { index = target }
        let current = visible.indices.contains(index) ? visible[index] : nil
        if let before, let current, previous != current.id || before.finished {
            recordStep(.select, photo: current, from: before)
        }
        if previous != current?.id, quickHintPhoto != nil { quickHintPhoto = nil }
        if !grid && !comparing && (browsing || mode == .export) {
            // The next card is already visible during a swipe. Decode its successor too.
            let offsets = quick ? [0, 1, 2, -1] : [0, 1, -1]
            cache.focus(offsets.compactMap { distance in
                let i = index + distance
                return visible.indices.contains(i) ? visible[i].id : nil
            }, prepareCards: quick)
        }
        if remember && !importing { rememberSelection() }
        if browsing { activateQuickHintIfNeeded() }
    }

    func navigate(by offset: Int) {
        let target = index + offset
        guard !slideshowActive, items.indices.contains(target), target != index else { return }
        guard !history.isReplaying, !comparing else { return }
        let before = historyPosition
        select(target, preserveBrowseUndo: true)
        if let selected { recordStep(offset < 0 ? .previous : .next, photo: selected, from: before) }
    }

    func keepCurrentPhoto() {
        guard let selected else { return }
        let before = historyPosition
        decision = nil
        if items.indices.contains(index + 1) {
            select(index + 1, preserveBrowseUndo: true)
        } else { quickFinished = true }
        recordStep(.keep, photo: selected, from: before)
    }

    /// A swipe may finish after navigation, a mode change or a failed file move.
    func commitQuickDecision(_ action: Decision, for photoID: URL) {
        guard quick, !grid, canMove, selected?.id == photoID else { return }
        switch action {
        case .discard:
            discard(animate: false)
        case .keep:
            keepCurrentPhoto()
        }
    }

    func toggleBin() {
        guard !busy, !importing, !slideshowActive else { return }
        showsFootprintMap = false
        let previousActive = workspace.active
        endSelection()
        comparison = nil
        clearVisualState()
        if !inBin {
            sourceBeforeTrash = currentSource
            lastPosition = index
            currentSource = .trash
            inBin = true
            browsePosition.inBin = true
            discarded = allDiscarded
        } else {
            let target = sourceBeforeTrash == .trash ? PhotoSource.allPhotos : sourceBeforeTrash
            currentSource = target
            inBin = false
            browsePosition.inBin = false
            if case .folder(let url) = target { workspace.active = url } else { workspace.active = nil }
        }
        searchQuery = ""
        filter = PhotoFilter()
        if inBin {
            refreshOptions()
            _ = updateBurstVisibility()
            select(0)
        } else {
            applyScope()
            refreshOptions()
            rememberSelection()
        }
        if workspace.active != previousActive { scheduleWorkspaceSave() }
        if browsing { activateQuickHintIfNeeded() }
    }

    func pick(_ position: Int, modifiers: NSEvent.ModifierFlags) {
        guard items.indices.contains(position) else { select(position); return }
        if modifiers.contains(.shift) {
            selecting = true
            let start = anchor ?? index
            anchor = start
            let range = min(start, position)...max(start, position)
            if !modifiers.contains(.command) { marked.removeAll() }
            marked.formUnion(items[range].map(\.id))
        } else if selecting || modifiers.contains(.command) {
            if !selecting && modifiers.contains(.command), let current = selected, current.id != items[position].id {
                marked.insert(current.id)
            }
            selecting = true
            let url = items[position].id
            if !marked.insert(url).inserted { marked.remove(url) }
            anchor = position
        } else {
            anchor = position
        }
        select(position)
    }

    var canSelectAll: Bool {
        !items.isEmpty && !comparing && mode != .dashboard && mode != .creation && !exclusiveMove && !slideshowActive
    }

    func beginSelection(all: Bool = false) {
        guard canSelectAll else { return }
        selecting = true
        anchor = index
        marked = all ? Set(currentResults.map(\.id)) : []
    }

    func endSelection() {
        selecting = false
        anchor = nil
        marked.removeAll()
    }
}
