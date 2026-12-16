import SwiftUI

struct Filmstrip: View {
    let library: Library
    @AppStorage("stripHeight") private var height = 74.0

    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 7) {
                    ForEach(library.items.enumerated(), id: \.element.id) { i, item in
                        Thumbnail(photo: item, selected: i == library.index, cache: library.cache,
                                  height: height, index: i, selecting: library.selecting,
                                  marked: library.marked.contains(item.id),
                                  rating: library.pending[item.id] ?? library.ratings[item.id] ?? 0) {
                            library.pick(i, modifiers: NSEvent.modifierFlags)
                        }
                        .contextMenu {
                            Button("在访达中显示", systemImage: "folder") {
                                NSWorkspace.shared.activateFileViewerSelecting(item.files)
                            }
                        }.id(item.id)
                    }
                }.padding(.horizontal, 14)
            }
            .scrollIndicators(.hidden)
            .frame(height: height + 12).padding(.bottom, 6)
            .onChange(of: library.selected?.id, initial: true) {
                if let id = library.selected?.id { reader.scrollTo(id, anchor: .center) }
            }
            .onChange(of: height) {
                if let id = library.selected?.id { reader.scrollTo(id, anchor: .center) }
            }
        }
    }
}
