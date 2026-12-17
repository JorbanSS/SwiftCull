import Foundation
import SwiftUI

private struct CompareLayout {
    let columns: Int
    let rows: Int
    let spacing: CGFloat
    let cellWidth: CGFloat
    let cellHeight: CGFloat

    init(count: Int, size: CGSize) {
        spacing = 6
        let count = max(1, count)
        if count <= 2 {
            columns = count
        } else if count == 3 {
            columns = size.width >= 900 && size.width / max(1, size.height) > 1.15 ? 3 : 2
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

/// Press feedback for controls floating over photos, matching native button highlighting.
private struct ComparePressButtonStyle<S: Shape>: ButtonStyle {
    let shape: S

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Color.primary.opacity(0.22) : Color.clear, in: shape)
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}

private struct CompareBarIconButton: View {
    let title: String
    let systemImage: String
    let help: String
    var tint: Color = .primary
    var isActive = false
    let action: () -> Void
    @ViewState private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.title3.weight(.medium))
                .foregroundStyle(isActive ? Color.white : tint)
                .frame(width: 32, height: 32)
                .background(isActive ? Color.accentColor
                                      : (hovering && isEnabled ? Color.primary.opacity(0.12) : Color.clear),
                            in: Circle())
                .contentShape(.circle)
        }
        .buttonStyle(ComparePressButtonStyle(shape: Circle()))
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(title)
    }
}

/// Temporary preview-page mode for comparing up to four photos with synchronized zoom/pan.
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
                                            .id(photo.id)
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
            .onChange(of: comparison.source) { pinch = nil; dragStart = nil; zoom.reset() }
            .task(id: library.comparisonPrefetchIDs) {
                library.cache.prefetch(library.comparisonPrefetchIDs)
            }
        }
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
                    ProgressView().controlSize(.regular)
                }
            }
            .clipped()
            .overlay(alignment: .topLeading) {
                if showOverlay {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            if pinned {
                                Label("基准", systemImage: "pin.fill")
                                    .font(.callout.weight(.semibold)).foregroundStyle(.white)
                                    .padding(.horizontal, 9).padding(.vertical, 4)
                                    .background(Color.accentColor.opacity(0.92), in: .capsule)
                            }
                            if kept {
                                Label("已保留", systemImage: "checkmark.circle.fill")
                                    .font(.callout.weight(.semibold)).foregroundStyle(.white)
                                    .padding(.horizontal, 9).padding(.vertical, 4)
                                    .background(Color.green.opacity(0.9), in: .capsule)
                            }
                            if let similarity {
                                Text(String(format: "%.2f", similarity))
                                    .font(.callout.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 9).padding(.vertical, 4)
                                    .background(.black.opacity(0.68), in: .capsule)
                                    .help("余弦相似度 \(similarity)")
                            }
                        }
                        Text(photo.name)
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1).truncationMode(.middle)
                            .shadow(color: .black.opacity(0.85), radius: 2, x: 0, y: 1)
                            .shadow(color: .black.opacity(0.45), radius: 6, y: 2)
                    }
                    .padding(12)
                    .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottom) {
                HStack(spacing: 4) {
                    if bounds.size.width >= 305 {
                        HStack(spacing: 0) {
                            ForEach(1...5, id: \.self) { n in
                                Button {
                                    library.rate(rating == n ? 0 : n, for: photo)
                                } label: {
                                    Image(systemName: n <= rating ? "star.fill" : "star")
                                        .font(.title3)
                                        .foregroundStyle(n <= rating ? Color.orange : Color.primary)
                                        .frame(width: 26, height: 32)
                                        .contentShape(.rect)
                                }
                                .buttonStyle(ComparePressButtonStyle(shape: Circle()))
                                .disabled(!library.canRate(photo))
                                .accessibilityLabel("\(n) 星")
                            }
                        }
                    } else {
                        Menu {
                            ForEach(0...5, id: \.self) { n in
                                Button(n == 0 ? "取消星级" : "\(n) 星") { library.rate(n, for: photo) }
                            }
                        } label: {
                            Label("\(rating)", systemImage: rating > 0 ? "star.fill" : "star")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(rating > 0 ? Color.orange : Color.primary)
                                .padding(.horizontal, 6)
                                .frame(minWidth: 46, minHeight: 32)
                                .contentShape(.rect)
                        }
                        .menuStyle(.borderlessButton).fixedSize()
                        .disabled(!library.canRate(photo))
                        .accessibilityLabel("评星，当前 \(rating) 星")
                    }
                    Divider().frame(height: 22).overlay(Color.primary.opacity(0.25))
                    CompareBarIconButton(title: kept ? "取消保留" : "保留",
                                         systemImage: kept ? "checkmark.circle.fill" : "checkmark.circle",
                                         help: kept ? "取消保留标记" : "保留这张照片",
                                         tint: kept ? Color.green : Color.primary) {
                        library.toggleComparisonKeep(photo)
                    }
                    CompareBarIconButton(title: "移入回收站", systemImage: "trash",
                                         help: "移入回收站", tint: .red) {
                        library.discardFromComparison(photo)
                    }
                    .disabled(!library.canDiscard(photo))
                    CompareBarIconButton(title: pinned ? "取消固定" : "固定",
                                         systemImage: pinned ? "pin.fill" : "pin",
                                         help: pinned ? "取消固定：其余照片恢复同时轮换"
                                                      : "固定为基准照片：切换上一张/下一张时保留这张，只替换其他照片",
                                         isActive: pinned) {
                        library.toggleComparisonPin(photo)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .glassEffect(.regular, in: Capsule())
                .environment(\.colorScheme, .dark)
                .padding(10)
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
