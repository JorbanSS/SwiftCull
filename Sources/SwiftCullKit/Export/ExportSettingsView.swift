import SwiftUI

struct ExportSettingsView: View {
    @Binding var format: PhotoExporter.Format
    @Binding var redact: Bool
    @Bindable var config: ExportOptions
    let editing: FocusState<Bool>.Binding
    let photosCount: Int
    let rawCount: Int
    let totalBytes: Int64
    let estimateText: String
    let namingExample: String?
    let pair: ImageEncoder.Comparison?
    let prepared: Bool
    let sourceSize: Int64
    let error: String?

    private enum Tab: String, CaseIterable {
        case output = "导出"
        case watermark = "水印"
        case info = "信息"
    }
    @ViewState private var tab: Tab = .output

    var body: some View {
        VStack(spacing: 0) {
            Picker("设置分类", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 10)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch tab {
                    case .output:
                        exportSettings
                        namingSettings
                    case .watermark:
                        watermarkSettings
                    case .info:
                        photoInfo
                        batchInfo
                    }
                    if let error {
                        Text(error).font(.callout).foregroundStyle(.red)
                            .padding(.horizontal, 4).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .monospacedDigit()
            }
            .scrollContentBackground(.hidden)
        }
    }

    private var exportSettings: some View {
        SettingsCard(title: "导出设置") {
            Toggle("隐私脱敏", isOn: $redact)
                .toggleStyle(.switch)
                .onChange(of: redact, initial: true) {
                    if redact && !format.supportsRedaction { format = .jpeg }
                }
            if redact {
                Text("只保留镜头与曝光参数，移除位置、序列号和拍摄时间。脱敏时不输出原件。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            SettingsRow(label: "文件格式") {
                Picker("文件格式", selection: $format) {
                    ForEach(PhotoExporter.Format.allCases.filter { !redact || $0.supportsRedaction }, id: \.self) {
                        Text($0.rawValue).tag($0)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if format.lossy {
                SettingsRow(label: "压缩方式") {
                    Picker("压缩方式", selection: $config.bySize) {
                        Text("质量").tag(false)
                        Text("目标大小").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                if config.bySize {
                    SettingsRow(label: "每张上限") {
                        HStack(spacing: 6) {
                            TextField("大小", value: $config.limit, format: .number.grouping(.never))
                                .focused(editing)
                                .multilineTextAlignment(.trailing)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 86)
                            Text("KB").foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                        }
                    }
                    Text("保持原分辨率。无法达到上限时跳过该张，RAW 原件另计。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    HStack(spacing: 10) {
                        Text("质量").frame(width: 72, alignment: .leading)
                        Slider(value: Binding(get: { config.quality }, set: { value in
                            config.quality = value.rounded()
                        }), in: 1...100) { Text("质量") }
                            .labelsHidden()
                        Text("\(Int(config.quality))%")
                            .monospacedDigit().frame(width: 38, alignment: .trailing)
                    }
                }
            }
        }
    }

    private var namingSettings: some View {
        SettingsCard(title: "文件命名") {
            Toggle("批量重命名输出文件", isOn: $config.naming.enabled)
                .toggleStyle(.switch)
            if config.naming.enabled {
                SettingsRow(label: "命名规则") {
                    TextField("输入命名规则", text: $config.naming.pattern)
                        .focused(editing)
                        .textFieldStyle(.roundedBorder)
                }
                Text("可用变量：{YYYY} {MM} {DD} {HH} {mm} {ss} {相机型号} {镜头} {4位序号} {原文件名}")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let namingExample {
                    Text("示例：\(namingExample)")
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                        .help(namingExample)
                }
            }
        }
    }

    @ViewBuilder
    private var watermarkSettings: some View {
        if format.converts {
            SettingsCard(title: "水印") {
                WatermarkEditor(mark: $config.watermark, editing: editing)
                if redact && config.watermark.kind == .photo {
                    Text("脱敏导出会自动隐藏水印中的拍摄时间与地点。")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } else {
            Text("原件直接复制。选择 JPEG、HEIC、PNG 或 TIFF 可添加水印或转换格式。")
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 4).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var photoInfo: some View {
        if format.converts {
            SettingsCard(title: "当前照片") {
                if prepared, let pair {
                    SettingsValueRow(label: "转换前", value: byteCount(sourceSize))
                    SettingsValueRow(label: "转换后", value: byteCount(Int64(pair.bytes)))
                    if sourceSize > 0 {
                        let change = Int((Double(pair.bytes) / Double(sourceSize) - 1) * 100)
                        SettingsValueRow(label: "体积变化", value: change <= 0 ? "减小 \(abs(change))%" : "增加 \(change)%")
                    }
                    if config.bySize, let quality = pair.quality {
                        SettingsValueRow(label: "实际质量", value: "\(quality)%")
                    }
                    SettingsValueRow(label: "分辨率", value: "\(pair.after.width) × \(pair.after.height)")
                    Text("拖动分界线对比，放大后拖动照片查看细节。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("正在计算输出效果…").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var batchInfo: some View {
        SettingsCard(title: "批量信息") {
            SettingsValueRow(label: "照片", value: "\(photosCount) 张")
            SettingsValueRow(label: "RAW 原件", value: "\(rawCount) 份")
            SettingsValueRow(label: "原件总大小", value: byteCount(totalBytes))
            SettingsValueRow(label: "预计输出", value: estimateText, emphasized: true)
            if photosCount > 1 && format.converts {
                Text("按当前样张估算，切换样张会更新总量。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func byteCount(_ value: Int64) -> String {
        value.formatted(.byteCount(style: .file))
    }
}

struct SettingsCard<Content: View>: View {
    let title: String
    let content: Content

    init(title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.07), lineWidth: 0.5)
        }
    }
}

struct SettingsRow<Content: View>: View {
    let label: String
    let labelWidth: CGFloat
    let content: Content

    init(label: String, labelWidth: CGFloat = 72, @ViewBuilder content: () -> Content) {
        self.label = label
        self.labelWidth = labelWidth
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(label).frame(width: labelWidth, alignment: .leading)
            content
        }
    }
}

struct SettingsValueRow: View {
    let label: String
    let value: String
    var emphasized = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value).fontWeight(emphasized ? .semibold : .regular)
                .multilineTextAlignment(.trailing)
        }
    }
}
