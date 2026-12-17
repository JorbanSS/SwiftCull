import Foundation
import SwiftUI

private struct CompareLayout {
    let columns: Int
    let rows: Int
    let spacing: CGFloat
    let cellWidth: CGFloat
    let cellHeight: CGFloat

    init(count: Int, size: CGSize) {
        spacing = 2
        let count = max(1, count)
        if count <= 2 {
            columns = count
        } else if count == 3 {
            columns = size.width >= 750 && size.width / max(1, size.height) > 1.15 ? 3 : 2
        } else {
            columns = 2
        }
        rows = Int(ceil(Double(count) / Double(columns)))
        cellWidth = max(1, (size.width - spacing * CGFloat(columns - 1)) / CGFloat(columns))
        cellHeight = max(1, (size.height - spacing * CGFloat(rows - 1)) / CGFloat(rows))
    }
}

private struct ComparePinch {
    let start: StageZoom
}

/// Temporary preview-page mode for comparing two to four photos with synchronized zoom/pan.
struct CompareStage: View {
    let library: Library
    let showOverlay: Bool
    @ViewState private var zoom = StageZoom()
    @ViewState private var dragStart: CGSize?
    @ViewState private var pinch: ComparePinch?
    @Environment(\.colorScheme) private var colorScheme

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var canvas: Color {
        colorScheme == .dark
            ? Color(red: 20/255, green: 20/255, blue: 22/255)
            : Color(red: 240/255, green: 240/255, blue: 242/255)
    }

    var body: some View {
        if let comparison = library.comparison {
            GeometryReader { proxy in
                let layout = CompareLayout(count: comparison.photos.count, size: proxy.size)
                let paneSize = CGSize(width: layout.cellWidth, height: layout.cellHeight)
                let center = CGPoint(x: proxy.size.width / 2, y: proxy.size.height / 2)
                ZStack {
                    canvas
                    VStack(spacing: layout.spacing) {
                        ForEach(0..<layout.rows, id: \.self) { row in
                            HStack(spacing: layout.spacing) {
                                ForEach(0..<layout.columns, id: \.self) { column in
                                    let index = row * layout.columns + column
                                    if comparison.photos.indices.contains(index) {
                                        let photo = comparison.photos[index]
                                        CompareCell(library: library, photo: photo, zoom: zoom,
                                                    pinned: comparison.pinned == photo.id,
                                                    kept: comparison.kept.contains(photo.id),
                                                    similarity: library.visualScores[photo.id],
                                                    showOverlay: showOverlay)
                                            .frame(width: layout.cellWidth, height: layout.cellHeight)
                                    } else {
                                        Color.clear
                                            .frame(width: layout.cellWidth, height: layout.cellHeight)
                                    }
                                }
                            }
                        }
                    }
                }
                .clipped()
                .contentShape(.rect)
                .onTapGesture(count: 2) { _ in
                    pinch = nil
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                        zoom.toggle(at: center, center: center)
                    }
                }
                .simultaneousGesture(
                    MagnifyGesture(minimumScaleDelta: 0.001)
                        .onChanged { value in
                            let session: ComparePinch
                            if let pinch {
                                session = pinch
                            } else {
                                let created = ComparePinch(start: zoom)
                                pinch = created
                                session = created
                            }
                            zoom.magnify(from: session.start, anchor: center, center: center,
                                         magnification: value.magnification)
                        }
                        .onEnded { _ in
                            pinch = nil
                            if !zoom.isZoomed { zoom.reset() }
                        }
                )
                .simultaneousGesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { drag in
                            let start = dragStart ?? zoom.offset
                            dragStart = start
                            zoom.pan(from: start, by: drag.translation, viewport: paneSize)
                        }
                        .onEnded { _ in dragStart = nil }
                )
                .background {
                    let viewport = paneSize
                    PhotoWheel { event, _ in
                        if event.modifierFlags.contains(.command) {
                            let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.008 : 0.12)
                            zoom.magnify(from: zoom, anchor: center, center: center, magnification: exp(delta))
                        } else if event.hasPreciseScrollingDeltas {
                            let delta = CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY)
                            zoom.pan(from: zoom.offset, by: delta, viewport: viewport)
                        } else {
                            return false
                        }
                        return true
                    }
                }
            }
            .padding(.bottom, 44)
            .overlay(alignment: .bottom) { compareBar(comparison).padding(.bottom, 5) }
            .onChange(of: comparison.source) { pinch = nil; dragStart = nil; zoom.reset() }
        }
    }

    private func compareBar(_ comparison: PhotoComparison) -> some View {
        let limit = min(4, comparison.pool.count)
        return HStack(spacing: 6) {
            HStack(spacing: 2) {
                ForEach(2...max(2, limit), id: \.self) { count in
                    if count <= limit {
                        Button("\(count) 张") { library.setComparisonCount(count) }
                            .font(.callout.weight(comparison.count == count ? .semibold : .regular))
                            .foregroundStyle(comparison.count == count ? Color.white : Color.primary)
                            .fixedSize().padding(.horizontal, 7).padding(.vertical, 4)
                            .background(comparison.count == count ? Color.accentColor : Color.clear,
                                        in: .capsule)
                            .help("同时对比 \(count) 张照片")
                    }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .help("同时对比 \(comparison.count) 张照片")
            }
            if library.comparisonCanAdvance {
                Divider().frame(height: 16)
                Button("上一张", systemImage: "chevron.left") { library.advanceComparison(by: -1) }
                    .labelStyle(.iconOnly)
                    .help("用上一张候选替换对比照片")
                Text(library.comparisonPositionText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 42)
                Button("下一张", systemImage: "chevron.right") { library.advanceComparison(by: 1) }
                    .labelStyle(.iconOnly)
                    .help("用下一张候选替换对比照片")
            }
            Divider().frame(height: 16)
            Button("退出对比", systemImage: "xmark.circle.fill") { library.exitComparison() }
                .labelStyle(.iconOnly)
                .help("退出多图对比，返回原视图")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(.regularMaterial, in: .capsule)
        .overlay(Capsule().stroke(.white.opacity(0.14), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
    }
}

private struct CompareCell: View {
    let library: Library
    let photo: Photo
    let zoom: StageZoom
    let pinned: Bool
    let kept: Bool
    let similarity: Float?
    let showOverlay: Bool
    @ViewState private var preview: Preview?
    @ViewState private var thumbnail: CGImage?
    @Environment(\.colorScheme) private var colorScheme

    private struct LoadKey: Equatable {
        let id: URL
        let revision: Int
    }

    private var rating: Int {
        library.pending[photo.id] ?? library.ratings[photo.id] ?? 0
    }

    private var canvas: Color {
        colorScheme == .dark
            ? Color(red: 26/255, green: 26/255, blue: 28/255)
            : Color(red: 228/255, green: 228/255, blue: 230/255)
    }

    var body: some View {
        GeometryReader { bounds in
            let image = preview?.image ?? thumbnail
            ZStack {
                canvas
                if let image {
                    OrientedPhoto(image: image, transform: library.transform(for: photo))
                        .reviewAssist(image: image, transform: library.transform(for: photo))
                        .scaleEffect(zoom.scale)
                        .offset(zoom.offset)
                        .accessibilityLabel(photo.name)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .clipped()
            .overlay(alignment: .topLeading) {
                if showOverlay {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 4) {
                            if pinned {
                                Label("基准", systemImage: "pin.fill")
                                    .font(.caption2.bold()).foregroundStyle(.white)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.9), in: .capsule)
                            }
                            if kept {
                                Label("已保留", systemImage: "checkmark.circle.fill")
                                    .font(.caption2.bold()).foregroundStyle(.white)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Color.green.opacity(0.88), in: .capsule)
                            }
                            if let similarity {
                                Text(String(format: "%.2f", similarity))
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(.black.opacity(0.68), in: .capsule)
                                    .help("余弦相似度 \(similarity)")
                            }
                        }
                        Text(photo.name)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1).truncationMode(.middle)
                            .shadow(color: .black.opacity(0.85), radius: 2, x: 0, y: 1)
                            .shadow(color: .black.opacity(0.45), radius: 6, y: 2)
                    }
                    .padding(8)
                    .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottom) {
                HStack(spacing: 7) {
                    if bounds.size.width < 210 {
                        Menu {
                            ForEach(0...5, id: \.self) { n in
                                Button(n == 0 ? "取消星级" : "\(n) 星") { library.rate(n, for: photo) }
                            }
                        } label: {
                            Label("\(rating)", systemImage: "star.fill")
                        }
                        .menuStyle(.borderlessButton).fixedSize().environment(\.colorScheme, .dark)
                        .disabled(!library.canRate(photo)).accessibilityLabel("评星")
                    } else {
                        HStack(spacing: 0) {
                            ForEach(1...5, id: \.self) { n in
                                Button {
                                    library.rate(rating == n ? 0 : n, for: photo)
                                } label: {
                                    Image(systemName: n <= rating ? "star.fill" : "star")
                                        .font(.caption)
                                        .foregroundStyle(n <= rating ? Color.orange : Color.white.opacity(0.85))
                                        .frame(width: 18, height: 22)
                                        .contentShape(.rect)
                                }
                                .buttonStyle(.plain)
                                .disabled(!library.canRate(photo))
                                .accessibilityLabel("\(n) 星")
                            }
                        }
                    }
                    Divider().frame(height: 16).overlay(.white.opacity(0.25))
                    Button {
                        library.toggleComparisonKeep(photo)
                    } label: {
                        Image(systemName: kept ? "checkmark.circle.fill" : "checkmark.circle")
                            .foregroundStyle(kept ? Color.green : Color.white)
                            .font(.callout)
                    }
                    .buttonStyle(.plain)
                    .help(kept ? "取消保留标记" : "保留这张照片")
                    .accessibilityLabel(kept ? "取消保留" : "保留")
                    Button {
                        library.discardFromComparison(photo)
                    } label: {
                        Image(systemName: "trash")
                            .foregroundStyle(Color.red)
                            .font(.callout)
                    }
                    .buttonStyle(.plain)
                    .disabled(!library.canDiscard(photo))
                    .help("移入回收站")
                    .accessibilityLabel("删除")
                    Button {
                        library.toggleComparisonPin(photo)
                    } label: {
                        Image(systemName: pinned ? "pin.fill" : "pin")
                            .foregroundStyle(pinned ? Color.accentColor : Color.white)
                            .font(.callout)
                    }
                    .buttonStyle(.plain)
                    .help(pinned ? "取消基准固定" : "固定为基准照片，其余照片依次替换对比")
                    .accessibilityLabel(pinned ? "取消基准固定" : "固定为基准")
                }
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(.black.opacity(0.64), in: .capsule)
                .overlay(Capsule().stroke(.white.opacity(0.14), lineWidth: 0.5))
                .padding(8)
            }
            .overlay {
                if pinned {
                    Rectangle().stroke(Color.accentColor, lineWidth: 3)
                } else if kept {
                    Rectangle().stroke(Color.green.opacity(0.85), lineWidth: 2)
                }
            }
        }
        .task(id: LoadKey(id: photo.id, revision: library.previewRevision)) {
            preview = library.cache.cached(photo.id)
            thumbnail = library.cache.cached(photo.id, thumbnail: true)?.image
            let result = await library.cache.preview(photo.id)
            guard !Task.isCancelled else { return }
            preview = result
            if result?.image == nil { thumbnail = await library.cache.thumbnail(photo.id) }
        }
    }
}
