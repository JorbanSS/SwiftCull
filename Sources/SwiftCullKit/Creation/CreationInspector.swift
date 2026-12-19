import SwiftUI

struct CreationInspector: View {
    @Bindable var studio: CreationStudio
    private var project: CreationProject { studio.project }
    @ViewState private var fineTune = false
    @ViewState private var yearText: String?
    @FocusState private var typingYear: Bool

    var body: some View {
        VStack(spacing: 0) {
            Picker("创作设置", selection: $studio.section) {
                ForEach(CreationStudio.Section.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
            }.labelsHidden().pickerStyle(.segmented).padding(.horizontal, 16).frame(height: 50)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 17) {
                    switch studio.section {
                    case .layout: layout
                    case .style: style
                    case .motion: motion
                    }
                }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
            }.scrollBounceBehavior(.basedOnSize)
        }.background(.background)
    }

    @ViewBuilder private var layout: some View {
        Text("画布").font(.headline)
        choices("宽高比", $studio.project.format)
        if project.format == .custom { control("宽 ÷ 高", $studio.project.customRatio, 0.25...4, step: 0.05) }
        if project.kind == .year {
            HStack {
                Text("年份")
                Spacer()
                TextField("年份", text: Binding(get: { yearText ?? String(project.year) }, set: { text in
                    yearText = text
                    if text.count == 4, let year = Int(text), (1000...9999).contains(year) { studio.project.year = year }
                }))
                .labelsHidden().monospacedDigit().multilineTextAlignment(.trailing).frame(width: 76)
                .focused($typingYear)
                .onChange(of: project.year) { yearText = nil }
                .onChange(of: typingYear) { if !typingYear { yearText = nil } }
                .onSubmit { typingYear = false; yearText = nil }
                Stepper("年份", value: $studio.project.year, in: 1000...9999).labelsHidden()
            }
            choices("构图", $studio.project.layout)
            if project.layout == .inside { choices("底图", $studio.project.backdrop) }
            if project.layout == .dual {
                Text("在底部右键点按照片，选择放在数字内或数字外。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if project.layout == .outside {
                Text("数字外使用数码字形。照片不足或突出主图时，年份将叠印在照片上。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        if project.kind != .postcard {
            Divider()
            Text("照片").font(.headline)
            choices("排列", $studio.project.grid)
            HStack {
                Text("顺序")
                Spacer()
                Menu("重新排列") {
                    ForEach(CreationStudio.Sort.allCases, id: \.self) { order in
                        Button(order.rawValue) { studio.sort(order) }
                    }
                }.fixedSize().disabled(project.photos.count < 2 || !studio.ready)
            }
            control("间距", $studio.project.gap, 0...24)
            control("圆角", $studio.project.roundness, 0...40)
            Toggle("重复铺满至 72 张", isOn: $studio.project.repeatPhotos)
        }
        control("留白", $studio.project.margin, 0...12, suffix: "%")
        Toggle("保留照片全幅", isOn: $studio.project.fit)
        Divider()
        if project.kind != .postcard { Toggle("显示拍摄统计栏", isOn: $studio.project.footer) }
        if project.footer || project.kind == .postcard {
            TextField("题注", text: $studio.project.caption, prompt: Text("为作品写一句话"))
        }
        if !project.photos.isEmpty { summary }
    }

    @ViewBuilder private var summary: some View {
        let assets = project.photos.compactMap { studio.thumbnails[$0.url] }
        let dates = assets.compactMap(\.date).sorted()
        let cameras = Set(assets.map(\.camera).filter { !$0.isEmpty })
        let lenses = Set(assets.map(\.lens).filter { !$0.isEmpty })
        let focal = Set(assets.map(\.focal).filter { !$0.isEmpty })
        DisclosureGroup("素材信息") {
            VStack(alignment: .leading, spacing: 8) {
                if let first = dates.first, let last = dates.last {
                    Text("\(first.formatted(date: .numeric, time: .omitted)) – \(last.formatted(date: .numeric, time: .omitted))")
                }
                if !cameras.isEmpty { Text(cameras.sorted().joined(separator: " · ")) }
                if !lenses.isEmpty { Text(lenses.sorted().joined(separator: " · ")) }
                if !focal.isEmpty { Text(focal.sorted().joined(separator: " · ")) }
                Text("缺少拍摄日期时使用文件修改时间。")
            }.font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
        }
    }

    @ViewBuilder private var style: some View {
        if project.kind == .year {
            Text("年份").font(.headline)
            if project.layout != .outside { choices("字形", $studio.project.typeStyle) }
            choices("方向", $studio.project.lines)
            control("大小", $studio.project.size, 20...100, suffix: "%")
            DisclosureGroup("位置和描边", isExpanded: $fineTune) {
                VStack(spacing: 14) {
                    control("水平", $studio.project.dx, -1...1, step: 0.01)
                    control("垂直", $studio.project.dy, -1...1, step: 0.01)
                    control("描边", $studio.project.stroke, 0...10, suffix: "‰")
                }.padding(.top, 10)
            }
            let filled = project.layout == .outside || project.layout == .overlay
            let gradient = project.layout == .inside && project.backdrop == .gradient
            if filled { choices("材质", $studio.project.material) }
            if filled || gradient || project.stroke > 0 {
                Divider()
                HStack {
                    Text("配色").font(.headline)
                    Spacer()
                    Text(project.palette.rawValue).foregroundStyle(.secondary)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 12) {
                    ForEach(WallPalette.allCases, id: \.self) { palette in
                        let stops = palette == .custom ? project.customColors : palette.stops
                        Button { studio.project.palette = palette } label: {
                            RoundedRectangle(cornerRadius: 9)
                                .fill(LinearGradient(colors: stops.map { Color(cgColor: .studio($0)) }, startPoint: .topLeading, endPoint: .bottomTrailing))
                                .frame(height: 34)
                                .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.black.opacity(0.1)) }
                                .overlay {
                                    if palette == project.palette { Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.65)) }
                                    else if palette == .custom { Image(systemName: "eyedropper").foregroundStyle(.black) }
                                }
                        }.buttonStyle(.plain).help(palette.rawValue).accessibilityLabel(palette.rawValue)
                            .accessibilityAddTraits(palette == project.palette ? .isSelected : [])
                    }
                    if let first = project.photos.first, let asset = studio.thumbnails[first.id] {
                        Button("从主图取色", systemImage: "eyedropper.halffull") {
                            studio.project.customColors = [asset.colors[0], asset.colors[2], asset.colors[4]]
                            studio.project.palette = .custom
                        }.labelStyle(.iconOnly).help("从主图取色")
                    }
                }
                if project.palette == .custom {
                    HStack {
                        Text("自定渐变")
                        Spacer()
                        ForEach(0..<3, id: \.self) { i in
                            ColorPicker("颜色 \(i+1)", selection: color($studio.project.customColors[i]), supportsOpacity: false).labelsHidden()
                        }
                    }
                }
                if gradient || filled && project.material != .solid && project.material != .outline {
                    HStack {
                        Text("渐变方向")
                        Spacer()
                        Picker("渐变方向", selection: $studio.project.horizontal) {
                            Text("纵向").tag(false)
                            Text("横向").tag(true)
                        }.labelsHidden().pickerStyle(.segmented)
                    }
                }
            }
            Divider()
        }
        Text("相纸与影调").font(.headline)
        HStack {
            Text("背景")
            Spacer()
            ColorPicker("背景", selection: color($studio.project.paper), supportsOpacity: false).labelsHidden()
        }
        choices("影调", $studio.project.tone)
        if project.tone != .natural { control("强度", $studio.project.intensity, 0...100, suffix: "%") }
    }

    @ViewBuilder private var motion: some View {
        Text("动画").font(.headline)
        choices("效果", $studio.project.motion)
        Stepper("时长  \(project.seconds) 秒", value: $studio.project.seconds, in: 3...60).monospacedDigit()
        Button("从头播放", systemImage: "play.fill") { studio.time = 0; studio.playing = true }
            .disabled(!studio.ready || studio.playing)
        Divider()
        Text("配乐").font(.headline)
        if let url = project.music {
            HStack {
                Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("移除音乐", systemImage: "xmark.circle.fill") { studio.project.music = nil }.labelStyle(.iconOnly).buttonStyle(.borderless)
            }
        }
        Button(project.music == nil ? "选择音乐…" : "更换音乐…", systemImage: "music.note", action: studio.chooseMusic)
        Text("预览时静音。导出 MP4 时，音乐会循环至片尾并淡出。")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Divider()
        Text("视频").font(.headline)
        Picker("长边", selection: $studio.project.resolution) {
            ForEach([1280,1920,3840], id: \.self) { edge in Text("\(edge) px").tag(edge) }
        }
        Text("H.264  ·  24 fps").foregroundStyle(.secondary)
    }

    private func choices<T: RawRepresentable & CaseIterable & Hashable>(_ title: String, _ binding: Binding<T>) -> some View where T.RawValue == String {
        HStack {
            Text(title)
            Spacer()
            Picker(title, selection: binding) {
                ForEach(Array(T.allCases), id: \.self) { item in Text(item.rawValue).tag(item) }
            }.labelsHidden().fixedSize()
        }
    }

    private func control(_ title: String, _ binding: Binding<Double>, _ bounds: ClosedRange<Double>, step: Double = 1, suffix: String = "") -> some View {
        HStack(spacing: 10) {
            Text(title).frame(minWidth: 32, alignment: .leading)
            Slider(value: Binding(get: { binding.wrappedValue }, set: { value in
                binding.wrappedValue = (value / step).rounded() * step
            }), in: bounds) { Text(title) }.labelsHidden()
            Text(binding.wrappedValue.formatted(.number.precision(.fractionLength(0...2))) + suffix)
                .monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 42, alignment: .trailing)
        }
    }

    private func color(_ hex: Binding<Int>) -> Binding<Color> {
        Binding(get: { Color(cgColor: .studio(hex.wrappedValue)) }, set: { value in
            guard let rgb = NSColor(value).usingColorSpace(.sRGB) else { return }
            func channel(_ v: CGFloat) -> Int { min(255, max(0, Int((v * 255).rounded()))) }
            hex.wrappedValue = channel(rgb.redComponent) << 16 | channel(rgb.greenComponent) << 8 | channel(rgb.blueComponent)
        })
    }
}
