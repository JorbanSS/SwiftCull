import SwiftUI

@main
struct SwiftCullApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ViewState private var library = Library()
    @AppStorage("animateDeletion") private var animate = true

    var body: some Scene {
        Window("SwiftCull", id: "browser") {
            Browser(library: library)
                .onAppear {
                    delegate.library = library
                    library.start(arguments: CommandLine.arguments)
                    NSApp.activate(ignoringOtherApps: true)
                }
        }
        .defaultSize(width: 1220, height: 820)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("导入文件夹…", action: library.chooseFolder)
                    .keyboardShortcut("o").disabled(!library.canImport)
                Button("批量导出…") { library.showExport = true }
                    .keyboardShortcut("e").disabled(!library.canExport)
                Button("在访达中显示", action: library.reveal)
                    .keyboardShortcut("r").disabled(library.selected == nil)
            }
            CommandGroup(replacing: .undoRedo) {
                Button("撤销移入回收站") {
                    if let last = library.discarded.first { library.restore(last) }
                }
                .keyboardShortcut("z")
                .disabled(library.discarded.isEmpty || library.moving || library.importing)
            }
            CommandMenu("照片") {
                Button("选择全部照片") { library.beginSelection(all: true) }
                    .keyboardShortcut("a").disabled(!library.canExport)
                Button("取消多选", action: library.endSelection).disabled(!library.selecting)
                Divider()
                Button("上一张") { library.select(library.index - 1) }
                    .keyboardShortcut(.leftArrow, modifiers: []).disabled(library.index == 0)
                Button("下一张") { library.select(library.index + 1) }
                    .keyboardShortcut(.rightArrow, modifiers: []).disabled(library.index + 1 >= library.items.count)
                Divider()
                ForEach(0...5, id: \.self) { n in
                    Button(n == 0 ? "取消星级" : "评为 \(n) 星") { library.rate(n) }
                        .keyboardShortcut(KeyEquivalent(Character(String(n))), modifiers: [])
                        .disabled(!library.canRate)
                }
                Divider()
                Button("移入回收站") { library.discard(animate: animate && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) }
                    .keyboardShortcut(.delete, modifiers: []).disabled(library.inBin || !library.canMove)
                Button(library.inBin ? "返回照片" : "查看回收站", action: library.toggleBin)
                    .keyboardShortcut("b").disabled(library.folders.isEmpty || library.moving || library.importing)
                Toggle("显示照片信息", isOn: $library.showInspector).keyboardShortcut("i")
                Toggle("显示缩略图", isOn: $library.showFilmstrip).keyboardShortcut("t")
            }
        }
        Settings {
            Preferences(library: library)
        }
    }
}
