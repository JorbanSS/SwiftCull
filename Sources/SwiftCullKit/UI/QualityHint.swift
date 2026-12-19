import SwiftUI

struct QualityControls: View {
    @AppStorage(QualityCheck.enabledKey) private var enabled = true
    @AppStorage(QualityCheck.selectionKey) private var selection = QualityCheck.all

    var body: some View {
        Toggle("自动检查照片质量", isOn: $enabled)
        ForEach(QualityCheck.allCases, id: \.self) { check in
            Toggle(check.title, isOn: Binding(
                get: { selection & check.rawValue != 0 },
                set: { selected in
                    if selected { selection |= check.rawValue }
                    else { selection &= ~check.rawValue }
                }
            ))
            .disabled(!enabled)
        }
    }
}

struct QualityHint: View {
    let photo: Photo
    let image: CGImage
    let transform: PhotoTransform
    let cache: PreviewCache
    var thumbnail = false
    var compact = false

    @AppStorage(QualityCheck.enabledKey) private var enabled = true
    @AppStorage(QualityCheck.selectionKey) private var selection = QualityCheck.all
    @ViewState private var report: Report?

    private struct Request: Hashable {
        let url: URL
        let imageID: ObjectIdentifier
        let orientation: UInt32
        let selection: Int
    }

    private struct Report {
        let request: Request
        let issues: [QualityCheck]
    }

    var body: some View {
        let request = Request(url: photo.id, imageID: ObjectIdentifier(image), orientation: transform.orientation.rawValue,
                              selection: enabled ? selection : 0)
        ZStack {
            if let report, report.request == request, let first = report.issues.first {
                QualityBadge(primary: first, issues: report.issues, thumbnail: thumbnail, compact: compact)
                    .id(request)
            }
        }
        .task(id: request, priority: thumbnail ? .utility : .userInitiated) {
            guard request.selection != 0 else { report = nil; return }
            // Let fast scrolling and card transitions settle before scheduling work.
            do { try await Task.sleep(for: .milliseconds(thumbnail ? 300 : 90)) } catch { return }
            let checks = QualityCheck.selected(request.selection)
            let findings = await cache.quality.inspect(request.url, image: image, thumbnail: thumbnail,
                                                       transform: transform, checks: checks)
            guard !Task.isCancelled else { return }
            cache.onQualityResult?(photo, transform, checks, findings)
            report = Report(request: request, issues: QualityCheck.ranked(findings))
        }
    }
}

private struct QualityBadge: View {
    let primary: QualityCheck
    let issues: [QualityCheck]
    let thumbnail: Bool
    let compact: Bool
    @ViewState private var hovering = false

    var body: some View {
        let iconOnly = thumbnail || compact
        let multiple = issues.count > 1
        let message = "疑似" + issues.map(\.finding).joined(separator: "、")
        HStack(spacing: 4) {
            Image(systemName: primary.symbol)
            if !iconOnly {
                Text("疑似" + primary.finding)
                if multiple { Text("+\(issues.count - 1)").monospacedDigit() }
            }
        }
        .lineLimit(1)
        .font(thumbnail ? .caption2.weight(.medium) : .caption.weight(.medium))
        .foregroundStyle(.white)
        .padding(.horizontal, thumbnail ? 2 : (compact ? 5 : 8))
        .padding(.vertical, thumbnail ? 2 : 5)
        .background(.black.opacity(0.62), in: .capsule)
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .anchorPreference(key: QualityHoverKey.self, value: .bounds) { anchor in
            guard hovering, multiple || iconOnly else { return nil }
            return QualityHover(anchor: anchor, issues: iconOnly ? issues : Array(issues.dropFirst()))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("质量检查，" + message)
    }
}

private struct QualityHover {
    let anchor: Anchor<CGRect>
    let issues: [QualityCheck]
}

private struct QualityHoverKey: PreferenceKey {
    static var defaultValue: QualityHover? { nil }

    static func reduce(value: inout QualityHover?, nextValue: () -> QualityHover?) {
        if let next = nextValue() { value = next }
    }
}

extension View {
    // Resolve anchors above the grid and filmstrip so even a 48 pt tile can
    // expand without clipping, changing layout, or intercepting photo gestures.
    func qualityHintOverlay() -> some View {
        overlayPreferenceValue(QualityHoverKey.self) { hover in
            QualityHoverOverlay(hover: hover)
        }
    }
}

private struct QualityHoverOverlay: View {
    let hover: QualityHover?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { bounds in
            ZStack(alignment: .topLeading) {
                if let hover {
                    let badge = bounds[hover.anchor]
                    let above = badge.midY > bounds.size.height / 2
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(hover.issues, id: \.self) { issue in
                            HStack(spacing: 6) {
                                Image(systemName: issue.symbol).frame(width: 16)
                                Text(issue.finding)
                            }
                        }
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(10)
                    .background(.black.opacity(0.82), in: .rect(cornerRadius: 12))
                    .fixedSize()
                    .alignmentGuide(.leading) { size in
                        -max(6, min(badge.maxX, bounds.size.width - 6) - size.width)
                    }
                    .alignmentGuide(.top) { size in
                        above ? size.height + 4 - badge.minY : -badge.maxY - 4
                    }
                    .transition(.scale(scale: 0.88, anchor: above ? .bottomTrailing : .topTrailing).combined(with: .opacity))
                }
                Color.clear
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: hover != nil)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
