import AppKit
import CoreGraphics
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// 菜单栏「相机快门次数…」打开的弹窗，按机身（机型 + 序列号）显示最后读数。
struct ShutterCountSheet: View {
    @Bindable var library: Library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @ViewState private var busy = false
    @ViewState private var exportError: String?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(width: 560, height: 460)
        .task(id: library.catalogRevision) {
            library.refreshShutterBodies()
        }
        .alert("操作未完成", isPresented: Binding(
            get: { exportError != nil }, set: { if !$0 { exportError = nil } }
        )) {
            Button("好") { exportError = nil }
        } message: {
            Text(exportError ?? "")
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text("相机快门次数")
                .font(.headline)
            Spacer(minLength: 12)
            if busy {
                ProgressView().controlSize(.small)
            } else if library.shutterScanning && !library.shutterBodies.isEmpty {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在更新…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Button("分享", systemImage: "square.and.arrow.up") { beginShare() }
                .disabled(library.shutterBodies.isEmpty || busy)
                .help("自动打码序列号后分享这张图")
                .accessibilityLabel("自动打码并分享这张图")
            Button("下载", systemImage: "arrow.down.circle") { beginDownload() }
                .disabled(library.shutterBodies.isEmpty || busy)
                .help("自动打码序列号后下载为 PNG")
                .accessibilityLabel("自动打码并下载这张图为 PNG")
            Button("关闭") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    @ViewBuilder
    private var content: some View {
        if library.shutterBodies.isEmpty {
            emptyContent
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(library.shutterBodies.enumerated()), id: \.element.id) { index, body in
                        if index > 0 { Divider() }
                        row(body)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }

    @ViewBuilder
    private var emptyContent: some View {
        if library.shutterScanning {
            VStack(spacing: 10) {
                ProgressView()
                Text("正在读取相机快门次数…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = library.shutterScanError {
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text("读取快门次数失败")
                    .font(.callout.weight(.medium))
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                Button("重试") { library.refreshShutterBodies() }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 8) {
                Text("图库中没有可读取的快门次数")
                    .font(.callout.weight(.medium))
                Text("支持的相机品牌为尼康、佳能、索尼、宾得和富士。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if library.shutterSkippedCount > 0 {
                    Text("另有 \(library.shutterSkippedCount) 个机型不提供快门次数。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func row(_ body: ShutterBody) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(body.camera)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        Text("序列号")
                            .foregroundStyle(.secondary)
                        if let serial = body.displaySerial {
                            Text(serial)
                                .monospacedDigit()
                                .textSelection(.enabled)
                        } else {
                            Text("未读取到")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption)
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        if body.reading.isReference {
                            Text("参考")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(.quaternary, in: Capsule())
                        }
                        Text(body.reading.displayCount)
                            .font(.title3.weight(.semibold))
                            .monospacedDigit()
                        Text("次")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let breakdown = body.reading.breakdownText {
                        Text(breakdown)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
            HStack(spacing: 10) {
                Text("图库 \(body.photoCount) 张")
                if !body.firstDay.isEmpty {
                    if body.lastDay.isEmpty || body.lastDay == body.firstDay {
                        Text(body.firstDay)
                    } else {
                        Text("\(body.firstDay) – \(body.lastDay)")
                    }
                }
                if let coverage = body.coverage {
                    Text("覆盖 \(coverage.formatted(.percent.precision(.fractionLength(0...2))))")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .lineLimit(1)
            if body.reading.isReference {
                Text("固件升级可能清零，仅供参考。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = library.shutterScanError, !library.shutterBodies.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("部分机身读取失败：\(error)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    Button("重试") { library.refreshShutterBodies() }
                        .buttonStyle(.link)
                }
            }
            Text(footnote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footnote: String {
        var text = "读数来自照片内嵌信息，仅反映拍摄当时；静音电子快门可能不计数。同一机型按序列号区分机身，未读取到序列号时合并显示。"
        if library.shutterSkippedCount > 0 {
            text += "另有 \(library.shutterSkippedCount) 个机型不提供快门次数。"
        }
        return text
    }

    private var exportFileName: String { "SwiftCull-相机快门次数.png" }

    private func exportPNG() async throws -> Data {
        let bodies = library.shutterBodies
        let skipped = library.shutterSkippedCount
        let dark = colorScheme == .dark
        let canvas = ShutterShareCanvas(bodies: bodies, skippedCount: skipped, dark: dark)
            .frame(width: 560)
            .environment(\.colorScheme, colorScheme)
        let renderer = ImageRenderer(content: canvas)
        renderer.scale = 2
        renderer.isOpaque = true
        guard let cgImage = renderer.cgImage else {
            throw FileIssue("无法生成分享图片，请稍后重试。")
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
            throw FileIssue("PNG 编码失败。")
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw FileIssue("PNG 编码失败。")
        }
        return data as Data
    }

    private func beginDownload() {
        guard !busy, !library.shutterBodies.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = exportFileName
        panel.prompt = "下载"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let data = try await exportPNG()
                try await BackgroundTask.run(priority: .userInitiated) {
                    try data.write(to: destination, options: .atomic)
                }
            } catch {
                exportError = "无法下载图片：\(error.localizedDescription)"
            }
        }
    }

    private func beginShare() {
        guard !busy, !library.shutterBodies.isEmpty else { return }
        busy = true
        Task {
            defer { busy = false }
            let fm = FileManager.default
            let folder = fm.temporaryDirectory
                .appending(path: "SwiftCull-Share-\(UUID().uuidString)", directoryHint: .isDirectory)
            let file = folder.appending(path: exportFileName)
            do {
                let data = try await exportPNG()
                try await BackgroundTask.run(priority: .userInitiated) {
                    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                    try data.write(to: file, options: .atomic)
                }
                if !ShareService.shared.present([file], cleanup: folder) {
                    try? fm.removeItem(at: folder)
                    exportError = "无法打开分享面板。"
                }
            } catch {
                try? fm.removeItem(at: folder)
                exportError = "无法分享图片：\(error.localizedDescription)"
            }
        }
    }
}

/// 分享 / 下载用的快门统计图：序列号自动打码。
struct ShutterShareCanvas: View {
    let bodies: [ShutterBody]
    let skippedCount: Int
    let dark: Bool

    private var foreground: Color { dark ? .white : .black }
    private var background: Color { dark ? Color(red: 0.11, green: 0.11, blue: 0.12) : Color(red: 0.96, green: 0.96, blue: 0.97) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("相机快门次数")
                    .font(.system(size: 18, weight: .semibold))
                Spacer()
                Text("序列号已自动打码")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            Divider()
            VStack(spacing: 0) {
                ForEach(Array(bodies.enumerated()), id: \.element.id) { index, body in
                    if index > 0 { Divider() }
                    row(body)
                }
            }
            Divider()
            Text(footnote)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
        }
        .foregroundStyle(foreground)
        .background(background)
    }

    private func row(_ body: ShutterBody) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(body.camera)
                        .font(.system(size: 13, weight: .semibold))
                    HStack(spacing: 5) {
                        Text("序列号").foregroundStyle(.secondary)
                        Text(body.displaySerial == nil ? "未读取到" : "••••••")
                            .monospacedDigit()
                    }
                    .font(.system(size: 11))
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        if body.reading.isReference {
                            Text("参考")
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.secondary.opacity(0.18), in: Capsule())
                        }
                        Text(body.reading.displayCount)
                            .font(.system(size: 16, weight: .semibold))
                            .monospacedDigit()
                        Text("次")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    if let breakdown = body.reading.breakdownText {
                        Text(breakdown)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
            HStack(spacing: 10) {
                Text("图库 \(body.photoCount) 张")
                if !body.firstDay.isEmpty {
                    if body.lastDay.isEmpty || body.lastDay == body.firstDay {
                        Text(body.firstDay)
                    } else {
                        Text("\(body.firstDay) – \(body.lastDay)")
                    }
                }
                if let coverage = body.coverage {
                    Text("覆盖 \(coverage.formatted(.percent.precision(.fractionLength(0...2))))")
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .monospacedDigit()
            if body.reading.isReference {
                Text("固件升级可能清零，仅供参考。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var footnote: String {
        var text = "读数来自照片内嵌信息，仅反映拍摄当时；静音电子快门可能不计数。同一机型按序列号区分机身。"
        if skippedCount > 0 {
            text += "另有 \(skippedCount) 个机型不提供快门次数。"
        }
        return text
    }
}
