import SwiftUI

struct ComparisonView: View {
    let pair: ImageEncoder.Comparison
    /// Extra export controls (photo counter, watermark compare) shown on the same row as zoom controls.
    let accessory: AnyView?

    init(pair: ImageEncoder.Comparison, accessory: AnyView? = nil) {
        self.pair = pair
        self.accessory = accessory
    }

    @Environment(\.displayScale) private var displayScale
    @ViewState private var split = 0.5
    @ViewState private var zoom: CGFloat = 1
    @ViewState private var pan: CGSize = .zero
    @ViewState private var start: CGSize?
    @ViewState private var pinch: CGFloat?

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let width = CGFloat(pair.before.width), height = CGFloat(pair.before.height)
            let fit = max(0.0001, min(size.width / width, size.height / height))
            let pixel = 1 / (fit * displayScale)
            let scale = fit * zoom
            let x = split * size.width
            ZStack {
                Color(white: 0.095)
                layer(pair.before, size, scale)
                layer(pair.after, size, scale)
                    .background(Color(white: 0.095))
                    .mask(alignment: .trailing) { Rectangle().frame(width: max(0, size.width - x)) }
                Color.clear.contentShape(.rect)
                    .gesture(DragGesture().onChanged { drag in
                        let base = start ?? pan
                        start = base
                        let dx = max(0, (width * scale - size.width) / 2)
                        let dy = max(0, (height * scale - size.height) / 2)
                        pan = CGSize(width: min(dx, max(-dx, base.width + drag.translation.width)),
                                     height: min(dy, max(-dy, base.height + drag.translation.height)))
                    }.onEnded { _ in start = nil })
                    .onTapGesture(count: 2) { zoom = zoom == 1 ? max(2, pixel) : 1; pan = .zero }
                HStack {
                    Text("原图").padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.black.opacity(0.68), in: .capsule)
                    Spacer()
                    Text("导出效果").padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.black.opacity(0.68), in: .capsule)
                }
                .font(.callout.bold()).foregroundStyle(.white)
                .padding(16).frame(maxHeight: .infinity, alignment: .top).allowsHitTesting(false)
                ZStack {
                    Rectangle().fill(.white).frame(width: 1.5).shadow(radius: 2)
                    Image(systemName: "chevron.left.chevron.right").font(.caption.bold())
                        .foregroundStyle(.black).frame(width: 32, height: 32)
                        .background(.white, in: .circle).shadow(radius: 3)
                }
                .frame(width: 36).contentShape(.rect).position(x: x, y: size.height / 2)
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("comparison"))
                    .onChanged { split = min(1, max(0, $0.location.x / max(1, size.width))) })
                .accessibilityLabel("对比分界线")
                .accessibilityAdjustableAction { split = min(1, max(0, split + ($0 == .increment ? 0.05 : -0.05))) }
                HStack(alignment: .center, spacing: 10) {
                    GlassBarSurface {
                        GlassBarTextButton(title: "适应") { zoom = 1; pan = .zero }
                        GlassBarTextButton(title: "1:1") { zoom = pixel; pan = .zero }
                        GlassBarDivider()
                        GlassBarIconButton(title: "缩小", systemImage: "minus", help: "缩小") {
                            zoom = max(min(1, pixel), zoom / 1.5)
                            pan = .zero
                        }
                        Text("\(Int((scale * displayScale * 100).rounded()))%")
                            .font(.callout.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                            .frame(minWidth: 46, minHeight: 32)
                            .fixedSize()
                        GlassBarIconButton(title: "放大", systemImage: "plus", help: "放大") {
                            zoom = min(max(8, pixel * 4), zoom * 1.5)
                        }
                    }
                    if let accessory { accessory }
                }
                .fixedSize(horizontal: true, vertical: false)
                .padding(12).frame(maxHeight: .infinity, alignment: .bottom)
            }
            .coordinateSpace(name: "comparison")
            .simultaneousGesture(MagnifyGesture().onChanged { value in
                let base = pinch ?? zoom
                pinch = base
                zoom = min(max(8, pixel * 4), max(min(1, pixel), base * value.magnification))
                if zoom < base { pan = .zero }
            }.onEnded { _ in pinch = nil })
            .clipped()
        }
    }

    private func layer(_ image: CGImage, _ size: CGSize, _ scale: CGFloat) -> some View {
        Image(decorative: image, scale: 1).resizable()
            .frame(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
            .offset(pan)
            .frame(width: size.width, height: size.height)
            .clipped()
    }
}
