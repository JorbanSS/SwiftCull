import SwiftUI

/// Compact status for the active text search, shown in the window toolbar.
struct SearchResultStatus: View {
    let library: Library

    private var loading: Bool {
        library.matching || library.searchIndexing || library.semanticQueryEncoding
    }

    private var title: String {
        if library.items.isEmpty {
            return loading ? "正在搜索…" : "没有匹配"
        }
        return "找到 \(library.items.count) 张"
    }

    var body: some View {
        HStack(spacing: 5) {
            if loading {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
            }
            Text(title)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if library.semanticSearchEngaged {
                Image(systemName: "sparkles")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("已使用本机 SigLIP 2 模型按语义相关度排序")
            }
        }
        .fixedSize()
        .help(helpText)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
    }

    private var helpText: String {
        var parts = [title]
        if !library.searchSummary.isEmpty { parts.append(library.searchSummary) }
        if library.searchFallback { parts.append("无完全匹配，按相关度显示") }
        return parts.joined(separator: " · ")
    }
}
