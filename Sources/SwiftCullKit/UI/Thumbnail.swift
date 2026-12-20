import Foundation
import SwiftUI

struct Thumbnail: View {
    let photo: Photo
    let transform: PhotoTransform
    let selected: Bool
    let cache: PreviewCache
    let index: Int
    let selecting: Bool
    let marked: Bool
    let rating: Int
    var grid = false
    var burstCount: Int = 0
    var burstExpanded = false
    var onToggleBurst: (() -> Void)? = nil
    var colorLabel: PhotoColorLabel? = nil
    var flag: PhotoFlag? = nil
    var similarity: Float? = nil
    let action: () -> Void
    @ViewState private var thumbnail: CGImage?

    private var highlighted: Bool { selected || marked }

    private var background: Color {
        if let colorLabel {
            return colorLabel.background(selected: highlighted, grid: grid)
        }
        if !grid {
            return highlighted
                ? Color(.sRGB, red: 202/255, green: 203/255, blue: 203/255)
                : Color(.sRGB, red: 157/255, green: 156/255, blue: 157/255)
        }
        return selected || marked
            ? Color(.sRGB, red: 202/255, green: 202/255, blue: 203/255)
            : Color(.sRGB, red: 146/255, green: 146/255, blue: 145/255)
    }

    func label(image thumbnail: CGImage?) -> some View {
        background.aspectRatio(1, contentMode: .fit)
            .overlay {
                if let thumbnail {
                    OrientedPhoto(image: thumbnail, transform: transform).padding(4)
                } else {
                    Image(systemName: "photo").foregroundStyle(.secondary)
                }
            }
            .accessibilityHidden(true)
            .overlay {
                GeometryReader { bounds in
                    topRow(image: thumbnail, stackIcons: selecting && bounds.size.width < 76)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if similarity != nil || rating > 0 || flag != nil {
                    HStack(spacing: 4) {
                        if let similarity {
                            Text(String(format: "%.2f", similarity))
                                .font(.caption2.weight(.semibold)).monospacedDigit().foregroundStyle(.white)
                                .padding(.horizontal, 5).padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.9), in: .capsule)
                                .help("余弦相似度 \(similarity)")
                                .accessibilityLabel("相似度 \(String(format: "%.2f", similarity))")
                        }
                        if let flag, flag != .unflagged {
                            Image(systemName: flag == .picked ? "flag.fill" : "flag.slash.fill")
                                .font(.caption2.bold())
                                .foregroundStyle(flag == .picked ? Color.green : Color.red)
                                .opacity(grid || highlighted ? 1 : 157.0 / 203.0)
                                .padding(3)
                                .background(.black.opacity(0.72), in: .circle)
                                .accessibilityLabel(flag.title)
                        }
                        if rating > 0 {
                            Text("\(rating) ★").font(.caption2.bold()).foregroundStyle(.white)
                                .padding(.horizontal, 5).padding(.vertical, 2)
                                .background(.black.opacity(0.78), in: .capsule)
                        }
                    }.padding(4).accessibilityHidden(true)
                }
            }
            .contentShape(.rect)
    }

    private func topRow(image: CGImage?, stackIcons: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Text("\(index + 1)").font(.caption.weight(.bold)).monospacedDigit().foregroundStyle(.white)
                .shadow(color: .black.opacity(0.9), radius: 2, x: 0, y: 1)
                .shadow(color: .black.opacity(0.45), radius: 5, x: 0, y: 2)
                .lineLimit(1).minimumScaleFactor(0.7)
                .accessibilityLabel(accessibilityText)
            Spacer(minLength: 0)
            ZStack(alignment: .topTrailing) {
                if let image {
                    QualityHint(photo: photo, image: image, transform: transform, cache: cache,
                                thumbnail: true)
                        .padding(.trailing, selecting && !stackIcons ? 20 : 0)
                        .padding(.top, stackIcons ? 16 : 0)
                }
                if selecting {
                    Image(systemName: marked ? "checkmark.circle.fill" : "circle")
                        .font(stackIcons ? .body : .title3).symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color(nsColor: .systemBlue))
                        .background(.black.opacity(0.45), in: .circle)
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(stackIcons ? 2 : 4)
    }

    private var burstBadge: some View {
        HStack(spacing: 2) {
            Image(systemName: "photo.stack")
            Text("\(burstCount)").monospacedDigit()
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 5).padding(.vertical, 2)
        .background(.black.opacity(0.72), in: .capsule)
        .padding(4)
        .accessibilityLabel(burstExpanded ? "折叠照片组，共 \(burstCount) 张" : "展开照片组，共 \(burstCount) 张")
    }

    private var accessibilityText: String {
        var parts = ["第 \(index + 1) 张", photo.name, "\(rating) 星"]
        if let similarity { parts.append("相似度 \(String(format: "%.2f", similarity))") }
        if let flag, flag != .unflagged { parts.append(flag.title) }
        if let colorLabel { parts.append("\(colorLabel.title)标签") }
        if burstCount > 1 { parts.append("连拍 \(burstCount) 张") }
        return parts.joined(separator: "，")
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Button(action: action) { label(image: thumbnail) }
                .buttonStyle(.plain)
                .focusable(false)
                .accessibilityAddTraits((selecting ? marked : selected) ? .isSelected : [])
            if burstCount > 1 {
                if let onToggleBurst {
                    Button(action: onToggleBurst) { burstBadge }
                        .buttonStyle(.plain)
                        .help(burstExpanded ? "折叠这组照片" : "展开查看全部 \(burstCount) 张照片")
                } else {
                    burstBadge
                }
            }
        }
        .task(id: photo.id) {
            thumbnail = nil
            let image = await cache.thumbnail(photo.id)
            guard !Task.isCancelled else { return }
            thumbnail = image
        }
    }
}
