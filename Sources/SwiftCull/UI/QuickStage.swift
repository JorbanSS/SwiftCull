import SwiftUI

struct QuickStage: View {
    let library: Library
    let photo: Photo
    let preview: Preview?
    let showOverlay: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var progress: CGFloat = 0
    @ViewState private var incoming: Preview?
    @ViewState private var incomingID: URL?
    @ViewState private var settling: Task<Void, Never>?
    @ViewState private var outgoingTask: Task<Void, Never>?
    @ViewState private var outgoingProgress: CGFloat = 0
    @ViewState private var pendingCommit: PendingCommit?
    @ViewState private var tracking = false
    @ViewState private var dragOrigin: CGFloat?

    private struct PendingCommit: Equatable {
        let photoID: URL
        let direction: CGFloat
    }

    private var next: Photo? {
        guard !library.quickFinished else { return nil }
        let i = library.index + 1
        return library.items.indices.contains(i) ? library.items[i] : nil
    }

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            let finished = library.quickFinished
            let transitioning = pendingCommit != nil
            let displacement = transitioning ? outgoingProgress : progress
            let amount = finished ? 1 : min(1, abs(displacement))
            ZStack {
                Color(nsColor: .underPageBackgroundColor)
                if let next {
                    Stage(photo: next, preview: incomingID == next.id ? incoming : library.cache.cached(next.id),
                          cache: library.cache, active: false, transform: library.transform(for: next),
                          showOverlay: showOverlay, card: true)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .scaleEffect(0.82 + 0.18 * amount)
                        .opacity(amount)
                } else {
                    VStack(spacing: 12) {
                        Text("本轮快筛完成").font(.headline)
                        Button("从头查看") {
                            progress = 0
                            library.select(0)
                        }
                    }
                    .opacity(amount)
                    .allowsHitTesting(finished)
                }
                let group = library.burstGroup(for: photo)
                let toggle: (() -> Void)? = library.burstCollapseApplies && group != nil ? {
                    if let group { library.toggleBurst(group.id) }
                } : nil
                let compare: (() -> Void)? = (group?.count ?? 0) > 1 ? {
                    library.startBurstComparison(for: photo)
                } : nil
                Stage(photo: photo, preview: preview, cache: library.cache, active: !finished,
                      transform: library.transform(for: photo), showOverlay: showOverlay,
                      card: true, swipeHints: !finished && !transitioning && library.quickHintPhoto == photo.id,
                      displacement: displacement,
                      burstCount: group?.count ?? 0,
                      burstExpanded: group.map { library.isBurstExpanded($0.id) } ?? false,
                      onToggleBurst: toggle, onCompareBurst: compare,
                      swipe: { track($0, width: width) },
                      dragCard: { delta, ended in
                          if pendingCommit != nil {
                              dragOrigin = progress
                              finishPendingCommit()
                              progress = 0
                              dragOrigin = 0
                          }
                          guard library.canMove else { return }
                          if dragOrigin == nil { interrupt(); dragOrigin = progress }
                          progress = Self.clamp((dragOrigin ?? 0) + delta / width)
                          if ended { dragOrigin = nil; release() }
                      })
                    .opacity(finished ? 0 : 1)
                    .allowsHitTesting(!finished)
            }
            .clipped()
        }
        .task(id: next?.id) {
            guard let id = next?.id else { return }
            let loaded = await library.cache.load(id)
            guard !Task.isCancelled else { return }
            incoming = loaded
            incomingID = id
        }
        .onChange(of: library.decision, initial: true) {
            guard let decision = library.decision, pendingCommit == nil else { return }
            startCommit(direction: decision == .keep ? 1 : -1)
        }
        .onChange(of: photo.id) {
            if pendingCommit != nil {
                cancelPendingCommit()
                progress = 0
                dragOrigin = nil
                return
            }
            guard !tracking, dragOrigin == nil else { return }
            interrupt()
            dragOrigin = nil
            progress = 0
        }
        .onChange(of: library.filter) { reset() }
        .onDisappear { reset() }
    }

    private static func clamp(_ value: CGFloat) -> CGFloat { min(1, max(-1, value)) }

    private func track(_ event: NSEvent, width: CGFloat) {
        guard event.momentumPhase.isEmpty else { return }
        if pendingCommit != nil {
            // A fresh gesture takes over on the incoming photo immediately.
            tracking = true
            finishPendingCommit()
            progress = 0
        }
        guard library.canMove else {
            tracking = false
            return
        }
        if event.phase.contains(.cancelled) {
            if tracking { tracking = false; settle(to: 0) }
            return
        }
        if event.phase.contains(.ended) {
            if tracking { tracking = false; release() }
            return
        }
        let dx = event.scrollingDeltaX
        if !tracking {
            guard abs(dx) > abs(event.scrollingDeltaY), abs(dx) > 0.2 else { return }
            interrupt()
            tracking = true
        }
        // Follow the physical fingers even when natural scrolling is turned off.
        let movement = event.isDirectionInvertedFromDevice ? dx : -dx
        progress = Self.clamp(progress + movement / min(width, 540))
    }

    private func release() {
        if abs(progress) >= 0.2 {
            startCommit(direction: progress < 0 ? -1 : 1)
        } else {
            settle(to: 0)
        }
    }

    private func interrupt() {
        settling?.cancel()
        settling = nil
        tracking = false
    }

    private func reset() {
        cancelPendingCommit()
        interrupt()
        if library.selected?.id == photo.id { library.decision = nil }
        dragOrigin = nil
        outgoingProgress = 0
        progress = 0
    }

    private func cancelPendingCommit() {
        outgoingTask?.cancel()
        outgoingTask = nil
        pendingCommit = nil
        outgoingProgress = 0
    }

    /// Begin the exit animation without touching Library state; the actual
    /// selection/delete runs once the card finishes leaving, keeping the
    /// animation off the expensive UI update frame.
    private func startCommit(direction: CGFloat) {
        guard library.quick, library.canMove, pendingCommit == nil,
              let active = library.selected else {
            settle(to: 0)
            return
        }
        interrupt()
        dragOrigin = nil
        let start = progress
        progress = 0
        library.decision = nil
        pendingCommit = PendingCommit(photoID: active.id, direction: direction)
        outgoingProgress = start
        guard !reduceMotion else {
            finishPendingCommit()
            return
        }
        let duration: Double = direction < 0 ? 0.15 : 0.13
        withAnimation(.easeOut(duration: duration)) {
            outgoingProgress = direction * 1.08
        }
        outgoingTask?.cancel()
        outgoingTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(Int(duration * 1000) + 20)) }
            catch { return }
            guard !Task.isCancelled, pendingCommit != nil else { return }
            finishPendingCommit()
        }
    }

    private func finishPendingCommit() {
        guard let pending = pendingCommit else { return }
        cancelPendingCommit()
        guard library.quick, library.selected?.id == pending.photoID, library.canMove else {
            progress = 0
            return
        }
        let hasNext = next != nil
        if pending.direction < 0 {
            library.discard(animate: false)
        } else if hasNext {
            library.select(library.index + 1)
        } else {
            library.quickFinished = true
        }
        progress = 0
    }

    // Snap back below threshold; keep a takeover-capable presentation position.
    private func settle(to target: CGFloat) {
        interrupt()
        let start = progress
        guard start != target else { return }
        let duration = reduceMotion ? 0 : 0.16 * min(1, abs(target - start) + 0.35)
        settling = Task { @MainActor in
            let began = CACurrentMediaTime()
            while !Task.isCancelled && duration > 0 {
                let t = min(1, (CACurrentMediaTime() - began) / duration)
                let eased = 1 - pow(1 - t, 3)
                progress = start + (target - start) * eased
                if t >= 1 { break }
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            progress = target
            settling = nil
        }
    }
}
