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
    let deletion: Int
    let showOverlay: Bool
    @ViewState private var zoom = StageZoom()
    @ViewState private var pinch: PinchSession?
    @ViewState private var last: CGImage?
    @ViewState private var outgoing: CGImage?
    @ViewState private var outgoingID = 0
    @Environment(\.colorScheme) private var colorScheme

    private var canvas: Color {
        colorScheme == .dark
            ? Color(red: 20/255, green: 20/255, blue: 22/255)
            : Color(red: 240/255, green: 240/255, blue: 242/255)
    }

    var body: some View {
        GeometryReader { proxy in
            let image = preview?.image ?? cache.cached(photo.id, thumbnail: true)?.image
            let center = CGPoint(x: proxy.size.width / 2, y: proxy.size.height / 2)
            ZStack {
                canvas
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                        .scaleEffect(zoom.scale)
                        .offset(zoom.offset)
                        .accessibilityLabel(photo.name)
                } else if preview == nil {
                    ProgressView().controlSize(.small)
                } else {
                    ContentUnavailableView("无法预览照片", systemImage: "photo.badge.exclamationmark",
                        description: Text("文件可能损坏，或当前系统不支持此 RAW 格式。"))
                }
                if let outgoing {
                    let version = outgoingID
                    Image(decorative: outgoing, scale: 1).resizable().scaledToFit()
                        .keyframeAnimator(initialValue: 1.0, repeating: false) { view, value in
                            view.scaleEffect(0.86 + 0.14 * value).opacity(value)
                        } keyframes: { _ in
                            CubicKeyframe(0, duration: 0.17)
                        }
                        .task {
                            try? await Task.sleep(for: .milliseconds(190))
                            if !Task.isCancelled, version == outgoingID { self.outgoing = nil }
                        }
                        .id(version)
                }
            }
            .clipped()
            .overlay(alignment: .topLeading) {
                if showOverlay, image != nil {
                    PhotoOverlay(name: photo.name, info: preview?.info)
                        .padding(20)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(.rect)
            .onTapGesture(count: 2) { point in
                pinch = nil
                withAnimation(.easeInOut(duration: 0.18)) {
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
            .help("触控板捏合缩放，双击放大或还原")
        }
        .onChange(of: deletion) {
            outgoing = last
            outgoingID = deletion
        }
        .onChange(of: photo.id) {
            pinch = nil
            zoom.reset()
        }
        .onChange(of: preview?.image, initial: true) { last = preview?.image }
    }
}
