import SwiftUI

struct StageZoom: Equatable {
    static let minScale: CGFloat = 1
    static let maxScale: CGFloat = 8
    static let doubleTapScale: CGFloat = 2.5

    private(set) var scale: CGFloat = 1
    private(set) var offset: CGSize = .zero

    var isZoomed: Bool { scale > Self.minScale + 0.001 }

    mutating func magnify(from start: StageZoom, anchor: CGPoint, center: CGPoint, magnification: CGFloat) {
        let target = min(Self.maxScale, max(Self.minScale, start.scale * magnification))
        guard target > Self.minScale else {
            self = StageZoom()
            return
        }
        let factor = target / start.scale
        scale = target
        offset = CGSize(
            width: factor * start.offset.width + (1 - factor) * (anchor.x - center.x),
            height: factor * start.offset.height + (1 - factor) * (anchor.y - center.y)
        )
    }

    mutating func toggle(at anchor: CGPoint, center: CGPoint) {
        if isZoomed {
            self = StageZoom()
            return
        }
        let start = self
        magnify(from: start, anchor: anchor, center: center,
                magnification: Self.doubleTapScale / start.scale)
    }

    mutating func pan(from start: CGSize, by delta: CGSize, viewport: CGSize) {
        let x = viewport.width * (scale - 0.25) / 2
        let y = viewport.height * (scale - 0.25) / 2
        offset.width = min(x, max(-x, start.width + delta.width))
        offset.height = min(y, max(-y, start.height + delta.height))
    }

    mutating func reset() {
        self = StageZoom()
    }
}

private struct PinchSession {
    let start: StageZoom
    let anchor: CGPoint
}

struct Stage: View {
    let photo: Photo
    let preview: Preview?
    let cache: PreviewCache
    let active: Bool
    let transform: PhotoTransform
    let showOverlay: Bool
    var card = false
    var swipeHints = false
    var displacement: CGFloat = 0
    var burstCount = 0
    var burstExpanded = false
    var onToggleBurst: (() -> Void)?
    var onCompareBurst: (() -> Void)?
    var swipe: ((NSEvent) -> Void)?
    var dragCard: ((CGFloat, Bool) -> Void)?
    @ViewState private var zoom = StageZoom()
    @ViewState private var dragStart: CGSize?
    @ViewState private var pinch: PinchSession?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Environment(\.displayScale) private var displayScale

    private var canvas: Color {
        colorScheme == .dark
            ? Color(red: 20/255, green: 20/255, blue: 22/255)
            : Color(red: 240/255, green: 240/255, blue: 242/255)
    }

    private func photoContent(_ image: CGImage?, width: CGFloat) -> some View {
        ZStack {
            if !card { canvas } else { Color.clear }
            if let image {
                OrientedPhoto(image: image, transform: transform)
                    .reviewAssist(image: preview?.image ?? image, transform: transform)
                    .overlay {
                        if card {
                            (displacement < 0 ? Color.red : Color.green)
                                .opacity(min(0.66, abs(displacement) * 1.15))
                        }
                    }
                    .overlay {
                        if card && swipeHints {
                            QuickSwipeHints(progress: displacement)
                        }
                    }
                    .clipShape(.rect(cornerRadius: card ? 16 : 0))
                    .scaleEffect(zoom.scale)
                    .offset(zoom.offset)
                    .accessibilityLabel(photo.name)
                    .overlay {
                        GeometryReader { bounds in
                            let gap = (width - bounds.size.width) / 2
                            let avoidCompare = burstCount > 1 && onCompareBurst != nil && gap < 88
                            HStack(alignment: .top, spacing: 6) {
                                if card && showOverlay {
                                    PhotoOverlay(name: photo.name, info: preview?.info)
                                        .allowsHitTesting(false)
                                }
                                Spacer(minLength: 0)
                                if active, let frame = preview?.image {
                                    QualityHint(photo: photo, image: frame, transform: transform, cache: cache,
                                                compact: bounds.size.width < (card ? 300 : 240))
                                        .layoutPriority(1)
                                        .padding(.top, avoidCompare ? (card ? 14 : 36) : 0)
                                }
                            }
                            .padding(card ? 16 : 20)
                        }
                    }
                    .padding(card ? 22 : 0)
            } else if preview == nil {
                ProgressView().controlSize(.small)
            } else {
                ContentUnavailableView("无法预览照片", systemImage: "photo.badge.exclamationmark",
                    description: Text("文件可能损坏，或当前系统不支持此 RAW 格式。"))
            }
        }
        .clipped()
        .overlay(alignment: .topLeading) {
            if !card, showOverlay, image != nil {
                PhotoOverlay(name: photo.name, info: preview?.info)
                    .frame(maxWidth: width * 0.52, alignment: .leading)
                    .padding(20)
                    .allowsHitTesting(false)
            }
        }
    }

    private func displayedImage(in size: CGSize) -> CGImage? {
        guard let full = preview?.image else { return cache.cached(photo.id, thumbnail: true)?.image }
        guard card, !zoom.isZoomed, let prepared = preview?.cardImage else { return full }
        let required = Int(ceil(max(size.width, size.height) * displayScale))
        // A resize can outgrow a prefetched card. Never stretch it in place of the full preview.
        return max(prepared.width, prepared.height) >= min(required, max(full.width, full.height)) ? prepared : full
    }

    var body: some View {
        GeometryReader { proxy in
            let image = displayedImage(in: proxy.size)
            let center = CGPoint(x: proxy.size.width / 2, y: proxy.size.height / 2)
            // The next photo gets a fresh transform. Keep the gesture recognizers
            // on a stable container so a new drag can interrupt the previous exit.
            ZStack {
                photoContent(image, width: proxy.size.width)
                    .rotationEffect(.degrees(12 * displacement))
                    .offset(x: displacement * proxy.size.width * 1.12,
                            y: displacement * displacement * proxy.size.height * 0.74)
                    .id(card ? photo.id : nil)
                    .transition(.identity)
            }
            .contentShape(.rect)
            .onTapGesture(count: 2) { point in
                pinch = nil
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                    zoom.toggle(at: point, center: center)
                }
            }
            .simultaneousGesture(
                MagnifyGesture(minimumScaleDelta: 0.001)
                    .onChanged { value in
                        let anchor = CGPoint(x: value.startAnchor.x * proxy.size.width,
                                             y: value.startAnchor.y * proxy.size.height)
                        let session: PinchSession
                        if let pinch {
                            session = pinch
                        } else {
                            let created = PinchSession(start: zoom, anchor: anchor)
                            pinch = created
                            session = created
                        }
                        zoom.magnify(from: session.start, anchor: session.anchor, center: center,
                                     magnification: value.magnification)
                    }
                    .onEnded { _ in
                        pinch = nil
                        if !zoom.isZoomed { zoom.reset() }
                    }
            )
            .simultaneousGesture(DragGesture(minimumDistance: 2)
                .onChanged { drag in
                    if let dragCard, !zoom.isZoomed {
                        dragCard(drag.translation.width, false)
                        return
                    }
                    let start = dragStart ?? zoom.offset
                    dragStart = start
                    zoom.pan(from: start, by: drag.translation, viewport: proxy.size)
                }
                .onEnded { drag in
                    if !zoom.isZoomed { dragCard?(drag.translation.width, true) }
                    dragStart = nil
                })
            // Keep interactive controls outside the tap/drag gesture subtree; otherwise double-click zoom swallows their clicks.
            .overlay(alignment: .topTrailing) {
                if image != nil, burstCount > 1, let onCompareBurst {
                    Button(action: onCompareBurst) {
                        Label("对比", systemImage: "rectangle.split.2x1")
                            .font(.callout.weight(.medium))
                            .padding(.horizontal, 10).padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                    .background(.regularMaterial, in: .capsule)
                    .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
                    .help("在预览页对比这组 \(burstCount) 张连拍")
                    .padding(card ? 16 : 20)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if image != nil, burstCount > 1, let onToggleBurst {
                    Button(action: onToggleBurst) {
                        HStack(spacing: 4) {
                            Image(systemName: "photo.stack")
                            Text("\(burstCount)").monospacedDigit()
                        }
                        .font(.callout.weight(.semibold))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                    .background(.regularMaterial, in: .capsule)
                    .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
                    .help(burstExpanded ? "折叠这组连拍" : "展开查看全部 \(burstCount) 张连拍")
                    .accessibilityLabel(burstExpanded ? "折叠照片组，共 \(burstCount) 张" : "展开照片组，共 \(burstCount) 张")
                    .padding(card ? 16 : 20)
                }
            }
            .background {
                if active {
                    let viewport = proxy.size
                    PhotoWheel { event, point in
                        if event.modifierFlags.contains(.command) {
                            guard event.isCommandWheelZoom else { return true }
                            let delta = event.scrollingDeltaY * 0.12
                            zoom.magnify(from: zoom, anchor: point, center: center, magnification: exp(delta))
                        } else if event.hasPreciseScrollingDeltas {
                            if !zoom.isZoomed, let swipe {
                                swipe(event)
                                return true
                            }
                            let delta = CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY)
                            zoom.pan(from: zoom.offset, by: delta, viewport: viewport)
                        } else { return false }
                        return true
                    }
                }
            }
        }
        .onChange(of: transform) { pinch = nil; zoom.reset() }
        .onChange(of: photo.id) {
            dragStart = nil
            pinch = nil
            zoom.reset()
        }
    }
}
