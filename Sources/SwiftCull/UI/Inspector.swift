import SwiftUI

struct Inspector: View {
    let library: Library
    let photo: Photo
    let preview: Preview?
    @AppStorage("expandExif") private var expanded = false

    private struct SidecarCheck: Equatable {
        let photo: Photo
        let revision: Int
        let busy: Bool
    }
    @ViewState private var sourceWithoutSidecar: URL?
    private var hasSidecar: Bool { sourceWithoutSidecar != photo.id }

    private var address: PhotoAddress? {
        if let address = library.address(for: photo) { return address }
        return hasSidecar ? nil : preview?.info?.embeddedAddress
    }

    private var locationCard: some View {
        let coordinate = library.coordinate(for: photo)
        let latitude = coordinate?.latitude ?? (hasSidecar ? nil : preview?.info?.latitude)
        let longitude = coordinate?.longitude ?? (hasSidecar ? nil : preview?.info?.longitude)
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
                    if let details = preview?.info?.details, !details.isEmpty {
                        detailsCard(details)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentMargins(.top, 0, for: .scrollContent)
        .task(id: SidecarCheck(photo: photo, revision: library.previewRevision, busy: library.busy)) {
            let source = photo.raw ?? photo.preview
            let exists = await Task.detached(priority: .userInitiated) { SidecarStore.exists(for: source) }.value
            guard !Task.isCancelled else { return }
            sourceWithoutSidecar = exists ? nil : photo.id
        }
    }

    private func detailsCard(_ details: [String: String]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { expanded.toggle() }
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
