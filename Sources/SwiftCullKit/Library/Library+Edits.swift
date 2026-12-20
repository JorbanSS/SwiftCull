import AppKit
import Foundation

enum PhotoEditPreferences {
    static let autoAdvanceAfterMarkKey = "autoAdvanceAfterMark"
}

extension Library {
    func transform(for photo: Photo) -> PhotoTransform {
        workspace.transforms?[photo.id.path] ?? PhotoTransform()
    }

    func transformCurrent(_ action: PhotoTransform.Action) {
        let targets = editTargets
        guard !targets.isEmpty, canApplyPhotoEdits else { return }
        if workspace.transforms == nil { workspace.transforms = [:] }
        for photo in targets {
            var value = transform(for: photo)
            value.apply(action)
            workspace.transforms?[photo.id.path] = value == PhotoTransform() ? nil : value
        }
        qualityTransformsChanged(targets)
        rememberSelection()
    }

    func rate(_ stars: Int) {
        guard canEditSelection else { return }
        applyRating(stars, to: editTargets)
    }

    func rate(_ stars: Int, for photo: Photo) {
        guard canRate(photo) else { return }
        applyRating(stars, to: [photo])
    }

    private func applyRating(_ stars: Int, to targets: [Photo]) {
        guard !history.isReplaying, (0...5).contains(stars), let photo = targets.first else { return }
        let before = historyPosition
        let old = pending[photo.id] ?? ratings[photo.id] ?? 0
        enqueueRatings(stars, for: targets)
        advanceAfterMarking(targets)
        if targets.count == 1, pending[photo.id] == stars {
            recordStep(.rating(old, stars), photo: photo, from: before)
        } else { history.reset() }
    }

    func advanceAfterMarking(_ targets: [Photo]) {
        guard autoAdvanceAfterMark, !selecting, !grid, !comparing, !inBin, !slideshowActive,
              mode != .dashboard, !showsFootprintMap,
              targets.count == 1, targets.first?.id == selected?.id else { return }
        if items.indices.contains(index + 1) { select(index + 1, preserveBrowseUndo: true) }
    }

    func nextEdits<Change>(_ changes: inout [URL: Change]) -> [(photo: Photo, change: Change)] {
        Array(changes.prefix(128)).compactMap { id, change in
            guard let photo = storage.kept[id] else { changes.removeValue(forKey: id); return nil }
            return (photo, change)
        }
    }

    func enqueueRatings(_ stars: Int, for targets: [Photo]) {
        guard (0...5).contains(stars) else { return }
        for photo in targets where storage.kept[photo.id] != nil && !removingIDs.contains(photo.id) {
            pending[photo.id] = stars
        }
        refreshRatingFolders(for: targets)
        if filter.rating != nil || searchActive { updateMatches() }
        guard writer == nil else { return }
        let stepID = replayStepID
        writer = Task {
            var success = true
            while !pending.isEmpty {
                let batch = nextEdits(&pending)
                let store = editStore
                let failures = await BackgroundTask.perform(priority: .userInitiated) {
                    let edits = batch.map { ($0.photo, ["rating": String($0.change)]) }
                    return Dictionary(uniqueKeysWithValues: store.writeBatch(edits))
                }
                var rolledBack = false
                for (i, entry) in batch.enumerated() {
                    let (item, value) = entry
                    let url = item.id
                    if let message = failures[i] {
                        issue = "\(item.name) 星级写入失败。\n\(message)"
                        if pending[url] == value { rolledBack = true }
                    } else {
                        ratings[url] = value
                        syncPriority.insert(url)
                        written.insert(url)
                    }
                    if pending[url] == value { pending[url] = nil }
                }
                if failures.count < batch.count {
                    footprintRevision += 1
                }
                analyticsDirty = true
                if rolledBack {
                    success = false
                    if stepID == nil { history.reset() }
                    refreshRatingFolders(for: batch.map(\.photo))
                    if filter.rating != nil || searchActive { updateMatches() }
                }
            }
            writer = nil
            historyWriteFinished(stepID, success: success)
        }
    }


    func setFlag(_ flag: PhotoFlag, for photo: Photo) {
        setFlag(flag, for: [photo])
    }

    func refreshFlagFolders(for targets: [Photo]) {
        guard targets.count == 1, let photo = targets.first,
              smartFolderTask == nil, smartFolderOrder[photo.id] != nil else {
            refreshSmartFolderSets()
            return
        }
        let rating = pending[photo.id] ?? ratings[photo.id] ?? 0
        let context = SmartFolderContext(ratings: [photo.id: rating], flags: flags)
        for id: SmartFolderID in [.picked, .unrated] {
            updateSmartFolder(id, photo: photo, included: SmartFolderEngine.matches(id, photo: photo, context: context))
        }
        syncDynamicScope()
    }

    func setLabel(_ label: PhotoColorLabel?, for targets: [Photo]) {
        for photo in targets { setLabel(label, for: photo) }
    }

    /// Lightroom-style color label shortcut behavior: apply the label, or clear it when all targets already have it.
    func toggleLabel(_ label: PhotoColorLabel) {
        let targets = labelTargets
        guard !targets.isEmpty else { return }
        let alreadyApplied = targets.allSatisfy { labels[$0.id] == label }
        setLabel(alreadyApplied ? nil : label, for: targets)
    }

    func setLabel(_ label: PhotoColorLabel?, for photo: Photo) {
        guard !inBin, !exclusiveMove, !addressWriting, !dateTimeWriting, !importing, !exporting,
              !removingIDs.contains(photo.id), storage.kept[photo.id] != nil else { return }
        let committed = pendingLabels[photo.id].map { $0.committed } ?? labels[photo.id]
        pendingLabels[photo.id] = LabelChange(value: label, committed: committed)
        labels[photo.id] = label
        labelVersion[photo.id, default: 0] += 1
        guard labelWriter == nil else { return }
        labelWriter = Task {
            while !pendingLabels.isEmpty {
                let batch = nextEdits(&pendingLabels)
                let store = editStore
                let failures = await BackgroundTask.perform(priority: .userInitiated) {
                    let edits = batch.map { ($0.photo, ["label": $0.change.value?.rawValue ?? ""]) }
                    return Dictionary(uniqueKeysWithValues: store.writeBatch(edits))
                }
                for (i, entry) in batch.enumerated() {
                    let (item, change) = entry
                    let url = item.id
                    if let message = failures[i] {
                        if pendingLabels[url]?.id == change.id { labels[url] = change.committed }
                        issue = "\(item.name) 颜色标签写入失败。\n\(message)"
                    } else {
                        syncPriority.insert(url)
                        pendingLabels[url]?.committed = change.value
                    }
                    if pendingLabels[url]?.id == change.id { pendingLabels.removeValue(forKey: url) }
                }
            }
            labelWriter = nil
        }
    }

    func setFlag(_ flag: PhotoFlag, for targets: [Photo], replaying: Bool = false) {
        guard replaying == history.isReplaying, let first = targets.first else { return }
        let before = historyPosition
        let old = flags[first.id] ?? .unflagged
        guard !inBin, !exclusiveMove, !addressWriting, !dateTimeWriting, !importing, !exporting else { return }
        var changed: [Photo] = []
        for photo in targets where !removingIDs.contains(photo.id) && storage.kept[photo.id] != nil {
            let committed = pendingFlags[photo.id].map { $0.committed } ?? flags[photo.id]
            pendingFlags[photo.id] = FlagChange(value: flag, committed: committed)
            flags[photo.id] = flag == .unflagged ? nil : flag
            flagVersion[photo.id, default: 0] += 1
            changed.append(photo)
        }
        guard !changed.isEmpty else { return }
        refreshFlagFolders(for: changed)
        if !replaying {
            advanceAfterMarking(changed)
            if targets.count == 1 { recordStep(.flag(old, flag), photo: first, from: before) }
            else { history.reset() }
        }
        guard flagWriter == nil else { return }
        let stepID = replayStepID
        flagWriter = Task {
            var success = true
            while !pendingFlags.isEmpty {
                let batch = nextEdits(&pendingFlags)
                let store = editStore
                let failures = await BackgroundTask.perform(priority: .userInitiated) {
                    let edits = batch.map { ($0.photo, ["pick": String($0.change.value.rawValue)]) }
                    return Dictionary(uniqueKeysWithValues: store.writeBatch(edits))
                }
                for (i, entry) in batch.enumerated() {
                    let (item, change) = entry
                    let url = item.id
                    if let message = failures[i] {
                        success = false
                        if stepID == nil { history.reset() }
                        if pendingFlags[url]?.id == change.id { flags[url] = change.committed }
                        refreshDerivedSources()
                        issue = "\(item.name) 旗标写入失败。\n\(message)"
                    } else {
                        syncPriority.insert(url)
                        pendingFlags[url]?.committed = change.value == .unflagged ? nil : change.value
                    }
                    if pendingFlags[url]?.id == change.id { pendingFlags.removeValue(forKey: url) }
                }
            }
            flagWriter = nil
            historyWriteFinished(stepID, success: success)
        }
    }
}
