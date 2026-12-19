import SwiftUI

struct ActivityStatus: View {
    let activity: BackgroundActivity
    @ViewState private var details = false

    var body: some View {
        if let current = activity.current {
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
                    ForEach(activity.snapshots) { snapshot in
                        VStack(alignment: .leading, spacing: 8) {
                            JobStatus(job: snapshot.progress)
                            if activity.canCancel(snapshot.kind) {
                                Button("取消\(snapshot.progress.title)") {
                                    activity.cancel(snapshot.kind)
                                }
                            }
                        }
                    }
                }.padding(16).frame(width: 300)
            }
        }
    }
}

struct DisplayMenuContent: View {
    @Bindable var library: Library
    let inspector: Binding<Bool>
    @AppStorage("showOverlay") private var showOverlay = true
    @AppStorage(ReviewAssistKeys.clippingWarning) private var clippingWarning = false
    @AppStorage(ReviewAssistKeys.focusPeaking) private var focusPeaking = false
    @ViewState private var textFocus = TextInputFocus.shared

    private var photoTogglesDisabled: Bool {
        library.grid || library.comparing || library.mode == .dashboard
            || library.mode == .creation || library.showsFootprintMap
    }

    var body: some View {
        Toggle("显示叠加信息", isOn: $showOverlay)
        Menu("质量检查") { QualityControls() }
        Divider()
        Toggle("过曝与欠曝警告", isOn: Binding(
            get: { clippingWarning },
            set: { value in
                guard !textFocus.isActive else { return }
                clippingWarning = value
            }
        ))
        .keyboardShortcut("j", modifiers: [])
        .disabled(textFocus.isActive)
        Toggle("对焦峰值", isOn: Binding(
            get: { focusPeaking },
            set: { value in
                guard !textFocus.isActive else { return }
                focusPeaking = value
            }
        ))
        .keyboardShortcut("k", modifiers: [])
        .disabled(textFocus.isActive)
        Divider()
        Toggle("显示照片信息", isOn: inspector)
            .keyboardShortcut("i")
            .disabled(photoTogglesDisabled)
        Toggle("显示缩略图", isOn: $library.showFilmstrip)
            .keyboardShortcut("t")
            .disabled(photoTogglesDisabled)
    }
}

struct MoreMenuContent: View {
    let library: Library

    var body: some View {
        Menu("连拍") {
            Toggle("折叠连拍组", isOn: Binding(get: { library.collapseBursts },
                                             set: { library.collapseBursts = $0 }))
                .disabled(library.inBin)
            Button("重新计算连拍分组", systemImage: "arrow.clockwise") {
                library.recomputeBursts()
            }
            .disabled(!library.canRecomputeBursts)
        }
        Button("查找重复照片…", systemImage: "doc.on.doc") {
            library.findDuplicateFiles()
        }
        .disabled(!library.canFindDuplicates)
        Menu("清理 RAW") {
            rawCleanupItems
        }
    }

    @ViewBuilder
    private var rawCleanupItems: some View {
        let selected = library.selected
        let filtered = library.filteredRAWTargets
        let marked = library.markedRAWTargets
        let (one, two) = library.lowStarRAWCounts
        Button("当前照片的 RAW") {
            if let selected { library.cleanupRAW([selected]) }
        }.disabled(!library.canCleanupRAW || selected?.raw == nil
            || (library.visualSearchActive && !library.photos.contains { $0.id == selected?.id }))
        if library.selecting {
            Button("所选中的 RAW（\(marked.count) 张）") { library.cleanupRAW(marked) }
                .disabled(!library.canCleanupRAW || marked.isEmpty)
        }
        Button("筛选结果中的 RAW（\(filtered.count) 张）") { library.cleanupRAW(filtered) }
            .disabled(!library.canCleanupRAW || filtered.isEmpty)
        Button("一星照片的 RAW（\(one) 张）") { library.cleanupRAW(library.lowStarRAWTargets(1)) }
            .disabled(!library.canCleanupRAW || one == 0)
        Button("两星照片的 RAW（\(two) 张）") { library.cleanupRAW(library.lowStarRAWTargets(2)) }
            .disabled(!library.canCleanupRAW || two == 0)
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
