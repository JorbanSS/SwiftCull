import SwiftUI

struct CreationCanvas: View {
    @Bindable var studio: CreationStudio
    let library: Library
    @ViewState private var enlarged = false
    @ViewState private var editingPhoto: WallPhoto?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var photos: [WallPhoto] { studio.project.photos }
    private var demo: Bool { photos.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { proxy in
                let ratio = studio.project.ratio
                let w = max(1, min(proxy.size.width - 48, (proxy.size.height - 44) * ratio))
                let size = CGSize(width: w, height: w / ratio)
                ZStack {
                    Color(nsColor: .underPageBackgroundColor)
                    if let image = studio.image {
                        Image(decorative: image, scale: 1).resizable()
                            .frame(width: w, height: size.height)
                            .shadow(color: .black.opacity(0.18), radius: 12, y: 5)
                            .contentShape(.rect)
                            .gesture(DragGesture(minimumDistance: 4).onEnded { drag in
                                if let a = hit(drag.startLocation, size), let b = hit(drag.location, size) { studio.exchange(a.url, b.url) }
                            })
                            .onTapGesture(count: 2) { point in editingPhoto = hit(point, size) }
                            .onTapGesture { point in studio.selection = hit(point, size)?.url }
                            .accessibilityLabel("\(studio.project.kind.rawValue)预览")
                    } else if studio.ready || studio.issue != nil {
                        ContentUnavailableView("无法预览", systemImage: "photo.badge.exclamationmark")
                    } else { ProgressView().controlSize(.small) }
                }.clipped()
                .overlay(alignment: .topTrailing) {
                    if !studio.ready && studio.image != nil { ProgressView().controlSize(.small).padding(10) }
                }
            }
            Divider()
            playback.padding(.horizontal, 16).frame(height: 44)
            if !enlarged {
                Divider()
                if demo {
                    HStack(spacing: 12) {
                        Image(systemName: "photo.badge.plus").font(.title2).foregroundStyle(.secondary)
                        Text("当前为示例，拖入照片开始创作").foregroundStyle(.secondary)
                        Button("添加照片…") { studio.choosePhotos(library: library) }.buttonStyle(.borderedProminent)
                    }.frame(height: 80)
                } else { strip }
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .task(id: studio.project) { await studio.refresh() }
        .task(id: studio.playing ? nil : studio.time) { await studio.play() }
        .sheet(item: $editingPhoto) { photo in
            let index = photos.firstIndex(of: photo)
            let rect = studio.layout?.inner.first { $0.index == index }?.rect ?? studio.layout?.tiles.first { $0.index == index }?.rect
            let aspect = rect.map { $0.width / $0.height } ?? studio.project.ratio
            PhotoAdjustment(photo: photo, asset: studio.thumbnails[photo.url], aspect: aspect, fit: studio.project.fit) { value in
                if let i = photos.firstIndex(where: { $0.id == photo.id }) { studio.project.photos[i] = value }
            }
        }
    }

    private func hit(_ point: CGPoint, _ size: CGSize) -> WallPhoto? {
        guard studio.ready, !studio.playing, studio.time == 1 else { return nil }
        let ref = studio.project.dimensions(longEdge: 1200)
        let local = CGPoint(x: point.x / size.width * ref.width, y: (1 - point.y / size.height) * ref.height)
        guard let i = studio.layout?.hit(local)?.index, photos.indices.contains(i) else { return nil }
        return photos[i]
    }

    private var playback: some View {
        HStack(spacing: 12) {
            Button(studio.playing ? "暂停" : "播放", systemImage: studio.playing ? "pause.fill" : "play.fill") { studio.playing.toggle() }
                .disabled(!studio.ready).help("预览动效（静音）")
            Slider(value: $studio.time, in: 0...1, onEditingChanged: { active in if active { studio.playing = false } }) {
                Text("预览进度")
            }.disabled(!studio.ready)
            Text("\((studio.time * Double(studio.project.seconds)).formatted(.number.precision(.fractionLength(1)))) / \(studio.project.seconds) 秒")
                .monospacedDigit().font(.callout).foregroundStyle(.secondary).fixedSize()
            Button("显示或隐藏照片栏", systemImage: enlarged ? "rectangle.compress.vertical" : "rectangle.expand.vertical") {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) { enlarged.toggle() }
            }.help("显示或隐藏照片栏")
        }.buttonStyle(.borderless).labelStyle(.iconOnly).labelsHidden()
    }

    private var strip: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 7) {
                    ForEach(photos) { item in
                        Button {
                            studio.selection = item.url
                            if studio.project.kind == .postcard { studio.promote(item.url) }
                        } label: {
                            Rectangle().fill(.quaternary).frame(width: 62, height: 58)
                                .overlay {
                                    if let asset = studio.thumbnails[item.url] {
                                        Image(decorative: asset.image, scale: 1).resizable().scaledToFill()
                                    } else { Image(systemName: "photo") }
                                }.clipShape(.rect(cornerRadius: 7))
                                .overlay(alignment: .topTrailing) {
                                    if item.locked { Image(systemName: "lock.fill").padding(4).background(.regularMaterial, in: Circle()).padding(3) }
                                }
                                .overlay {
                                    if item.url == studio.selection || studio.project.kind == .postcard && item.id == photos.first?.id {
                                        RoundedRectangle(cornerRadius: 7).stroke(Color.accentColor, lineWidth: 3)
                                    }
                                }
                        }
                        .buttonStyle(.plain).accessibilityLabel(item.url.lastPathComponent)
                        .help("\(item.url.lastPathComponent) · 拖动交换，右键编辑")
                        .draggable(item.url.absoluteString)
                        .dropDestination(for: String.self) { values, _ in
                            if let value = values.first, let other = URL(string: value) { studio.exchange(other, item.url) }
                        }
                        .contextMenu {
                            Button("调整画面…") { editingPhoto = item }
                            Button("设为主图") {
                                studio.promote(item.url)
                                studio.project.grid = .feature
                            }.disabled(item.locked || photos.first?.locked == true)
                            Button(item.locked ? "解锁位置" : "锁定位置") {
                                if let i = photos.firstIndex(of: item) { studio.project.photos[i].locked.toggle() }
                            }
                            if studio.project.kind == .year && studio.project.layout == .dual {
                                Menu("照片区域") {
                                    ForEach(WallPhoto.Zone.allCases, id: \.self) { zone in
                                        Button {
                                            if let i = photos.firstIndex(of: item) { studio.project.photos[i].zone = zone }
                                        } label: {
                                            if item.zone == zone { Label(zone.rawValue, systemImage: "checkmark") }
                                            else { Text(zone.rawValue) }
                                        }
                                    }
                                }
                            }
                            Button("替换…") { studio.choosePhotos(library: library, replacing: item.url) }
                            Button("从作品移除", role: .destructive) { studio.project.photos.removeAll { $0.id == item.id } }
                                .foregroundStyle(.red)
                        }
                    }
                }.padding(.horizontal, 16)
            }
            .onChange(of: studio.selection) { if let id = studio.selection { reader.scrollTo(id) } }
        }.frame(height: 82)
    }
}

private struct PhotoAdjustment: View {
    @ViewState var photo: WallPhoto
    let asset: StudioAsset?
    let aspect: Double
    let fit: Bool
    let apply: (WallPhoto) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Text(photo.url.lastPathComponent).font(.headline).lineLimit(1)
            if let asset {
                GeometryReader { proxy in
                    let w = proxy.size.width, h = proxy.size.height
                    let width = (fit ? min(w, h * asset.ratio) : max(w, h * asset.ratio)) * photo.zoom
                    let height = width / asset.ratio
                    Image(decorative: asset.image, scale: 1).resizable().frame(width: width, height: height)
                        .position(x: w/2 + photo.x * abs(width - w)/2, y: h/2 + photo.y * abs(height - h)/2)
                }.aspectRatio(aspect, contentMode: .fit).background(.quaternary).clipped().frame(height: 250)
            }
            Slider(value: $photo.zoom, in: 1...5) { Text("缩放") }
            Slider(value: $photo.x, in: -1...1) { Text("水平") }
            Slider(value: $photo.y, in: -1...1) { Text("垂直") }
            HStack {
                Button("复位") { photo.zoom = 1; photo.x = 0; photo.y = 0 }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("完成") { apply(photo); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 450)
    }
}
