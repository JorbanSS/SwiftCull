import SwiftUI

struct PeopleView: View {
    let library: Library
    private var people: PeopleLibrary { library.people }
    private var snapshot: PeopleSnapshot { people.snapshot }
    private let columns = [GridItem(.adaptive(minimum: 112, maximum: 158), spacing: 18)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if !people.installed {
                    setup
                } else {
                    if let error = people.error {
                        Label(error, systemImage: "exclamationmark.triangle")
                        Button("重试") { people.scan(library) }
                    } else if people.paused {
                        Button("继续识别") { people.scan(library) }
                    } else if people.visibleSubjects.isEmpty && people.visibleGroups.isEmpty && snapshot.groups.isEmpty {
                        if let job = library.activity.progress(for: .people) {
                            ActivityJobRow(activity: library.activity, kind: .people, job: job)
                                .frame(maxWidth: 390)
                                .frame(maxWidth: .infinity)
                        } else {
                            ContentUnavailableView("没有可显示的相册", systemImage: "person.2",
                                description: Text(emptyDescription))
                        }
                    }
                    if people.visibleSubjects.isEmpty && !snapshot.visible.isEmpty && !snapshot.groups.isEmpty {
                        Text("暂无达到 \(people.albumThresholds.individual) 张照片的人物与宠物相册。")
                            .foregroundStyle(.secondary)
                    }
                    if !people.visibleSubjects.isEmpty {
                        LazyVGrid(columns: columns, spacing: 22) {
                            ForEach(people.visibleSubjects) { subject in
                                let album = PeopleAlbum.individual(subject.id)
                                Button { library.browsePeople(album) } label: {
                                    VStack(spacing: 6) {
                                        PortraitImage(face: subject.cover, cache: library.cache, kind: subject.kind, size: 98)
                                        caption(album)
                                    }
                                    .contentShape(.rect)
                                }
                                .buttonStyle(.plain)
                                .contextMenu { SubjectActions(library: library, subject: subject) }
                            }
                        }
                    }
                    if !snapshot.groups.isEmpty { groups }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
    }

    private var emptyDescription: String {
        if !snapshot.visible.isEmpty { return "可在设置 → AI 中降低人物与宠物相册的最少照片数。" }
        if !snapshot.hidden.isEmpty { return "可在“已屏蔽”中恢复相册。" }
        return "添加有人物、猫或狗的照片后会自动识别。"
    }

    private var setup: some View {
        VStack(spacing: 14) {
            Image(systemName: "person.2.fill").font(.largeTitle).foregroundStyle(.secondary)
            Text("自动整理人物、猫狗和合照").font(.title2.bold())
            Text("下载 SFace 后，在这台 Mac 上识别全图库的人脸。猫狗由系统检测并按外观分组，可能需要手动合并。照片不会上传。")
                .foregroundStyle(.secondary)
            if library.includeICloudPhotos {
                Text("识别 iCloud 照片时，系统可能会下载预览图。").foregroundStyle(.secondary)
            }
            if let job = library.activity.progress(for: .people) {
                ActivityJobRow(activity: library.activity, kind: .people, job: job)
            } else {
                if let error = people.error { Text(error).foregroundStyle(.secondary) }
                Button("下载并识别（18 MB）") { people.download(library) }.buttonStyle(.borderedProminent)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 390)
        .padding(.vertical, 32)
        .frame(maxWidth: .infinity)
    }

    private func caption(_ album: PeopleAlbum) -> some View {
        VStack(spacing: 2) {
            Text(snapshot.title(album)).font(.headline).lineLimit(1)
            Text("\(snapshot.albums[album]?.count ?? 0) 张").font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private var groups: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("合照").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("查看全部") { library.browsePeople(.together([])) }
            }
            if people.visibleGroups.isEmpty {
                Text("暂无达到 \(people.albumThresholds.group) 张照片的合照组合。")
                    .foregroundStyle(.secondary)
            }
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(people.visibleGroups, id: \.self) { album in
                    if let photo = snapshot.albums[album]?.first {
                        Button { library.browsePeople(album) } label: {
                            VStack(spacing: 6) {
                                GroupCover(photo: photo, cache: library.cache)
                                caption(album)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

private struct GroupCover: View {
    let photo: Photo
    let cache: PreviewCache
    @ViewState private var image: CGImage?

    var body: some View {
        Color.secondary.opacity(0.1).aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() }
            }
            .clipShape(.rect(cornerRadius: 12))
            .task(id: photo.id) {
                image = nil
                let result = await cache.thumbnail(photo.id)
                if !Task.isCancelled { image = result }
            }
    }
}

struct PortraitImage: View {
    let face: PeopleSnapshot.Face
    let cache: PreviewCache
    let kind: Portrait.Kind
    let size: CGFloat
    var source: CGImage?
    @ViewState private var image: CGImage?

    var body: some View {
        Circle().fill(.quaternary)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else { Image(systemName: kind.symbol).foregroundStyle(.secondary) }
            }
            .frame(width: size, height: size)
            .clipShape(.circle)
            .accessibilityHidden(true)
            .task(id: face.photo.id) {
                image = nil
                let photo = face.photo, rect = face.rect
                if let original = source ?? cache.cached(photo.id)?.image {
                    image = await BackgroundTask.perform { Portrait.crop(rect, in: original) }
                    return
                }
                guard let thumbnail = await cache.thumbnail(photo.id), !Task.isCancelled else { return }
                image = await BackgroundTask.perform { Portrait.crop(rect, in: thumbnail) }
                guard !Task.isCancelled, !photo.isPhotoLibraryAsset,
                      CGFloat(image?.width ?? 0) < size * 1.5 else { return }
                let edge = Int(min(1536, 2 * size / max(0.01, min(rect.width, rect.height))))
                let sharper = await BackgroundTask.perform {
                    Portrait.localImage(photo, edge: edge).flatMap { Portrait.crop(rect, in: $0) }
                }
                if let sharper, !Task.isCancelled { image = sharper }
            }
    }
}

struct PeopleToolbarMenu: View {
    let library: Library
    private var people: PeopleLibrary { library.people }

    var body: some View {
        Menu("管理人物与宠物", systemImage: "ellipsis.circle") {
            if case .people(.individual(let id)) = library.currentSource, let subject = people.snapshot.subjects[id] {
                SubjectActions(library: library, subject: subject)
                Divider()
            }
            if people.snapshot.albums[.together([])] != nil {
                Button("全部合照", systemImage: "person.3") { library.browsePeople(.together([])) }
            }
            if people.state == .scanning {
                Button("停止识别", systemImage: "stop.circle") { people.cancel(library) }
                    .disabled(people.paused)
            } else {
                Button(people.paused ? "继续识别" : "识别新照片", systemImage: "arrow.clockwise") { people.scan(library) }
                    .disabled(people.state != .idle)
            }
            Button("已屏蔽…", systemImage: "eye.slash") { people.prompt = .blocked }
                .disabled(people.snapshot.hidden.isEmpty)
            Divider()
            Button("移除模型并清除识别数据…", role: .destructive) { people.prompt = .clear }
                .disabled(people.state != .idle && people.state != .scanning)
        }
        .help("管理人物与宠物")
    }
}

struct SubjectActions: View {
    let library: Library
    let subject: PeopleSnapshot.Subject
    var photo: Photo?
    private var people: PeopleLibrary { library.people }

    var body: some View {
        if let photo {
            Button("查看相册", systemImage: "person.crop.circle") { library.browsePeople(.individual(subject.id)) }
            Button("从此相册移除这张照片", systemImage: "minus.circle") {
                people.edit(.remove(subject.id, photo: photo.id), in: library)
            }
            Divider()
        }
        Button(subject.name.isEmpty ? "添加名字…" : "重新命名…", systemImage: "pencil") { people.prompt = .name(subject.id) }
        Button("合并相册…", systemImage: "rectangle.stack.badge.plus") { people.prompt = .merge(subject.id) }
            .disabled(!people.snapshot.visible.contains { $0.id != subject.id && $0.kind == subject.kind })
        Button(subject.kind == .person ? "屏蔽此人" : "屏蔽这只宠物", systemImage: "eye.slash") {
            people.edit(.hide(subject.id, true), in: library)
        }
    }
}
