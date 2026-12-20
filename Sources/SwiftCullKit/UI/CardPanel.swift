import SwiftUI

struct CardPanel: View {
    @Bindable var card: CardTransfer
    let cache: PreviewCache
    @Environment(\.dismiss) private var dismiss
    @ViewState private var showHistory = false
    @ViewState private var showPreview = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Label("拷卡", systemImage: "sdcard").font(.title2.bold())
                Spacer(minLength: 12)
                sourceMenu
                Button("关闭", systemImage: "xmark.circle.fill") { dismiss() }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
            }
            Divider()
            FilterPanel(filter: $card.filter, cameras: card.cameras, lenses: card.lenses, days: card.days,
                        readingRatings: card.progress != nil).disabled(card.progress != nil)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(card.matchCount) 张").font(.headline)
                Text(card.bytes.formatted(.byteCount(style: .file)))
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("网格预览", systemImage: "square.grid.3x3") { showPreview = true }
                    .disabled(card.matchCount == 0)
            }
            CardMatchStrip(card: card, cache: cache)
                .frame(height: 78)
            VStack(alignment: .leading, spacing: 8) {
                Toggle("仅选择未导入的新照片", isOn: $card.onlyNew)
                    .toggleStyle(.switch)
                    .disabled(card.copying)
                    .help("按拍摄时间、原始文件名和大小跳过已拷贝过的文件")
                if card.onlyNew && card.skippedCopied > 0 {
                    Text("已自动跳过 \(card.skippedCopied) 张已导入照片")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Toggle("拷贝时按规则重命名", isOn: renameEnabled)
                    .toggleStyle(.switch)
                if card.naming.enabled {
                    SettingsRow(label: "命名规则") {
                        TextField("输入命名规则", text: namingPattern)
                            .textFieldStyle(.roundedBorder)
                            .help("可用变量：{YYYY} {MM} {DD} {HH} {mm} {ss} {相机型号} {镜头} {4位序号} {原文件名}")
                    }
                    Text("可用变量：{YYYY} {MM} {DD} {相机型号} {镜头} {4位序号}")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let example = card.namingExample {
                        Text("示例：\(example)")
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                            .help(example)
                    }
                }
                Divider()
                Toggle("增量导入：跳过目标中已存在的相同文件", isOn: $card.incremental)
                Toggle("校验源文件与目标文件 SHA-256", isOn: $card.verifyHash)
                if card.canEject {
                    Toggle("导入完成后安全推出存储卡", isOn: $card.ejectAfterCopy)
                }
                if let notice = card.duplicateNotice {
                    Label(notice, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .disabled(card.copying || card.progress != nil)
            if let job = card.progress {
                ActivityJobRow(activity: card.activity, kind: .card, job: job)
            }
            if let result = card.result {
                Text(result).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(5).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if card.copying {
                    Button("在后台继续") { dismiss() }.keyboardShortcut(.cancelAction)
                } else {
                    Button("拷卡记录", systemImage: "clock.arrow.circlepath") { showHistory = true }
                    if card.canRetry {
                        Button("重试失败项（\(card.retryCount)）", systemImage: "arrow.clockwise", action: card.retryFailed)
                    }
                    Spacer()
                    Button(card.result == nil ? "取消" : "完成") {
                        if card.result == nil { card.stop() }
                        dismiss()
                    }.keyboardShortcut(.cancelAction)
                }
                if !card.copying {
                    Button("选择位置并拷贝…", action: card.chooseDestination)
                        .buttonStyle(.borderedProminent).disabled(card.matchCount == 0 || card.progress != nil)
                }
            }
        }.padding(18).frame(width: 640)
        .sheet(isPresented: $showPreview) { CardPreview(card: card, cache: cache) }
        .sheet(isPresented: $showHistory) { CardHistoryView(records: card.history) }
        .background(Color(nsColor: .windowBackgroundColor))
        .task { await card.refreshDevices() }
        .onChange(of: card.copying) { _, copying in if copying { dismiss() } }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            Task { await card.refreshDevices() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            Task { await card.refreshDevices() }
        }
    }

    private var renameEnabled: Binding<Bool> {
        Binding(get: { card.naming.enabled }, set: { card.naming.enabled = $0 })
    }

    private var namingPattern: Binding<String> {
        Binding(get: { card.naming.pattern }, set: { card.naming.pattern = $0 })
    }

    private var sourceMenu: some View {
        Menu {
            ForEach(card.devices) { device in
                Button {
                    card.scan(device)
                } label: {
                    Label(device.name, systemImage: device.kind == .camera ? "camera" : "externaldrive")
                }
            }
            if !card.devices.isEmpty { Divider() }
            Button("其他文件夹…", action: chooseFolder)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: card.source == nil && !card.isCamera ? "folder"
                      : (card.isCamera ? "camera" : "externaldrive"))
                Text(card.sourceLabel).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: 260, alignment: .trailing)
        }
        .fixedSize()
        .disabled(card.copying)
        .help(card.sourceHelp)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        FolderPanelMemory.configure(panel)
        if panel.runModal() == .OK, let url = panel.url {
            FolderPanelMemory.remember(url)
            card.scan(url)
        }
    }
}

private struct CardMatchStrip: View {
    let card: CardTransfer
    let cache: PreviewCache

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 6) {
                if card.isCamera {
                    ForEach(card.cameraMatches) { entry in
                        CardCameraThumbnail(card: card, entry: entry)
                    }
                } else {
                    ForEach(card.matches) { photo in
                        CardLocalThumbnail(photo: photo, cache: cache)
                    }
                }
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 5)
            .background {
                PhotoWheel(strip: true) { _, _ in false }
            }
        }
        .overlay {
            if card.matchCount == 0 {
                Text(card.progress != nil ? "正在读取照片…"
                     : (card.onlyNew && card.skippedCopied > 0 ? "没有未导入的新照片" : "没有符合条件的照片"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.primary.opacity(0.07), lineWidth: 0.5)
        }
    }
}

private struct CardLocalThumbnail: View {
    let photo: Photo
    let cache: PreviewCache
    @ViewState private var image: CGImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.07))
            if let image {
                OrientedPhoto(image: image, transform: PhotoTransform()).padding(2)
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }
        .frame(width: 68, height: 68)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
        }
        .help(photo.name)
        .task(id: photo.id) {
            let result = await cache.thumbnail(photo.id)
            guard !Task.isCancelled else { return }
            image = result
        }
    }
}

struct CardCameraThumbnail: View {
    var side: CGFloat = 68
    let card: CardTransfer
    let entry: CameraSession.Entry
    @ViewState private var image: CGImage?
    @ViewState private var attempted = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.07))
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit().padding(2)
            } else if attempted {
                Image(systemName: "photo").foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .help(entry.name)
        .task(id: entry.id) {
            let result = await card.cameraThumbnail(for: entry)
            guard !Task.isCancelled else { return }
            image = result
            attempted = true
        }
    }
}
