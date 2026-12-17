import SwiftUI

struct Controls: View {
    let library: Library
    @AppStorage("gridColumns") private var columns = 6
    var grid: Bool = true
    var gridWidth: CGFloat = 0

    var body: some View {
        VStack(spacing: 5) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    selection
                    editing
                    Spacer(minLength: 0)
                    rawCleanup
                    FilterPanel(library: library)
                }
                VStack(spacing: 6) {
                    if library.selecting { selection }
                    ViewThatFits(in: .horizontal) {
                        HStack { editing; Spacer(); rawCleanup; FilterPanel(library: library) }
                        VStack(spacing: 4) { editing; rawCleanup; FilterPanel(library: library) }
                    }
                }
            }
            if library.searchActive && !library.visualSearchActive && !library.items.isEmpty { searchSummary }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private var searchSummary: some View {
        HStack(spacing: 6) {
            if library.searchIndexing || library.semanticQueryEncoding {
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

    @ViewBuilder
    private var selection: some View {
        if library.selecting {
            HStack {
                Button("取消", action: library.endSelection)
                Button("全选") { library.beginSelection(all: true) }
                Button("添加地址…", systemImage: "mappin.and.ellipse") {
                    library.requestAddress(for: library.addressTargets)
                }.disabled(library.marked.isEmpty)
                Text("\(library.marked.count) 张").foregroundStyle(.secondary).lineLimit(1)
            }.buttonStyle(.bordered).controlSize(.small)
        }
    }

    private var labelMenu: some View {
        let current = library.selected.flatMap { library.labels[$0.id] }
        let targets = library.labelTargets
        return Menu {
            ForEach(PhotoColorLabel.allCases, id: \.self) { label in
                Button {
                    library.setLabel(label, for: targets)
                } label: {
                    let shortcut = label.shortcutKey.map { "（\($0)）" } ?? ""
                    Label(label.title + shortcut, systemImage: current == label ? "checkmark.circle.fill" : "circle.fill")
                }
            }
            Divider()
            Button("无标签") { library.setLabel(nil, for: targets) }
                .disabled(current == nil)
        } label: {
            Label("颜色标签", systemImage: current == nil ? "circle.dashed" : "circle.fill")
                .foregroundStyle(current?.swatch ?? Color.secondary)
        }
        .disabled(targets.isEmpty || library.moving || library.addressWriting || library.importing || library.exporting)
        .help("设置颜色标签，按通用 xmp:Label 写入同名 XMP 侧车")
    }

    private var flagMenu: some View {
        let current = library.selected.flatMap { library.flags[$0.id] }
        let targets = library.flagTargets
        return Menu {
            Button("标为选取（P）") { library.setFlag(.picked, for: targets) }
            Button("标为排除（X）") { library.setFlag(.rejected, for: targets) }
            Divider()
            Button("取消旗标（U）") { library.setFlag(.unflagged, for: targets) }
                .disabled(current == nil)
        } label: {
            Label("旗标", systemImage: current == .picked ? "flag.fill"
                  : (current == .rejected ? "flag.slash.fill" : "flag"))
                .foregroundStyle(current == .picked ? Color.green : (current == .rejected ? Color.red : Color.secondary))
        }
        .disabled(targets.isEmpty || library.moving || library.addressWriting || library.importing || library.exporting)
        .help("设置 Lightroom 兼容旗标（xmpDM:pick）")
    }

    private var rawCleanup: some View {
        let selected = library.selected
        let filtered = library.filteredRAWTargets
        let marked = library.markedRAWTargets
        let one = library.lowStarRAWTargets(1)
        let two = library.lowStarRAWTargets(2)
        return Menu {
            Button("仅清理当前照片的 RAW") {
                if let selected { library.cleanupRAW([selected]) }
            }.disabled(selected?.raw == nil || (library.visualSearchActive && !library.photos.contains { $0.id == selected?.id }))
            if library.selecting {
                Button("清理所选中的 RAW（\(marked.count) 张）") { library.cleanupRAW(marked) }
                    .disabled(marked.isEmpty)
            }
            Button("清理筛选结果中的 RAW（\(filtered.count) 张）") { library.cleanupRAW(filtered) }
                .disabled(filtered.isEmpty)
            Divider()
            Button("清理一星照片的 RAW（\(one.count) 张）") { library.cleanupRAW(one) }
                .disabled(one.isEmpty)
            Button("清理两星照片的 RAW（\(two.count) 张）") { library.cleanupRAW(two) }
                .disabled(two.isEmpty)
        } label: {
            Label("仅清理 RAW", systemImage: "trash.slash")
        }
        .controlSize(.small)
        .help("把配对照片中的 RAW 移入回收站，保留 JPEG")
        .disabled(!library.canCleanupRAW)
    }

    @ViewBuilder
    private var editing: some View {
        if grid {
            let maximum = GridLayout(width: gridWidth, requested: 16).columns
            let visible = min(maximum, max(1, columns))
            HStack(spacing: 8) {
                Stepper("每行 \(visible) 张", value: Binding(get: { visible }, set: { columns = $0 }), in: 1...maximum)
                    .monospacedDigit().fixedSize().controlSize(.small).help("调整每行照片数量，窄窗口会自动减少列数")
                if let group = library.burstGroup(for: library.selected), library.burstCollapseApplies {
                    Button(library.isBurstExpanded(group.id) ? "折叠连拍" : "展开连拍（\(group.count) 张）",
                           systemImage: "photo.stack") {
                        library.toggleBurst(group.id)
                    }
                    .controlSize(.small)
                    .help(library.isBurstExpanded(group.id) ? "折叠这组连拍" : "展开查看全部 \(group.count) 张连拍")
                }
                labelMenu
                flagMenu
            }
            .controlSize(.small)
        } else {
            let stars = library.selected.flatMap { library.pending[$0.id] ?? library.ratings[$0.id] } ?? 0
            HStack(spacing: 6) {
                Button("顺时针旋转", systemImage: "rotate.right") { library.transformCurrent(.rotate) }
                    .help("顺时针旋转 90°")
                Button("水平翻转", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") {
                    library.transformCurrent(.horizontal)
                }.help("水平翻转")
                Button("竖直翻转", systemImage: "arrow.up.and.down.righttriangle.up.righttriangle.down") {
                    library.transformCurrent(.vertical)
                }.help("竖直翻转")
                Divider().frame(height: 18)
                StarRating(stars: stars) { library.rate(stars == $0 ? 0 : $0) }
                    .help("给当前照片评星，再点同一颗星清零")
                Divider().frame(height: 18)
                labelMenu
                flagMenu
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.bordered)
            .disabled(!library.canRate)
            .fixedSize()
        }
    }
}
