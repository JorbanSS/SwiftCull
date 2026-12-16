import AppKit
import CoreGraphics
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum ReportStyle: String, CaseIterable, Identifiable {
    case magazine = "暗黑器材志"
    case receipt = "胶片小票风"
    case gallery = "极简白底年报"

    var id: String { rawValue }

    var canvasHeight: CGFloat {
        switch self {
        case .magazine: 1560
        case .receipt: 1240
        case .gallery: 1380
        }
    }

    var fileName: String {
        switch self {
        case .magazine: "暗黑器材志"
        case .receipt: "胶片小票"
        case .gallery: "白底年报"
        }
    }
}

struct ReportSheet: View {
    let library: Library
    let snapshot: AnalyticsSnapshot
    @Environment(\.dismiss) private var dismiss
    @ViewState private var style: ReportStyle = .magazine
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
                    Text("自动挑选 3 张代表作，复用本机 ImageRenderer 排版")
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
        case .magazine:
            DarkMagazineReport(snapshot: snapshot, images: images, date: date)
                .frame(width: 1080, height: style.canvasHeight)
        case .receipt:
            CameraReceiptReport(snapshot: snapshot, images: images, date: date)
                .frame(width: 1080, height: style.canvasHeight)
        case .gallery:
            GalleryWhiteReport(snapshot: snapshot, images: images, date: date)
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
    var corner: CGFloat = 14

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: [Color(white: 0.2), Color(white: 0.1)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "camera.aperture")
                        .font(.system(size: min(width, height) * 0.28))
                        .foregroundStyle(.white.opacity(0.25))
                }
            }
        }
        .frame(width: width, height: height)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}

// MARK: - Dark Magazine

private struct DarkMagazineReport: View {
    let snapshot: AnalyticsSnapshot
    let images: [CGImage]
    let date: Date

    private var maxFocal: Int { max(1, snapshot.focal.map(\.count).max() ?? 1) }
    private var topLens: AnalyticsSnapshot.LensStat? { snapshot.lenses.first { !$0.name.isEmpty } }
    private func topExposure(_ items: [AnalyticsSnapshot.CountItem]) -> String {
        items.max { $0.count < $1.count }.flatMap { $0.count > 0 ? $0.label : nil } ?? "—"
    }

    var body: some View {
        ZStack {
            Color(red: 0.045, green: 0.045, blue: 0.055)
            RadialGradient(colors: [Color(red: 0.96, green: 0.46, blue: 0.14).opacity(0.22), .clear],
                           center: .topTrailing, startRadius: 20, endRadius: 760)
            RadialGradient(colors: [Color(red: 0.7, green: 0.14, blue: 0.1).opacity(0.16), .clear],
                           center: .bottomLeading, startRadius: 20, endRadius: 700)
            VStack(alignment: .leading, spacing: 26) {
                header
                collage
                metrics
                focalSection
                HStack(alignment: .top, spacing: 22) {
                    gearPanel
                    exposurePanel
                }
                footer
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 54)
            .padding(.vertical, 52)
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                Text("SWIFTCULL")
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .tracking(7)
                    .foregroundStyle(.white.opacity(0.55))
                Text("摄影复盘 · 暗房器材志")
                    .font(.system(size: 44, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 5) {
                Text(reportDate(date))
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.6))
                Text(snapshot.scopeTitle)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.orange.opacity(0.9))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.white.opacity(0.08), in: Capsule())
            }
        }
    }

    private var collage: some View {
        HStack(spacing: 12) {
            ReportPhoto(image: images.first, width: 600, height: 604, corner: 18)
            VStack(spacing: 12) {
                ReportPhoto(image: images.count > 1 ? images[1] : nil, width: 360, height: 296, corner: 18)
                ReportPhoto(image: images.count > 2 ? images[2] : nil, width: 360, height: 296, corner: 18)
            }
        }
    }

    private var metrics: some View {
        HStack(spacing: 0) {
            metric("拍摄张数", "\(snapshot.funnel.totalCount.formatted())", unit: "张")
            metricDivider
            metric("快筛留存", ReportFormat.percent(snapshot.funnel.retention), unit: "留存率")
            metricDivider
            metric("累计释放", ReportFormat.gb(snapshot.ledger.totalFreedBytes), unit: "GB")
            metricDivider
            metric("三星精选", "\(snapshot.funnel.premiumCount)", unit: "张")
        }
        .padding(.vertical, 20)
        .padding(.horizontal, 24)
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(.white.opacity(0.1), lineWidth: 1))
    }

    private var metricDivider: some View {
        Rectangle().fill(.white.opacity(0.1)).frame(width: 1, height: 46)
    }

    private func metric(_ title: String, _ value: String, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.45))
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value)
                    .font(.system(size: 32, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(LinearGradient(colors: [.white, .white.opacity(0.7)],
                                                    startPoint: .top, endPoint: .bottom))
                Text(unit)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.45))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18)
    }

    private var focalSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("焦段光谱")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white.opacity(0.92))
                Spacer()
                if let top = snapshot.topFocal {
                    Text("本命 \(top.label) · \(top.personality)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.orange.opacity(0.9))
                }
            }
            HStack(alignment: .bottom, spacing: 14) {
                ForEach(snapshot.focal) { item in
                    VStack(spacing: 6) {
                        Text("\(item.count)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.55))
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(item.shortLabel == snapshot.topFocal?.shortLabel
                                  ? AnyShapeStyle(LinearGradient(colors: [Color(red: 1, green: 0.74, blue: 0.24),
                                                                          Color(red: 0.94, green: 0.28, blue: 0.12)],
                                                                 startPoint: .top, endPoint: .bottom))
                                  : AnyShapeStyle(Color.white.opacity(0.16)))
                            .frame(height: max(8, 88 * CGFloat(item.count) / CGFloat(maxFocal)))
                        Text(item.shortLabel == "300+" ? "300+" : "\(item.shortLabel)mm")
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.42))
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 136, alignment: .bottom)
        }
        .padding(22)
        .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(.white.opacity(0.09), lineWidth: 1))
    }

    private var gearPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("器材铭牌")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white.opacity(0.9))
            if let lens = topLens {
                Text(lens.name)
                    .font(.system(size: 21, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text("使用 \(lens.count) 张 · 占比 \(ReportFormat.percent(lens.share)) · 留存率 \(ReportFormat.percent(lens.survival)) · 出片率 \(ReportFormat.percent(lens.hitRate))")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.55))
            } else {
                Text("尚未记录镜头信息")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.white.opacity(0.6))
            }
            Divider().overlay(.white.opacity(0.1))
            Text("清理战果")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.45))
            Text("永久删除 \(snapshot.ledger.deletedCount) 张 · 释放 \(ReportFormat.gb(snapshot.ledger.deletedBytes)) GB")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.8))
            Text("导出压缩节省 \(ReportFormat.gb(snapshot.ledger.exportSavedBytes)) GB · 回收站待清理 \(ReportFormat.bytes(snapshot.binBytes))")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.5))
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(.white.opacity(0.09), lineWidth: 1))
    }

    private var exposurePanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("曝光三角")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white.opacity(0.9))
            exposureLine("光圈", topExposure(snapshot.aperture))
            exposureLine("快门", topExposure(snapshot.shutter))
            exposureLine("感光度", topExposure(snapshot.iso))
            Divider().overlay(.white.opacity(0.1))
            Text("三星以上 \(snapshot.funnel.premiumCount) 张 · 精品率 \(ReportFormat.percent(snapshot.funnel.premiumRate))")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.52))
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(.white.opacity(0.09), lineWidth: 1))
    }

    private func exposureLine(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.45))
            Spacer()
            Text(value)
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundStyle(.orange.opacity(0.9))
        }
    }

    private var footer: some View {
        HStack {
            Text("SwiftCull · 本机离线生成 · 照片与数据不会上传")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.32))
            Spacer()
            Text("STATS LEDGER / EXIF / AI INDEX")
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .tracking(1.5)
                .foregroundStyle(.white.opacity(0.24))
        }
    }
}

// MARK: - Camera Receipt

private struct CameraReceiptReport: View {
    let snapshot: AnalyticsSnapshot
    let images: [CGImage]
    let date: Date

    private let ink = Color(red: 0.12, green: 0.11, blue: 0.1)
    private let paper = Color(red: 0.965, green: 0.945, blue: 0.895)

    private func top(_ items: [AnalyticsSnapshot.CountItem]) -> String {
        items.max { $0.count < $1.count }.flatMap { $0.count > 0 ? $0.label : nil } ?? "—"
    }

    private var starLine: String {
        snapshot.stars.filter { $0.label != "未评星" }.map { "\($0.label)×\($0.count)" }.joined(separator: "  ")
    }

    var body: some View {
        ZStack {
            paper
            VStack(spacing: 13) {
                Text("SWIFTCULL")
                    .font(.system(size: 34, weight: .heavy, design: .monospaced))
                    .tracking(5)
                Text("CAMERA RECEIPT · 摄影复盘小票")
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .tracking(1.6)
                dashed
                row("DATE", reportDate(date))
                row("SCOPE", snapshot.scopeTitle)
                row("SHOTS", "\(snapshot.funnel.totalCount.formatted()) 张")
                row("KEPT", "\(snapshot.funnel.keptCount) 张 · 留存 \(ReportFormat.percent(snapshot.funnel.retention))")
                row("PREMIUM", "\(snapshot.funnel.premiumCount) 张 · 精品 \(ReportFormat.percent(snapshot.funnel.premiumRate))")
                dashed
                row("PERMANENT", "\(snapshot.ledger.deletedCount) 张废片已彻底删除")
                row("FREED TOTAL", "\(ReportFormat.gb(snapshot.ledger.totalFreedBytes)) GB")
                row("  DELETE", "\(ReportFormat.gb(snapshot.ledger.deletedBytes)) GB")
                row("  EXPORT", "\(ReportFormat.gb(snapshot.ledger.exportSavedBytes)) GB")
                row("  BIN", "\(ReportFormat.bytes(snapshot.binBytes)) · \(snapshot.binCount) 张待清理")
                dashed
                if let topLens = snapshot.lenses.first(where: { !$0.name.isEmpty }) {
                    row("TOP LENS", topLens.name)
                    row("  USAGE", "占比 \(ReportFormat.percent(topLens.share)) · 留存 \(ReportFormat.percent(topLens.survival)) · \(String(format: "%.1f★", topLens.avgStars))")
                }
                if let focal = snapshot.topFocal {
                    row("TOP FOCAL", "\(focal.label) · 占比 \(ReportFormat.percent(focal.share))")
                    row("  NOTE", focal.personality)
                }
                row("APERTURE", top(snapshot.aperture))
                row("SHUTTER", top(snapshot.shutter))
                row("ISO", top(snapshot.iso))
                dashed
                row("STARS", starLine.isEmpty ? "—" : starLine)
                if let photo = images.first {
                    HStack {
                        Spacer()
                        ReportPhoto(image: photo, width: 330, height: 210, corner: 4)
                        Spacer()
                    }
                    .padding(.vertical, 4)
                }
                dashed
                Text("THANK YOU FOR CULLING")
                    .font(.system(size: 17, weight: .bold, design: .monospaced))
                    .tracking(3)
                Text("请保留此小票，作为你的摄影成长凭证")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .opacity(0.65)
                barcode
                Spacer(minLength: 0)
            }
            .foregroundStyle(ink)
            .padding(.horizontal, 76)
            .padding(.top, 58)
            .padding(.bottom, 44)
        }
    }

    private var dashed: some View {
        Rectangle()
            .fill(.clear)
            .frame(height: 1)
            .overlay(
                Rectangle()
                    .stroke(ink.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [5, 5]))
            )
            .padding(.vertical, 2)
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(ink.opacity(0.62))
                .frame(width: 150, alignment: .leading)
            Text(value)
                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                .foregroundStyle(ink)
                .lineLimit(2)
                .minimumScaleFactor(0.72)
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
        .frame(width: 460, height: 52)
        .padding(.top, 4)
    }
}

// MARK: - Gallery White

private struct GalleryWhiteReport: View {
    let snapshot: AnalyticsSnapshot
    let images: [CGImage]
    let date: Date

    private var topLens: AnalyticsSnapshot.LensStat? { snapshot.lenses.first { !$0.name.isEmpty } }

    var body: some View {
        ZStack {
            Color(red: 0.975, green: 0.97, blue: 0.955)
            VStack(alignment: .leading, spacing: 28) {
                header
                photoGrid
                metrics
                HStack(alignment: .top, spacing: 40) {
                    textBlock("本命焦段",
                              snapshot.topFocal.map { "\($0.label) · \(ReportFormat.percent($0.share))" } ?? "—",
                              detail: snapshot.topFocal?.personality ?? "")
                    textBlock("常用器材", topLens?.name ?? "—",
                              detail: topLens.map { "留存率 \(ReportFormat.percent($0.survival)) · 均星 \(String(format: "%.1f", $0.avgStars))" } ?? "")
                    textBlock("曝光习惯",
                              topExposure(snapshot.aperture),
                              detail: "\(topExposure(snapshot.shutter)) · \(topExposure(snapshot.iso))")
                }
                Divider().overlay(Color.black.opacity(0.14))
                footer
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 62)
            .padding(.vertical, 56)
        }
        .foregroundStyle(Color(red: 0.1, green: 0.1, blue: 0.11))
    }

    private func topExposure(_ items: [AnalyticsSnapshot.CountItem]) -> String {
        items.max { $0.count < $1.count }.flatMap { $0.count > 0 ? $0.label : nil } ?? "—"
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 10) {
                Text("PHOTOGRAPHY RETROSPECTIVE")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .tracking(4)
                    .foregroundStyle(.black.opacity(0.45))
                Text("把快门，留在\n值得的地方。")
                    .font(.system(size: 58, weight: .heavy, design: .rounded))
                    .lineSpacing(2)
                Text("\(snapshot.scopeTitle) · \(snapshot.funnel.totalCount.formatted()) 张照片 · \(reportDate(date))")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.black.opacity(0.55))
            }
            Spacer()
            Text("SWIFTCULL")
                .font(.system(size: 13, weight: .heavy, design: .monospaced))
                .tracking(3)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .overlay(Rectangle().stroke(.black.opacity(0.7), lineWidth: 1.5))
        }
    }

    private var photoGrid: some View {
        VStack(spacing: 12) {
            ReportPhoto(image: images.first, width: 956, height: 420, corner: 4)
            HStack(spacing: 12) {
                ReportPhoto(image: images.count > 1 ? images[1] : nil, width: 472, height: 236, corner: 4)
                ReportPhoto(image: images.count > 2 ? images[2] : nil, width: 472, height: 236, corner: 4)
            }
        }
    }

    private var metrics: some View {
        HStack(spacing: 0) {
            metric("累计释放", "\(ReportFormat.gb(snapshot.ledger.totalFreedBytes))", "GB")
            verticalDivider
            metric("清理废片", "\(snapshot.ledger.deletedCount)", "张")
            verticalDivider
            metric("快筛留存率", ReportFormat.percent(snapshot.funnel.retention), "")
            verticalDivider
            metric("三星以上", "\(snapshot.funnel.premiumCount)", "张")
        }
        .padding(.vertical, 6)
    }

    private var verticalDivider: some View {
        Rectangle().fill(.black.opacity(0.14)).frame(width: 1, height: 54)
    }

    private func metric(_ title: String, _ value: String, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.black.opacity(0.45))
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(.system(size: 38, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                Text(unit)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.black.opacity(0.45))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18)
    }

    private func textBlock(_ title: String, _ value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .tracking(1.2)
                .foregroundStyle(.black.opacity(0.42))
            Text(value)
                .font(.system(size: 17, weight: .bold, design: .rounded))
                .lineLimit(2)
                .minimumScaleFactor(0.75)
            Text(detail)
                .font(.system(size: 11))
                .foregroundStyle(.black.opacity(0.52))
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footer: some View {
        HStack {
            Text("SwiftCull · 本机离线生成")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.black.opacity(0.42))
            Spacer()
            Text("EXIF / CACHE / AI INDEX")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .tracking(1.6)
                .foregroundStyle(.black.opacity(0.32))
        }
    }
}
