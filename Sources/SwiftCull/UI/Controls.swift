import SwiftUI

struct Controls: View {
    let library: Library
    let photo: Photo
    private var stars: Int { library.pending[photo.id] ?? library.ratings[photo.id] ?? 0 }

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 8) {
                if library.inBin {
                    Text(photo.format).font(.caption.bold()).foregroundStyle(.secondary)
                } else if library.selecting {
                    Button("完成", action: library.endSelection)
                    Button("全选") { library.beginSelection(all: true) }
                    Text("已选 \(library.marked.count) 张").foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Button("选择", systemImage: "checkmark.circle") { library.beginSelection() }
                        .help("选择多张照片进行导出")
                }
            }.buttonStyle(.borderless).frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 0) {
                ForEach(1...5, id: \.self) { value in
                    Button {
                        library.rate(stars == value ? 0 : value)
                    } label: {
                        Image(systemName: stars >= value ? "star.fill" : "star")
                            .font(.title3).foregroundStyle(stars >= value ? Color.orange : Color.secondary)
                            .frame(width: 28, height: 32).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(value) 星")
                    .accessibilityValue("当前 \(stars) 星")
                    .help(stars == value ? "取消星级（0）" : "评为 \(value) 星")
                }
            }
            .disabled(!library.canRate)
            HStack(spacing: 16) {
                if library.inBin {
                    Button("恢复照片") { library.restore(photo) }.disabled(!library.canMove)
                }
                Button("上一张", systemImage: "chevron.left") { library.select(library.index - 1) }
                    .disabled(library.index == 0).help("上一张 ←")
                Button("下一张", systemImage: "chevron.right") { library.select(library.index + 1) }
                    .disabled(library.index + 1 >= library.items.count).help("下一张 →")
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }.padding(.horizontal, 20).frame(height: 50)
    }
}
