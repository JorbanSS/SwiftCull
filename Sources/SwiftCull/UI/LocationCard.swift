import AppKit
import MapKit
import SwiftUI

struct LocationCard: View {
    let latitude: Double?
    let longitude: Double?
    let address: PhotoAddress?
    let editable: Bool
    let image: CGImage?
    let onAdd: () -> Void
    let onRemove: () -> Void
    @ViewState private var ready = false
    @ViewState private var confirmRemove = false

    private var exifCoordinate: CLLocationCoordinate2D? {
        guard let latitude, let longitude else { return nil }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    private var mapCoordinate: CLLocationCoordinate2D? {
        address?.coordinate ?? exifCoordinate
    }

    private var mapLabel: String {
        address?.coordinate == nil && exifCoordinate != nil ? "拍摄位置" : "照片地址"
    }

    private var mapAction: String {
        address?.coordinate == nil && exifCoordinate != nil ? "在地图中查看拍摄位置" : "在地图中查看照片地址"
    }

    private var showsCard: Bool {
        mapCoordinate != nil || address != nil || editable
    }

    var body: some View {
        Group {
            if showsCard { card }
        }
        .confirmationDialog("移除照片地址？", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("移除地址", role: .destructive, action: onRemove)
            Button("取消", role: .cancel) {}
        } message: {
            Text((address?.formatted ?? "") + (address == nil ? ""
                 : "\n\n同名 .xmp 侧车中的地址与 GPS 位置也会一并清除，原件保持不变。"))
        }
    }

    private var card: some View {
        VStack(spacing: 0) {
            if let coordinate = mapCoordinate {
                mapView(coordinate)
                Divider()
            }
            if let address {
                addressRow(address)
                Divider()
            }
            footer
        }
        .background(.quaternary.opacity(0.6))
        .clipShape(.rect(cornerRadius: 16))
    }

    private func mapView(_ coordinate: CLLocationCoordinate2D) -> some View {
        Group {
            if ready {
                Map(initialPosition: .region(MKCoordinateRegion(center: coordinate, latitudinalMeters: 1250,
                                                               longitudinalMeters: 1250)), interactionModes: []) {
                    Annotation(mapLabel, coordinate: coordinate) {
                        if let image {
                            Image(decorative: image, scale: 1).resizable().scaledToFill()
                                .frame(width: 48, height: 40).clipShape(.rect(cornerRadius: 7))
                                .overlay { RoundedRectangle(cornerRadius: 7).stroke(.white, lineWidth: 2) }
                                .shadow(radius: 4)
                        }
                    }.annotationTitles(.hidden)
                }
            } else {
                Color.clear
            }
        }
        .frame(height: 156)
        .task(id: "\(coordinate.latitude),\(coordinate.longitude)") {
            ready = false
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            ready = true
        }
    }

    private func addressRow(_ address: PhotoAddress) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "mappin.circle.fill")
                .font(.title3).foregroundStyle(.tint).padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text("照片地址").font(.caption).foregroundStyle(.secondary)
                if !address.name.isEmpty {
                    Text(address.name).font(.callout.weight(.semibold))
                }
                Text(address.formatted)
                    .font(.callout)
                    .foregroundStyle(address.name.isEmpty ? .primary : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 8)
            Menu {
                Button(address.coordinate != nil ? "在地图中查看地址" : "在苹果地图中查找地址",
                       systemImage: "map") {
                    openAddress(address)
                }
                if editable {
                    Button("更改地址…", systemImage: "pencil", action: onAdd)
                    Divider()
                    Button("移除地址", systemImage: "trash", role: .destructive) {
                        confirmRemove = true
                    }
                    .foregroundStyle(.red)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(.rect)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("地址操作")
        }
        .padding(13)
    }

    @ViewBuilder
    private var footer: some View {
        if let coordinate = mapCoordinate {
            HStack(spacing: 0) {
                Button {
                    openMap(coordinate)
                } label: {
                    HStack(spacing: 6) {
                        Text(mapAction)
                        Spacer(minLength: 4)
                        Image(systemName: "arrow.up.right")
                    }
                    .foregroundStyle(.tint)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                if editable && address == nil {
                    Divider().frame(height: 18)
                    Button("添加地址…", action: onAdd)
                        .buttonStyle(.plain)
                        .foregroundStyle(.tint)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 12)
                        .contentShape(.rect)
                }
            }
        } else if let address {
            Button {
                openAddress(address)
            } label: {
                HStack(spacing: 6) {
                    Text("在苹果地图中查找地址")
                    Spacer(minLength: 4)
                    Image(systemName: "arrow.up.right")
                }
                .foregroundStyle(.tint)
                .padding(13)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        } else if editable {
            Button(action: onAdd) {
                HStack(spacing: 6) {
                    Label("添加地址…", systemImage: "mappin.and.ellipse")
                    Spacer(minLength: 4)
                }
                .foregroundStyle(.tint)
                .padding(13)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }

    private func openMap(_ coordinate: CLLocationCoordinate2D, name: String? = nil) {
        let item = MKMapItem(location: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude),
                             address: nil)
        item.name = name ?? mapLabel
        item.openInMaps()
    }

    private func openAddress(_ address: PhotoAddress) {
        if let coordinate = address.coordinate {
            openMap(coordinate, name: "照片地址")
        } else {
            var components = URLComponents()
            components.scheme = "maps"
            components.host = ""
            components.queryItems = [URLQueryItem(name: "q", value: address.query)]
            if let url = components.url { NSWorkspace.shared.open(url) }
        }
    }
}
