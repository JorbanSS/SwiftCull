import Charts
import SwiftUI

// MARK: - Lenses
struct LensCard: View {
    let snapshot: AnalyticsSnapshot
    let onPickLens: (String) -> Void
    @ViewState private var hoveredLens: String?

    private var lenses: [AnalyticsSnapshot.LensStat] {
        snapshot.lenses.filter { !$0.name.isEmpty }
    }

    private var idleLens: AnalyticsSnapshot.LensStat? {
        lenses.filter { ($0.daysIdle ?? 0) >= 180 }.max {
            ($0.daysIdle ?? 0) < ($1.daysIdle ?? 0)
        }
    }

    var body: some View {
        DashboardCard(title: "镜头与器材",
                      subtitle: lenses.isEmpty ? "使用频次与出片率" : "\(lenses.count) 支镜头 · 点击跳回快筛筛选",
                      minHeight: 320) {
            if lenses.isEmpty {
                Text("还没有镜头信息")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    let shown = Array(lenses.prefix(4))
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, lens in
                        lensRow(lens)
                        if index < shown.count - 1 {
                            Divider().overlay(Color.secondary.opacity(0.12))
                        }
                    }
                    Divider().overlay(Color.secondary.opacity(0.12)).padding(.top, 4)
                    if let idle = idleLens, let days = idle.daysIdle {
                        insight(icon: "shippingbox",
                                text: "\(idle.name) 距上次拍摄 \(days) 天")
                    }
                    if let combo = snapshot.topCombo {
                        insight(icon: "camera",
                                text: "常用组合：\(combo)")
                    }
                    if idleLens == nil && snapshot.topCombo == nil {
                        Text("点击镜头可跳回快筛筛选")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .padding(.top, 9)
                    }
                }
            }
        }
    }

    private func lensRow(_ lens: AnalyticsSnapshot.LensStat) -> some View {
        Button {
            onPickLens(lens.name)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: "camera.aperture")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Text(lens.name)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text("\(lens.count.formatted()) 张")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    Text(stars(lens.avgStars))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(AnalyticsPalette.accent)
                    Text("占比 \(percentText(lens.share)) · 留存 \(percentText(lens.survival)) · 出片 \(percentText(lens.hitRate))")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .padding(.leading, 19)
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hoveredLens == lens.name ? Color.primary.opacity(0.045) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("点击跳回快筛并按这支镜头筛选")
        .onHover { hovering in
            hoveredLens = hovering ? lens.name : nil
        }
    }

    private func insight(icon: String, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 14)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Spacer(minLength: 0)
        }
        .padding(.top, 9)
    }

    private func stars(_ average: Double) -> String {
        let filled = max(0, min(5, Int(average.rounded())))
        return String(repeating: "★", count: filled) + String(repeating: "☆", count: 5 - filled)
    }
}

// MARK: - Focal evolution
struct FocalEvolutionCard: View {
    let snapshot: AnalyticsSnapshot
    @ViewState private var period: Period = .year

    private enum Period: String, CaseIterable, Identifiable {
        case year = "年"
        case quarter = "季度"
        case month = "月"

        var id: String { rawValue }
    }

    private struct Segment: Identifiable {
        let id: String
        let label: String
        let buckets: [Int]
        let color: Color
    }

    private struct Point: Identifiable {
        let id: String
        let period: String
        let series: String
        let share: Double
    }

    private let segments: [Segment] = [
        Segment(id: "le24", label: "≤24mm", buckets: [0, 1],
                color: Color(red: 217 / 255, green: 119 / 255, blue: 6 / 255)),
        Segment(id: "35", label: "35mm", buckets: [2],
                color: Color(red: 192 / 255, green: 108 / 255, blue: 84 / 255)),
        Segment(id: "50", label: "50mm", buckets: [3],
                color: Color(red: 181 / 255, green: 141 / 255, blue: 106 / 255)),
        Segment(id: "85", label: "85mm", buckets: [4],
                color: Color(red: 138 / 255, green: 154 / 255, blue: 134 / 255)),
        Segment(id: "135", label: "135mm", buckets: [5],
                color: Color(red: 90 / 255, green: 107 / 255, blue: 124 / 255)),
        Segment(id: "200", label: "200mm", buckets: [6],
                color: Color(red: 124 / 255, green: 147 / 255, blue: 168 / 255)),
        Segment(id: "300", label: "≥300mm", buckets: [7],
                color: Color(red: 154 / 255, green: 154 / 255, blue: 158 / 255))
    ]

    private var periods: [AnalyticsSnapshot.FocalPeriodPoint] {
        switch period {
        case .year: return snapshot.focalEvolution.yearly
        case .quarter: return Array(snapshot.focalEvolution.quarterly.suffix(8))
        case .month: return Array(snapshot.focalEvolution.monthly.suffix(12))
        }
    }

    private func count(for segment: Segment, in item: AnalyticsSnapshot.FocalPeriodPoint) -> Int {
        segment.buckets.reduce(0) { total, index in
            total + (item.counts.indices.contains(index) ? item.counts[index] : 0)
        }
    }

    private var points: [Point] {
        var result: [Point] = []
        for item in periods where item.total > 0 {
            for segment in segments {
                let value = count(for: segment, in: item)
                guard value > 0 else { continue }
                result.append(Point(id: "\(item.label)|\(segment.id)", period: item.label,
                                    series: segment.label,
                                    share: Double(value) / Double(item.total)))
            }
        }
        return result
    }

    private var subtitle: String {
        switch period {
        case .year: return "按年查看 · 经典焦段按焦距排序"
        case .quarter: return "按季度查看 · 最近 8 个季度"
        case .month: return "按月查看 · 最近 12 个月"
        }
    }

    var body: some View {
        DashboardCard(title: "焦段偏好的演变", subtitle: subtitle, minHeight: 392) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Picker("周期", selection: $period) {
                        ForEach(Period.allCases) { option in
                            Text(option.rawValue).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 168)
                    Spacer()
                }
                if periods.isEmpty || points.isEmpty {
                    Text("暂无可按时间统计的焦距数据")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 240, alignment: .center)
                } else {
                    Chart(points) { point in
                        BarMark(
                            x: .value("占比", point.share),
                            y: .value("周期", point.period)
                        )
                        .foregroundStyle(by: .value("焦段", point.series))
                    }
                    .chartXScale(domain: 0...1)
                    .chartYScale(domain: periods.map(\.label))
                    .chartForegroundStyleScale(domain: segments.map(\.label),
                                               range: segments.map(\.color))
                    .chartLegend(.hidden)
                    .chartXAxis {
                        AxisMarks(values: [0, 0.25, 0.5, 0.75, 1.0]) { value in
                            AxisGridLine().foregroundStyle(Color.secondary.opacity(0.12))
                            AxisValueLabel {
                                if let share = value.as(Double.self) {
                                    Text(percentText(share))
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .chartYAxis {
                        AxisMarks { value in
                            AxisValueLabel {
                                if let label = value.as(String.self) {
                                    Text(label)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.75)
                                }
                            }
                        }
                    }
                    .frame(height: 220)

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 62), spacing: 10, alignment: .leading)],
                              alignment: .leading, spacing: 6) {
                        ForEach(segments) { segment in
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(segment.color)
                                    .frame(width: 7, height: 7)
                                Text(segment.label)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Gear efficiency scatter
struct GearEfficiencyCard: View {
    let snapshot: AnalyticsSnapshot

    private var lenses: [AnalyticsSnapshot.LensStat] {
        Array(snapshot.lenses.filter { !$0.name.isEmpty }.prefix(8))
    }

    private var xMax: Double {
        niceCeiling(lenses.map(\.share).max() ?? 0.1)
    }

    private var yMax: Double {
        niceCeiling(lenses.map(\.hitRate).max() ?? 0.1)
    }

    private func niceCeiling(_ value: Double) -> Double {
        let step = value <= 0.2 ? 0.05 : (value <= 0.5 ? 0.1 : 0.2)
        return min(1, max(0.1, (ceil(value / step) * step)))
    }

    private var mainLens: AnalyticsSnapshot.LensStat? {
        lenses.max { $0.share < $1.share }
    }

    private var nicheLens: AnalyticsSnapshot.LensStat? {
        lenses.filter { $0.share < xMax / 2 && $0.hitRate >= yMax / 2 }
            .max { $0.hitRate < $1.hitRate }
    }

    private func shortName(_ name: String) -> String {
        if name.count <= 18 { return name }
        return String(name.prefix(17)) + "…"
    }

    var body: some View {
        DashboardCard(title: "器材出片效率",
                      subtitle: "使用占比 × 出片率 · 气泡越大张数越多", minHeight: 392) {
            if lenses.isEmpty {
                Text("还没有镜头信息")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 260, alignment: .center)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    GearEfficiencyCanvas(lenses: lenses, xMax: xMax, yMax: yMax)
                        .frame(height: 254)
                    HStack(alignment: .top, spacing: 18) {
                        summaryColumn("主力镜头", mainLens)
                        summaryColumn("低频高产", nicheLens)
                    }
                }
            }
        }
    }

    private func summaryColumn(_ title: String, _ lens: AnalyticsSnapshot.LensStat?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text(lens.map { shortName($0.name) } ?? "—")
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct GearEfficiencyCanvas: View {
    let lenses: [AnalyticsSnapshot.LensStat]
    let xMax: Double
    let yMax: Double

    private let sage = Color(red: 0.42, green: 0.60, blue: 0.50)
    private let slate = Color(red: 0.40, green: 0.49, blue: 0.59)
    private let gray = Color(red: 0.58, green: 0.58, blue: 0.61)

    var body: some View {
        Canvas { context, size in
            let plot = CGRect(x: 40, y: 22, width: size.width - 54, height: size.height - 54)
            guard plot.width > 40, plot.height > 40 else { return }
            let midX = plot.midX, midY = plot.midY
            let labelColor = Color(nsColor: .secondaryLabelColor)

            // Highlight the main-lens quadrant.
            context.fill(Path(CGRect(x: midX, y: plot.minY, width: plot.width / 2, height: plot.height / 2)),
                         with: .color(AnalyticsPalette.accent.opacity(0.05)))

            // Grid and axis labels.
            for index in 0...4 {
                let fraction = CGFloat(index) / 4
                let y = plot.maxY - plot.height * fraction
                var horizontal = Path()
                horizontal.move(to: CGPoint(x: plot.minX, y: y))
                horizontal.addLine(to: CGPoint(x: plot.maxX, y: y))
                context.stroke(horizontal, with: .color(Color.secondary.opacity(index == 0 ? 0.3 : 0.16)),
                               style: StrokeStyle(lineWidth: 0.7, dash: [4, 4]))
                let yLabel = context.resolve(Text(percentText(yMax * Double(fraction)))
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(labelColor))
                context.draw(yLabel, at: CGPoint(x: plot.minX - 6, y: y), anchor: .trailing)

                let x = plot.minX + plot.width * fraction
                var vertical = Path()
                vertical.move(to: CGPoint(x: x, y: plot.minY))
                vertical.addLine(to: CGPoint(x: x, y: plot.maxY))
                context.stroke(vertical, with: .color(Color.secondary.opacity(index == 0 ? 0.3 : 0.16)),
                               style: StrokeStyle(lineWidth: 0.7, dash: [4, 4]))
                let xLabel = context.resolve(Text(percentText(xMax * Double(fraction)))
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(labelColor))
                context.draw(xLabel, at: CGPoint(x: x, y: plot.maxY + 12), anchor: .center)
            }

            // Quadrant midlines.
            var midVertical = Path()
            midVertical.move(to: CGPoint(x: midX, y: plot.minY))
            midVertical.addLine(to: CGPoint(x: midX, y: plot.maxY))
            context.stroke(midVertical, with: .color(Color.secondary.opacity(0.4)),
                           style: StrokeStyle(lineWidth: 0.8, dash: [4, 4]))
            var midHorizontal = Path()
            midHorizontal.move(to: CGPoint(x: plot.minX, y: midY))
            midHorizontal.addLine(to: CGPoint(x: plot.maxX, y: midY))
            context.stroke(midHorizontal, with: .color(Color.secondary.opacity(0.4)),
                           style: StrokeStyle(lineWidth: 0.8, dash: [4, 4]))

            let quadrants: [(String, CGPoint, UnitPoint)] = [
                ("低频高产", CGPoint(x: plot.minX + 6, y: plot.minY + 4), .topLeading),
                ("主力镜头", CGPoint(x: plot.maxX - 6, y: plot.minY + 4), .topTrailing),
                ("低频低产", CGPoint(x: plot.minX + 6, y: plot.maxY - 4), .bottomLeading),
                ("高频低产", CGPoint(x: plot.maxX - 6, y: plot.maxY - 4), .bottomTrailing)
            ]
            for (title, point, anchor) in quadrants {
                let text = context.resolve(Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(title == "主力镜头" ? AnalyticsPalette.accent : labelColor))
                context.draw(text, at: point, anchor: anchor)
            }

            // Bubbles.
            let maxCount = max(1, lenses.map(\.count).max() ?? 1)
            for lens in lenses {
                let x = plot.minX + plot.width * CGFloat(min(1, max(0, lens.share / xMax)))
                let y = plot.maxY - plot.height * CGFloat(min(1, max(0, lens.hitRate / yMax)))
                let radius = 7 + 15 * sqrt(CGFloat(lens.count) / CGFloat(maxCount))
                let color: Color = lens.hitRate >= yMax / 2 ? sage : (lens.share >= xMax / 2 ? slate : gray)
                let bubbleRect = CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)
                context.fill(Path(ellipseIn: bubbleRect), with: .color(color.opacity(0.55)))
                context.stroke(Path(ellipseIn: bubbleRect), with: .color(color), lineWidth: 1.5)

                var label = lens.name
                if label.count > 18 { label = String(label.prefix(17)) + "…" }
                let resolved = context.resolve(Text(label)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color(nsColor: .labelColor)))
                let labelY = y - radius - 10 < plot.minY + 12 ? y + radius + 11 : y - radius - 10
                let labelX = min(max(x, plot.minX + 44), plot.maxX - 44)
                context.draw(resolved, at: CGPoint(x: labelX, y: labelY))
            }

            let axisTitle = context.resolve(Text("使用占比")
                .font(.system(size: 10))
                .foregroundStyle(labelColor))
            context.draw(axisTitle, at: CGPoint(x: plot.midX, y: size.height - 6))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("器材出片效率气泡图，横轴使用占比，纵轴出片率")
    }
}

// MARK: - Annual activity
struct AnnualActivityCard: View {
    let snapshot: AnalyticsSnapshot
    let onPickDay: (String) -> Void

    private var subtitle: String {
        guard !snapshot.days.isEmpty else { return "尚无拍摄日期" }
        return "全年快门记录 · 连续拍摄 \(snapshot.longestStreak) 天"
    }

    var body: some View {
        DashboardCard(title: "年度拍摄活跃度", subtitle: subtitle, minHeight: 284) {
            YearHeatmapView(days: snapshot.days, onPick: onPickDay)
        }
    }
}

struct YearHeatmapView: View {
    let days: [AnalyticsSnapshot.DayStat]
    let onPick: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
                        .font(.system(size: 13, weight: .semibold))
                    Text("\(latest.total.formatted()) 张")
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    legend
                    if years.count > 1 {
                        Button {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { showOlderYears.toggle() }
                        } label: {
                            Label(showOlderYears ? "收起往年" : "往年（\(years.count - 1)）",
                                  systemImage: showOlderYears ? "chevron.up" : "chevron.down")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.borderless)
                        .help(showOlderYears ? "收起往年热力图" : "展开往年热力图")
                    }
                }
                SingleYearHeatmap(year: latest.year, days: latest.days, onPick: onPick)
                if showOlderYears {
                    ForEach(years.dropFirst()) { data in
                        Divider().padding(.vertical, 4)
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(String(data.year)) 年")
                                .font(.system(size: 13, weight: .semibold))
                            Text("\(data.total.formatted()) 张")
                                .font(.system(size: 12))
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
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 96, alignment: .leading)
        }
    }

    private var legend: some View {
        HStack(spacing: 3) {
            Text("少")
            ForEach([0.16, 0.36, 0.58, 0.78, 0.95], id: \.self) { opacity in
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(AnalyticsPalette.accent.opacity(opacity))
                    .frame(width: 8, height: 8)
            }
            Text("多")
        }
        .font(.system(size: 10))
        .foregroundStyle(.tertiary)
    }
}

struct SingleYearHeatmap: View {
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
        var weeks = 1
        var maxCount = 1
        var monthStarts: [(month: Int, week: Int)] = []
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
        for month in 1...12 {
            if let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)) {
                let offset = calendar.dateComponents([.day], from: jan1, to: first).day ?? 0
                grid.monthStarts.append((month, (leading + offset) / 7))
            }
        }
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
        guard count > 0 else { return Color.secondary.opacity(0.09) }
        let ratio = Double(count) / Double(maxCount)
        return AnalyticsPalette.accent.opacity(0.16 + 0.79 * ratio)
    }

    var body: some View {
        let grid = makeGrid()
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geo in
                let left: CGFloat = 24
                let top: CGFloat = 18
                let stride = max(5, min(16, (geo.size.width - left) / CGFloat(max(1, grid.weeks))))
                let cell = stride - 2.4
                let height = top + CGFloat(7) * stride + 4
                Canvas { context, size in
                    let labelColor = Color(nsColor: .tertiaryLabelColor)
                    let weekdays = ["一", "二", "三", "四", "五", "六", "日"]
                    for (row, day) in weekdays.enumerated() {
                        let text = context.resolve(Text(day)
                            .font(.system(size: 9))
                            .foregroundStyle(labelColor))
                        context.draw(text, at: CGPoint(x: 9, y: top + (CGFloat(row) + 0.5) * stride))
                    }
                    for (month, week) in grid.monthStarts {
                        let x = min(left + CGFloat(week) * stride + 1, size.width - 16)
                        let text = context.resolve(Text("\(month)月")
                            .font(.system(size: 9))
                            .foregroundStyle(labelColor))
                        context.draw(text, at: CGPoint(x: x, y: 9), anchor: .leading)
                    }
                    for item in grid.cells where item.count >= 0 {
                        let rect = CGRect(x: left + CGFloat(item.week) * stride,
                                          y: top + CGFloat(item.row) * stride,
                                          width: cell, height: cell)
                        let path = Path(roundedRect: rect, cornerRadius: 2)
                        let isHovered = hoveredCell?.week == item.week && hoveredCell?.row == item.row
                        context.fill(path, with: .color(cellColor(count: item.count, max: grid.maxCount)))
                        if isHovered {
                            context.stroke(path, with: .color(.primary.opacity(0.8)), lineWidth: 1.2)
                        }
                    }
                }
                .frame(width: geo.size.width, height: height)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        let week = Int((location.x - left) / stride)
                        let row = Int((location.y - top) / stride)
                        if week >= 0, row >= 0, row < 7,
                           let hit = grid.cells.first(where: { $0.week == week && $0.row == row }),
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
                    let week = Int((value.location.x - left) / stride)
                    let row = Int((value.location.y - top) / stride)
                    if let hit = grid.cells.first(where: { $0.week == week && $0.row == row }),
                       let stat = hit.stat {
                        onPick(stat.day)
                    }
                })
                .accessibilityLabel("\(year) 年每日快门热力图")
            }
            .frame(height: 142)

            HStack(spacing: 6) {
                if let hovered {
                    Text(hovered.day).monospacedDigit()
                    Text("\(hovered.count) 张 · \(byteText(hovered.bytes))")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(year) 年 1 月至 12 月")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Text("点击任意一天跳转快筛")
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 11))
            .lineLimit(1)
        }
    }
}
