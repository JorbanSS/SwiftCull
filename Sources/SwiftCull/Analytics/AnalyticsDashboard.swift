import Charts
import SwiftUI

enum AnalyticsDate {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }()

    static func parse(_ day: String) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    static func format(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

private func byteText(_ bytes: Int64) -> String {
    bytes.formatted(.byteCount(style: .file))
}

private func gbText(_ bytes: Int64) -> String {
    let gb = Double(bytes) / 1_000_000_000
    if gb >= 100 { return String(format: "%.0f", gb) }
    return String(format: gb >= 1 ? "%.1f" : "%.2f", gb)
}

private func percentText(_ value: Double) -> String {
    "\(Int((value * 100).rounded()))%"
}

struct AnalyticsDashboard: View {
    let library: Library
    @ViewState private var snapshot: AnalyticsSnapshot?
    @ViewState private var showReport = false
    @ViewState private var computing = false
    @ViewState private var buildProgress = 0.0
    @Environment(\.colorScheme) private var colorScheme

    private struct BuildKey: Equatable {
        let loading: Bool
        let signature: AnalyticsSignature?
    }

    private struct ProgressInfo {
        let value: Double?
        let label: String
        let detail: String
    }

    private var loadingLibrary: Bool {
        library.importing || library.metadataProgress != nil
    }

    private var signature: AnalyticsSignature {
        AnalyticsSignature(revision: library.analyticsRevision,
                           photos: library.allPhotos.count,
                           discarded: library.allDiscarded.count,
                           addresses: library.workspace.addresses?.count ?? 0,
                           ledger: library.ledger.entries.count,
                           ledgerBytes: library.ledger.totalFreedBytes,
                           binBytes: library.storage.bin.bytes)
    }

    private var key: BuildKey {
        BuildKey(loading: loadingLibrary, signature: loadingLibrary ? nil : signature)
    }

    private var progressInfo: ProgressInfo? {
        if library.importing {
            if let job = library.scanProgress, let fraction = job.fraction {
                return ProgressInfo(value: fraction, label: job.title,
                                    detail: "\(job.done) / \(job.total)")
            }
            if let detail = library.scanProgress?.detail, !detail.isEmpty {
                return ProgressInfo(value: nil, label: "正在扫描文件夹", detail: detail)
            }
            return ProgressInfo(value: nil, label: "正在扫描文件夹", detail: "")
        }
        if let job = library.metadataProgress {
            let value = job.fraction.map { 0.15 + 0.75 * $0 }
            return ProgressInfo(value: value, label: "正在读取拍摄信息",
                                detail: "\(job.done) / \(job.total)")
        }
        if computing {
            return ProgressInfo(value: 0.9 + 0.1 * buildProgress,
                                label: "正在统计看板数据", detail: "")
        }
        return nil
    }

    private var pageBackground: Color {
        colorScheme == .dark
            ? Color(nsColor: .windowBackgroundColor)
            : Color(nsColor: .underPageBackgroundColor)
    }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    if let progress = progressInfo {
                        progressBar(progress)
                    }
                    if let snapshot {
                        content(snapshot, width: proxy.size.width - 40)
                    } else {
                        loading
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 28)
                .frame(maxWidth: 1360)
                .frame(maxWidth: .infinity)
            }
            .background(pageBackground)
        }
        .task(id: key) { await rebuild(key) }
        .sheet(isPresented: $showReport) {
            if let snapshot {
                ReportSheet(library: library, snapshot: snapshot)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("摄影看板")
                    .font(.title2.weight(.semibold))
                Text("全图库 · \(library.allPhotos.count) 张照片 · \(library.allDiscarded.count) 张在回收站")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button {
                showReport = true
            } label: {
                Label("生成复盘长图", systemImage: "doc.richtext")
            }
            .disabled(snapshot == nil)
            .help("自动挑选代表作，生成可分享的摄影复盘长图")
        }
    }

    private var loading: some View {
        Text("正在准备看板数据，完成后会自动显示统计。")
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 220, alignment: .center)
    }

    private func progressBar(_ info: ProgressInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(info.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if !info.detail.isEmpty {
                    Text(info.detail)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                if let value = info.value {
                    Text(percentText(value))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 34, alignment: .trailing)
                }
            }
            if let value = info.value {
                ProgressView(value: min(1, max(0, value)))
                    .progressViewStyle(.linear)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
            }
        }
        .padding(.horizontal, 2)
        .animation(.easeInOut(duration: 0.15), value: info.value)
    }

    private func rebuild(_ key: BuildKey) async {
        if key.loading {
            if snapshot == nil, let cached = library.analyticsCache {
                snapshot = cached.snapshot
            }
            return
        }
        let currentSignature = signature
        if let cached = library.analyticsCache, cached.signature == currentSignature {
            if snapshot != cached.snapshot { snapshot = cached.snapshot }
            computing = false
            return
        }
        computing = true
        buildProgress = 0.3
        let built = await AnalyticsBuilder.build(
            kept: library.allPhotos, discarded: library.allDiscarded,
            captures: library.captures, ratings: library.ratings, pending: library.pending,
            sizes: library.storage.sizes, annotations: library.annotations,
            addresses: library.workspace.addresses ?? [:],
            ledger: library.ledger.summary,
            binBytes: library.storage.bin.bytes, binCount: library.storage.bin.count,
            scopeTitle: "全图库")
        guard !Task.isCancelled else {
            computing = false
            return
        }
        buildProgress = 1
        computing = false
        library.analyticsCache = AnalyticsCacheEntry(signature: currentSignature, snapshot: built)
        withAnimation(.easeInOut(duration: 0.2)) {
            snapshot = built
        }
    }

    @ViewBuilder
    private func content(_ snapshot: AnalyticsSnapshot, width: CGFloat) -> some View {
        let wide = width >= 820
        VStack(alignment: .leading, spacing: 16) {
            HeroSummaryCard(snapshot: snapshot, wide: wide, onOpenBin: { library.showRecycleBin() })
            TimeRhythmCard(snapshot: snapshot, wide: wide) { day in
                library.applyQuickFilter(PhotoFilter(day: day))
            }
            FootprintCard(snapshot: snapshot, wide: wide)
            FocalExposureCard(snapshot: snapshot, wide: wide)
            LensCard(snapshot: snapshot, wide: wide) { lens in
                library.applyQuickFilter(PhotoFilter(lens: lens))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: snapshot)
    }
}

// MARK: - Card container

private struct DashboardCard<Content: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var colorScheme

    private var fill: Color {
        colorScheme == .dark
            ? Color(nsColor: .underPageBackgroundColor)
            : Color(nsColor: .windowBackgroundColor)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(title)
                    .font(.headline)
                Spacer(minLength: 0)
                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            fill,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(colorScheme == .dark ? 0.55 : 0.4),
                              lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.22 : 0.06), radius: 8, y: 2)
    }
}

// MARK: - Hero summary

private struct HeroSummaryCard: View {
    let snapshot: AnalyticsSnapshot
    let wide: Bool
    let onOpenBin: () -> Void
    @ViewState private var displayedBytes: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var freedBytes: Double { Double(snapshot.ledger.totalFreedBytes) }

    var body: some View {
        DashboardCard(title: "空间释放", subtitle: "彻底删除 + 压缩导出") {
            if wide {
                HStack(alignment: .center, spacing: 24) {
                    summary
                        .frame(minWidth: 300, maxWidth: 380, alignment: .leading)
                    Divider()
                        .frame(height: 98)
                    FunnelBars(funnel: snapshot.funnel)
                        .frame(maxWidth: .infinity)
                }
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    summary
                    Divider()
                    FunnelBars(funnel: snapshot.funnel)
                }
            }
        }
        .onAppear { animate(to: freedBytes) }
        .onChange(of: freedBytes) { _, value in animate(to: value) }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("累计释放")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(String(format: "%.1f", displayedBytes / 1_000_000_000))
                    .font(.system(size: 42, weight: .bold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(Color.accentColor)
                Text("GB")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Text("废片清理 \(gbText(snapshot.ledger.deletedBytes)) GB · 压缩节省 \(gbText(snapshot.ledger.exportSavedBytes)) GB")
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            HStack(spacing: 8) {
                Label(snapshot.binCount > 0
                      ? "回收站待清理 \(byteText(snapshot.binBytes)) · \(snapshot.binCount) 张"
                      : "回收站已清空",
                      systemImage: "trash")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if snapshot.binCount > 0 {
                    Button("查看", action: onOpenBin)
                        .controlSize(.mini)
                }
            }
            .padding(.top, 2)
        }
    }

    private func animate(to value: Double) {
        if reduceMotion {
            displayedBytes = value
            return
        }
        withAnimation(.easeOut(duration: 0.45)) { displayedBytes = value }
    }
}

private struct FunnelBars: View {
    let funnel: AnalyticsSnapshot.Funnel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            row("总导入", count: funnel.totalCount, detail: byteText(funnel.totalBytes), fraction: 1)
            row("快筛保留", count: funnel.keptCount, detail: "留存 \(percentText(funnel.retention))", fraction: funnel.retention)
            row("三星以上", count: funnel.premiumCount, detail: "精品 \(percentText(funnel.premiumRate))", fraction: funnel.premiumRate)
        }
    }

    private func row(_ title: String, count: Int, detail: String, fraction: Double) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: 64, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.secondary.opacity(0.14))
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: max(4, geo.size.width * min(1, max(0, fraction))))
                }
            }
            .frame(height: 6)
            Text("\(count.formatted()) 张")
                .font(.callout)
                .monospacedDigit()
                .frame(width: 76, alignment: .trailing)
            Text(detail)
                .font(.callout)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 104, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title) \(count) 张，\(detail)")
    }
}

// MARK: - Time & rhythm

private struct TimeRhythmCard: View {
    let snapshot: AnalyticsSnapshot
    let wide: Bool
    let onPickDay: (String) -> Void

    private var peakHour: AnalyticsSnapshot.HourStat? {
        snapshot.hours.max { $0.count < $1.count }.flatMap { $0.count > 0 ? $0 : nil }
    }

    private var goldenShare: Double {
        let total = snapshot.hours.reduce(0) { $0 + $1.count }
        guard total > 0 else { return 0 }
        let golden = snapshot.hours.filter { (16..<19).contains($0.hour) }.reduce(0) { $0 + $1.count }
        return Double(golden) / Double(total)
    }

    private var subtitle: String {
        if let peakHour {
            return "最常在 \(String(format: "%02d:00", peakHour.hour)) 拍摄"
        }
        return "尚无拍摄时间"
    }

    var body: some View {
        DashboardCard(title: "拍摄节奏", subtitle: subtitle) {
            if wide {
                HStack(alignment: .top, spacing: 28) {
                    heatmapSection
                        .frame(maxWidth: .infinity, alignment: .leading)
                    hourSection
                        .frame(width: 280, alignment: .leading)
                }
            } else {
                VStack(alignment: .leading, spacing: 20) {
                    heatmapSection
                    Divider()
                    hourSection
                }
            }
        }
    }

    private var heatmapSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("每日快门")
                .font(.subheadline.weight(.medium))
            YearHeatmapView(days: snapshot.days, onPick: onPickDay)
        }
    }

    private var hourSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("24 小时分布")
                .font(.subheadline.weight(.medium))
            HourColumnChart(hours: snapshot.hours)
                .frame(height: 112)
            if let peakHour {
                Text("16–19 点占 \(percentText(goldenShare)) · 峰值 \(peakHour.count) 张")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            } else {
                Text("暂无拍摄时间")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct HourColumnChart: View {
    let hours: [AnalyticsSnapshot.HourStat]

    var body: some View {
        Chart(hours) { item in
            BarMark(
                x: .value("小时", item.hour),
                y: .value("张数", item.count)
            )
            .foregroundStyle((16..<19).contains(item.hour)
                             ? Color.accentColor
                             : Color.accentColor.opacity(0.35))
            .cornerRadius(2)
            .accessibilityLabel("\(item.hour) 点 \(item.count) 张")
        }
        .chartXScale(domain: -0.5...23.5)
        .chartXAxis {
            AxisMarks(values: [0, 6, 12, 18]) { value in
                AxisValueLabel {
                    if let hour = value.as(Int.self) {
                        Text(String(format: "%02d", hour))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
    }
}

private struct YearHeatmapView: View {
    let days: [AnalyticsSnapshot.DayStat]
    let onPick: (String) -> Void
    @ViewState private var showOlderYears = false

    private struct YearData: Identifiable {
        let year: Int
        let days: [AnalyticsSnapshot.DayStat]
        let total: Int
        var id: Int { year }
    }

    private var years: [YearData] {
        let grouped = Dictionary(grouping: days) { Int($0.day.prefix(4)) ?? 0 }
        return grouped.map { year, list in
            YearData(year: year, days: list.sorted { $0.day < $1.day },
                     total: list.reduce(0) { $0 + $1.count })
        }.sorted { $0.year > $1.year }
    }

    var body: some View {
        let years = years
        if let latest = years.first {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(String(latest.year)) 年")
                        .font(.subheadline.weight(.medium))
                    Text("\(latest.total) 张")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    if years.count > 1 {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) { showOlderYears.toggle() }
                        } label: {
                            Label(showOlderYears ? "收起往年" : "往年（\(years.count - 1)）",
                                  systemImage: showOlderYears ? "chevron.up" : "chevron.down")
                                .font(.caption)
                        }
                        .buttonStyle(.borderless)
                        .help(showOlderYears ? "收起往年热力图" : "展开往年热力图")
                    }
                }
                SingleYearHeatmap(year: latest.year, days: latest.days, onPick: onPick)
                if showOlderYears {
                    ForEach(years.dropFirst()) { data in
                        Divider()
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(String(data.year)) 年")
                                .font(.subheadline.weight(.medium))
                            Text("\(data.total) 张")
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                        }
                        SingleYearHeatmap(year: data.year, days: data.days, onPick: onPick)
                    }
                }
            }
        } else {
            Text("暂无带拍摄日期的照片")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 88, alignment: .leading)
        }
    }
}

private struct SingleYearHeatmap: View {
    let year: Int
    let days: [AnalyticsSnapshot.DayStat]
    let onPick: (String) -> Void
    @ViewState private var hovered: AnalyticsSnapshot.DayStat?
    @ViewState private var hoveredCell: (week: Int, row: Int)?

    private struct Grid {
        struct Cell {
            let week: Int
            let row: Int
            let count: Int
            let stat: AnalyticsSnapshot.DayStat?
            let date: Date
        }
        var cells: [Cell] = []
        var weeks = 0
        var maxCount = 1
    }

    private func makeGrid() -> Grid {
        var grid = Grid()
        let calendar = AnalyticsDate.calendar
        let stats = Dictionary(uniqueKeysWithValues: days.map { ($0.day, $0) })
        guard let jan1 = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) else { return grid }
        let leading = (calendar.component(.weekday, from: jan1) + 5) % 7
        let totalDays = calendar.range(of: .day, in: .year, for: jan1)?.count ?? 365
        grid.weeks = max(1, (leading + totalDays + 6) / 7)
        grid.maxCount = max(1, days.map(\.count).max() ?? 1)
        let today = calendar.startOfDay(for: .now)
        for week in 0..<grid.weeks {
            for row in 0..<7 {
                let index = week * 7 + row - leading
                guard index >= 0, index < totalDays,
                      let date = calendar.date(byAdding: .day, value: index, to: jan1) else { continue }
                let key = AnalyticsDate.format(date)
                let stat = stats[key]
                let future = date > today
                grid.cells.append(Grid.Cell(week: week, row: row,
                                            count: future ? -1 : (stat?.count ?? 0),
                                            stat: stat, date: date))
            }
        }
        return grid
    }

    private func cellColor(count: Int, max maxCount: Int) -> Color {
        if count < 0 { return Color.clear }
        guard count > 0 else { return Color.secondary.opacity(0.13) }
        let ratio = Double(count) / Double(maxCount)
        return Color.accentColor.opacity(0.25 + 0.75 * ratio)
    }

    var body: some View {
        let grid = makeGrid()
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geo in
                let stride = max(5, min(14, geo.size.width / CGFloat(max(1, grid.weeks))))
                let cell = stride - 2.2
                let top: CGFloat = 2
                let height = top + CGFloat(7) * stride + 4
                Canvas { context, size in
                    for item in grid.cells where item.count >= 0 {
                        let rect = CGRect(x: CGFloat(item.week) * stride,
                                          y: top + CGFloat(item.row) * stride,
                                          width: cell, height: cell)
                        let path = Path(roundedRect: rect, cornerRadius: 2)
                        let isHovered = hoveredCell?.week == item.week && hoveredCell?.row == item.row
                        context.fill(path, with: .color(cellColor(count: item.count, max: grid.maxCount)))
                        if isHovered {
                            context.stroke(path, with: .color(.primary.opacity(0.85)), lineWidth: 1.2)
                        }
                    }
                }
                .frame(width: geo.size.width, height: height)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        let week = Int(location.x / stride)
                        let row = Int((location.y - top) / stride)
                        if let hit = grid.cells.first(where: { $0.week == week && $0.row == row }),
                           let stat = hit.stat {
                            hoveredCell = (week, row)
                            hovered = stat
                        } else {
                            hoveredCell = nil
                            hovered = nil
                        }
                    case .ended:
                        hoveredCell = nil
                        hovered = nil
                    }
                }
                .gesture(SpatialTapGesture().onEnded { value in
                    let week = Int(value.location.x / stride)
                    let row = Int((value.location.y - top) / stride)
                    if let hit = grid.cells.first(where: { $0.week == week && $0.row == row }),
                       let stat = hit.stat {
                        onPick(stat.day)
                    }
                })
                .accessibilityLabel("\(year) 年每日快门热力图")
            }
            .frame(height: 110)

            HStack(spacing: 6) {
                if let hovered {
                    Text(hovered.day)
                        .monospacedDigit()
                    Text("\(hovered.count) 张 · \(byteText(hovered.bytes))")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(year) 年 1 月至 12 月")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Text("点击日期筛选")
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
            }
            .font(.caption)
            .lineLimit(1)
        }
    }
}

// MARK: - Footprint

private struct FootprintCard: View {
    let snapshot: AnalyticsSnapshot
    let wide: Bool

    var body: some View {
        DashboardCard(title: "拍摄足迹",
                      subtitle: snapshot.locatedCount > 0 ? "已识别 \(snapshot.locatedCount) 张照片的地点" : nil) {
            if snapshot.locatedCount == 0 {
                HStack(spacing: 8) {
                    Image(systemName: "mappin.and.ellipse")
                        .foregroundStyle(.secondary)
                    Text("还没有带地址的照片。在预览或快筛中为照片添加地址后，这里会按国家、省份和城市统计。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
            } else if wide {
                HStack(alignment: .top, spacing: 28) {
                    GeoColumn(title: "国家", items: snapshot.countries)
                    Divider()
                    GeoColumn(title: "省份", items: snapshot.provinces)
                    Divider()
                    GeoColumn(title: "城市", items: snapshot.cities)
                }
            } else {
                VStack(alignment: .leading, spacing: 18) {
                    GeoColumn(title: "国家", items: snapshot.countries)
                    Divider()
                    GeoColumn(title: "省份", items: snapshot.provinces)
                    Divider()
                    GeoColumn(title: "城市", items: snapshot.cities)
                }
            }
        }
    }
}

private struct GeoColumn: View {
    let title: String
    let items: [AnalyticsSnapshot.GeoStat]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.subheadline.weight(.medium))
            if items.isEmpty {
                Text("暂无")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ForEach(items.prefix(4)) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(item.name)
                                .font(.callout)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 4)
                            Text("\(item.count) 张 · \(percentText(item.share))")
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.secondary.opacity(0.14))
                                Capsule()
                                    .fill(Color.accentColor)
                                    .frame(width: max(3, geo.size.width * min(1, max(0, item.share))))
                            }
                        }
                        .frame(height: 5)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Focal & exposure

private struct FocalExposureCard: View {
    let snapshot: AnalyticsSnapshot
    let wide: Bool
    @ViewState private var hovered: AnalyticsSnapshot.FocalItem?

    private var maxCount: Int {
        max(1, snapshot.focal.map(\.count).max() ?? 1)
    }

    private var focalSubtitle: String {
        if let hovered {
            return "\(hovered.label) · \(hovered.count) 张 · \(percentText(hovered.share))"
        }
        if let top = snapshot.topFocal {
            return "最常用 \(top.label) · \(percentText(top.share))"
        }
        return "暂无焦距信息"
    }

    var body: some View {
        DashboardCard(title: "焦段与曝光", subtitle: focalSubtitle) {
            if wide {
                HStack(alignment: .top, spacing: 24) {
                    focalSection
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Divider()
                        .frame(height: 196)
                    exposureSection
                        .frame(width: 360, alignment: .leading)
                }
            } else {
                VStack(alignment: .leading, spacing: 18) {
                    focalSection
                    Divider()
                    exposureSection
                }
            }
        }
    }

    @ViewBuilder
    private var focalSection: some View {
        if snapshot.focal.contains(where: { $0.count > 0 }) {
            VStack(alignment: .leading, spacing: 6) {
                Chart(snapshot.focal) { item in
                    BarMark(
                        x: .value("焦段", item.shortLabel),
                        y: .value("张数", item.count),
                        width: .fixed(26)
                    )
                    .foregroundStyle(snapshot.topFocal?.shortLabel == item.shortLabel
                                     ? Color.accentColor
                                     : Color.accentColor.opacity(0.3))
                    .cornerRadius(3)
                    .accessibilityLabel("\(item.label) 焦段 \(item.count) 张")
                }
                .chartXAxis {
                    AxisMarks(values: snapshot.focal.map(\.shortLabel)) { value in
                        AxisValueLabel {
                            if let label = value.as(String.self) {
                                Text(label == "300+" ? "300+" : "\(label)mm")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .chartYAxis(.hidden)
                .chartLegend(.hidden)
                .chartYScale(domain: 0...maxCount)
                .frame(height: 150)
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        Rectangle()
                            .fill(.clear)
                            .contentShape(Rectangle())
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let location):
                                    let origin = proxy.plotFrame.map { geo[$0].origin } ?? .zero
                                    if let label: String = proxy.value(atX: location.x - origin.x),
                                       let item = snapshot.focal.first(where: { $0.shortLabel == label }) {
                                        hovered = item
                                    }
                                case .ended:
                                    hovered = nil
                                }
                            }
                    }
                }
                Text("悬停查看各焦段张数")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        } else {
            Text("还没有可用的焦距信息")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 140, alignment: .leading)
        }
    }

    private var exposureSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("曝光三角")
                .font(.subheadline.weight(.medium))
            HStack(alignment: .top, spacing: 18) {
                ExposureMiniChart(title: "光圈", items: snapshot.aperture)
                ExposureMiniChart(title: "快门", items: snapshot.shutter)
                ExposureMiniChart(title: "感光度", items: snapshot.iso)
            }
        }
    }
}

private struct ExposureMiniChart: View {
    let title: String
    let items: [AnalyticsSnapshot.CountItem]

    private var maxShare: Double {
        max(0.0001, items.map(\.share).max() ?? 1)
    }

    private var top: AnalyticsSnapshot.CountItem? {
        items.max { $0.count < $1.count }.flatMap { $0.count > 0 ? $0 : nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(items) { item in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(top?.id == item.id ? Color.accentColor : Color.accentColor.opacity(0.28))
                        .frame(height: max(3, 58 * CGFloat(item.share / maxShare)))
                        .frame(maxWidth: .infinity)
                        .help("\(item.label)：\(item.count) 张 · \(percentText(item.share))")
                }
            }
            .frame(height: 62, alignment: .bottom)
            Text(top?.label ?? "暂无")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Lenses

private struct LensCard: View {
    let snapshot: AnalyticsSnapshot
    let wide: Bool
    let onPickLens: (String) -> Void
    @ViewState private var hoveredLens: String?

    private var lenses: [AnalyticsSnapshot.LensStat] {
        snapshot.lenses.filter { !$0.name.isEmpty }
    }

    var body: some View {
        DashboardCard(title: "镜头",
                      subtitle: lenses.isEmpty ? nil : "\(lenses.count) 支镜头 · 点击跳回快筛筛选") {
            if lenses.isEmpty {
                Text("还没有镜头信息")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            } else if wide {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 24),
                                    GridItem(.flexible(), spacing: 24, alignment: .top)],
                          alignment: .leading, spacing: 2) {
                    ForEach(lenses.prefix(4)) { lens in
                        lensRow(lens)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(lenses.prefix(4)) { lens in
                        lensRow(lens)
                    }
                }
            }
        }
    }

    private func lensRow(_ lens: AnalyticsSnapshot.LensStat) -> some View {
        Button {
            onPickLens(lens.name)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(lens.name)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text("\(lens.count) 张 · 占比 \(percentText(lens.share))")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: min(1, max(0, lens.survival)))
                    .progressViewStyle(.linear)
                Text("留存 \(percentText(lens.survival)) · 出片 \(percentText(lens.hitRate)) · 均星 \(String(format: "%.1f", lens.avgStars))")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                hoveredLens == lens.name ? Color.primary.opacity(0.05) : Color.clear,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("点击跳回快筛并按这支镜头筛选")
        .onHover { hovering in
            hoveredLens = hovering ? lens.name : nil
        }
    }
}
