import SwiftUI

struct QuickStage: View {
    let library: Library
    let photo: Photo
    let preview: Preview?
    let showOverlay: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @ViewState private var progress: CGFloat = 0
    @ViewState private var incoming: Preview?
    @ViewState private var incomingID: URL?
    @ViewState private var pendingCommit: PendingCommit?
    @ViewState private var gesture: Swipe?

    private struct Swipe {
        enum Input { case mouse, trackpad }
        let input: Input
        let photoID: URL
        var cancelled = false
    }

    private struct PendingCommit: Equatable {
        let id = UUID()
        let photoID: URL
        let decision: Library.Decision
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
            let amount = finished ? 1 : min(1, abs(progress))
            let currentPreview = preview
                ?? (incomingID == photo.id ? incoming : library.cache.cached(photo.id))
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
                        .id(next.id)
                        .transition(.identity)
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
                Stage(photo: photo, preview: currentPreview, cache: library.cache, active: !finished,
                      transform: library.transform(for: photo), showOverlay: showOverlay,
                      card: true, swipeHints: !finished && library.quickHintPhoto == photo.id,
                      displacement: progress,
                      burstCount: group?.count ?? 0,
                      burstExpanded: group.map { library.isBurstExpanded($0.id) } ?? false,
                      onToggleBurst: toggle, onCompareBurst: compare,
                      swipe: { track($0, width: width) },
                      dragCard: { delta, ended in
                          if gesture == nil {
                              guard !ended, beginGesture(.mouse) else { return }
                          }
                          guard gesture?.input == .mouse else { return }
                          if gesture?.cancelled == false { progress = Self.clamp(delta / width) }
                          if ended { release() }
                      })
                    .overlay(alignment: .bottomLeading) {
                        if !finished, progress == 0, !library.inBin, let image = currentPreview?.image {
                            PortraitStrip(library: library, photo: photo, image: image)
                                .id(photo.id)
                                .frame(maxWidth: max(52, width - (toggle == nil ? 40 : 126)), alignment: .leading)
                                .padding(16)
                        }
                    }
                    .opacity(finished ? 0 : 1)
                    .allowsHitTesting(!finished)
            }
            .clipped()
        }
        .onGeometryChange(for: Int.self) { [displayScale] proxy in
            Int(ceil(max(proxy.size.width, proxy.size.height) * displayScale))
        } action: { pixels in
            library.cache.cardPixelLimit = max(1024, pixels)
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
            if let pendingCommit { finish(pendingCommit) }
            startCommit(decision)
        }
        .onChange(of: photo.id) {
            if let target = pendingCommit?.photoID ?? gesture?.photoID, target != photo.id { cancelMotion() }
        }
        .onChange(of: library.filter) { cancelMotion() }
        .onDisappear {
            cancelMotion()
            gesture = nil
        }
    }

    private static func clamp(_ value: CGFloat) -> CGFloat { min(1, max(-1, value)) }

    private func beginGesture(_ input: Swipe.Input) -> Bool {
        if let pendingCommit { finish(pendingCommit) }
        guard library.quick, library.canMove, let active = library.selected else { return false }
        gesture = Swipe(input: input, photoID: active.id)
        return true
    }

    private func track(_ event: NSEvent, width: CGFloat) {
        guard event.momentumPhase.isEmpty, gesture?.input != .mouse else { return }
        if event.phase.contains(.cancelled) {
            if gesture?.cancelled == false { snapBack() }
            gesture = nil
            return
        }
        if event.phase.contains(.ended) {
            release()
            return
        }
        if event.phase.contains(.began), gesture != nil {
            gesture = nil
            progress = 0
        }
        let dx = event.scrollingDeltaX
        if gesture == nil {
            guard abs(dx) > abs(event.scrollingDeltaY), abs(dx) > 0.2, beginGesture(.trackpad) else { return }
        }
        guard gesture?.cancelled == false else { return }
        // Follow the physical fingers even when natural scrolling is turned off.
        let movement = event.isDirectionInvertedFromDevice ? dx : -dx
        progress = Self.clamp(progress + movement / min(width, 540))
    }

    private func release() {
        guard let swipe = gesture else { return }
        gesture = nil
        guard !swipe.cancelled else { return }
        guard swipe.photoID == library.selected?.id, abs(progress) >= 0.2 else {
            snapBack()
            return
        }
        startCommit(progress < 0 ? .discard : .keep)
    }

    private func snapBack() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.1)) { progress = 0 }
    }

    private func cancelMotion() {
        pendingCommit = nil
        // Consume the rest of this gesture without retargeting it to a new selection.
        gesture?.cancelled = true
        if library.selected?.id == photo.id { library.decision = nil }
        progress = 0
    }

    private func startCommit(_ decision: Library.Decision) {
        guard library.quick, library.canMove, let active = library.selected else {
            snapBack()
            return
        }
        gesture?.cancelled = true
        library.decision = nil
        let commit = PendingCommit(photoID: active.id, decision: decision)
        pendingCommit = commit
        guard !reduceMotion else { finish(commit); return }

        // Continue the same displacement used by the drag, without swapping cards at release.
        let duration = 0.14 * max(0.4, 1 - abs(progress))
        withAnimation(.easeOut(duration: duration), completionCriteria: .removed) {
            progress = decision == .discard ? -1.08 : 1.08
        } completion: {
            finish(commit)
        }
    }

    private func finish(_ commit: PendingCommit) {
        guard pendingCommit == commit else { return }
        pendingCommit = nil
        progress = 0
        library.commitQuickDecision(commit.decision, for: commit.photoID)
    }
}
