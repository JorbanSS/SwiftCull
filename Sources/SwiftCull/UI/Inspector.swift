import SwiftUI

struct Inspector: View {
    let library: Library
    let photo: Photo
    let preview: Preview?
    @AppStorage("expandExif") private var expanded = false
    @ViewState private var editTags = false
    @ViewState private var draft = ""

    private var tags: [String] { library.workspace.keywords?[photo.id.path] ?? [] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HistogramView(histogram: preview?.histogram)
                if let info = preview?.info {
                    CaptureCard(info: info, format: photo.format, size: library.storage.sizes[photo.id])
                    if let lat = info.latitude, let lon = info.longitude {
                        LocationCard(latitude: lat, longitude: lon, image: preview?.image).id(photo.id)
                    }
                    if !library.inBin { keywordButton }
                    DisclosureGroup("更多拍摄信息", isExpanded: $expanded) {
                        VStack(spacing: 10) {
                            ForEach(info.details.keys.sorted(), id: \.self) { key in
                                LabeledContent(key, value: info.details[key] ?? "")
                            }
                            if !info.details.isEmpty { Divider() }
                            Text("ISO 表示感光度。焦距越长，取景范围通常越窄。EV 表示曝光补偿，正值提亮，负值压暗。光圈值越小，进光量越大。快门时间越短，越容易拍清运动中的物体。")
                                .font(.callout).foregroundStyle(.secondary).lineSpacing(3)
                        }.padding(.top, 10).textSelection(.enabled)
                    }
                    .padding(13).background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 14))
                } else if preview != nil {
                    Text("无法读取拍摄信息").foregroundStyle(.secondary)
                }
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var keywordButton: some View {
        Button {
            draft = tags.joined(separator: "，")
            editTags = true
        } label: {
            HStack {
                Text(tags.isEmpty ? "添加关键词" : tags.joined(separator: " · "))
                    .multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: tags.isEmpty ? "plus" : "pencil")
            }
            .foregroundStyle(.tint).padding(14)
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 14))
            .contentShape(.rect)
        }.buttonStyle(.plain)
        .sheet(isPresented: $editTags) {
            VStack(alignment: .leading, spacing: 14) {
                Text("照片关键词").font(.headline)
                TextField("用逗号分隔关键词", text: $draft)
                Text("关键词保存在 SwiftCull 图库中。").foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("取消") { editTags = false }.keyboardShortcut(.cancelAction)
                    Button("保存") {
                        var seen = Set<String>()
                        let values = draft.split(whereSeparator: { $0 == "," || $0 == "，" })
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty && seen.insert($0).inserted }
                        library.setKeywords(values, for: photo)
                        editTags = false
                    }.keyboardShortcut(.defaultAction)
                }
            }.frame(width: 324).padding(20)
        }
    }
}
