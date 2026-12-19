import SwiftUI

struct OrientedPhoto: View {
    let image: CGImage
    let transform: PhotoTransform

    var body: some View {
        Image(decorative: image, scale: 1, orientation: orientation).resizable().scaledToFit()
    }

    private var orientation: Image.Orientation {
        switch transform.orientation {
        case .up: .up
        case .right: .right
        case .down: .down
        case .left: .left
        case .upMirrored: .upMirrored
        case .rightMirrored: .rightMirrored
        case .downMirrored: .downMirrored
        case .leftMirrored: .leftMirrored
        @unknown default: .up
        }
    }
}
