import SwiftUI

struct Stage: View {
    let photo: Photo
    let preview: Preview?
    let cache: PreviewCache
    let deletion: Int
    @ViewState private var zoom = false
    @ViewState private var anchor: UnitPoint = .center
    @ViewState private var last: CGImage?
    @ViewState private var outgoing: CGImage?
    @ViewState private var outgoingID = 0

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color(red: 20/255, green: 20/255, blue: 22/255)
                if let image = preview?.image ?? cache.cached(photo.id, thumbnail: true)?.image {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                        .scaleEffect(zoom ? 2.5 : 1, anchor: anchor)
                        .accessibilityLabel(photo.name)
                } else if preview == nil {
                    ProgressView().controlSize(.small).colorScheme(.dark)
                } else {
                    ContentUnavailableView("无法预览照片", systemImage: "photo.badge.exclamationmark",
                        description: Text("文件可能损坏，或当前系统不支持此 RAW 格式。"))
                        .colorScheme(.dark)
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
            .contentShape(.rect)
            .onTapGesture(count: 2) { point in
                anchor = UnitPoint(x: point.x / max(1, proxy.size.width), y: point.y / max(1, proxy.size.height))
                zoom.toggle()
            }
            .help("双击放大或还原")
        }
        .onChange(of: deletion) {
            outgoing = last
            outgoingID = deletion
        }
        .onChange(of: photo.id) { zoom = false }
        .onChange(of: preview?.image, initial: true) { last = preview?.image }
    }
}
