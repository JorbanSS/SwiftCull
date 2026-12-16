import SwiftUI

struct Thumbnail: View {
    let photo: Photo
    let selected: Bool
    let cache: PreviewCache
    let height: Double
    let index: Int
    let selecting: Bool
    let marked: Bool
    let rating: Int
    let action: () -> Void
    @ViewState private var thumbnail: CGImage?

    private var blurScale: CGFloat {
        CGFloat(max(2.2, 1 + 80 / height))
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                Color.secondary.opacity(0.12)
                if let thumbnail {
                    Image(decorative: thumbnail, scale: 1).resizable().scaledToFill()
                        .scaleEffect(blurScale).blur(radius: 10)
                    Image(decorative: thumbnail, scale: 1).resizable().scaledToFit()
                } else {
                    Image(systemName: "photo").foregroundStyle(.secondary)
                }
            }.frame(width: height, height: height)
            .clipShape(.rect(cornerRadius: 6))
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 6).fill(Color(white: 0.56).opacity(0.3))
                }
            }
            .overlay(alignment: .topLeading) {
                Text("\(index + 1)").font(.caption.weight(.bold)).monospacedDigit().foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.9), radius: 2, x: 0, y: 1)
                    .shadow(color: .black.opacity(0.45), radius: 5, x: 0, y: 2)
                    .padding(5)
            }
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
        }
        .buttonStyle(.plain)
        .accessibilityLabel("第 \(index + 1) 张，\(photo.name)，\(rating) 星")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help("按住 ⌘ 多选，按住 ⇧ 连选。右键在访达中显示。")
        .task(id: photo.id) { thumbnail = await cache.thumbnail(photo.id) }
    }
}
