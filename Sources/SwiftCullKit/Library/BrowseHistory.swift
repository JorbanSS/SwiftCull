import Foundation

struct BrowseHistory {
    struct Position {
        let photoID: URL?
        let index: Int
        let finished: Bool
        let comparison: PhotoComparison?
    }

    enum Action {
        case keep, unkeep, previous, next, select, discard
        case rating(Int, Int)
        case flag(PhotoFlag, PhotoFlag)

        var title: String {
            switch self {
            case .keep: "保留"
            case .unkeep: "取消保留"
            case .select: "选择照片"
            case .previous: "上一张"
            case .next: "下一张"
            case .discard: "移入回收站"
            case .rating(_, let value): value == 0 ? "取消星级" : "评为 \(value) 星"
            case .flag(_, let value): value == .unflagged ? "取消旗标" : (value == .picked ? "标为选取" : "标为排除")
            }
        }
    }

    struct Step: Identifiable {
        let id = UUID()
        let action: Action
        let photo: Photo
        let before: Position
        let after: Position
    }

    private(set) var steps: [Step] = []
    // The cursor counts applied steps. Zero is the state before the oldest retained step.
    private(set) var cursor = 0
    var destination: Int?
    var isReplaying: Bool { destination != nil }
    var nextIndex: Int { (destination ?? cursor) < cursor ? cursor - 1 : cursor }

    mutating func reset() { self = Self() }

    mutating func append(_ step: Step) {
        guard !isReplaying else { return }
        steps.removeSubrange(cursor...)
        steps.append(step)
        if steps.count > 100 { steps.removeFirst() }
        cursor = steps.count
    }

    mutating func advance() {
        guard let destination else { return }
        cursor += destination > cursor ? 1 : -1
        if cursor == destination { self.destination = nil }
    }
}

extension Library {
    var historyPosition: BrowseHistory.Position {
        .init(photoID: selected?.id, index: index, finished: quickFinished, comparison: comparison)
    }

    func recordStep(_ action: BrowseHistory.Action, photo: Photo, from before: BrowseHistory.Position) {
        guard !inBin, !history.isReplaying else { return }
        history.append(.init(action: action, photo: photo, before: before, after: historyPosition))
    }

    var historyAvailable: Bool {
        !inBin && !history.isReplaying && !busy && !importing && !matching && !editingExport
            && !slideshowActive && !showsFootprintMap && mode != .dashboard && mode != .creation && decision == nil
    }

    var canUndoBrowseAction: Bool { history.cursor > 0 && historyAvailable }
    var canRedoBrowseAction: Bool { history.cursor < history.steps.count && historyAvailable }
    var undoBrowseActionTitle: String {
        history.cursor > 0 ? "撤销" + history.steps[history.cursor - 1].action.title : "撤销"
    }

    func undoBrowseAction() { moveHistory(to: history.cursor - 1) }
    func redoBrowseAction() { moveHistory(to: history.cursor + 1) }

    func moveHistory(to target: Int) {
        guard historyAvailable, (0...history.steps.count).contains(target), target != history.cursor else { return }
        history.destination = target
        resumeHistory()
    }

    // Navigation can skip intermediate selections. Persistent edits must finish in order.
    func resumeHistory() {
        guard !busy else { history.destination = nil; return }
        while let target = history.destination {
            let forward = target > history.cursor
            let step = history.steps[history.nextIndex]
            switch step.action {
            case .previous, .next, .select, .keep, .unkeep:
                history.advance()
                if !history.isReplaying { restorePosition(forward ? step.after : step.before) }
            case .discard:
                if forward, let photo = storage.kept[step.photo.id], canDiscard(photo) {
                    discard(photo: photo, replaying: true)
                    if drainingTrash { return }
                } else if !forward, discarded.contains(step.photo) {
                    processBin([step.photo], restoring: true)
                    if exclusiveMove { return }
                }
                history.reset()
            case let .rating(old, new):
                guard let photo = storage.kept[step.photo.id] else { history.reset(); return }
                enqueueRatings(forward ? new : old, for: [photo])
                return
            case let .flag(old, new):
                guard let photo = storage.kept[step.photo.id] else { history.reset(); return }
                setFlag(forward ? new : old, for: [photo], replaying: true)
                if flagWriter == nil { history.destination = nil }
                return
            }
        }
    }

    func historyWriteFinished(_ stepID: UUID?, success: Bool) {
        guard let stepID, history.isReplaying else { return }
        let step = history.steps[history.nextIndex]
        guard step.id == stepID else { return }
        let forward = history.nextIndex == history.cursor
        guard success else {
            history.destination = nil
            restorePosition(forward ? step.before : step.after)
            return
        }
        history.advance()
        restorePosition(forward ? step.after : step.before)
        resumeHistory()
    }

    var replayStepID: UUID? { history.isReplaying ? history.steps[history.nextIndex].id : nil }

    private func restorePosition(_ position: BrowseHistory.Position) {
        comparison = position.comparison
        let visible = items
        let slot = visible.indices.contains(position.index) && visible[position.index].id == position.photoID
            ? position.index : restoredIndex(position.photoID, fallback: position.index, in: visible)
        select(slot, preserveBrowseUndo: true)
        quickFinished = position.finished && selected?.id == position.photoID
    }
}
