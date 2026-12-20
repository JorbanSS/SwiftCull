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
                BackgroundActivityList(activity: activity)
                    .padding(16)
                    .frame(width: 340)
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

struct BackgroundActivityList: View {
    let activity: BackgroundActivity

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if activity.snapshots.count > 4 {
                ScrollView { rows }
                    .frame(maxHeight: 320)
            } else {
                rows
            }
            if activity.snapshots.count > 1 {
                HStack {
                    Spacer()
                    ForEach(BackgroundActivity.Control.allCases, id: \.self) { control in
                        if activity.count(for: control) > 1 {
                            Button("\(control.title)全部", systemImage: control.symbol) {
                                activity.cancelAll(control)
                            }
                        }
                    }
                    if activity.count(for: .pause) > 0 && activity.count(for: .cancel) > 0 {
                        Button("停止全部", systemImage: "stop.fill") {
                            activity.cancelAll(.pause)
                            activity.cancelAll(.cancel)
                        }
                    }
                }
                .controlSize(.small)
            }
        }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(activity.snapshots) { snapshot in
                ActivityJobRow(activity: activity, kind: snapshot.kind, job: snapshot.progress)
                if snapshot.id != activity.snapshots.last?.id { Divider() }
            }
        }
    }
}

struct ActivityJobRow: View {
    let activity: BackgroundActivity
    let kind: BackgroundActivity.Kind
    let job: JobProgress

    var body: some View {
        JobStatus(job: job, progressText: job.displayProgress(unit: kind.countUnit)) {
            if let control = activity.control(for: kind) {
                Button("\(control.title)\(job.title)", systemImage: control.symbol) {
                    activity.cancel(kind)
                }
                .labelStyle(.iconOnly)
                .help("\(control.title)\(job.title)")
            }
        }
    }
}

struct JobStatus<Actions: View>: View {
    let job: JobProgress
    let progressText: String
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(job.title).font(.headline).layoutPriority(1)
                Spacer(minLength: 8)
                Text(progressText)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
            HStack(spacing: 8) {
                ProgressView(value: job.fraction)
                    .progressViewStyle(.linear)
                    .accessibilityLabel(job.title)
                actions()
                    .controlSize(.small)
                    .buttonStyle(.bordered)
            }
        }
        .help(job.detail.isEmpty ? job.title : job.detail)
    }
}
