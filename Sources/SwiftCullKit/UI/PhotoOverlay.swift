import SwiftUI

struct PhotoOverlay: View {
    let name: String
    let info: PhotoInfo?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name)
                .font(.title2.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)
            if let info, !info.overlayParameters.isEmpty {
                Text(info.overlayParameters)
                    .font(.body.weight(.medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.85), radius: 2, x: 0, y: 1)
        .shadow(color: .black.opacity(0.45), radius: 7, x: 0, y: 2)
        .accessibilityElement(children: .combine)
    }
}
