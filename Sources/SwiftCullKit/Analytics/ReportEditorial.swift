import AppKit
import CoreGraphics
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct ReportEditorialView: View {
    let theme: ReportTheme
    let title: String
    let snapshot: AnalyticsSnapshot
    let images: [CGImage]
    let date: Date

    private var contentWidth: CGFloat { 976 }

    var body: some View {
        ZStack {
            theme.background
            VStack(alignment: .leading, spacing: 16) {
                header
                photos
                metrics
                storageCard
                HStack(alignment: .top, spacing: 16) {
                    colorCard
                    sunCard
                }
                HStack(alignment: .top, spacing: 16) {
                    focalCard
                    footprintCard
                }
                lensCard
                heatmapCard
                footer
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 52)
            .padding(.top, 42)
            .padding(.bottom, 30)
        }
        .foregroundStyle(theme.primary)
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 5) {
                Text("SWIFTCULL")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .tracking(4)
                    .foregroundStyle(theme.secondary)
                Text(title)
                    .font(.system(size: 38, weight: .heavy))
                    .foregroundStyle(theme.primary)
                Text("\(snapshot.scopeTitle) · \(snapshot.funnel.totalCount.formatted()) 张照片 · \(reportDate(date))")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(theme.secondary)
            }
            Spacer()
            Text("留存 \(ReportFormat.percent(snapshot.funnel.retention)) · 连续拍摄 \(snapshot.longestStreak) 天")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(theme.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(theme.surface, in: Capsule())
                .overlay(Capsule().strokeBorder(theme.border, lineWidth: 1))
                .padding(.top, 4)
        }
    }

    private var photos: some View {
        HStack(spacing: 10) {
            ReportPhoto(image: images.first, width: 632, height: 350, corner: 12)
            VStack(spacing: 10) {
                ReportPhoto(image: images.count > 1 ? images[1] : nil, width: 334, height: 170, corner: 12)
                ReportPhoto(image: images.count > 2 ? images[2] : nil, width: 334, height: 170, corner: 12)
            }
        }
    }

    private var metrics: some View {
        HStack(spacing: 0) {
            metric("累计释放", String(format: "%.1f GB", Double(snapshot.ledger.totalFreedBytes) / 1_000_000_000), accent: true)
            metricDivider
            metric("拍摄张数", "\(snapshot.funnel.totalCount.formatted()) 张")
            metricDivider
            metric("快筛留存", ReportFormat.percent(snapshot.funnel.retention))
            metricDivider
            metric("连续拍摄", "\(snapshot.longestStreak) 天")
        }
        .padding(.vertical, 13)
        .padding(.horizontal, 18)
        .background(theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
    }

    private var metricDivider: some View {
        Rectangle().fill(theme.border).frame(width: 1, height: 40)
    }

    private func metric(_ title: String, _ value: String, accent: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(theme.secondary)
            Text(value)
                .font(.system(size: 25, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(accent ? theme.accent : theme.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var storageCard: some View {
        card {
            VStack(alignment: .leading, spacing: 12) {
                sectionHeader("存储与筛选", "快筛漏斗与清理记录")
                HStack(alignment: .bottom, spacing: 12) {
                    funStage("导入", "\(snapshot.funnel.totalCount.formatted()) 张",
                             "\(ReportFormat.gb(snapshot.funnel.totalBytes)) GB",
                             width: 300, height: 96, highlighted: false)
                    funStage("快筛保留", "\(snapshot.funnel.keptCount.formatted()) 张",
                             "留存 \(ReportFormat.percent(snapshot.funnel.retention))",
                             width: 240, height: 82, highlighted: false)
                    funStage("三星以上", "\(snapshot.funnel.premiumCount.formatted()) 张",
                             "精品 \(ReportFormat.percent(snapshot.funnel.premiumRate))",
                             width: 190, height: 68, highlighted: true)
                    funStage("压缩导出", "\(snapshot.ledger.exportCount) 次",
                             snapshot.ledger.exportSavedBytes > 0
                                ? "节省 \(ReportFormat.gb(snapshot.ledger.exportSavedBytes)) GB" : "尚未导出",
                             width: 146, height: 56,
                             highlighted: snapshot.ledger.exportSavedBytes > 0)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("已释放 \(String(format: "%.1f", Double(snapshot.ledger.totalFreedBytes) / 1_000_000_000)) GB \(cardEquivalent)")
                        .font(.system(size: 11))
                        .foregroundStyle(theme.secondary)
                    if let burst = snapshot.burstInsight {
                        Text("连拍克星：\(max(1, Int(burst.duration.rounded()))) 秒内连按 \(burst.maxShotCount) 次快门，最终只留 \(burst.maxRunKept) 张 · 首图命中率 \(ReportFormat.percent(burst.firstShotHitRate))")
                            .font(.system(size: 11))
                            .foregroundStyle(theme.secondary)
                    }
                    Text(snapshot.binCount > 0
                         ? "回收站待清理 \(ReportFormat.bytes(snapshot.binBytes)) · \(snapshot.binCount) 张"
                         : "回收站已清空")
                        .font(.system(size: 11))
                        .foregroundStyle(theme.secondary)
                }
                .monospacedDigit()
            }
        }
    }

    private var cardEquivalent: String {
        let gb = Double(snapshot.ledger.totalFreedBytes) / 1_000_000_000
        guard gb >= 32 else { return gb >= 1 ? String(format: "≈ 省下 %.1f GB 存储卡空间", gb) : "" }
        let sizes = [32, 64, 128, 256, 512, 1024, 2048]
        let size = sizes.last { Double($0) <= gb } ?? 32
        return "≈ 省下一张 \(size) GB 存储卡"
    }

    private func funStage(_ title: String, _ value: String, _ detail: String,
                          width: CGFloat, height: CGFloat, highlighted: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(theme.secondary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 15, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(highlighted ? theme.accent : theme.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(detail)
                .font(.system(size: 9))
                .monospacedDigit()
                .foregroundStyle(theme.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .frame(width: width, height: height, alignment: .leading)
        .background(highlighted ? theme.accent.opacity(0.10) : theme.primary.opacity(0.045),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(highlighted ? theme.accent.opacity(0.35) : theme.border, lineWidth: 1))
    }

    private var colorCard: some View {
        card(size: CGSize(width: 480, height: 228)) {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader("色彩基因", "\(snapshot.colorDNAScope)色调")
                if snapshot.colorDNA.isEmpty {
                    Text("暂无法提取年度色调")
                        .font(.system(size: 12))
                        .foregroundStyle(theme.secondary)
                        .frame(maxWidth: .infinity, minHeight: 120, alignment: .leading)
                } else {
                    let colors = Array(snapshot.colorDNA.prefix(5))
                    ReportFilmStrip(items: colors)
                        .frame(width: 444, height: 58)
                    ReportColorLegend(items: colors, theme: theme)
                }
            }
        }
    }

    private var sunCard: some View {
        card(size: CGSize(width: 480, height: 228)) {
            VStack(alignment: .leading, spacing: 8) {
                sectionHeader("光影时钟", "24 小时拍摄分布")
                ReportSunArc(hours: snapshot.hours, theme: theme)
                    .frame(width: 444, height: 106)
                HStack {
                    Text("蓝调")
                    Spacer()
                    Text("正午硬光")
                    Spacer()
                    Text("黄金时刻")
                }
                .font(.system(size: 9))
                .foregroundStyle(theme.secondary)
                .padding(.horizontal, 6)
                Text(sunCaption)
                    .font(.system(size: 10))
                    .foregroundStyle(theme.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
    }

    private var sunCaption: String {
        let total = snapshot.hours.reduce(0) { $0 + $1.count }
        let golden = snapshot.hours.filter { (16..<19).contains($0.hour) }.reduce(0) { $0 + $1.count }
        let share = total > 0 ? Double(golden) / Double(total) : 0
        if let peak = snapshot.hours.max(by: { $0.count < $1.count }), peak.count > 0 {
            return "16–19 点占 \(ReportFormat.percent(share)) · 峰值 \(String(format: "%02d:00", peak.hour))"
        }
        return "暂无拍摄时间"
    }

    private var focalCard: some View {
        card(size: CGSize(width: 480, height: 240)) {
            VStack(alignment: .leading, spacing: 8) {
                sectionHeader("焦段分布", snapshot.topFocal.map {
                    "最常用 \($0.label) · 占比 \(ReportFormat.percent($0.share))"
                } ?? "常用视角与取景框线")
                ReportViewfinder(items: snapshot.focal, top: snapshot.topFocal, theme: theme)
                    .frame(width: 444, height: 140)
                let topItems = snapshot.focal.filter { $0.count > 0 }.sorted {
                    $0.count != $1.count ? $0.count > $1.count : $0.shortLabel < $1.shortLabel
                }.prefix(3)
                HStack(spacing: 12) {
                    ForEach(Array(topItems)) { item in
                        Text("\(item.label) \(item.count.formatted()) 张 · \(ReportFormat.percent(item.share))")
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(theme.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var footprintCard: some View {
        card(size: CGSize(width: 480, height: 240)) {
            VStack(alignment: .leading, spacing: 8) {
                sectionHeader("拍摄足迹", snapshot.locatedCount > 0
                              ? "已识别 \(snapshot.locatedCount) 张照片的地点" : "按国家、省份与城市统计")
                ReportFootprintMap(points: snapshot.geoPoints, theme: theme)
                    .frame(width: 444, height: 104)
                ReportGeoStats(countries: snapshot.countries,
                               provinces: snapshot.provinces,
                               cities: snapshot.cities,
                               theme: theme)
            }
        }
    }

    private var lensCard: some View {
        card {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader("镜头与器材", "使用频次、留存率与出片率")
                let lenses = Array(snapshot.lenses.filter { !$0.name.isEmpty }.prefix(4))
                if lenses.isEmpty {
                    Text("还没有镜头信息")
                        .font(.system(size: 12))
                        .foregroundStyle(theme.secondary)
                } else {
                    let columns = [Array(lenses.prefix(2)), Array(lenses.dropFirst(2))]
                    HStack(alignment: .top, spacing: 24) {
                        ForEach(0..<2, id: \.self) { column in
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(columns[column]) { lens in
                                    lensLine(lens)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                let idle = snapshot.lenses.filter { ($0.daysIdle ?? 0) >= 180 }.max { ($0.daysIdle ?? 0) < ($1.daysIdle ?? 0) }
                if idle != nil || snapshot.topCombo != nil {
                    HStack(spacing: 18) {
                        if let idle, let days = idle.daysIdle {
                            Text("\(idle.name) 距上次拍摄 \(days) 天")
                        }
                        if let combo = snapshot.topCombo {
                            Text("常用组合：\(combo)")
                        }
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(theme.secondary)
                    .lineLimit(1)
                }
            }
        }
    }

    private func lensLine(_ lens: AnalyticsSnapshot.LensStat) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(lens.name)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text("\(lens.count.formatted()) 张")
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(theme.secondary)
            }
            HStack(spacing: 6) {
                Text(stars(lens.avgStars))
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(theme.accent)
                Text("占比 \(ReportFormat.percent(lens.share)) · 留存 \(ReportFormat.percent(lens.survival)) · 出片 \(ReportFormat.percent(lens.hitRate))")
                    .font(.system(size: 9))
                    .monospacedDigit()
                    .foregroundStyle(theme.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
    }

    private func stars(_ average: Double) -> String {
        let filled = max(0, min(5, Int(average.rounded())))
        return String(repeating: "★", count: filled) + String(repeating: "☆", count: 5 - filled)
    }

    private var heatmapCard: some View {
        card {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader("年度拍摄活跃度", "全年快门记录 · 连续拍摄 \(snapshot.longestStreak) 天")
                ReportYearHeatmap(days: snapshot.days, theme: theme)
                    .frame(width: 940, height: 130)
            }
        }
    }

    private var footer: some View {
        HStack {
            Text("SwiftCull · 本机离线生成 · 照片与数据不会上传")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(theme.secondary)
            Spacer()
            Text("EXIF / CACHE / AI INDEX")
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .tracking(1.4)
                .foregroundStyle(theme.secondary)
        }
    }

    private func sectionHeader(_ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(theme.primary)
            Text(subtitle)
                .font(.system(size: 11))
                .foregroundStyle(theme.secondary)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private func card<Content: View>(size: CGSize? = nil, @ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(18)
            .frame(minWidth: size?.width, maxWidth: size == nil ? .infinity : size?.width,
                   minHeight: size?.height, maxHeight: size?.height, alignment: .topLeading)
            .background(theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(theme.border, lineWidth: 1))
    }
}

// MARK: - Editorial report components
struct ReportFilmStrip: View {
    let items: [AnalyticsSnapshot.ColorDNAItem]

    var body: some View {
        GeometryReader { geo in
            let spacing: CGFloat = 3
            let total = max(0.0001, items.reduce(0) { $0 + $1.share })
            let usable = max(40, geo.size.width - spacing * CGFloat(max(0, items.count - 1)))
            HStack(spacing: spacing) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    let width = max(4, usable * CGFloat(item.share / total))
                    ZStack {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Color(red: item.red / 255, green: item.green / 255, blue: item.blue / 255))
                        VStack {
                            sprockets(max(2, Int(width / 14)))
                            Spacer(minLength: 0)
                            sprockets(max(2, Int(width / 14)))
                        }
                        .padding(.vertical, 3)
                        .padding(.horizontal, 3)
                    }
                    .frame(width: width)
                    .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                }
            }
        }
    }

    private func sprockets(_ count: Int) -> some View {
        HStack(spacing: 3) {
            ForEach(0..<count, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(Color.white.opacity(0.78))
                    .frame(maxWidth: .infinity)
                    .frame(height: 3)
            }
        }
    }
}

struct ReportColorLegend: View {
    let items: [AnalyticsSnapshot.ColorDNAItem]
    let theme: ReportTheme

    var body: some View {
        let columns = [Array(items.prefix(3)), Array(items.dropFirst(3))]
        VStack(alignment: .leading, spacing: 7) {
            ForEach(0..<2, id: \.self) { row in
                HStack(alignment: .top, spacing: 10) {
                    ForEach(columns[row]) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                    .fill(Color(red: item.red / 255, green: item.green / 255, blue: item.blue / 255))
                                    .frame(width: 8, height: 8)
                                Text(item.name)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(theme.primary)
                                    .lineLimit(1)
                            }
                            Text("\(ReportFormat.percent(item.share)) · \(item.hex)")
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(theme.secondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }
}
