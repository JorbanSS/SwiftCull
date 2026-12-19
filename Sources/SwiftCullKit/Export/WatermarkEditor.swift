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
            Picker("水印类型", selection: $mark.kind) {
                ForEach(Watermark.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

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
            }

            if mark.kind != .off {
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
