import MapKit
import SwiftUI

struct LocationCard: View {
    let latitude: Double
    let longitude: Double
    let image: CGImage?
    @ViewState private var ready = false

    var body: some View {
        let location = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        VStack(spacing: 0) {
            Group {
                if ready {
                    Map(initialPosition: .region(MKCoordinateRegion(center: location, latitudinalMeters: 1250,
                                                                   longitudinalMeters: 1250)), interactionModes: []) {
                        Annotation("拍摄位置", coordinate: location) {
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
            .task {
                // Do not create a map (or request tiles) for photos skipped during a scroll.
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                ready = true
            }
            .frame(height: 156)
            Button {
                let item = MKMapItem(location: CLLocation(latitude: latitude, longitude: longitude), address: nil)
                item.name = "拍摄位置"
                item.openInMaps()
            } label: {
                HStack {
                    Text("在地图中查看拍摄位置")
                    Spacer()
                    Image(systemName: "arrow.up.right")
                }.foregroundStyle(.tint).padding(13).contentShape(.rect)
            }.buttonStyle(.plain)
        }
        .background(.quaternary.opacity(0.6)).clipShape(.rect(cornerRadius: 16))
    }
}
