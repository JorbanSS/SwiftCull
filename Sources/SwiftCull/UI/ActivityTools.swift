import SwiftUI

struct ActivityStatus: View {
    let library: Library
    @ViewState private var details = false

    var body: some View {
        if let current = library.analyticsProgress ?? library.card.progress ?? library.scanProgress
            ?? library.cacheProgress ?? library.metadataProgress ?? library.gpsProgress
            ?? library.searchProgress ?? library.burstProgress {
            Button { details.toggle() } label: {
                HStack(spacing: 5) {
                    ProgressView(value: current.fraction).progressViewStyle(.circular).controlSize(.small)
                    if let fraction = current.fraction {
                        Text(fraction.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit().font(.caption)
                    }
                }
            }
            .help(current.title + (current.detail.isEmpty ? "" : " " + current.detail))
            .accessibilityLabel("后台任务")
            .popover(isPresented: $details) {
                VStack(alignment: .leading, spacing: 14) {
                    if let job = library.analyticsProgress { JobStatus(job: job) }
                    if let job = library.scanProgress { JobStatus(job: job) }
                    if let job = library.metadataProgress { JobStatus(job: job) }
                    if let job = library.gpsProgress {
                        JobStatus(job: job)
                        if library.gpsWriting {
                            Button("取消\(job.title)", action: library.cancelGPXWrite)
                        }
                    }
                    if let job = library.cacheProgress { JobStatus(job: job) }
                    if let job = library.searchProgress { JobStatus(job: job) }
                    if let job = library.burstProgress { JobStatus(job: job) }
                    if let job = library.card.progress {
                        JobStatus(job: job)
                        Button("取消\(job.title)", action: library.card.stop)
                    }
                }.padding(16).frame(width: 300)
            }
        }
    }
}

struct ActivityTools: ToolbarContent {
    let library: Library

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            ActivityMoreMenu(library: library)
        }
    }
}

struct DisplayOptionsMenu: View {
    let creating: Bool
    @AppStorage("showOverlay") private var showOverlay = true
    @AppStorage(ReviewAssistKeys.clippingWarning) private var clippingWarning = false
    @AppStorage(ReviewAssistKeys.focusPeaking) private var focusPeaking = false
    @ViewState private var showShortcuts = false

    var body: some View {
        Menu("显示内容", systemImage: "eye") {
            Toggle("显示叠加信息", isOn: $showOverlay)
            Divider()
            Toggle("过曝与欠曝警告", isOn: $clippingWarning)
            Toggle("对焦峰值", isOn: $focusPeaking)
            Divider()
            Button("显示所有快捷键…", systemImage: "keyboard") {
                showShortcuts = true
            }
        }
        .help("选择叠加在照片上的信息")
        .sheet(isPresented: $showShortcuts) {
            ShortcutReferenceSheet(creating: creating)
        }
    }
}

struct ActivityMoreMenu: View {
    let library: Library

    var body: some View {
        Menu("更多", systemImage: "ellipsis.circle") {
            if !library.metadataConflicts.isEmpty {
                Button("处理元数据冲突（\(library.metadataConflicts.count)）…",
                       systemImage: "exclamationmark.triangle") {
                    library.showMetadataConflicts = true
                }
                .disabled(library.busy || library.importing || library.readingRatings)
                Divider()
            }
            Toggle("折叠连拍组", isOn: Binding(get: { library.collapseBursts },
                                             set: { library.collapseBursts = $0 }))
                .disabled(library.inBin)
            Divider()
            Button("重新计算连拍分组", systemImage: "arrow.clockwise") {
                library.recomputeBursts()
            }
            .disabled(!library.canRecomputeBursts)
            Divider()
            rawCleanupSection
            if library.gpxUndo != nil {
                Divider()
                Button("撤销上次 GPX 匹配写入", systemImage: "arrow.uturn.backward") {
                    library.undoGPXMatch()
                }
                .disabled(!library.canUndoGPX || library.busy)
            }
        }.help("更多选项")
    }

    @ViewBuilder
    private var rawCleanupSection: some View {
        let selected = library.selected
        let filtered = library.filteredRAWTargets
        let marked = library.markedRAWTargets
        let one = library.lowStarRAWTargets(1)
        let two = library.lowStarRAWTargets(2)
        Section("仅清理 RAW") {
            Button("仅清理当前照片的 RAW") {
                if let selected { library.cleanupRAW([selected]) }
            }.disabled(!library.canCleanupRAW || selected?.raw == nil
                || (library.visualSearchActive && !library.photos.contains { $0.id == selected?.id }))
            if library.selecting {
                Button("清理所选中的 RAW（\(marked.count) 张）") { library.cleanupRAW(marked) }
                    .disabled(!library.canCleanupRAW || marked.isEmpty)
            }
            Button("清理筛选结果中的 RAW（\(filtered.count) 张）") { library.cleanupRAW(filtered) }
                .disabled(!library.canCleanupRAW || filtered.isEmpty)
            Button("清理一星照片的 RAW（\(one.count) 张）") { library.cleanupRAW(one) }
                .disabled(!library.canCleanupRAW || one.isEmpty)
            Button("清理两星照片的 RAW（\(two.count) 张）") { library.cleanupRAW(two) }
                .disabled(!library.canCleanupRAW || two.isEmpty)
        }
    }
}

struct JobStatus: View {
    let job: JobProgress
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(job.title).font(.headline)
                Spacer()
                if job.total > 0 { Text("\(job.done) / \(job.total)").monospacedDigit() }
            }
            ProgressView(value: job.fraction).progressViewStyle(.linear)
            if !job.detail.isEmpty { Text(job.detail).font(.caption).foregroundStyle(.secondary) }
        }
    }
}
