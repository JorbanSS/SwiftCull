import Foundation
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let swiftCullPhotoPaths = UTType(exportedAs: "com.swiftcull.photo-paths", conformingTo: .data)
}

/// Transferable payload used when dragging thumbnails onto a sidebar collection.
struct PhotoDragPayload: Codable, Transferable, Sendable {
    let paths: [String]

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .swiftCullPhotoPaths)
    }
}
