import SwiftUI

struct Inspector: View {
    let library: Library
    let photo: Photo
    let preview: Preview?
    @AppStorage("expandExif") private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var locationCard: some View {
        let coordinate = library.coordinate(for: photo)
        let latitude = coordinate?.latitude
        let longitude = coordinate?.longitude
        let address = library.address(for: photo)
        return LocationCard(latitude: latitude, longitude: longitude,
                            address: address, editable: !library.inBin, image: preview?.image,
                            onAdd: { library.requestAddress(for: [photo]) },
                            onRemove: { library.removeAddress(for: photo) })
            .id(photo.id)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HistogramView(histogram: preview?.histogram)
                if preview != nil {
                    if let info = preview?.info {
                        CaptureCard(info: info, format: photo.format, size: library.storage.sizes[photo.id])
                    } else {
                        Text("无法读取拍摄信息").foregroundStyle(.secondary)
                    }
                    locationCard
                    let details = preview?.info?.details ?? [:]
                    if !details.isEmpty || library.shutterStatus(for: photo) != .idle {
                        detailsCard(details)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentMargins(.top, 0, for: .scrollContent)
        .task(id: photo.id) { library.requestShutterCount(for: photo) }
    }

    @ViewBuilder
    private var shutterRow: some View {
        switch library.shutterStatus(for: photo) {
        case .idle, .loading:
            infoRow("快门次数", "正在读取…")
        case .reading(let reading):
            VStack(alignment: .leading, spacing: 3) {
                infoRow("快门次数", reading.isReference ? "\(reading.displayCount) 次（参考）" : "\(reading.displayCount) 次")
                if let breakdown = reading.breakdownText {
                    Text(breakdown)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                if reading.isReference {
                    Text("固件升级可能清零，不计入统计。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        case .unsupported:
            infoRow("快门次数", "此相机不提供")
        case .failed(let message):
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("快门次数").foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Button("重试") { library.retryShutterCount(for: photo) }
                    .buttonStyle(.link)
            }
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .lineLimit(2)
        }
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value).multilineTextAlignment(.trailing)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func detailsCard(_ details: [String: String]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { expanded.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    Text("更多拍摄信息").font(.callout.weight(.medium))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("更多拍摄信息")
            .accessibilityValue(expanded ? "已展开" : "已收起")
            if expanded {
                Divider().padding(.horizontal, 14)
                VStack(alignment: .leading, spacing: 9) {
                    shutterRow
                    ForEach(details.keys.sorted(), id: \.self) { key in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(key).foregroundStyle(.secondary)
                            Spacer(minLength: 12)
                            Text(details[key] ?? "")
                                .multilineTextAlignment(.trailing)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 11)
                .padding(.bottom, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .transition(.opacity)
            }
        }
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 14))
    }
}
