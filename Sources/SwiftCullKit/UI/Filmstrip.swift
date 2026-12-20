import SwiftUI

struct Filmstrip: View {
    let library: Library
    let grid: Bool
    var inspectorWidth: CGFloat = 0
    var folderWidth: CGFloat = 0

    var body: some View {
        ThumbnailViewport(items: library.items, index: library.index, grid: grid,
                          inspectorWidth: inspectorWidth, folderWidth: folderWidth) { item, index, side, resizing in
            let group = library.burstGroup(for: item)
            let toggleID = library.burstCollapseApplies ? group?.id : nil
            FilmstripCell(
                library: library,
                item: item,
                index: index,
                transform: library.transform(for: item),
                selected: index == library.index,
                selecting: library.selecting,
                marked: library.marked.contains(item.id),
                rating: library.pending[item.id] ?? library.ratings[item.id] ?? 0,
                burstCount: library.burstBadge(for: item) ?? 0,
                burstGroupID: toggleID,
                burstExpanded: group.map { library.isBurstExpanded($0.id) } ?? false,
                colorLabel: library.labels[item.id],
                flag: library.flags[item.id],
                similarity: library.visualSearchActive ? library.visualScores[item.id] : nil,
                side: side,
                resizing: resizing,
                grid: grid
            )
            .equatable()
        }
    }
}

private struct FilmstripCell: View, Equatable {
    let library: Library
    let item: Photo
    let index: Int
    let transform: PhotoTransform
    let selected: Bool
    let selecting: Bool
    let marked: Bool
    let rating: Int
    let burstCount: Int
    let burstGroupID: URL?
    let burstExpanded: Bool
    let colorLabel: PhotoColorLabel?
    let flag: PhotoFlag?
    let similarity: Float?
    let side: CGFloat
    let resizing: Bool
    let grid: Bool
    @ViewState private var lastClick: (id: URL, time: TimeInterval)?

    nonisolated static func == (lhs: FilmstripCell, rhs: FilmstripCell) -> Bool {
        lhs.library === rhs.library && lhs.item == rhs.item && lhs.index == rhs.index
            && lhs.transform == rhs.transform && lhs.selected == rhs.selected
            && lhs.selecting == rhs.selecting && lhs.marked == rhs.marked
            && lhs.rating == rhs.rating && lhs.burstCount == rhs.burstCount
            && lhs.burstGroupID == rhs.burstGroupID && lhs.burstExpanded == rhs.burstExpanded
            && lhs.colorLabel == rhs.colorLabel && lhs.flag == rhs.flag
            && lhs.similarity == rhs.similarity && lhs.side == rhs.side
            && lhs.resizing == rhs.resizing && lhs.grid == rhs.grid
    }

    @ViewBuilder
    var body: some View {
        let i = index
        let tile = Thumbnail(photo: item, transform: transform, selected: selected,
                      cache: library.cache, index: i, selecting: selecting,
                      marked: marked,
                      rating: rating, grid: grid,
                      burstCount: burstCount,
                      burstExpanded: burstExpanded,
                      onToggleBurst: burstGroupID.map { groupID in
                          { library.toggleBurst(groupID) }
                      },
                      colorLabel: colorLabel,
                      flag: flag,
                      similarity: similarity) {
                let flags = NSEvent.modifierFlags
                let plain = grid && flags.intersection([.command, .shift, .option, .control]).isEmpty
                let now = ProcessInfo.processInfo.systemUptime
                if plain, let previous = lastClick, previous.id == item.id,
                   now - previous.time <= NSEvent.doubleClickInterval {
                    lastClick = nil
                    library.select(i)
                    library.grid = false
                } else {
                    lastClick = plain ? (item.id, now) : nil
                    if library.comparing { library.exitComparison() }
                    library.pick(i, modifiers: flags)
                }
            }
        if resizing {
            tile.label(image: library.cache.cached(item.id, thumbnail: true)?.image)
                .frame(width: side, height: side)
        } else {
            tile.frame(width: side, height: side)
            .draggable(PhotoDragPayload(paths: library.dragPaths(for: item)))
            .contextMenu {
                photoMenu(item)
            }
        }
    }

    private func share(_ item: Photo) {
        Task { @MainActor in
            let files = await library.materialize([item])
            guard !files.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(80))
            if !ShareService.shared.present(files) {
                library.issue = "无法打开分享面板。"
            }
        }
    }

    private func revealInFinder(_ item: Photo) {
        Task { @MainActor in
            let files = await library.materialize([item])
            guard !files.isEmpty else { return }
            NSWorkspace.shared.activateFileViewerSelecting(files)
        }
    }

    @ViewBuilder
    private func photoMenu(_ item: Photo) -> some View {
        let group = library.burstGroup(for: item)
        let hasCompare = !library.inBin || (group?.count ?? 0) >= 2
        if case .people(.individual(let id)) = library.currentSource {
            Button("从此相册移除这张照片", systemImage: "minus.circle") {
                library.people.edit(.remove(id, photo: item.id), in: library)
            }
            Divider()
        }
        Button("复制", systemImage: "doc.on.doc") {
            library.copy(library.contextTargets(for: item))
        }
        .keyboardShortcut("c")
        Button("分享", systemImage: "square.and.arrow.up") { share(item) }
        Divider()
        Button("在访达中显示", systemImage: "folder") {
            revealInFinder(item)
        }
        Button("设为桌面壁纸", systemImage: "desktopcomputer") {
            setDesktopWallpaper(item)
        }
        EditorMenu(photo: item, library: library)
        if !library.inBin {
            collectionMenu(item)
        }
        if hasCompare {
            Divider()
            if !library.inBin {
                Button("查找视觉相似照片", systemImage: "photo.on.rectangle.angled") {
                    library.findVisuallySimilar(to: item)
                }
                if library.visualSearchActive {
                    Button("对比相似照片（固定基准）", systemImage: "rectangle.split.2x1") {
                        library.startVisualComparison(pinned: item)
                    }
                }
                if library.selecting, library.marked.count >= 2 {
                    Button("对比所选照片（\(library.marked.count) 张）", systemImage: "rectangle.split.2x1") {
                        library.startMarkedComparison()
                    }
                }
            }
            if let group, group.count >= 2 {
                Button("对比这组连拍（\(group.count) 张）", systemImage: "rectangle.split.2x1") {
                    library.startBurstComparison(for: item)
                }
                if library.burstCollapseApplies {
                    Button(library.isBurstExpanded(group.id) ? "折叠连拍组（\(group.count) 张）"
                                                             : "展开连拍组（\(group.count) 张）",
                           systemImage: "photo.stack") {
                        library.toggleBurst(group.id)
                    }
                }
            }
        }
        if !library.inBin {
            Divider()
            Menu("旗标", systemImage: library.flags[item.id] == .picked ? "flag.fill"
                 : (library.flags[item.id] == .rejected ? "flag.slash.fill" : "flag")) {
                Button("标为选取", systemImage: "flag.fill") { library.setFlag(.picked, for: [item]) }
                    .keyboardShortcut("p", modifiers: [])
                Button("标为排除", systemImage: "flag.slash.fill") { library.setFlag(.rejected, for: [item]) }
                    .keyboardShortcut("x", modifiers: [])
                Divider()
                Button("取消旗标", systemImage: "flag") { library.setFlag(.unflagged, for: [item]) }
                    .keyboardShortcut("u", modifiers: [])
            }
            .disabled(library.exclusiveMove || library.addressWriting || library.importing || library.exporting)
            colorLabelMenu(item)
        }
        let targets = library.contextTargets(for: item)
        if !library.inBin {
            Divider()
            Button(targets.count > 1 ? "修改所选 \(targets.count) 张的日期与时间…" : "修改拍摄日期与时间…",
                   systemImage: "calendar.badge.clock") {
                library.requestDateTime(for: targets)
            }
            .disabled(library.exclusiveMove || library.addressWriting || library.dateTimeWriting
                      || library.importing || library.exporting)
            let rawTargets = targets.filter { $0.raw != nil }
            if !rawTargets.isEmpty {
                Button(rawTargets.count > 1 ? "仅清理所选 \(rawTargets.count) 张的 RAW，保留 JPEG" : "仅清理 RAW，保留 JPEG",
                       systemImage: "trash.slash", role: .destructive) {
                    library.cleanupRAW(rawTargets)
                }
                .foregroundStyle(.red)
                .disabled(!library.canCleanupRAW || !rawTargets.allSatisfy(library.canDiscard))
            }
        }
        Divider()
        if library.inBin {
            Button("恢复到图库", systemImage: "arrow.uturn.backward") { library.restoreSelection(item) }
                .disabled(library.busy || library.importing)
        }
        if library.isCollectionSource {
            Button {
                library.removeFromCurrentCollection([item])
            } label: {
                Label("从收藏夹移除", systemImage: "minus.circle")
            }
            .keyboardShortcut(.delete, modifiers: [])
            .disabled(library.exclusiveMove || library.importing || library.exporting)
        }
        Button(role: .destructive) {
            guard let index = library.items.firstIndex(of: item) else { return }
            library.select(index)
            if library.inBin { library.requestDeletePermanently(item) }
            else { library.discardTargets([item]) }
        } label: {
            Label(library.inBin ? "移到系统回收站…" : "移入回收站",
                  systemImage: library.inBin ? "trash.fill" : "trash")
        }
        .keyboardShortcut(library.isCollectionSource ? KeyEquivalent.delete : KeyEquivalent.delete,
                          modifiers: library.isCollectionSource && !library.inBin ? [.option] : [])
        .foregroundStyle(.red)
        .disabled(library.inBin ? library.busy || library.importing : !library.canDiscard(item))
    }

    private func setDesktopWallpaper(_ item: Photo) {
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            library.issue = "没有可用的显示器，无法设为桌面壁纸。"
            return
        }
        do {
            for screen in screens {
                try NSWorkspace.shared.setDesktopImageURL(item.preview, for: screen, options: [:])
            }
        } catch {
            library.issue = "无法将“\(item.name)”设为桌面壁纸。\n\(error.localizedDescription)"
        }
    }

    private func collectionMenu(_ item: Photo) -> some View {
        let targets = library.contextTargets(for: item)
        return Menu {
            ForEach(library.collections) { collection in
                Button(collection.name) {
                    library.addToCollection(collection.id, photos: targets)
                }
            }
            if !library.collections.isEmpty { Divider() }
            Button("新建收藏夹…") {
                library.requestNewCollection(adding: targets)
            }
        } label: {
            Label("添加到收藏夹", systemImage: "folder.badge.plus")
        }
        .disabled(library.exclusiveMove || library.importing || library.exporting)
    }

    private func colorLabelMenu(_ item: Photo) -> some View {
        let current = library.labels[item.id]
        return Menu {
            ForEach(PhotoColorLabel.allCases, id: \.self) { label in
                colorLabelButton(label, item: item)
            }
            Divider()
            Button("无标签", systemImage: "circle.dashed") { library.setLabel(nil, for: [item]) }
        } label: {
            Label {
                Text("颜色标签")
            } icon: {
                Image(systemName: current == nil ? "circle.dashed" : "circle.fill")
                    .foregroundStyle(current?.swatch ?? Color.secondary)
            }
        }
        .disabled(library.exclusiveMove || library.addressWriting || library.importing || library.exporting)
    }

    @ViewBuilder
    private func colorLabelButton(_ label: PhotoColorLabel, item: Photo) -> some View {
        let button = Button {
            library.setLabel(label, for: [item])
        } label: {
            Label {
                Text(label.title)
            } icon: {
                Image(systemName: "circle.fill").foregroundStyle(label.swatch)
            }
        }
        if let key = label.shortcutKey {
            button.keyboardShortcut(KeyEquivalent(key), modifiers: [])
        } else {
            button
        }
    }
}
