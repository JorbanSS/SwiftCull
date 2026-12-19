import SwiftUI

struct CaptureCard: View {
    let info: PhotoInfo
    let format: String
    let size: Int64?

    private var properties: String {
        [info.megapixels, info.dimensions, size?.formatted(.byteCount(style: .file)) ?? ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !info.date.isEmpty {
                Text(info.date).font(.headline).monospacedDigit().padding(14)
                Divider()
            }
            HStack(spacing: 6) {
                Text(info.camera.isEmpty ? "未记录相机型号" : info.camera).font(.headline)
                Spacer(minLength: 0)
                Text(format).font(.caption.weight(.medium)).fixedSize()
                    .padding(.horizontal, 8).padding(.vertical, 4).background(.quaternary, in: .capsule)
            }.padding(14)
            Divider()
            VStack(alignment: .leading, spacing: 5) {
                if !info.lens.isEmpty { Text(info.lens) }
                Text(properties).font(.callout).monospacedDigit().minimumScaleFactor(0.85)
            }.foregroundStyle(.secondary).padding(14)
            Divider()
            HStack(spacing: 0) {
                value("感光度", info.iso)
                Divider()
                value("焦距", info.focal)
                Divider()
                value("曝光补偿", info.compensation)
                Divider()
                value("光圈", info.aperture)
                Divider()
                value("快门", info.shutter)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 12).padding(.horizontal, 4)
        }
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 16))
        .textSelection(.enabled)
    }

    private func value(_ name: String, _ content: String) -> some View {
        VStack(spacing: 4) {
            Text(name).font(.caption2).foregroundStyle(.secondary)
            Text(content).font(.callout.weight(.medium)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7)
        }.frame(maxWidth: .infinity).padding(.horizontal, 2)
    }
}
