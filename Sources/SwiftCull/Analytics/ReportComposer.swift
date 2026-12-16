import AppKit
import CoreGraphics
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum ReportStyle: String, CaseIterable, Identifiable {
    case gallery = "极简白底年报"
    case magazine = "暗黑器材志"
    case receipt = "胶片小票风"

    var id: String { rawValue }

    var canvasHeight: CGFloat {
        switch self {
        case .gallery: 1780
        case .magazine: 1780
        case .receipt: 960
        }
    }

    var fileName: String {
        switch self {
        case .gallery: "白底年报"
        case .magazine: "暗黑器材志"
        case .receipt: "胶片小票"
        }
    }
}

struct ReportSheet: View {
    let library: Library
    let snapshot: AnalyticsSnapshot
    @Environment(\.dismiss) private var dismiss
    @ViewState private var style: ReportStyle = .gallery
    @ViewState private var images: [CGImage] = []
    @ViewState private var rendered: NSImage?
    @ViewState private var file: URL?
    @ViewState private var folder: URL?
    @ViewState private var rendering = true
    @ViewState private var error: String?
    @ViewState private var shared = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("摄影复盘长图")
                        .font(.title3.weight(.bold))
                    Text("自动挑选 3 张代表作，按当前看板内容生成长图")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Picker("模板", selection: $style) {
                    ForEach(ReportStyle.allCases) { option in
                        Text(option.rawValue).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 330)
                .disabled(rendering)
            }
            .padding(18)
            Divider()
            ZStack {
                Color(nsColor: .underPageBackgroundColor)
                if let rendered {
                    ScrollView {
                        Image(nsImage: rendered)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 500)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .shadow(color: .black.opacity(0.5), radius: 18, y: 8)
                            .padding(22)
                    }
                } else if rendering {
                    VStack(spacing: 10) {
                        ProgressView().controlSize(.large)
                        Text("正在排版 \(style.rawValue)…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("长图生成失败").foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack(spacing: 10) {
                if let error {
                    Text(error).font(.caption).foregroundStyle(.red).lineLimit(2)
                }
                if rendering {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("存储为 PNG…", systemImage: "square.and.arrow.down") { save() }
                    .disabled(file == nil)
                Button("隔空投送", systemImage: "dot.radiowaves.left.and.right") { airDrop() }
                    .buttonStyle(.borderedProminent)
                    .disabled(file == nil)
            }
            .padding(16)
        }
        .frame(width: 820, height: 680)
        .task(id: style) { await render() }
        .onDisappear {
            if !shared, let folder { try? FileManager.default.removeItem(at: folder) }
        }
    }

    private func render() async {
        if let folder, !shared { try? FileManager.default.removeItem(at: folder) }
        folder = nil
        file = nil
        rendered = nil
        error = nil
        shared = false
        rendering = true
        try? await Task.sleep(for: .milliseconds(60))
        guard !Task.isCancelled else { return }
        if images.isEmpty {
            var loaded: [CGImage] = []
            for url in snapshot.topPicks.prefix(3) {
                if Task.isCancelled { return }
                if let image = await library.cache.thumbnail(url) {
                    loaded.append(image)
                }
            }
            images = loaded
        }
        guard !Task.isCancelled else { return }
        let canvas = ReportCanvas(style: style, snapshot: snapshot, images: images, date: .now)
            .frame(width: 1080, height: style.canvasHeight)
        let renderer = ImageRenderer(content: canvas)
        renderer.scale = 1
        renderer.isOpaque = false
        guard let cgImage = renderer.cgImage else {
            error = "无法生成长图，请稍后重试。"
            rendering = false
            return
        }
        guard let data = Self.pngData(cgImage) else {
            error = "PNG 编码失败。"
            rendering = false
            return
        }
        do {
            let root = FileManager.default.temporaryDirectory
                .appending(path: "SwiftCull-Report-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let imageURL = root.appending(path: "SwiftCull-复盘-\(style.fileName).png")
            try data.write(to: imageURL, options: .atomic)
            folder = root
            file = imageURL
            rendered = NSImage(cgImage: cgImage, size: NSSize(width: 1080, height: style.canvasHeight))
            rendering = false
        } catch {
            self.error = error.localizedDescription
            rendering = false
        }
    }

    private func save() {
        guard let file else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "SwiftCull-复盘-\(style.fileName).png"
        panel.prompt = "存储"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: file, to: destination)
            error = nil
        } catch {
            self.error = "无法保存 PNG：\(error.localizedDescription)"
        }
    }

    private func airDrop() {
        guard let file, let folder else { return }
        if AirDropSharer.shared.share([file], cleanup: folder) {
            shared = true
            error = nil
        } else {
            error = "无法打开隔空投送，请确认已开启 Wi-Fi 和蓝牙。"
        }
    }

    private static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}

// MARK: - Canvas


private enum ReportFormat {
    static func bytes(_ value: Int64) -> String {
        value.formatted(.byteCount(style: .file))
    }

    static func gb(_ value: Int64) -> String {
        let gb = Double(value) / 1_000_000_000
        if gb >= 100 { return String(format: "%.0f", gb) }
        return String(format: gb >= 1 ? "%.1f" : "%.2f", gb)
    }

    static func percent(_ value: Double) -> String {
        "\(Int((value * 100).rounded()))%"
    }
}

struct ReportCanvas: View {
    let style: ReportStyle
    let snapshot: AnalyticsSnapshot
    let images: [CGImage]
    let date: Date

    var body: some View {
        switch style {
        case .gallery:
            ReportEditorialView(theme: .light, title: "年度摄影复盘", snapshot: snapshot,
                                images: images, date: date)
                .frame(width: 1080, height: style.canvasHeight)
        case .magazine:
            ReportEditorialView(theme: .dark, title: "摄影复盘 · 暗黑器材志", snapshot: snapshot,
                                images: images, date: date)
                .frame(width: 1080, height: style.canvasHeight)
        case .receipt:
            ReceiptReportView(snapshot: snapshot, images: images, date: date)
                .frame(width: 1080, height: style.canvasHeight)
        }
    }
}

private func reportDate(_ date: Date) -> String {
    let parts = AnalyticsDate.calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d.%02d.%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
}

private struct ReportPhoto: View {
    let image: CGImage?
    let width: CGFloat
    let height: CGFloat
    var corner: CGFloat = 10

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Color(white: 0.22)
                    Image(systemName: "camera.aperture")
                        .font(.system(size: min(width, height) * 0.26))
                        .foregroundStyle(.white.opacity(0.28))
                }
            }
        }
        .frame(width: width, height: height)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}

// MARK: - Report theme & editorial layout

private struct ReportTheme {
    let background: Color
    let surface: Color
    let border: Color
    let primary: Color
    let secondary: Color
    let accent: Color
    let placeholder: Color

    static let light = ReportTheme(
        background: Color(red: 0.961, green: 0.961, blue: 0.969),
        surface: .white,
        border: Color.black.opacity(0.06),
        primary: Color(red: 0.114, green: 0.114, blue: 0.122),
        secondary: Color(red: 0.525, green: 0.525, blue: 0.545),
        accent: Color(red: 0.851, green: 0.467, blue: 0.024),
        placeholder: Color(white: 0.22)
    )

    static let dark = ReportTheme(
        background: Color(red: 0.055, green: 0.055, blue: 0.065),
        surface: Color(red: 0.094, green: 0.094, blue: 0.106),
        border: Color.white.opacity(0.10),
        primary: Color.white.opacity(0.94),
        secondary: Color.white.opacity(0.55),
        accent: Color(red: 0.92, green: 0.60, blue: 0.22),
        placeholder: Color(white: 0.18)
    )
}

private struct ReportEditorialView: View {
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
                sectionHeader("存储与筛选", "快筛漏斗与清理战果")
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
                            Text("\(idle.name) 已在防潮箱静置 \(days) 天")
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

private struct ReportFilmStrip: View {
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

private struct ReportColorLegend: View {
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

private struct ReportSunArc: View {
    let hours: [AnalyticsSnapshot.HourStat]
    let theme: ReportTheme

    var body: some View {
        Canvas { context, size in
            let width = size.width
            let baseline = size.height - 8
            let center = CGPoint(x: width / 2, y: baseline)
            let radius = min(width / 2 - 10, baseline - 6)
            guard radius > 10 else { return }
            func point(_ angle: Double, _ r: CGFloat? = nil) -> CGPoint {
                let distance = r ?? radius
                return CGPoint(x: center.x + cos(angle) * distance,
                               y: center.y - sin(angle) * distance)
            }
            let maxCount = max(1, hours.map(\.count).max() ?? 1)
            for item in hours where item.count > 0 {
                let a0 = Double.pi * (1 - Double(item.hour) / 24)
                let a1 = Double.pi * (1 - Double(item.hour + 1) / 24)
                var wedge = Path()
                wedge.move(to: center)
                for step in 0...4 {
                    let angle = a0 + (a1 - a0) * Double(step) / 4
                    wedge.addLine(to: point(angle))
                }
                wedge.closeSubpath()
                let ratio = Double(item.count) / Double(maxCount)
                let golden = (16..<19).contains(item.hour)
                let opacity = (0.10 + 0.38 * ratio) * (golden ? 1.35 : 1.0)
                context.fill(wedge, with: .color(theme.accent.opacity(min(0.78, opacity))))
            }
            var horizon = Path()
            horizon.move(to: CGPoint(x: center.x - radius - 5, y: baseline))
            horizon.addLine(to: CGPoint(x: center.x + radius + 5, y: baseline))
            context.stroke(horizon, with: .color(theme.secondary.opacity(0.5)), lineWidth: 0.8)

            var arc = Path()
            for step in 0...72 {
                let angle = Double.pi * Double(step) / 72
                let p = point(angle)
                if step == 0 { arc.move(to: p) } else { arc.addLine(to: p) }
            }
            context.stroke(arc, with: .color(theme.secondary.opacity(0.45)), lineWidth: 1)

            var goldenArc = Path()
            let start = Double.pi * (1 - 19.0 / 24)
            let end = Double.pi * (1 - 16.0 / 24)
            for step in 0...16 {
                let angle = start + (end - start) * Double(step) / 16
                let p = point(angle)
                if step == 0 { goldenArc.move(to: p) } else { goldenArc.addLine(to: p) }
            }
            context.stroke(goldenArc, with: .color(theme.accent), lineWidth: 2)

            if let peak = hours.max(by: { $0.count < $1.count }), peak.count > 0 {
                let angle = Double.pi * (1 - (Double(peak.hour) + 0.5) / 24)
                let p = point(angle)
                context.fill(Path(ellipseIn: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)),
                             with: .color(theme.accent))
            }
        }
    }
}

private struct ReportViewfinder: View {
    let items: [AnalyticsSnapshot.FocalItem]
    let top: AnalyticsSnapshot.FocalItem?
    let theme: ReportTheme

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
            let outer = CGRect(origin: .zero, size: size).insetBy(dx: 4, dy: 4)
            context.stroke(Path(roundedRect: outer, cornerRadius: 4),
                           with: .color(theme.secondary.opacity(0.35)),
                           style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))
            guard !active.isEmpty else {
                let text = context.resolve(Text("暂无焦距信息")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.secondary))
                context.draw(text, at: CGPoint(x: size.width / 2, y: size.height / 2))
                return
            }
            let maxWidth = min(outer.width - 24, (outer.height - 20) * 1.5)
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
                context.fill(path, with: .color(isTop ? theme.accent.opacity(0.08)
                                                        : theme.primary.opacity(0.015)))
                context.stroke(path,
                               with: .color(isTop ? theme.accent : theme.secondary.opacity(0.4)),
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
                    context.stroke(thirds, with: .color(theme.accent.opacity(0.32)), lineWidth: 0.7)
                    var cross = Path()
                    cross.move(to: CGPoint(x: center.x - 4, y: center.y))
                    cross.addLine(to: CGPoint(x: center.x + 4, y: center.y))
                    cross.move(to: CGPoint(x: center.x, y: center.y - 4))
                    cross.addLine(to: CGPoint(x: center.x, y: center.y + 4))
                    context.stroke(cross, with: .color(theme.accent), lineWidth: 1)
                }
            }
        }
    }
}

private struct ReportFootprintMap: View {
    let points: [AnalyticsSnapshot.GeoPoint]
    let theme: ReportTheme

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            let mapPath = Path(roundedRect: rect, cornerRadius: 8)
            context.fill(mapPath, with: .color(theme.primary.opacity(0.04)))
            context.stroke(mapPath, with: .color(theme.border), lineWidth: 0.8)
            context.drawLayer { layer in
                layer.clip(to: mapPath)
                for index in 0..<4 {
                    var contour = Path()
                    let baseY = rect.height * (0.18 + 0.21 * CGFloat(index))
                    let amplitude = rect.height * 0.055
                    let frequency = 1.4 + 0.45 * Double(index)
                    var x: CGFloat = 0
                    var first = true
                    while x <= rect.maxX {
                        let t = Double(x / rect.width)
                        let y = baseY + sin(t * Double.pi * frequency + Double(index) * 1.3) * amplitude
                        let point = CGPoint(x: x, y: y)
                        if first { contour.move(to: point); first = false } else { contour.addLine(to: point) }
                        x += 5
                    }
                    layer.stroke(contour, with: .color(theme.secondary.opacity(0.35)), lineWidth: 0.8)
                }
            }
            guard !points.isEmpty else {
                let text = context.resolve(Text("添加照片地址后显示足迹地图")
                    .font(.system(size: 11))
                    .foregroundStyle(theme.secondary))
                context.draw(text, at: CGPoint(x: rect.midX, y: rect.midY))
                return
            }
            let inset = rect.insetBy(dx: 26, dy: 18)
            let lats = points.map(\.latitude), lons = points.map(\.longitude)
            var minLat = lats.min() ?? 0, maxLat = lats.max() ?? 0
            var minLon = lons.min() ?? 0, maxLon = lons.max() ?? 0
            if maxLat - minLat < 0.05 { minLat -= 0.5; maxLat += 0.5 }
            if maxLon - minLon < 0.05 { minLon -= 0.5; maxLon += 0.5 }
            let latPadding = (maxLat - minLat) * 0.12, lonPadding = (maxLon - minLon) * 0.12
            minLat -= latPadding; maxLat += latPadding; minLon -= lonPadding; maxLon += lonPadding
            for point in points.prefix(4) {
                let x = inset.minX + CGFloat((point.longitude - minLon) / max(0.0001, maxLon - minLon)) * inset.width
                let y = inset.maxY - CGFloat((point.latitude - minLat) / max(0.0001, maxLat - minLat)) * inset.height
                context.fill(Path(ellipseIn: CGRect(x: x - 7, y: y - 7, width: 14, height: 14)),
                             with: .color(theme.accent.opacity(0.18)))
                context.fill(Path(ellipseIn: CGRect(x: x - 3.5, y: y - 3.5, width: 7, height: 7)),
                             with: .color(theme.accent))
                context.stroke(Path(ellipseIn: CGRect(x: x - 3.5, y: y - 3.5, width: 7, height: 7)),
                               with: .color(theme.surface), lineWidth: 1)
                let label = context.resolve(Text("\(point.name) · \(point.count)")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(theme.primary))
                let labelX = min(max(x + 8, rect.minX + 40), rect.maxX - 40)
                let labelY = y < rect.minY + 20 ? y + 12 : y - 10
                context.draw(label, at: CGPoint(x: labelX, y: labelY))
            }
        }
    }
}

private struct ReportGeoStats: View {
    let countries: [AnalyticsSnapshot.GeoStat]
    let provinces: [AnalyticsSnapshot.GeoStat]
    let cities: [AnalyticsSnapshot.GeoStat]
    let theme: ReportTheme

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            column("国家", countries)
            column("省份", provinces)
            column("城市", cities)
        }
    }

    private func column(_ title: String, _ items: [AnalyticsSnapshot.GeoStat]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(theme.secondary)
            if items.isEmpty {
                Text("暂无")
                    .font(.system(size: 9))
                    .foregroundStyle(theme.secondary.opacity(0.7))
            } else {
                ForEach(items.prefix(2)) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(item.name)
                            .font(.system(size: 10))
                            .foregroundStyle(theme.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 2)
                        Text("\(item.count)")
                            .font(.system(size: 9, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(theme.secondary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ReportYearHeatmap: View {
    let days: [AnalyticsSnapshot.DayStat]
    let theme: ReportTheme

    private struct Grid {
        struct Cell { let week: Int; let row: Int; let count: Int }
        var cells: [Cell] = []
        var weeks = 1
        var maxCount = 1
        var months: [(Int, Int)] = []
        var year = 0
    }

    private func makeGrid() -> Grid? {
        guard let year = days.compactMap({ Int($0.day.prefix(4)) }).max() else { return nil }
        let calendar = AnalyticsDate.calendar
        guard let jan1 = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) else { return nil }
        let leading = (calendar.component(.weekday, from: jan1) + 5) % 7
        let totalDays = calendar.range(of: .day, in: .year, for: jan1)?.count ?? 365
        var grid = Grid()
        grid.year = year
        grid.weeks = max(1, (leading + totalDays + 6) / 7)
        let yearDays = days.filter { $0.day.hasPrefix(String(year)) }
        grid.maxCount = max(1, yearDays.map(\.count).max() ?? 1)
        let stats = Dictionary(uniqueKeysWithValues: yearDays.map { ($0.day, $0) })
        for month in 1...12 {
            if let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)) {
                let offset = calendar.dateComponents([.day], from: jan1, to: first).day ?? 0
                grid.months.append((month, (leading + offset) / 7))
            }
        }
        for week in 0..<grid.weeks {
            for row in 0..<7 {
                let index = week * 7 + row - leading
                guard index >= 0, index < totalDays,
                      let date = calendar.date(byAdding: .day, value: index, to: jan1) else { continue }
                let key = AnalyticsDate.format(date)
                grid.cells.append(Grid.Cell(week: week, row: row, count: stats[key]?.count ?? 0))
            }
        }
        return grid
    }

    var body: some View {
        if let grid = makeGrid() {
            GeometryReader { geo in
                let left: CGFloat = 8
                let top: CGFloat = 16
                let stride = max(5, min(16, (geo.size.width - left) / CGFloat(grid.weeks)))
                let cell = stride - 2.4
                Canvas { context, size in
                    for (month, week) in grid.months {
                        let x = min(left + CGFloat(week) * stride, size.width - 14)
                        let text = context.resolve(Text("\(month)月")
                            .font(.system(size: 9))
                            .foregroundStyle(theme.secondary))
                        context.draw(text, at: CGPoint(x: x, y: 8), anchor: .leading)
                    }
                    for item in grid.cells {
                        let rect = CGRect(x: left + CGFloat(item.week) * stride,
                                          y: top + CGFloat(item.row) * stride,
                                          width: cell, height: cell)
                        let path = Path(roundedRect: rect, cornerRadius: 2)
                        let color: Color = item.count > 0
                            ? theme.accent.opacity(0.16 + 0.79 * Double(item.count) / Double(grid.maxCount))
                            : theme.primary.opacity(0.07)
                        context.fill(path, with: .color(color))
                    }
                }
            }
        } else {
            Text("暂无带拍摄日期的照片")
                .font(.system(size: 12))
                .foregroundStyle(theme.secondary)
        }
    }
}

// MARK: - Receipt report

private struct ReceiptReportView: View {
    let snapshot: AnalyticsSnapshot
    let images: [CGImage]
    let date: Date

    private let ink = Color(red: 0.12, green: 0.11, blue: 0.10)
    private let paper = Color(red: 0.965, green: 0.945, blue: 0.895)
    private let accent = Color(red: 0.60, green: 0.31, blue: 0.06)

    private var goldenShare: Double {
        let total = snapshot.hours.reduce(0) { $0 + $1.count }
        guard total > 0 else { return 0 }
        let golden = snapshot.hours.filter { (16..<19).contains($0.hour) }.reduce(0) { $0 + $1.count }
        return Double(golden) / Double(total)
    }

    private var starLine: String {
        snapshot.stars.filter { $0.label != "未评星" }.map { "\($0.label)×\($0.count)" }.joined(separator: "  ")
    }

    private var colorLine: String {
        snapshot.colorDNA.isEmpty
            ? "—"
            : snapshot.colorDNA.prefix(5).map { "\($0.name) \(ReportFormat.percent($0.share))" }.joined(separator: " · ")
    }

    private var fullAddressLine: String {
        let country = snapshot.countries.first.map { "\($0.name) \($0.count) 张" } ?? "—"
        let province = snapshot.provinces.first.map { "\($0.name) \($0.count) 张" } ?? "—"
        let city = snapshot.cities.first.map { "\($0.name) \($0.count) 张" } ?? "—"
        return "\(country) / \(province) / \(city)"
    }

    var body: some View {
        ZStack {
            paper
            VStack(spacing: 9) {
                Text("SWIFTCULL")
                    .font(.system(size: 32, weight: .heavy, design: .monospaced))
                    .tracking(5)
                Text("CAMERA RECEIPT · 摄影复盘小票")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .tracking(1.4)
                dashed
                row("DATE", reportDate(date))
                row("SCOPE", snapshot.scopeTitle)
                row("SHOTS", "\(snapshot.funnel.totalCount.formatted()) 张")
                row("KEPT", "\(snapshot.funnel.keptCount.formatted()) 张 · 留存 \(ReportFormat.percent(snapshot.funnel.retention))")
                row("PREMIUM", "\(snapshot.funnel.premiumCount.formatted()) 张 · 精品 \(ReportFormat.percent(snapshot.funnel.premiumRate))")
                dashed
                row("FREED TOTAL", "\(ReportFormat.gb(snapshot.ledger.totalFreedBytes)) GB")
                row("  DELETE", "\(ReportFormat.gb(snapshot.ledger.deletedBytes)) GB · \(snapshot.ledger.deletedCount) 张")
                row("  EXPORT", "\(ReportFormat.gb(snapshot.ledger.exportSavedBytes)) GB · \(snapshot.ledger.exportCount) 次")
                row("  BIN", "\(ReportFormat.bytes(snapshot.binBytes)) · \(snapshot.binCount) 张待清理")
                if let burst = snapshot.burstInsight {
                    row("  BURST", "\(max(1, Int(burst.duration.rounded()))) 秒 \(burst.maxShotCount) 连拍 · 留 \(burst.maxRunKept) 张 · 首图 \(ReportFormat.percent(burst.firstShotHitRate))")
                }
                dashed
                row("COLOR DNA", colorLine)
                row("GOLDEN HOUR", "16–19 点占 \(ReportFormat.percent(goldenShare))")
                if let focal = snapshot.topFocal {
                    row("TOP FOCAL", "\(focal.label) · 占比 \(ReportFormat.percent(focal.share))")
                }
                row("FOOTPRINT", fullAddressLine)
                if let lens = snapshot.lenses.first(where: { !$0.name.isEmpty }) {
                    row("TOP LENS", lens.name)
                    row("  USAGE", "占比 \(ReportFormat.percent(lens.share)) · 留存 \(ReportFormat.percent(lens.survival)) · 出片 \(ReportFormat.percent(lens.hitRate))")
                }
                let idle = snapshot.lenses.filter { ($0.daysIdle ?? 0) >= 180 }.max { ($0.daysIdle ?? 0) < ($1.daysIdle ?? 0) }
                if let idle, let days = idle.daysIdle {
                    row("  IDLE", "\(idle.name) 已静置 \(days) 天")
                }
                if let combo = snapshot.topCombo {
                    row("  COMBO", combo)
                }
                row("STREAK", "连续拍摄 \(snapshot.longestStreak) 天")
                dashed
                row("STARS", starLine.isEmpty ? "—" : starLine)
                if let photo = images.first {
                    HStack {
                        Spacer()
                        ReportPhoto(image: photo, width: 320, height: 174, corner: 4)
                        Spacer()
                    }
                    .padding(.vertical, 2)
                }
                dashed
                Text("THANK YOU FOR CULLING")
                    .font(.system(size: 16, weight: .bold, design: .monospaced))
                    .tracking(2.5)
                Text("请保留此小票，作为你的摄影成长凭证")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .opacity(0.68)
                barcode
                Spacer(minLength: 0)
            }
            .foregroundStyle(ink)
            .padding(.horizontal, 70)
            .padding(.top, 40)
            .padding(.bottom, 28)
        }
    }

    private var dashed: some View {
        Rectangle()
            .fill(.clear)
            .frame(height: 1)
            .overlay(Rectangle().stroke(ink.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [5, 5])))
            .padding(.vertical, 1)
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(ink.opacity(0.62))
                .frame(width: 144, alignment: .leading)
            Text(value)
                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(ink)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
            Spacer(minLength: 0)
        }
    }

    private var barcode: some View {
        Canvas { context, size in
            var x: CGFloat = 0
            var index = 0
            let seed = snapshot.funnel.totalCount + snapshot.ledger.deletedCount + snapshot.funnel.premiumCount
            while x < size.width {
                let wide = ((index * 7 + seed) % 3) == 0
                let width: CGFloat = wide ? 4 : 2
                let height = size.height * (0.72 + CGFloat((index + seed) % 4) * 0.07)
                let rect = CGRect(x: x, y: (size.height - height) / 2, width: width, height: height)
                context.fill(Path(rect), with: .color(ink.opacity(0.82)))
                x += width + ((index % 2 == 0) ? 3 : 5)
                index += 1
            }
        }
        .frame(width: 430, height: 42)
        .padding(.top, 2)
    }
}
