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
                Button("分享", systemImage: "square.and.arrow.up") { share() }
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

    private func share() {
        guard let file, let folder else { return }
        if ShareService.shared.present([file], cleanup: folder) {
            shared = true
            error = nil
        } else {
            error = "无法打开分享面板。"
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
enum ReportFormat {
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

func reportDate(_ date: Date) -> String {
    let parts = AnalyticsDate.calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d.%02d.%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
}

struct ReportPhoto: View {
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
struct ReportTheme {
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
