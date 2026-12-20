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

enum AnalyticsPalette {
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

func byteText(_ bytes: Int64) -> String {
    bytes.formatted(.byteCount(style: .file))
}

func gbText(_ bytes: Int64) -> String {
    let gb = Double(bytes) / 1_000_000_000
    if gb >= 100 { return String(format: "%.0f", gb) }
    return String(format: gb >= 1 ? "%.1f" : "%.2f", gb)
}

func percentText(_ value: Double) -> String {
    "\(Int((value * 100).rounded()))%"
}

struct AnalyticsDashboard: View {
    @Bindable var library: Library
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                    VStack(spacing: 10) {
                        if let job = library.analyticsProgress {
                            ActivityJobRow(activity: library.activity, kind: .analytics, job: job)
                                .frame(maxWidth: 340)
                        } else {
                            Text("正在准备看板数据…")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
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
                    FootprintCard(library: library, snapshot: snapshot) { library.browseFootprintMap() }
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
                    FootprintCard(library: library, snapshot: snapshot) { library.browseFootprintMap() }
                        .frame(maxWidth: .infinity)
                }
                LensCard(snapshot: snapshot) { lens in
                    library.applyQuickFilter(PhotoFilter(lens: lens))
                }
            } else {
                FocalViewfinderCard(snapshot: snapshot)
                FootprintCard(library: library, snapshot: snapshot) { library.browseFootprintMap() }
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
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: snapshot)
    }
}

// MARK: - Card container
struct DashboardCard<Content: View>: View {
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
struct StorageCullingCard: View {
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

struct FunnelFlowView: View {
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

struct TaperedConnector: Shape {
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
struct ColorDNACard: View {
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
