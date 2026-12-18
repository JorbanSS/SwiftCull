import QuickLookUI
import SwiftUI

/// Presents a bundled document with the system Quick Look preview.
struct QuickLookDocumentView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal)!
        view.autostarts = true
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        guard (view.previewItem as? URL) != url else { return }
        view.previewItem = url as NSURL
        view.refreshPreviewItem()
    }
}

struct DocumentPreviewItem: Identifiable {
    let id = UUID()
    let title: String
    let url: URL
}
