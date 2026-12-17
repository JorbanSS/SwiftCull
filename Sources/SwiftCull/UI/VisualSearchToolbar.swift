import Foundation
import SwiftUI

/// Visual-similarity status, threshold control and close button shown in the window toolbar.
struct VisualSearchToolbar: View {
    let library: Library

    private var thresholdBinding: Binding<Double> {
        Binding(get: { VisualSimilarity.position(forThreshold: library.visualThreshold) },
                set: { library.setVisualThreshold(VisualSimilarity.threshold(atPosition: $0)) })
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
            Slider(value: Binding(get: { thresholdBinding.wrappedValue }, set: { value in
                thresholdBinding.wrappedValue = (value * 100).rounded() / 100
            }), in: 0...1)
                .frame(width: 110)
                .controlSize(.small)
                .help("只显示余弦相似度不低于该阈值的照片（对数刻度，最低 \(String(format: "%.2f", VisualSimilarity.minimumThreshold))）")
                .accessibilityLabel("视觉相似度阈值")
            Button("取消") {
                library.clearSearch()
            }
            .help("关闭视觉相似搜索")
            .accessibilityLabel("取消视觉相似搜索")
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func summary(for reference: Photo) -> String {
        if library.visualSearching { return "正在提取「\(reference.name)」的视觉特征…" }
        if library.items.isEmpty { return "与「\(reference.name)」没有达到阈值的相似照片" }
        return "与「\(reference.name)」相似 · \(library.items.count) 张"
    }
}
