import SwiftUI

struct HistogramView: View {
    let histogram: Histogram?

    var body: some View {
        Canvas { context, size in
            let colors: [Color] = [.red, .green, .blue]
            for i in 1...3 {
                let x = size.width * CGFloat(i) / 4
                var line = Path()
                line.move(to: CGPoint(x: x, y: 0))
                line.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(line, with: .color(.white.opacity(0.14)), lineWidth: 0.6)
            }
            guard let histogram else { return }
            var overlap = context
            context.blendMode = .plusLighter
            for (bins, color) in zip(histogram.channels, colors) {
                var area = Path()
                area.move(to: CGPoint(x: 0, y: size.height))
                for (index, count) in bins.enumerated() {
                    let fraction = sqrt(Double(count) / Double(max(1, histogram.peak)))
                    area.addLine(to: CGPoint(x: CGFloat(index) * size.width / 255,
                                             y: size.height * (1 - fraction * 0.95)))
                }
                area.addLine(to: CGPoint(x: size.width, y: size.height))
                area.closeSubpath()
                overlap.clip(to: area)
                context.fill(area, with: .color(color.opacity(0.56)))
                context.stroke(area, with: .color(color.opacity(0.9)), lineWidth: 0.7)
            }
            overlap.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.82)))
        }
        .frame(height: 112)
        .background(Color(white: 0.09), in: .rect(cornerRadius: 9))
        .clipShape(.rect(cornerRadius: 9))
        .accessibilityLabel("预览图的红、绿、蓝通道直方图")
        .help("基于预览图采样，纵轴使用平方根刻度")
    }
}
