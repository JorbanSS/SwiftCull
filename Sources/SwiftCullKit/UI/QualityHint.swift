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

    private struct Request: Equatable {
        let url: URL
        let imageID: ObjectIdentifier
        let transform: PhotoTransform
        let selection: Int
    }

    private struct Report {
        let request: Request
        let issues: [String]
    }

    var body: some View {
        let request = Request(url: photo.id, imageID: ObjectIdentifier(image), transform: transform,
                              selection: enabled ? selection : 0)
        ZStack {
            if let report, report.request == request, let first = report.issues.first {
                let message = "疑似" + report.issues.joined(separator: "、")
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle")
                    if !thumbnail && !compact {
                        Text("疑似" + first)
                        if report.issues.count > 1 { Text("+\(report.issues.count - 1)").monospacedDigit() }
                    }
                }
                .lineLimit(1)
                .font(thumbnail ? .caption2.weight(.medium) : .caption.weight(.medium))
                .foregroundStyle(.white)
                .padding(.horizontal, thumbnail ? 1 : (compact ? 5 : 8))
                .padding(.vertical, thumbnail ? 2 : 5)
                .background(.black.opacity(0.58), in: .capsule)
                .help(message)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("质量检查，" + message)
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
            report = Report(request: request, issues: QualityCheck.allCases.filter(findings.contains).map(\.finding))
        }
    }
}
