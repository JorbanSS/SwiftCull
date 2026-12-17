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

private enum AnalyticsPalette {
    /// 单一强调色：胶片琥珀暖橙 #D97706
    static let accent = Color(red: 217 / 255, green: 119 / 255, blue: 6 / 255)

    static func cardFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(nsColor: .underPageBackgroundColor) : Color(nsColor: .windowBackgroundColor)
    }

    static func pageFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(nsColor: .windowBackgroundColor) : Color(nsColor: .underPageBackgroundColor)
    }

    static func border(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)
    }

    static let track = Color.secondary.opacity(0.14)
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
    @Bindable var library: Library
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        statsContent
            .background(AnalyticsPalette.pageFill(colorScheme))
            .sheet(isPresented: $library.showReport) {
                if let snapshot = library.analyticsSnapshot {
                    ReportSheet(library: library, snapshot: snapshot)
                }
            }
    }

    private var statsContent: some View {
        GeometryReader { proxy in
            ScrollView {
                if let snapshot = library.analyticsSnapshot {
                    let available = min(max(proxy.size.width - 48, 0), 1400)
                    content(snapshot, available: available)
                        .padding(.horizontal, 24)
                        .padding(.top, 18)
                        .padding(.bottom, 30)
                        .frame(maxWidth: 1448)
                        .frame(maxWidth: .infinity)
                } else {
                    Text(library.analyticsProgress != nil ? "正在分析图库数据…" : "暂无图库统计数据")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 320)
                }
            }
        }
    }

    @ViewBuilder
    private func content(_ snapshot: AnalyticsSnapshot, available: CGFloat) -> some View {
        let wide = available >= 1040
        let twoColumn = available >= 820
        VStack(spacing: 16) {
            if twoColumn {
                HStack(alignment: .top, spacing: 16) {
                    StorageCullingCard(snapshot: snapshot)
                        .frame(maxWidth: .infinity)
                    ColorDNACard(snapshot: snapshot)
                        .frame(maxWidth: .infinity)
                }
            } else {
                StorageCullingCard(snapshot: snapshot)
                ColorDNACard(snapshot: snapshot)
            }

            if wide {
                HStack(alignment: .top, spacing: 16) {
                    FocalViewfinderCard(snapshot: snapshot)
                        .frame(maxWidth: .infinity)
                    FootprintCard(snapshot: snapshot) { library.showsFootprintMap = true }
                        .frame(maxWidth: .infinity)
                    LensCard(snapshot: snapshot) { lens in
                        library.applyQuickFilter(PhotoFilter(lens: lens))
                    }
                    .frame(maxWidth: .infinity)
                }
            } else if twoColumn {
                HStack(alignment: .top, spacing: 16) {
                    FocalViewfinderCard(snapshot: snapshot)
                        .frame(maxWidth: .infinity)
                    FootprintCard(snapshot: snapshot) { library.showsFootprintMap = true }
                        .frame(maxWidth: .infinity)
                }
                LensCard(snapshot: snapshot) { lens in
                    library.applyQuickFilter(PhotoFilter(lens: lens))
                }
            } else {
                FocalViewfinderCard(snapshot: snapshot)
                FootprintCard(snapshot: snapshot) { library.showsFootprintMap = true }
                LensCard(snapshot: snapshot) { lens in
                    library.applyQuickFilter(PhotoFilter(lens: lens))
                }
            }

            if wide {
                HStack(alignment: .top, spacing: 16) {
                    FocalEvolutionCard(snapshot: snapshot)
                        .frame(maxWidth: .infinity)
                    GearEfficiencyCard(snapshot: snapshot)
                        .frame(width: max(360, available * 0.39))
                }
            } else {
                FocalEvolutionCard(snapshot: snapshot)
                GearEfficiencyCard(snapshot: snapshot)
            }

            AnnualActivityCard(snapshot: snapshot) { day in
                library.applyQuickFilter(PhotoFilter(day: day))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: snapshot)
    }
}

// MARK: - Card container

private struct DashboardCard<Content: View>: View {
    let title: String
    var subtitle: String?
    var minHeight: CGFloat = 0
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.bottom, 14)
            content()
            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
        .background(AnalyticsPalette.cardFill(colorScheme),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(AnalyticsPalette.border(colorScheme), lineWidth: 1)
        )
    }
}

// MARK: - Storage & culling

private struct StorageCullingCard: View {
    let snapshot: AnalyticsSnapshot

    private var freedGB: Double { Double(snapshot.ledger.totalFreedBytes) / 1_000_000_000 }

    private var cardEquivalent: String {
        let gb = freedGB
        guard gb >= 1 else { return "清理废片后自动累计" }
        if gb >= 32 {
            let sizes = [32, 64, 128, 256, 512, 1024, 2048]
            let size = sizes.last { Double($0) <= gb } ?? 32
            return "≈ 省下一张 \(size) GB 存储卡"
        }
        return String(format: "≈ 省下 %.1f GB 存储卡空间", gb)
    }

    var body: some View {
        DashboardCard(title: "存储与筛选", subtitle: "全图库空间释放与快筛漏斗", minHeight: 296) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(String(format: "%.1f", freedGB))
                            .font(.system(size: 38, weight: .bold))
                            .monospacedDigit()
                        Text("GB 已释放")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    Text("全图库 \(snapshot.funnel.totalCount.formatted()) 张 · 总容量 \(gbText(snapshot.funnel.totalBytes)) GB")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                FunnelFlowView(snapshot: snapshot)

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    insightRow(icon: "sdcard",
                               text: "已释放 \(String(format: "%.1f", freedGB)) GB \(cardEquivalent)")
                    if let burst = snapshot.burstInsight {
                        let seconds = max(1, Int(burst.duration.rounded()))
                        insightRow(icon: "bolt.fill",
                                   text: "连拍克星：\(seconds) 秒内连按 \(burst.maxShotCount) 次快门，最终只留 \(burst.maxRunKept) 张 · 首图命中率 \(percentText(burst.firstShotHitRate))")
                    }
                    insightRow(icon: "trash",
                               text: snapshot.binCount > 0
                                ? "回收站待清理 \(byteText(snapshot.binBytes)) · \(snapshot.binCount) 张"
                                : "回收站已清空")
                }
            }
        }
    }

    private func insightRow(icon: String, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 14)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .monospacedDigit()
            Spacer(minLength: 0)
        }
    }
}

private struct FunnelFlowView: View {
    let snapshot: AnalyticsSnapshot

    private struct Stage {
        let title: String
        let value: String
        let detail: String
        let weight: CGFloat
        let height: CGFloat
        let highlighted: Bool
    }

    private var stages: [Stage] {
        let exportDetail = snapshot.ledger.exportSavedBytes > 0
            ? "节省 \(gbText(snapshot.ledger.exportSavedBytes)) GB"
            : "尚未导出"
        return [
            Stage(title: "导入", value: "\(snapshot.funnel.totalCount.formatted()) 张",
                  detail: "\(gbText(snapshot.funnel.totalBytes)) GB",
                  weight: 1.0, height: 100, highlighted: false),
            Stage(title: "快筛保留", value: "\(snapshot.funnel.keptCount.formatted()) 张",
                  detail: "留存 \(percentText(snapshot.funnel.retention))",
                  weight: 0.82, height: 84, highlighted: false),
            Stage(title: "三星以上", value: "\(snapshot.funnel.premiumCount.formatted()) 张",
                  detail: "精品 \(percentText(snapshot.funnel.premiumRate))",
                  weight: 0.64, height: 68, highlighted: true),
            Stage(title: "压缩导出", value: "\(snapshot.ledger.exportCount) 次",
                  detail: exportDetail, weight: 0.48, height: 54,
                  highlighted: snapshot.ledger.exportSavedBytes > 0)
        ]
    }

    var body: some View {
        GeometryReader { geo in
            let connectorWidth: CGFloat = 16
            let connections = connectorWidth * CGFloat(max(0, stages.count - 1))
            let totalWeight = stages.reduce(0) { $0 + $1.weight }
            let usable = max(120, geo.size.width - connections)
            HStack(alignment: .center, spacing: 0) {
                ForEach(Array(stages.enumerated()), id: \.offset) { index, stage in
                    if index > 0 {
                        TaperedConnector()
                            .fill(Color.secondary.opacity(index == 3 && stage.highlighted
                                                          ? 0.28 : 0.13))
                            .frame(width: connectorWidth, height: 46)
                    }
                    stageBox(stage)
                        .frame(width: max(68, usable * stage.weight / totalWeight),
                               height: stage.height)
                }
            }
            .frame(width: geo.size.width, height: 100, alignment: .leading)
        }
        .frame(height: 108)
    }

    private func stageBox(_ stage: Stage) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(stage.title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(stage.value)
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(stage.detail)
                .font(.system(size: 10))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.62)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(stage.highlighted ? AnalyticsPalette.accent.opacity(0.10) : Color.secondary.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(stage.highlighted ? AnalyticsPalette.accent.opacity(0.35) : Color.secondary.opacity(0.12),
                              lineWidth: 1)
        )
    }
}

private struct TaperedConnector: Shape {
    func path(in rect: CGRect) -> Path {
        let inset = rect.height * 0.16
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + 2))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + inset))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - inset))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - 2))
        path.closeSubpath()
        return path
    }
}

// MARK: - Color DNA & sun arc

private struct ColorDNACard: View {
    let snapshot: AnalyticsSnapshot

    var body: some View {
        DashboardCard(title: "色彩基因与光影时钟",
                      subtitle: "\(snapshot.colorDNAScope)色调与 24 小时拍摄分布", minHeight: 296) {
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 10) {
                    sectionLabel("色调光谱")
                    FilmStripView(items: snapshot.colorDNA)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 10) {
                    sectionLabel("光影时钟")
                    SunArcView(hours: snapshot.hours)
                        .frame(height: 128)
                    SunArcCaption(hours: snapshot.hours)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
    }
}

private struct FilmStripView: View {
    let items: [AnalyticsSnapshot.ColorDNAItem]

    var body: some View {
        if items.isEmpty {
            Text("暂无法提取年度色调，需要更多照片")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 108, alignment: .leading)
        } else {
            let colors = Array(items.prefix(5))
            VStack(alignment: .leading, spacing: 10) {
                GeometryReader { geo in
                    let spacing: CGFloat = 3
                    let total = max(0.0001, colors.reduce(0) { $0 + $1.share })
                    let usable = max(40, geo.size.width - spacing * CGFloat(max(0, colors.count - 1)))
                    let widths = colors.map { max(4, usable * CGFloat($0.share / total)) }
                    HStack(alignment: .center, spacing: spacing) {
                        ForEach(Array(colors.enumerated()), id: \.element.id) { index, item in
                            FilmFrame(item: item, holes: max(2, Int(widths[index] / 14)))
                                .frame(width: widths[index])
                        }
                    }
                    .frame(width: geo.size.width, alignment: .leading)
                }
                .frame(height: 78)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 58), spacing: 8, alignment: .leading)],
                          alignment: .leading, spacing: 8) {
                    ForEach(colors) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                    .fill(Color(red: item.red / 255, green: item.green / 255, blue: item.blue / 255))
                                    .frame(width: 8, height: 8)
                                Text(item.name)
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.72)
                            }
                            Text("\(percentText(item.share)) · \(item.hex)")
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.65)
                        }
                    }
                }
            }
        }
    }
}

private struct FilmFrame: View {
    let item: AnalyticsSnapshot.ColorDNAItem
    let holes: Int

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(Color(red: item.red / 255, green: item.green / 255, blue: item.blue / 255))
            VStack {
                sprockets
                Spacer(minLength: 0)
                sprockets
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 3)
        }
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
    }

    private var sprockets: some View {
        HStack(spacing: 4) {
            ForEach(0..<holes, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(Color.white.opacity(0.78))
                    .frame(maxWidth: .infinity)
                    .frame(height: 4)
            }
        }
    }
}

private struct SunArcView: View {
    let hours: [AnalyticsSnapshot.HourStat]

    var body: some View {
        Canvas { context, size in
            let width = size.width
            let baseline = size.height - 16
            let center = CGPoint(x: width / 2, y: baseline)
            let radius = min(width / 2 - 12, baseline - 8)
            guard radius > 10 else { return }
            func point(_ angle: Double, _ r: CGFloat? = nil) -> CGPoint {
                let distance = r ?? radius
                return CGPoint(x: center.x + cos(angle) * distance,
                               y: center.y - sin(angle) * distance)
            }
            let maxCount = max(1, hours.map(\.count).max() ?? 1)

            // Beam wedges per hour.
            for item in hours where item.count > 0 {
                let a0 = Double.pi * (1 - Double(item.hour) / 24)
                let a1 = Double.pi * (1 - Double(item.hour + 1) / 24)
                var wedge = Path()
                wedge.move(to: center)
                let steps = 4
                for step in 0...steps {
                    let angle = a0 + (a1 - a0) * Double(step) / Double(steps)
                    wedge.addLine(to: point(angle))
                }
                wedge.closeSubpath()
                let ratio = Double(item.count) / Double(maxCount)
                let golden = (16..<19).contains(item.hour)
                let opacity = (0.10 + 0.38 * ratio) * (golden ? 1.35 : 1.0)
                context.fill(wedge, with: .color(AnalyticsPalette.accent.opacity(min(0.78, opacity))))
            }

            // Horizon.
            var horizon = Path()
            horizon.move(to: CGPoint(x: center.x - radius - 6, y: baseline))
            horizon.addLine(to: CGPoint(x: center.x + radius + 6, y: baseline))
            context.stroke(horizon, with: .color(Color.secondary.opacity(0.35)), lineWidth: 0.8)

            // Sun path arc.
            var arc = Path()
            for step in 0...72 {
                let angle = Double.pi * Double(step) / 72
                let p = point(angle)
                if step == 0 { arc.move(to: p) } else { arc.addLine(to: p) }
            }
            context.stroke(arc, with: .color(Color.secondary.opacity(0.35)), lineWidth: 1)

            // Highlight the golden-hour arc segment.
            var goldenArc = Path()
            let start = Double.pi * (1 - 19.0 / 24)
            let end = Double.pi * (1 - 16.0 / 24)
            for step in 0...16 {
                let angle = start + (end - start) * Double(step) / 16
                let p = point(angle)
                if step == 0 { goldenArc.move(to: p) } else { goldenArc.addLine(to: p) }
            }
            context.stroke(goldenArc, with: .color(AnalyticsPalette.accent), lineWidth: 2)

            // Sun marker at the peak hour.
            if let peak = hours.max(by: { $0.count < $1.count }), peak.count > 0 {
                let angle = Double.pi * (1 - (Double(peak.hour) + 0.5) / 24)
                let p = point(angle)
                context.fill(Path(ellipseIn: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)),
                             with: .color(AnalyticsPalette.accent))
            }

            // Hour ticks and labels.
            for hour in [0, 6, 12, 18, 24] {
                let angle = Double.pi * (1 - Double(hour) / 24)
                let outer = point(angle)
                var tick = Path()
                tick.move(to: point(angle, radius - 3))
                tick.addLine(to: point(angle, radius + 2))
                context.stroke(tick, with: .color(Color.secondary.opacity(0.4)), lineWidth: 0.8)
                let label = context.resolve(Text(String(format: "%02d", hour))
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(Color(nsColor: .tertiaryLabelColor)))
                context.draw(label, at: CGPoint(x: outer.x, y: baseline + 10))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("24 小时光影时钟，黄金时刻为 16 点到 19 点")
    }
}

private struct SunArcCaption: View {
    let hours: [AnalyticsSnapshot.HourStat]

    private var peak: AnalyticsSnapshot.HourStat? {
        hours.max { $0.count < $1.count }.flatMap { $0.count > 0 ? $0 : nil }
    }

    private var goldenShare: Double {
        let total = hours.reduce(0) { $0 + $1.count }
        guard total > 0 else { return 0 }
        let golden = hours.filter { (16..<19).contains($0.hour) }.reduce(0) { $0 + $1.count }
        return Double(golden) / Double(total)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("蓝调")
                Spacer()
                Text("正午硬光")
                Spacer()
                Text("黄金时刻")
            }
            .font(.system(size: 10))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 6)

            if let peak {
                Text("16–19 点占 \(percentText(goldenShare)) · 峰值 \(String(format: "%02d:00", peak.hour))")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            } else {
                Text("暂无拍摄时间")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Focal viewfinder

private struct FocalViewfinderCard: View {
    let snapshot: AnalyticsSnapshot

    private var subtitle: String {
        if let top = snapshot.topFocal {
            return "最常用 \(top.label) · 占比 \(percentText(top.share))"
        }
        return "常用视角与取景框线"
    }

    private var topItems: [AnalyticsSnapshot.FocalItem] {
        snapshot.focal.filter { $0.count > 0 }.sorted {
            $0.count != $1.count ? $0.count > $1.count : $0.shortLabel < $1.shortLabel
        }.prefix(3).map { $0 }
    }

    var body: some View {
        DashboardCard(title: "焦段分布", subtitle: subtitle, minHeight: 320) {
            VStack(alignment: .leading, spacing: 12) {
                FocalViewfinderCanvas(items: snapshot.focal, top: snapshot.topFocal)
                    .frame(height: 190)
                if topItems.isEmpty {
                    Text("还没有可用的焦距信息")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 14) {
                        ForEach(topItems) { item in
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                Text(item.label)
                                    .font(.system(size: 12, weight: .medium))
                                    .monospacedDigit()
                                Text("\(item.count.formatted()) 张 · \(percentText(item.share))")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                    .lineLimit(1)
                            }
                        }
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                }
            }
        }
    }
}

private struct FocalViewfinderCanvas: View {
    let items: [AnalyticsSnapshot.FocalItem]
    let top: AnalyticsSnapshot.FocalItem?

    private func focalValue(_ short: String) -> CGFloat? {
        switch short {
        case "16": return 16
        case "24": return 24
        case "35": return 35
        case "50": return 50
        case "85": return 85
        case "135": return 135
        case "200": return 200
        case "300+": return 300
        default: return nil
        }
    }

    var body: some View {
        Canvas { context, size in
            let active = items.filter { $0.count > 0 }.compactMap { item -> (AnalyticsSnapshot.FocalItem, CGFloat)? in
                guard let focal = focalValue(item.shortLabel) else { return nil }
                return (item, focal)
            }.sorted { $0.1 < $1.1 }
            let outer = CGRect(origin: .zero, size: size).insetBy(dx: 8, dy: 6)
            let dashed = Path(roundedRect: outer, cornerRadius: 4)
            context.stroke(dashed, with: .color(Color.secondary.opacity(0.28)),
                           style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))

            guard !active.isEmpty else {
                let text = context.resolve(Text("暂无焦距信息")
                    .font(.system(size: 12))
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor)))
                context.draw(text, at: CGPoint(x: size.width / 2, y: size.height / 2))
                return
            }

            let maxWidth = min(outer.width - 22, (outer.height - 22) * 1.5)
            let maxHeight = maxWidth * 2 / 3
            let center = CGPoint(x: outer.midX, y: outer.midY)

            for (item, focal) in active {
                let scale = min(1, 24 / focal)
                let width = maxWidth * scale
                let height = maxHeight * scale
                let rect = CGRect(x: center.x - width / 2, y: center.y - height / 2,
                                  width: width, height: height)
                let path = Path(roundedRect: rect, cornerRadius: 2)
                let isTop = item.shortLabel == top?.shortLabel
                context.fill(path, with: .color(isTop ? AnalyticsPalette.accent.opacity(0.08)
                                                        : Color.secondary.opacity(0.025)))
                context.stroke(path,
                               with: .color(isTop ? AnalyticsPalette.accent : Color.secondary.opacity(0.35)),
                               lineWidth: isTop ? 2 : 1)

                if isTop {
                    var thirds = Path()
                    for fraction in [CGFloat(1) / 3, CGFloat(2) / 3] {
                        let x = rect.minX + rect.width * fraction
                        let y = rect.minY + rect.height * fraction
                        thirds.move(to: CGPoint(x: x, y: rect.minY))
                        thirds.addLine(to: CGPoint(x: x, y: rect.maxY))
                        thirds.move(to: CGPoint(x: rect.minX, y: y))
                        thirds.addLine(to: CGPoint(x: rect.maxX, y: y))
                    }
                    context.stroke(thirds, with: .color(AnalyticsPalette.accent.opacity(0.32)), lineWidth: 0.7)

                    var cross = Path()
                    cross.move(to: CGPoint(x: center.x - 4, y: center.y))
                    cross.addLine(to: CGPoint(x: center.x + 4, y: center.y))
                    cross.move(to: CGPoint(x: center.x, y: center.y - 4))
                    cross.addLine(to: CGPoint(x: center.x, y: center.y + 4))
                    context.stroke(cross, with: .color(AnalyticsPalette.accent), lineWidth: 1)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("焦段取景框线图，最常用 \(top?.label ?? "无")")
    }
}

// MARK: - Footprint & map

private struct FootprintMapEntryButton: View {
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "map")
                .font(.system(size: 13, weight: .medium))
                .frame(width: 26, height: 26)
                .contentShape(.circle)
        }
        .buttonStyle(FootprintGhostButtonStyle(hovering: hovering, reduceMotion: reduceMotion))
        .onHover { hovering = $0 }
        .help("打开足迹地图")
        .accessibilityLabel("打开足迹地图")
    }
}

private struct FootprintGhostButtonStyle: ButtonStyle {
    let hovering: Bool
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(configuration.isPressed ? Color.primary : (hovering ? Color.primary : Color.secondary))
            .background(Color.primary.opacity(configuration.isPressed ? 0.18 : (hovering ? 0.09 : 0)),
                        in: Circle())
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
    }
}

private struct FootprintCard: View {
    let snapshot: AnalyticsSnapshot
    let onOpenMap: () -> Void

    var body: some View {
        DashboardCard(title: "拍摄足迹",
                      subtitle: snapshot.locatedCount > 0 ? "已识别 \(snapshot.locatedCount) 张照片的地点" : "按国家、省份与城市统计",
                      minHeight: 320) {
            VStack(alignment: .leading, spacing: 12) {
                FootprintMapView(points: snapshot.geoPoints)
                    .frame(height: 142)
                GeoStatsView(countries: snapshot.countries,
                             provinces: snapshot.provinces,
                             cities: snapshot.cities)
            }
        }
        .overlay(alignment: .topTrailing) {
            FootprintMapEntryButton(action: onOpenMap)
                .padding(.top, 14)
                .padding(.trailing, 14)
        }
    }
}

private struct FootprintMapView: View {
    let points: [AnalyticsSnapshot.GeoPoint]

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2)
            let mapPath = Path(roundedRect: rect, cornerRadius: 8)
            context.fill(mapPath, with: .color(Color.secondary.opacity(0.055)))
            context.stroke(mapPath, with: .color(Color(nsColor: .separatorColor).opacity(0.45)), lineWidth: 0.8)

            context.drawLayer { layer in
                layer.clip(to: mapPath)
                // Minimal contour lines.
                for index in 0..<4 {
                    var contour = Path()
                    let baseY = rect.minY + rect.height * (0.18 + 0.21 * CGFloat(index))
                    let amplitude = rect.height * 0.055
                    let frequency = 1.4 + 0.45 * Double(index)
                    var x = rect.minX
                    var first = true
                    while x <= rect.maxX {
                        let t = Double((x - rect.minX) / rect.width)
                        let y = baseY + sin(t * Double.pi * frequency + Double(index) * 1.3) * amplitude
                        let point = CGPoint(x: x, y: y)
                        if first {
                            contour.move(to: point)
                            first = false
                        } else {
                            contour.addLine(to: point)
                        }
                        x += 5
                    }
                    layer.stroke(contour,
                                 with: .color(Color(nsColor: .separatorColor).opacity(0.55)),
                                 lineWidth: 0.8)
                }
            }

            guard !points.isEmpty else {
                let text = context.resolve(Text("添加照片地址后显示足迹地图")
                    .font(.system(size: 12))
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor)))
                context.draw(text, at: CGPoint(x: rect.midX, y: rect.midY))
                return
            }

            let inset = rect.insetBy(dx: 26, dy: 20)
            let lats = points.map(\.latitude)
            let lons = points.map(\.longitude)
            var minLat = lats.min() ?? 0, maxLat = lats.max() ?? 0
            var minLon = lons.min() ?? 0, maxLon = lons.max() ?? 0
            if maxLat - minLat < 0.05 { minLat -= 0.5; maxLat += 0.5 }
            if maxLon - minLon < 0.05 { minLon -= 0.5; maxLon += 0.5 }
            let latPadding = (maxLat - minLat) * 0.12
            let lonPadding = (maxLon - minLon) * 0.12
            minLat -= latPadding; maxLat += latPadding
            minLon -= lonPadding; maxLon += lonPadding

            for (index, point) in points.prefix(4).enumerated() {
                let x = inset.minX + CGFloat((point.longitude - minLon) / max(0.0001, maxLon - minLon)) * inset.width
                let y = inset.maxY - CGFloat((point.latitude - minLat) / max(0.0001, maxLat - minLat)) * inset.height
                let location = CGPoint(x: x, y: y)

                context.fill(Path(ellipseIn: CGRect(x: x - 7, y: y - 7, width: 14, height: 14)),
                             with: .color(AnalyticsPalette.accent.opacity(0.18)))
                context.fill(Path(ellipseIn: CGRect(x: x - 3.5, y: y - 3.5, width: 7, height: 7)),
                             with: .color(AnalyticsPalette.accent))
                context.stroke(Path(ellipseIn: CGRect(x: x - 3.5, y: y - 3.5, width: 7, height: 7)),
                               with: .color(Color(nsColor: .windowBackgroundColor)), lineWidth: 1)

                let label = context.resolve(Text("\(point.name) · \(point.count)")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color(nsColor: .labelColor)))
                let labelX = min(max(x + 8, rect.minX + 46), rect.maxX - 46)
                let labelY = y < rect.minY + 22 ? y + 13 : y - 11
                context.draw(label, at: CGPoint(x: labelX, y: labelY))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("拍摄足迹地图，共 \(points.count) 个地点")
    }
}

private struct GeoStatsView: View {
    let countries: [AnalyticsSnapshot.GeoStat]
    let provinces: [AnalyticsSnapshot.GeoStat]
    let cities: [AnalyticsSnapshot.GeoStat]

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            column("国家", items: countries)
            column("省份", items: provinces)
            column("城市", items: cities)
        }
    }

    private func column(_ title: String, items: [AnalyticsSnapshot.GeoStat]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            if items.isEmpty {
                Text("暂无")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            } else {
                ForEach(items.prefix(2)) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(item.name)
                            .font(.system(size: 12))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 2)
                        Text("\(item.count)")
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Lenses

private struct LensCard: View {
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

private struct FocalEvolutionCard: View {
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

private struct GearEfficiencyCard: View {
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

private struct GearEfficiencyCanvas: View {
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
            let faint = Color(nsColor: .tertiaryLabelColor)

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

private struct AnnualActivityCard: View {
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
                        .font(.system(size: 13, weight: .semibold))
                    Text("\(latest.total.formatted()) 张")
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    legend
                    if years.count > 1 {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) { showOlderYears.toggle() }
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
