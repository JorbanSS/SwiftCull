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
    @ViewState private var tracking = false
    @ViewState private var dragOrigin: CGFloat?

    private var next: Photo? {
        guard !library.quickFinished else { return nil }
        let i = library.index + 1
        return library.items.indices.contains(i) ? library.items[i] : nil
    }

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            let finished = library.quickFinished
            let amount = finished ? 1 : min(1, abs(progress))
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
                      card: true, swipeHints: !finished && library.quickHintPhoto == photo.id, displacement: progress,
                      burstCount: group?.count ?? 0,
                      burstExpanded: group.map { library.isBurstExpanded($0.id) } ?? false,
                      onToggleBurst: toggle, onCompareBurst: compare,
                      swipe: { track($0, width: width) },
                      dragCard: { delta, ended in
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
            guard let decision = library.decision else { return }
            settle(to: decision == .keep ? 1 : -1)
        }
        .onChange(of: library.filter) { reset() }
        .onDisappear { reset() }
    }

    private static func clamp(_ value: CGFloat) -> CGFloat { min(1, max(-1, value)) }

    private func track(_ event: NSEvent, width: CGFloat) {
        guard event.momentumPhase.isEmpty, library.canMove else { return }
        if event.phase.contains(.cancelled) {
            if tracking { settle(to: 0) }
            return
        }
        if event.phase.contains(.ended) {
            if tracking { release() }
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
        settle(to: abs(progress) >= 0.2 ? (progress < 0 ? -1 : 1) : 0)
    }

    private func interrupt() {
        settling?.cancel()
        settling = nil
        tracking = false
    }

    private func reset() {
        interrupt()
        if library.selected?.id == photo.id { library.decision = nil }
        dragOrigin = nil
        progress = 0
    }

    // Keep the presentation position available so a new gesture can take over mid-flight.
    private func settle(to target: CGFloat) {
        interrupt()
        let start = progress
        let duration = reduceMotion ? 0 : 0.22 * min(1, abs(target - start) + 0.28)
        settling = Task { @MainActor in
            let began = CACurrentMediaTime()
            while !Task.isCancelled && duration > 0 {
                let t = min(1, (CACurrentMediaTime() - began) / duration)
                let eased = start == 0 ? t * t * (3 - 2 * t) : 1 - pow(1 - t, 3)
                progress = start + (target - start) * eased
                if t >= 1 { break }
                do { try await Task.sleep(for: .milliseconds(8)) } catch { return }
            }
            guard !Task.isCancelled, library.quick, library.selected?.id == photo.id else { return }
            library.decision = nil
            progress = target
            guard target != 0 else { return }
            guard library.canMove else { progress = 0; return }
            if target < 0 {
                library.discard(animate: false)
            } else if next != nil {
                library.select(library.index + 1)
            } else {
                progress = 0
                library.quickFinished = true
            }
        }
    }
}
