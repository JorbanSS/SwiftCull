import AppKit
import SwiftUI

struct CreationMenuContent: View {
    @Bindable var studio: CreationStudio
    let library: Library

    private var exportDisabled: Bool {
        !studio.ready || studio.project.photos.isEmpty || library.exporting || studio.loading
    }

    private var selectionItems: [Photo] {
        library.inBin ? [] : library.exportPhotos
    }

    var body: some View {
        if library.mode == .creation {
            Button("返回预览") { library.mode = .preview }
                .disabled(library.exporting || studio.loading)
            Divider()
            if studio.editing {
                Button("保存工程…", systemImage: "square.and.arrow.down", action: studio.save)
                    .disabled(library.exporting || studio.loading)
                    .keyboardShortcut("s")
                Button("显示或隐藏检查器", systemImage: "sidebar.right") { studio.inspector.toggle() }
                Divider()
                Menu("添加照片") {
                    Button("选择照片或文件夹…") { studio.choosePhotos(library: library) }
                        .disabled(library.exporting || studio.loading)
                        .keyboardShortcut("o", modifiers: [.command, .shift])
                    Button("加入\(library.selecting ? "已选照片" : "当前列表")（\(selectionItems.count) 张）") {
                        studio.add(selectionItems, library: library)
                    }
                    .disabled(selectionItems.isEmpty || library.exporting || studio.loading)
                    if let selected = library.selected {
                        Button("加入当前照片") { studio.add([selected], library: library) }
                            .disabled(library.exporting || studio.loading)
                    }
                }
                if !studio.project.photos.isEmpty {
                    Button("清空画布", role: .destructive) { studio.project.photos.removeAll() }
                        .disabled(library.exporting || studio.loading)
                }
                Divider()
                Menu("导出作品") {
                    Button("导出 PNG…") { studio.export(.png, library: library) }
                        .disabled(exportDisabled)
                    Button("导出 JPEG…") { studio.export(.jpeg, library: library) }
                        .disabled(exportDisabled)
                    Button("导出 MP4…") { studio.export(.movie, library: library) }
                        .disabled(exportDisabled)
                    Divider()
                    Button("将实况照片存入「照片」", systemImage: "livephoto") {
                        studio.export(.live, library: library, target: .photos)
                    }
                    .disabled(exportDisabled)
                    Button("导出实况文件（JPEG + MOV）…") { studio.export(.live, library: library) }
                        .disabled(exportDisabled)
                    if studio.project.kind != .postcard && studio.project.photos.count > 1 {
                        Divider()
                        Button("批量导出三套排版 PNG…") { studio.export(.png, library: library, batch: true) }
                            .disabled(exportDisabled)
                        Button("批量导出三套排版 JPEG…") { studio.export(.jpeg, library: library, batch: true) }
                            .disabled(exportDisabled)
                    }
                }
                Menu("分享作品") {
                    Button("分享为 PNG…") { studio.export(.png, library: library, target: .share) }
                        .disabled(exportDisabled)
                    Button("分享为 JPEG…") { studio.export(.jpeg, library: library, target: .share) }
                        .disabled(exportDisabled)
                    Button("分享为 MP4…") { studio.export(.movie, library: library, target: .share) }
                        .disabled(exportDisabled)
                    Button("分享为实况照片…") { studio.export(.live, library: library, target: .share) }
                        .disabled(exportDisabled)
                }
                if let result = studio.result {
                    Divider()
                    Button("查看文件", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([result])
                    }
                }
            } else {
                Button("打开工程…", systemImage: "folder", action: studio.open)
                    .disabled(library.exporting || studio.loading)
                    .keyboardShortcut("o")
            }
        } else {
            Button("打开创作") { library.mode = .creation }
                .disabled(library.exporting)
            Button("打开工程…", systemImage: "folder") {
                studio.open()
                if studio.editing { library.mode = .creation }
            }
            .disabled(library.exporting || studio.loading)
        }
    }
}

struct CreationPage: View {
    @Bindable var studio: CreationStudio
    let library: Library
    let width: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if studio.editing {
                HStack(spacing: 0) {
                    CreationCanvas(studio: studio, library: library)
                    if studio.inspector {
                        Divider()
                        CreationInspector(studio: studio)
                            .frame(width: max(270, min(327, width * 0.29)))
                    }
                }
                .disabled(studio.exportTask != nil || studio.loading)
                .overlay {
                    if studio.exportTask != nil || studio.loading {
                        VStack(spacing: 14) {
                            if studio.loading { ProgressView("正在查找照片…") }
                            else {
                                ProgressView("正在导出作品…", value: studio.progress)
                                Button("取消") { studio.exportTask?.cancel() }
                            }
                        }.padding(24).frame(width: 264).background(.regularMaterial, in: .rect(cornerRadius: 20))
                    }
                }
            } else {
                CreationGallery(studio: studio, library: library, width: width)
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.26), value: studio.editing)
        .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: studio.inspector)
        .onDisappear { studio.playing = false }
        .overlay(alignment: .bottom) {
            if studio.savedToPhotos {
                Label("实况照片已存入「照片」", systemImage: "checkmark.circle.fill")
                    .padding(12).background(.regularMaterial, in: Capsule()).padding()
                    .task {
                        do { try await Task.sleep(for: .seconds(3)) } catch { return }
                        guard !Task.isCancelled else { return }
                        studio.savedToPhotos = false
                    }
            }
        }
        .alert("创作未完成", isPresented: Binding(get: { studio.issue != nil }, set: { if !$0 { studio.issue = nil } })) {
            Button("好") { studio.issue = nil }
        } message: { Text(studio.issue ?? "") }
    }
}

private struct CreationGallery: View {
    let studio: CreationStudio
    let library: Library
    let width: Double
    @ViewState private var covers: [CreationKind: CGImage] = [:]

    var body: some View {
        GeometryReader { proxy in
            let compact = width < 850 || proxy.size.height < 590
            let height = min(670, max(340, proxy.size.height - (compact ? 128 : 146)))
            ScrollView {
                VStack(alignment: .leading, spacing: compact ? 16 : 24) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("开始创作").font(.largeTitle.bold()).foregroundStyle(.primary)
                        let count = library.inBin ? 0 : library.exportPhotos.count
                        if count > 0 && count <= StudioAsset.limit {
                            Text("将使用\(library.selecting ? "已选的" : "当前的") \(count) 张照片，进入后可自由增减。")
                        } else {
                            Text("选择一种作品，或将照片和文件夹拖到这里制作光墙。")
                        }
                    }.foregroundStyle(.secondary)
                    HStack(alignment: .top, spacing: compact ? 18 : 28) {
                        card(.year, height: height - 63)
                        VStack(spacing: 20) {
                            card(.collage, height: (height - 146) / 2)
                            card(.postcard, height: (height - 146) / 2)
                        }
                    }
                }
                .frame(maxWidth: 1130, alignment: .leading)
                .padding(.horizontal, compact ? 24 : 46).padding(.vertical, compact ? 18 : 32)
                .frame(maxWidth: .infinity)
            }
        }
        .task {
            guard covers.isEmpty else { return }
            let source = library.inBin ? [] : library.exportPhotos
            let preview = Array(source.prefix(18))
            let materialized = preview.contains(where: \.isPhotoLibraryAsset)
                ? await library.materialize(preview) : []
            _ = materialized
            let items = preview.map { WallPhoto(url: $0.id, transform: library.transform(for: $0)) }
            covers = await Self.makeCovers(items)
        }
    }

    private func card(_ kind: CreationKind, height: Double) -> some View {
        Button { studio.enter(kind, library: library) } label: {
            VStack(alignment: .leading, spacing: 10) {
                Rectangle().fill(kind == .postcard ? Color(cgColor: .studio(0xf8f6f0)) : Color.primary.opacity(0.08)).frame(height: height)
                    .overlay {
                        if let image = covers[kind] {
                            if kind == .postcard {
                                VStack(spacing: 0) {
                                    Color.clear.overlay { Image(decorative: image, scale: 1).resizable().scaledToFill() }.clipped()
                                    HStack {
                                        Text("暮色  /  Afterglow").font(.headline)
                                        Spacer()
                                        let colors = StudioAsset(image).colors
                                        HStack(spacing: 5) {
                                            ForEach(colors.indices, id: \.self) { i in Circle().fill(Color(cgColor: .studio(colors[i]))).frame(width: 10, height: 10) }
                                        }
                                    }.foregroundStyle(.black.opacity(0.84)).padding(.horizontal, 18).frame(height: 43)
                                }
                            } else { Image(decorative: image, scale: 1).resizable().scaledToFill() }
                        } else { ProgressView().controlSize(.small) }
                    }
                    .clipShape(.rect(cornerRadius: 17))
                    .overlay { RoundedRectangle(cornerRadius: 17).strokeBorder(.primary.opacity(0.08)) }
                HStack {
                    Text(kind.rawValue).font(.title2.bold())
                    Spacer()
                    if studio.hasDraft(kind) { Text("继续编辑").foregroundStyle(.secondary) }
                    Image(systemName: "arrow.up.right").foregroundStyle(.secondary).accessibilityHidden(true)
                }
                Text(kind.detail).font(.callout).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }.contentShape(.rect)
        }.buttonStyle(GalleryButtonStyle())
    }

    @concurrent private static func makeCovers(_ items: [WallPhoto]) async -> [CreationKind: CGImage] {
        var covers: [CreationKind: CGImage] = [:]
        var samples: [StudioAsset] = []
        for item in items {
            if Task.isCancelled { return [:] }
            if let photo = try? StudioAsset.read(item, edge: 640) { samples.append(photo) }
        }
        if samples.isEmpty { samples = StudioSamples.images }
        for kind in CreationKind.allCases {
            var p = CreationProject(kind)
            p.format = kind == .year ? .square : .custom
            p.customRatio = 2.25
            p.margin = 0
            p.gap = kind == .year ? 4 : 7
            p.size = 75
            p.lines = .double
            p.paper = 0xf8f6f0
            var images = samples
            if kind == .collage { images = Array(samples.suffix(5)) }
            if kind == .postcard { covers[kind] = samples.first?.image; continue }
            covers[kind] = try? WallRenderer(p, assets: images).image(longEdge: 1280)
        }
        return covers
    }
}

private struct GalleryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.8 : 1)
            .scaleEffect(reduceMotion ? 1 : configuration.isPressed ? 0.99 : hovered ? 1.012 : 1)
            .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: hovered)
            .onHover { hovered = $0 }
    }
}
