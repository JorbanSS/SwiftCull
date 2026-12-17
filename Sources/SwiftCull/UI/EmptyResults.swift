import SwiftUI

struct EmptyResults: View {
    let library: Library

    private var loading: Bool {
        library.matching || (library.searchActive && (library.searchIndexing || library.visualSearching || library.semanticQueryEncoding))
    }

    var body: some View {
        VStack(spacing: 10) {
            if loading {
                ProgressView().controlSize(.small)
                Text(library.visualSearchActive ? "正在查找视觉相似照片…" : "正在分析照片…")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Text(library.visualSearchActive
                     ? "没有找到视觉相似的照片"
                     : (library.searchActive ? "没有找到照片" : "没有符合条件的照片"))
                    .font(.headline)
                if library.searchActive && !library.searchIndexing && !library.visualSearching {
                    if library.visualSearchActive {
                        Text("本机索引中的 SigLIP 2 向量尚未覆盖全部照片时，可等待后台索引完成后再试。")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        Text(library.semantic.isReady
                             ? "试试「穿红衣服在雨中撑伞的人」或「去年秋天 厦门 海边」这样的描述。"
                             : "试试「去年秋天 厦门 海边」或「五星 日落」这样的描述。")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            HStack(spacing: 10) {
                if library.searchActive {
                    Button("清除搜索") { library.clearSearch() }
                }
                if library.filter.active {
                    Button("清除筛选") { library.filter = PhotoFilter() }
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
