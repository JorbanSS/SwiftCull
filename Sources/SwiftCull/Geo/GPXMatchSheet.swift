import Foundation
import Observation
import SwiftUI

@MainActor @Observable
final class GPXMatchModel {
    let files: [URL]
    let targets: [Photo]

    var loading = true
    var errorTitle = "无法读取轨迹文件"
    var error: String?
    var warning: String?
    var tracks: [GPXTrack] = []
    var trackNames: [String] = []
    var timeline = GPXTimeline(points: [])
    var candidates: [GPXPhotoCandidate] = []
    var options = GPXMatchOptions() {
        didSet { if oldValue != options { scheduleRecompute() } }
    }
    var clockHours = 0 {
        didSet { syncClock() }
    }
    var clockMinutes = 0 {
        didSet { syncClock() }
    }
    var clockSeconds = 0 {
        didSet { syncClock() }
    }
    var plan: GPXMatchPlan?
    var computing = false

    @ObservationIgnored private let recompute = DebouncedTask()

    init(files: [URL], targets: [Photo]) {
        self.files = files
        self.targets = targets
    }

    var pointCount: Int { timeline.count }

    var hasElevation: Bool {
        timeline.points.contains { $0.elevation != nil }
    }

    var gapMinutes: Int {
        get { max(1, Int((options.maxGap / 60).rounded())) }
        set { options.maxGap = TimeInterval(max(1, newValue) * 60) }
    }

    private func syncClock() {
        let total = TimeInterval(clockHours * 3600 + clockMinutes * 60 + clockSeconds)
        if options.clockOffsetSeconds != total { options.clockOffsetSeconds = total }
    }

    func load(library: Library) async {
        loading = true
        error = nil
        warning = nil
        let files = self.files
        let outcome = await BackgroundTask.perform(priority: .userInitiated) {
            () -> (parsed: [(name: String, tracks: [GPXTrack])], failures: [String]) in
            var parsed: [(name: String, tracks: [GPXTrack])] = []
            var failures: [String] = []
            for url in files {
                do {
                    let tracks = try GPXParser.parse(url: url)
                    parsed.append((url.lastPathComponent, tracks))
                } catch {
                    failures.append("\(url.lastPathComponent)：\(error.localizedDescription)")
                }
            }
            return (parsed, failures)
        }
        guard !Task.isCancelled else { return }

        if outcome.parsed.isEmpty {
            loading = false
            errorTitle = "无法读取轨迹文件"
            error = outcome.failures.isEmpty ? "没有可用的轨迹点。" : outcome.failures.joined(separator: "\n")
            return
        }
        var allTracks: [GPXTrack] = []
        var names: [String] = []
        for entry in outcome.parsed {
            library.archiveGPXTracks(entry.tracks, source: entry.name)
            allTracks.append(contentsOf: entry.tracks)
            names.append(entry.name)
        }
        tracks = allTracks
        trackNames = names
        timeline = GPXTimeline(tracks: allTracks)
        if !outcome.failures.isEmpty {
            warning = "已忽略 \(outcome.failures.count) 个无法读取的轨迹文件。"
        }
        do {
            let info = try await library.loadGPXPhotoInfo(for: targets)
            guard !Task.isCancelled else { return }
            candidates = GPXPhotoTimingReader.candidates(photos: targets, info: info)
            loading = false
            scheduleRecompute()
        } catch {
            loading = false
            errorTitle = "无法读取照片的拍摄时间与位置"
            self.error = error.localizedDescription
        }
    }

    func scheduleRecompute() {
        guard !loading, error == nil else { return }
        let timeline = self.timeline
        let candidates = self.candidates
        let options = self.options
        computing = true
        recompute.schedule { [weak self] in
            let result = await BackgroundTask.perform(priority: .userInitiated) {
                GPXMatcher.plan(timeline: timeline, candidates: candidates, options: options)
            }
            guard let self, !Task.isCancelled else { return }
            self.plan = result
            self.computing = false
        }
    }
}

struct GPXMatchSheet: View {
    let library: Library
    let request: GPXMatchRequest

    var body: some View {
        GPXMatchSheetContent(library: library, request: request)
    }
}

private struct GPXMatchSheetContent: View {
    let library: Library
    let request: GPXMatchRequest
    @Environment(\.dismiss) private var dismiss
    @ViewState private var model: GPXMatchModel

    init(library: Library, request: GPXMatchRequest) {
        self.library = library
        self.request = request
        _model = State(initialValue: GPXMatchModel(files: request.files, targets: request.targets))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("按轨迹补充位置")
                    .font(.title2.bold())
                Text("\(request.targets.count) 张照片 · \(request.files.map(\.lastPathComponent).joined(separator: "、"))")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            if model.loading {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("正在读取轨迹与拍摄时间…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = model.error {
                VStack(alignment: .leading, spacing: 10) {
                    Text(model.errorTitle).font(.headline)
                    Text(error).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                content
            }

            HStack(spacing: 12) {
                Text("坐标保存在图库中，不修改原始文件。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(confirmTitle) { confirm() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.loading || model.error != nil || model.plan == nil || model.computing
                              || (model.plan?.writeCount ?? 0) == 0)
            }
        }
        .padding(24)
        .frame(width: 680, height: 620, alignment: .topLeading)
        .task {
            await model.load(library: library)
        }
    }

    private var confirmTitle: String {
        let count = model.plan?.writeCount ?? 0
        return count > 0 ? "写入位置（\(count) 张）" : "写入位置"
    }

    private func binding<T>(_ keyPath: ReferenceWritableKeyPath<GPXMatchModel, T>) -> Binding<T> {
        Binding(get: { model[keyPath: keyPath] }, set: { model[keyPath: keyPath] = $0 })
    }

    @ViewBuilder
    private var content: some View {
        let plan = model.plan
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("轨迹")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("\(model.tracks.count) 段 · \(model.pointCount) 点")
                        .font(.callout.weight(.medium))
                        .monospacedDigit()
                    Text(model.timeline.durationText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 12)
                stat("待写入", value: plan?.writeCount ?? 0, color: .primary)
                stat("已有跳过", value: plan?.skippedCount ?? 0, color: .secondary)
                stat("未定位", value: plan?.unmatchedCount ?? 0, color: .secondary)
            }
            if let warning = model.warning {
                Text(warning).font(.caption).foregroundStyle(.secondary)
            }

            GPXPreviewMap(tracks: model.tracks,
                          matches: Array((plan?.items.compactMap {
                              $0.disposition == .unmatched ? nil : $0.location?.coordinate
                          } ?? []).prefix(600)))
                .frame(height: 220)
                .clipShape(.rect(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10).strokeBorder(.separator.opacity(0.6), lineWidth: 1)
                }
                .accessibilityLabel("轨迹与命中照片预览")

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 9) {
                GridRow {
                    Text("无时区照片按")
                        .foregroundStyle(.secondary)
                    Picker("无时区照片按", selection: binding(\.options.fallbackTimeZone)) {
                        ForEach(TimeZone.knownTimeZoneIdentifiers, id: \.self) { identifier in
                            if let zone = TimeZone(identifier: identifier) {
                                Text(identifier).tag(zone)
                            }
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 320)
                }
                GridRow {
                    Text("相机时钟偏移")
                        .foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Stepper("\(model.clockHours) 时", value: binding(\.clockHours), in: -24...24)
                        Stepper("\(model.clockMinutes) 分", value: binding(\.clockMinutes), in: -59...59)
                        Stepper("\(model.clockSeconds) 秒", value: binding(\.clockSeconds), in: -59...59)
                    }
                    .monospacedDigit()
                }
                GridRow {
                    Text("最大时间间隔")
                        .foregroundStyle(.secondary)
                    Stepper("\(model.gapMinutes) 分钟", value: binding(\.gapMinutes), in: 1...240)
                        .monospacedDigit()
                }
                GridRow {
                    Text("冲突策略")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("仅写入无 GPS 照片", isOn: Binding(
                            get: { !model.options.overwriteExisting },
                            set: { model.options.overwriteExisting = !$0 }
                        ))
                        Toggle("写入海拔", isOn: binding(\.options.writeAltitude))
                            .disabled(!model.hasElevation)
                        Toggle("写入后补充地名", isOn: binding(\.options.supplementPlaceName))
                    }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func stat(_ title: String, value: Int, color: Color) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("\(value)")
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(color)
        }
        .frame(minWidth: 64, alignment: .trailing)
        .accessibilityElement(children: .combine)
    }

    private func confirm() {
        guard let plan = model.plan, !plan.writeItems.isEmpty else { return }
        if library.startGPXWrite(plan: plan) {
            dismiss()
        }
    }
}
