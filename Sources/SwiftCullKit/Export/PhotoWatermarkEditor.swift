import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct WatermarkEditor: View {
    @Binding var mark: Watermark
    let editing: FocusState<Bool>.Binding
    @ViewState private var presets: [String: Watermark] = [:]
    @ViewState private var name = ""
    @ViewState private var error: String?
    @ViewState private var choosingFont = false
    @ViewState private var search = ""
    private static let locations = ["左上", "上中", "右上", "左中", "居中", "右中", "左下", "下中", "右下"]
    private var key: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var widthPosition: Binding<Double> {
        Binding(get: { Watermark.sliderPosition(for: mark.width) },
                set: { mark.width = Watermark.width(forSliderPosition: $0) })
    }

    private var widthLabel: String {
        let value = min(Watermark.maxWidth, max(Watermark.minWidth, mark.width))
        return value.formatted(.number.precision(.fractionLength(0...1))) + "%"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsRow(label: "类型") {
                Picker("水印类型", selection: $mark.kind) {
                    ForEach(Watermark.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if mark.kind == .text {
                TextField("输入水印文字", text: $mark.text)
                    .focused(editing)
                    .textFieldStyle(.roundedBorder)
                SettingsRow(label: "字体") {
                    Button {
                        search = ""
                        choosingFont = true
                    } label: {
                        HStack(spacing: 4) {
                            Text(NSFont(name: mark.font, size: 13)?.displayName ?? mark.font)
                                .lineLimit(1).truncationMode(.tail)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.bordered)
                    .popover(isPresented: $choosingFont) { fontList }
                }
                SettingsRow(label: "颜色") {
                    Picker("颜色", selection: $mark.ink) {
                        ForEach(Watermark.Ink.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                Toggle("添加阴影", isOn: $mark.shadow).toggleStyle(.switch)
            } else if mark.kind == .png {
                HStack(spacing: 10) {
                    if let data = mark.png, let icon = NSImage(data: data) {
                        Image(nsImage: icon).resizable().scaledToFit()
                            .frame(width: 42, height: 42)
                            .padding(2)
                            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    } else {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                            .frame(width: 46, height: 46)
                            .overlay { Image(systemName: "photo").foregroundStyle(.secondary) }
                    }
                    Button(mark.png == nil ? "导入透明 PNG…" : "更换 PNG…", action: importPNG)
                }
            } else if mark.kind == .photo {
                PhotoWatermarkEditor(mark: $mark, editing: editing, error: $error)
            }

            if mark.kind != .off {
                if mark.kind == .text || mark.kind == .png {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("位置与宽度").font(.caption).foregroundStyle(.secondary)
                        HStack(alignment: .center, spacing: 16) {
                            Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                                ForEach(0..<3) { row in
                                    GridRow {
                                        ForEach(0..<3) { column in
                                            let index = row * 3 + column
                                            Button {
                                                mark.position = index
                                            } label: {
                                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                    .fill(mark.position == index ? Color.accentColor : Color.secondary.opacity(0.24))
                                                    .frame(width: 22, height: 18)
                                            }
                                            .buttonStyle(.plain)
                                            .accessibilityLabel(Self.locations[index])
                                            .accessibilityAddTraits(mark.position == index ? .isSelected : [])
                                        }
                                    }
                                }
                            }
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text("宽度")
                                    Spacer(minLength: 4)
                                    Text(widthLabel).monospacedDigit().foregroundStyle(.secondary)
                                }
                                Slider(value: widthPosition, in: 0...1) { Text("宽度占比") }
                                    .labelsHidden()
                                    .accessibilityValue(Text(widthLabel))
                                    .help("宽度 \(widthLabel) · 1%–50%，小比例调节更精细")
                            }
                        }
                    }
                }

                SettingsRow(label: "预设") {
                    Menu("使用预设") {
                        ForEach(presets.keys.sorted(), id: \.self) { title in
                            Button(title) {
                                if let value = presets[title] { mark = value; name = title; error = nil }
                            }
                        }
                    }
                    .disabled(presets.isEmpty)
                    .fixedSize()
                }
                HStack(spacing: 8) {
                    TextField("预设名称", text: $name)
                        .focused(editing)
                        .textFieldStyle(.roundedBorder)
                    Button(presets[key] == nil ? "保存预设" : "更新预设") { persist(remove: false) }
                        .disabled(key.isEmpty || !mark.valid)
                    if presets[key] != nil {
                        Button("删除预设", systemImage: "trash", role: .destructive) { persist(remove: true) }
                            .labelStyle(.iconOnly).help("删除此预设")
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.red).font(.caption).fixedSize(horizontal: false, vertical: true) }
        }
        .onAppear {
            do { presets = try WatermarkPresets().read() } catch { self.error = error.localizedDescription }
        }
    }

    private var fontList: some View {
        let fonts = NSFontManager.shared.availableFonts.sorted()
        return VStack {
            TextField("搜索字体", text: $search).focused(editing)
            ScrollView {
                LazyVStack(alignment: .leading) {
                    ForEach(fonts.filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }, id: \.self) { font in
                        Button {
                            mark.font = font
                            choosingFont = false
                        } label: {
                            HStack {
                                Text(NSFont(name: font, size: 14)?.displayName ?? font).lineLimit(1)
                                Spacer()
                                if font == mark.font { Image(systemName: "checkmark") }
                            }.padding(5).contentShape(.rect)
                        }.buttonStyle(.plain)
                    }
                }
            }
        }.padding(12).frame(width: 280, height: 330)
    }

    private func persist(remove: Bool) {
        do {
            var updated = try WatermarkPresets().read()
            var value = mark
            if value.kind != .png { value.png = nil } else { value.text = "" }
            updated[key] = remove ? nil : value
            try WatermarkPresets().save(updated)
            presets = updated
            error = nil
            if remove { name = "" }
        } catch { self.error = error.localizedDescription }
    }

    private func importPNG() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png]
        FolderPanelMemory.configure(panel)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        FolderPanelMemory.remember(url)
        do {
            let data = try Data(contentsOf: url)
            _ = try Watermark.decode(data)
            mark.png = data
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

struct PhotoWatermarkEditor: View {
    @Binding var mark: Watermark
    let editing: FocusState<Bool>.Binding
    @Binding var error: String?
    @ViewState private var choosingFont = false
    @ViewState private var search = ""

    private static let brands = ["Sony", "Nikon", "Canon", "Fujifilm", "Leica", "Panasonic", "Olympus",
                                 "OM System", "Ricoh", "Pentax", "Hasselblad", "Apple", "Xiaomi",
                                 "Huawei", "vivo", "OPPO", "Samsung", "DJI", "GoPro", "Insta360"]

    private var styleSelection: Binding<PhotoWatermark.Style> {
        Binding(get: { mark.photo.style }, set: { style in
            guard style != mark.photo.style else { return }
            mark.photo.applyDefaults(for: style)
        })
    }

    private var fontLabel: String {
        NSFont(name: mark.font, size: 13)?.displayName ?? mark.font
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsRow(label: "样式") {
                Picker("样式", selection: styleSelection) {
                    ForEach(PhotoWatermark.Style.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            SettingsRow(label: "品牌") {
                Picker("品牌", selection: $mark.photo.brand) {
                    Text("自动识别").tag("")
                    Text("不显示").tag("none")
                    Divider()
                    ForEach(Self.brands, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Toggle("显示品牌标志文字", isOn: $mark.photo.showBrandMark)
                .toggleStyle(.switch)

            DisclosureGroup("显示内容") {
                VStack(alignment: .leading, spacing: 8) {
                    fieldRow("机型", keyPath: \.model, prompt: "{机型}")
                    fieldRow("镜头", keyPath: \.lens, prompt: "{镜头}")
                    fieldRow("拍摄参数", keyPath: \.params, prompt: "{焦距} {光圈} {快门} {ISO}")
                    fieldRow("自定义", keyPath: \.custom, prompt: "例如 © {年份} · {地点}")
                    Text("变量：{机型} {品牌} {镜头} {焦距} {光圈} {快门} {ISO} {拍摄日期} {拍摄时间} {地点} {年份} {文件名}")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if mark.photo.style == .corner || mark.photo.style == .caption {
                        Text("位置：左下角为图注，右下角为角标。")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 8)
            }

            DisclosureGroup("字体与颜色") {
                VStack(alignment: .leading, spacing: 8) {
                    SettingsRow(label: "字体") {
                        Button {
                            search = ""
                            choosingFont = true
                        } label: {
                            HStack(spacing: 4) {
                                Text(fontLabel).lineLimit(1).truncationMode(.tail)
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.bordered)
                        .popover(isPresented: $choosingFont) { fontList }
                    }
                    sliderRow("字号", value: Binding(get: { mark.photo.fontScale }, set: { mark.photo.fontScale = $0 }),
                              range: 0.6...2.0, format: "%.2f×")
                    colorRow("主要文字", keyPath: \.textColor)
                    colorRow("次要文字", keyPath: \.secondaryColor)
                    colorRow("背景颜色", keyPath: \.backgroundColor)
                    SettingsRow(label: "不透明度") {
                        slider(value: Binding(get: { mark.photo.textOpacity }, set: { mark.photo.textOpacity = $0 }),
                               range: 0.4...1, label: "文字不透明度")
                        Text("\(Int((mark.photo.textOpacity * 100).rounded()))%")
                            .monospacedDigit().foregroundStyle(.secondary).frame(width: 38, alignment: .trailing)
                    }
                }
                .padding(.top, 8)
            }

            DisclosureGroup("边框与画幅") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("显示分隔线", isOn: $mark.photo.showDivider)
                    Toggle("文字阴影", isOn: $mark.photo.shadow)
                    SettingsRow(label: "画幅") {
                        Picker("画幅", selection: $mark.photo.aspect) {
                            ForEach(PhotoWatermark.Aspect.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .labelsHidden()
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    SettingsRow(label: "边距") {
                        slider(value: Binding(get: { mark.photo.margin }, set: { mark.photo.margin = $0 }),
                               range: 0...0.15, label: "边距")
                        Text("\(Int((mark.photo.margin * 100).rounded()))%")
                            .monospacedDigit().foregroundStyle(.secondary).frame(width: 38, alignment: .trailing)
                    }
                    SettingsRow(label: "圆角") {
                        slider(value: Binding(get: { mark.photo.cornerRadius }, set: { mark.photo.cornerRadius = $0 }),
                               range: 0...0.08, label: "圆角")
                        Text("\(Int((mark.photo.cornerRadius * 1000).rounded()))")
                            .monospacedDigit().foregroundStyle(.secondary).frame(width: 38, alignment: .trailing)
                    }
                    if mark.photo.style == .blur {
                        SettingsRow(label: "模糊") {
                            slider(value: Binding(get: { mark.photo.blurAmount }, set: { mark.photo.blurAmount = $0 }),
                                   range: 0.01...0.15, label: "背景模糊")
                            Text("\(Int((mark.photo.blurAmount * 100).rounded()))%")
                                .monospacedDigit().foregroundStyle(.secondary).frame(width: 38, alignment: .trailing)
                        }
                    }
                    if mark.photo.customLogo != nil || mark.photo.showBrandMark {
                        SettingsRow(label: "标志宽度") {
                            slider(value: Binding(get: { mark.photo.logoWidth }, set: { mark.photo.logoWidth = $0 }),
                                   range: 0.08...0.4, label: "标志宽度")
                            Text("\(Int((mark.photo.logoWidth * 100).rounded()))%")
                                .monospacedDigit().foregroundStyle(.secondary).frame(width: 38, alignment: .trailing)
                        }
                    }
                    HStack(spacing: 8) {
                        Button(mark.photo.customLogo == nil ? "导入标志 PNG…" : "更换标志 PNG…", action: importLogo)
                        if mark.photo.customLogo != nil {
                            Button("移除", role: .destructive) { mark.photo.customLogo = nil }
                        }
                    }
                    if mark.photo.customLogo != nil {
                        Text("自定义标志将替代品牌标志文字。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.top, 8)
            }
        }
    }

    private func fieldRow(_ label: String, keyPath: WritableKeyPath<PhotoWatermarkFields, String>,
                          prompt: String) -> some View {
        SettingsRow(label: label) {
            TextField(prompt, text: Binding(
                get: { mark.photo.fields[keyPath: keyPath] },
                set: { mark.photo.fields[keyPath: keyPath] = $0 }
            ), axis: .vertical)
            .lineLimit(1...3)
            .focused(editing)
            .textFieldStyle(.roundedBorder)
        }
    }

    private func colorRow(_ label: String, keyPath: WritableKeyPath<PhotoWatermark, WatermarkColor>) -> some View {
        SettingsRow(label: label) {
            ColorPicker(label, selection: Binding(
                get: {
                    let color = mark.photo[keyPath: keyPath]
                    return Color(.sRGB, red: color.red, green: color.green, blue: color.blue, opacity: color.alpha)
                },
                set: { value in
                    guard let converted = NSColor(value).usingColorSpace(.sRGB) else { return }
                    mark.photo[keyPath: keyPath] = WatermarkColor(red: Double(converted.redComponent),
                                                                  green: Double(converted.greenComponent),
                                                                  blue: Double(converted.blueComponent),
                                                                  alpha: Double(converted.alphaComponent))
                }
            ), supportsOpacity: true)
            .labelsHidden()
        }
    }

    private func sliderRow(_ label: String, value: Binding<Double>, range: ClosedRange<Double>,
                           format: String) -> some View {
        let display = String(format: format, value.wrappedValue)
        return SettingsRow(label: label) {
            Slider(value: Binding(get: { value.wrappedValue }, set: { new in
                value.wrappedValue = (new * 20).rounded() / 20
            }), in: range) { Text(label) }
                .labelsHidden()
                .accessibilityValue(Text(display))
            Text(display).monospacedDigit().foregroundStyle(.secondary).frame(width: 38, alignment: .trailing)
        }
    }

    private func slider(value: Binding<Double>, range: ClosedRange<Double>, label: String) -> some View {
        Slider(value: Binding(get: { value.wrappedValue }, set: { new in
            value.wrappedValue = (new * 100).rounded() / 100
        }), in: range) { Text(label) }
            .labelsHidden()
            .accessibilityValue(Text(String(format: "%.2f", value.wrappedValue)))
    }

    private var fontList: some View {
        let fonts = NSFontManager.shared.availableFonts.sorted()
        return VStack {
            TextField("搜索字体", text: $search).focused(editing)
            ScrollView {
                LazyVStack(alignment: .leading) {
                    ForEach(fonts.filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }, id: \.self) { font in
                        Button {
                            mark.font = font
                            choosingFont = false
                        } label: {
                            HStack {
                                Text(NSFont(name: font, size: 14)?.displayName ?? font).lineLimit(1)
                                Spacer()
                                if font == mark.font { Image(systemName: "checkmark") }
                            }.padding(5).contentShape(.rect)
                        }.buttonStyle(.plain)
                    }
                }
            }
        }.padding(12).frame(width: 280, height: 330)
    }

    private func importLogo() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png]
        FolderPanelMemory.configure(panel)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        FolderPanelMemory.remember(url)
        do {
            let data = try Data(contentsOf: url)
            _ = try Watermark.decode(data)
            mark.photo.customLogo = data
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
