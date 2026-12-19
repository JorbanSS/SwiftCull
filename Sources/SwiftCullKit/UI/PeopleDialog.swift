import SwiftUI

struct PeopleDialog: View {
    let library: Library
    let prompt: PeopleLibrary.Prompt
    @Environment(\.dismiss) private var dismiss
    @ViewState private var name = ""
    @ViewState private var target: UUID?
    private var people: PeopleLibrary { library.people }
    private var snapshot: PeopleSnapshot { people.snapshot }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch prompt {
            case .name(let id):
                if let subject = snapshot.subjects[id] {
                    Label("为\(subject.kind.rawValue)命名", systemImage: subject.kind.symbol).font(.headline)
                    TextField("名字", text: $name).onAppear { name = subject.name }
                    actions("保存") { people.edit(.rename(id, name), in: library) }
                } else { unavailable }
            case .merge(let id):
                if let subject = snapshot.subjects[id] {
                    HStack {
                        PortraitImage(face: subject.cover, cache: library.cache, kind: subject.kind, size: 54)
                        Text("将“\(subject.title)”合并到…").font(.headline)
                    }
                    List(selection: $target) {
                        ForEach(snapshot.visible) { candidate in
                            if candidate.id != id && candidate.kind == subject.kind {
                                HStack {
                                    PortraitImage(face: candidate.cover, cache: library.cache, kind: candidate.kind, size: 44)
                                    Text(candidate.title)
                                    Spacer()
                                    Text("\(snapshot.albums[.individual(candidate.id)]?.count ?? 0) 张").foregroundStyle(.secondary)
                                }.tag(candidate.id)
                            }
                        }
                    }.frame(height: 210)
                    Text("合并后将保留目标相册的名字，无法撤销。").foregroundStyle(.secondary)
                    actions("合并相册", disabled: target == nil) {
                        if let target { people.edit(.merge(id, into: target), in: library) }
                    }
                } else { unavailable }
            case .blocked:
                Text("已屏蔽").font(.headline)
                List(snapshot.hidden) { subject in
                    HStack {
                        PortraitImage(face: subject.cover, cache: library.cache, kind: subject.kind, size: 44)
                        Text(subject.title)
                        Spacer()
                        Button("取消屏蔽") { people.edit(.hide(subject.id, false), in: library) }
                            .disabled(people.state == .saving)
                    }
                }
                .frame(height: 225)
                .overlay { if snapshot.hidden.isEmpty { Text("没有已屏蔽的人物或宠物").foregroundStyle(.secondary) } }
                close
            case .clear:
                Text("移除识别模型并清除数据？").font(.headline)
                Text("将删除本机的 SFace 模型、识别结果、名字、合并和屏蔽记录。此操作无法撤销。原片和已有备份会保留。")
                HStack {
                    Spacer()
                    Button("取消", role: .cancel) { dismiss() }
                    Button("移除并清除", role: .destructive) { people.clear(library); dismiss() }
                }
            }
        }
        .padding(20)
        .frame(width: 390)
    }

    private var unavailable: some View {
        Group {
            Text("相册已更新，请重新选择。")
            close
        }
    }

    private var close: some View {
        HStack {
            Spacer()
            Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
        }
    }

    private func actions(_ title: String, disabled: Bool = false, perform: @escaping () -> Void) -> some View {
        HStack {
            Spacer()
            Button("取消", role: .cancel) { dismiss() }
            Button(title) { perform(); dismiss() }
                .keyboardShortcut(.defaultAction)
                .disabled(disabled || people.state == .saving)
        }
    }
}

struct PortraitStrip: View {
    let library: Library
    let photo: Photo
    let image: CGImage
    @ViewState private var detections: [PeopleSnapshot.Face] = []
    private var people: PeopleLibrary { library.people }

    var body: some View {
        let faces = people.installed ? people.snapshot.faces[photo.id] ?? [] : detections
        Group {
            if !faces.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 5) {
                        ForEach(faces) { face in
                            if let subject = people.snapshot.subjects[face.id] {
                                Button { library.browsePeople(.individual(subject.id)) } label: {
                                    avatar(face, kind: subject.kind)
                                }
                                .buttonStyle(.plain)
                                .contextMenu { SubjectActions(library: library, subject: subject, photo: photo) }
                                .accessibilityLabel(subject.title)
                                .help(subject.title)
                            } else {
                                Button { library.browsePeople() } label: { avatar(face, kind: .person) }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("打开人物与宠物")
                                    .help("打开人物与宠物")
                            }
                        }
                    }
                    .padding(5)
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .frame(maxWidth: CGFloat(faces.count * 43 + 5), maxHeight: 48)
                .background(.regularMaterial, in: .capsule)
                .clipShape(.capsule)
            }
        }
        .task(id: people.installed) {
            guard !people.installed else { return }
            do {
                try await Task.sleep(for: .milliseconds(220))
                let boxes = try await BackgroundTask.run { try PortraitDetector.previewFaces(image) }
                try Task.checkCancellation()
                detections = boxes.map { .init(id: UUID(), photo: photo, rect: $0) }
            } catch { detections = [] }
        }
    }

    private func avatar(_ face: PeopleSnapshot.Face, kind: Portrait.Kind) -> some View {
        PortraitImage(face: face, cache: library.cache, kind: kind, size: 38, source: image)
    }
}
