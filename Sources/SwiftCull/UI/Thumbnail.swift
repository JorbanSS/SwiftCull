import SwiftUI

struct Thumbnail: View {
    let photo: Photo
    let selected: Bool
    let cache: PreviewCache
    let height: Double
    let selecting: Bool
    let marked: Bool
    let rating: Int
    let action: () -> Void
    @ViewState private var thumbnail: CGImage?

    var body: some View {
        Button(action: action) {
            ZStack {
                Color.secondary.opacity(0.12)
                if let thumbnail {
                    Image(decorative: thumbnail, scale: 1).resizable().scaledToFill()
                } else {
                    Image(systemName: "photo").foregroundStyle(.secondary)
                }
            }.frame(width: (height * 1.4).rounded(), height: height)
            .clipShape(.rect(cornerRadius: 6))
            .overlay(alignment: .bottomLeading) {
                if rating > 0 {
                    Text("\(rating) ★").font(.caption2.bold()).foregroundStyle(.white)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(.black.opacity(0.78), in: .capsule).padding(4)
                }
            }
            .overlay(alignment: .topTrailing) {
                if selecting {
                    Image(systemName: marked ? "checkmark.circle.fill" : "circle")
                        .font(.title3).symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.accentColor)
                        .background(.black.opacity(0.45), in: .circle).padding(4)
                }
            }
            .padding(3)
            .overlay { if selected { RoundedRectangle(cornerRadius: 9).strokeBorder(Color.accentColor, lineWidth: 2.5) } }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(photo.name)，\(rating) 星")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help("按住 ⌘ 多选，按住 ⇧ 连选。右键在访达中显示。")
        .task(id: photo.id) { thumbnail = await cache.thumbnail(photo.id) }
    }
}
