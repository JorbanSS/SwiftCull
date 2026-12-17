import SwiftUI

/// The preview and export pages share selection, zoom, comparison and the virtualized grid.
struct PhotoCanvas: View {
    let library: Library
    let frame: Preview?
    @AppStorage("showOverlay") private var showOverlay = true

    var body: some View {
        if library.comparing {
            CompareStage(library: library, showOverlay: showOverlay)
        } else if library.items.isEmpty {
            EmptyResults(library: library)
        } else if library.grid {
            Filmstrip(library: library, grid: true)
        } else if let photo = library.selected {
            if library.browsing {
                QuickStage(library: library, photo: photo, preview: frame, showOverlay: showOverlay)
                    .id(photo.id)
            } else {
                stage(photo, frame: frame)
            }
        }
    }

    private func stage(_ photo: Photo, frame: Preview?) -> some View {
        let group = library.burstGroup(for: photo)
        let toggle: (() -> Void)? = library.burstCollapseApplies && group != nil ? {
            if let group { library.toggleBurst(group.id) }
        } : nil
        let compare: (() -> Void)? = (group?.count ?? 0) > 1 ? {
            library.startBurstComparison(for: photo)
        } : nil
        return Stage(photo: photo, preview: frame, cache: library.cache, active: !library.grid,
                     transform: library.transform(for: photo), showOverlay: showOverlay,
                     burstCount: group?.count ?? 0,
                     burstExpanded: group.map { library.isBurstExpanded($0.id) } ?? false,
                     onToggleBurst: toggle, onCompareBurst: compare)
    }


}
