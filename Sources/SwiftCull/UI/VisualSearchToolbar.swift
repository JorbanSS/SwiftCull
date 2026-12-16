import Foundation
import SwiftUI

/// Visual-similarity status, threshold control and close button shown in the window toolbar.
struct VisualSearchToolbar: View {
    let library: Library

    private var thresholdBinding: Binding<Double> {
        Binding(get: { Double(library.visualThreshold) },
                set: { library.setVisualThreshold(Float($0)) })
    }

    var body: some View {
        HStack(spacing: 8) {
            if library.visualSearching {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "photo.on.rectangle.angled")
                    .foregroundStyle(.secondary)
            }
            if let reference = library.visualReference {
                Text(summary(for: reference))
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 190, alignment: .leading)
            }
            Text("阈值 \(String(format: "%.2f", library.visualThreshold))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize()
            Slider(value: thresholdBinding, in: 0...1, step: 0.01)
                .frame(width: 96)
                .controlSize(.small)
                .help("只显示余弦相似度不低于该阈值的照片")
                .accessibilityLabel("视觉相似度阈值")
            Button("对比相似照片", systemImage: "rectangle.split.2x1") {
                library.startVisualComparison()
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .disabled(library.visualResults.isEmpty)
            .help("固定基准照片，在预览页依次替换对比相似照片")
            .accessibilityLabel("对比相似照片")
            Button("关闭视觉相似搜索", systemImage: "xmark.circle.fill") {
                library.clearSearch()
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("关闭视觉相似搜索")
            .accessibilityLabel("关闭视觉相似搜索")
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func summary(for reference: Photo) -> String {
        if library.visualSearching { return "正在提取「\(reference.name)」的视觉特征…" }
        if library.items.isEmpty { return "与「\(reference.name)」没有达到阈值的相似照片" }
        return "与「\(reference.name)」相似 · \(library.items.count) 张"
    }
}
