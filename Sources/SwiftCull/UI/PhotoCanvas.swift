import SwiftUI

/// The preview and export pages share selection, zoom, comparison and the virtualized grid.
struct PhotoCanvas: View {
    let library: Library
    let frame: Preview?
    @AppStorage("showOverlay") private var showOverlay = true

    var body: some View {
        if library.comparing {
            CompareStage(library: library, showOverlay: showOverlay)
        } else if library.items.isEmpty {
            emptyResults
        } else if library.grid {
            Filmstrip(library: library, grid: true)
        } else if let photo = library.selected {
            if library.quick {
                QuickStage(library: library, photo: photo, preview: frame, showOverlay: showOverlay)
                    .id(photo.id)
            } else {
                stage(photo, frame: frame)
            }
        }
    }

    private func stage(_ photo: Photo, frame: Preview?) -> some View {
        let group = library.burstGroup(for: photo)
        let toggle: (() -> Void)? = library.burstCollapseApplies && group != nil ? {
            if let group { library.toggleBurst(group.id) }
        } : nil
        let compare: (() -> Void)? = (group?.count ?? 0) > 1 ? {
            library.startBurstComparison(for: photo)
        } : nil
        return Stage(photo: photo, preview: frame, cache: library.cache, active: !library.grid,
                     transform: library.transform(for: photo), showOverlay: showOverlay,
                     burstCount: group?.count ?? 0,
                     burstExpanded: group.map { library.isBurstExpanded($0.id) } ?? false,
                     onToggleBurst: toggle, onCompareBurst: compare)
    }

    private var emptyResults: some View {
        VStack(spacing: 10) {
            if library.searchActive && (library.searchIndexing || library.visualSearching) {
                ProgressView().controlSize(.small)
                Text(library.visualSearchActive ? "正在查找视觉相似照片…" : "正在分析照片…")
                    .font(.callout).foregroundStyle(.secondary)
            }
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
            HStack(spacing: 10) {
                if library.searchActive {
                    Button("清除搜索") { library.clearSearch() }
                }
                if library.filter.active {
                    Button("清除筛选") { library.filter = PhotoFilter() }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
