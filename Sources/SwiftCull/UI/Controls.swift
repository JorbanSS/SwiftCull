import SwiftUI

/// Folder-level processing and multi-selection controls above the bottom strip.
struct Controls: View {
    let library: Library
    @AppStorage("gridColumns") private var columns = 6
    var grid: Bool = true
    var gridWidth: CGFloat = 0

    var body: some View {
        VStack(spacing: 5) {
            if gridWidth > 0 && gridWidth < 610 {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        selection
                        Spacer(minLength: 0)
                        if grid { folderTools }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        selection
                        if grid { folderTools }
                    }
                }
                HStack {
                    FilterPanel(library: library)
                    Spacer(minLength: 0)
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        selection
                        if grid { folderTools }
                        Spacer(minLength: 0)
                        FilterPanel(library: library)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            selection
                            if grid { folderTools }
                            Spacer(minLength: 0)
                        }
                        HStack {
                            FilterPanel(library: library)
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
            if library.searchActive && !library.visualSearchActive && !library.items.isEmpty { searchSummary }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    @ViewBuilder
    private var selection: some View {
        if library.selecting {
            let targets = library.collectionActionTargets
            HStack(spacing: 6) {
                Button("取消", action: library.endSelection)
                Button("全选") { library.beginSelection(all: true) }.disabled(!library.canSelectAll)
                if !library.inBin {
                    Button("添加地址…", systemImage: "mappin.and.ellipse") {
                        library.requestAddress(for: library.addressTargets)
                    }.disabled(library.marked.isEmpty)
                    Button("匹配轨迹…", systemImage: "map") {
                        library.chooseGPXFiles()
                    }.disabled(library.marked.isEmpty)
                    collectionMenu(targets)
                    if library.isCollectionSource {
                        Button("从收藏夹移除", systemImage: "minus.circle") {
                            library.removeSelectionFromCollection()
                        }
                        .disabled(targets.isEmpty || library.exclusiveMove || library.importing || library.exporting)
                        Button("移入回收站", systemImage: "trash", role: .destructive) {
                            library.discardActionTargets()
                        }
                        .disabled(targets.isEmpty || !targets.allSatisfy(library.canDiscard))
                    }
                }
                Text("\(library.marked.count) 张").foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        } else if !library.items.isEmpty {
            let targets = library.collectionActionTargets
            HStack(spacing: 6) {
                Button("多选", systemImage: "checklist") {
                    library.beginSelection()
                }
                .controlSize(.small)
                .help("进入多选模式，选择照片后顶部编辑操作会应用到全部所选照片")
                if !library.inBin {
                    collectionMenu(targets)
                    if library.isCollectionSource {
                        Button("从收藏夹移除", systemImage: "minus.circle") {
                            library.removeSelectionFromCollection()
                        }
                        .controlSize(.small)
                        .disabled(targets.isEmpty || library.exclusiveMove || library.importing || library.exporting)
                        .help("仅移除收藏夹引用，保留原片（⌫）")
                        Button("移入回收站", systemImage: "trash", role: .destructive) {
                            library.discardActionTargets()
                        }
                        .controlSize(.small)
                        .disabled(targets.isEmpty || !targets.allSatisfy(library.canDiscard))
                        .help("在图库中隐藏所选照片，原片保留在原文件夹中")
                    }
                }
            }
        }
    }

    private func collectionMenu(_ targets: [Photo]) -> some View {
        Menu("添加到收藏夹", systemImage: "folder.badge.plus") {
            ForEach(library.collections) { collection in
                Button(collection.name) {
                    library.addToCollection(collection.id, photos: targets)
                }
            }
            if !library.collections.isEmpty { Divider() }
            Button("新建收藏夹…") {
                library.requestNewCollection(adding: targets)
            }
        }
        .controlSize(.small)
        .disabled(targets.isEmpty || library.exclusiveMove || library.importing || library.exporting)
        .help("将所选照片添加到收藏夹")
    }

    @ViewBuilder
    private var folderTools: some View {
        HStack(spacing: 8) {
            columnPicker
            if let group = library.burstGroup(for: library.selected), library.burstCollapseApplies {
                Button(library.isBurstExpanded(group.id) ? "折叠连拍" : "展开连拍（\(group.count) 张）",
                       systemImage: "photo.stack") {
                    library.toggleBurst(group.id)
                }
                .controlSize(.small)
                .help(library.isBurstExpanded(group.id) ? "折叠这组连拍" : "展开查看全部 \(group.count) 张连拍")
            }
            if !library.inBin, !library.items.isEmpty {
                Button("匹配轨迹…", systemImage: "map") {
                    library.chooseGPXFiles()
                }
                .controlSize(.small)
                .help("为当前筛选或目录结果匹配 GPX 或 CSV 轨迹")
                .disabled(library.busy || library.importing)
            }
        }
        .controlSize(.small)
    }

    private var columnPicker: some View {
        let maximum = GridLayout(width: gridWidth, requested: 16).columns
        let visible = min(maximum, max(1, columns))
        return Stepper("每行 \(visible) 张", value: Binding(get: { visible }, set: { columns = $0 }), in: 1...maximum)
            .monospacedDigit().fixedSize().controlSize(.small).help("调整每行照片数量，窄窗口会自动减少列数")
    }

    private var searchSummary: some View {
        HStack(spacing: 6) {
            if library.matching || library.searchIndexing || library.semanticQueryEncoding {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "magnifyingglass")
            }
            Text(library.items.isEmpty ? "没有匹配的照片" : "找到 \(library.items.count) 张照片")
                .fontWeight(.medium)
            if library.semanticSearchEngaged {
                Label("AI 语义", systemImage: "sparkles")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help("已使用本机 SigLIP 2 模型按语义相关度排序")
            }
            if !library.searchSummary.isEmpty {
                Text("·").foregroundStyle(.tertiary)
                Text(library.searchSummary).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.tail)
            }
            if library.searchFallback {
                Text("· 无完全匹配，按相关度显示").foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 6)
            Button("清除搜索", systemImage: "xmark.circle.fill") { library.clearSearch() }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help("清除搜索")
                .accessibilityLabel("清除搜索")
        }
        .font(.callout)
        .lineLimit(1)
    }

}
