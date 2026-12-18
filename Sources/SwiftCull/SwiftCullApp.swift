import SwiftUI

@main
struct SwiftCullApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ViewState private var library = Library()
    @AppStorage("showOverlay") private var showOverlay = true
    @AppStorage(ReviewAssistKeys.clippingWarning) private var clippingWarning = false
    @AppStorage(ReviewAssistKeys.focusPeaking) private var focusPeaking = false
    @ViewState private var textFocus = TextInputFocus.shared

    @AppStorage("showQuickFolders") private var showFolders = true
    @ViewState private var compact = false

    private var inspector: Binding<Bool> {
        Binding {
            library.showInspector && !(library.browsing && compact && showFolders)
        } set: { visible in
            if visible && library.browsing && compact { showFolders = false }
            library.showInspector = visible
        }
    }

    var body: some Scene {
        Window("SwiftCull", id: "browser") {
            Browser(library: library, compact: $compact, inspector: inspector)
                .appAppearance()
                .onAppear {
                    delegate.library = library
                    library.start(arguments: CommandLine.arguments)
                    library.mode = .preview
                    NSApp.activate(ignoringOtherApps: true)
                }
        }
        .defaultSize(width: 1220, height: 820)
        .windowResizability(.contentMinSize)
        .commands {
            if library.mode != .creation && !library.exporting {
                CommandGroup(replacing: .newItem) {
                    Button("导入文件夹…", action: library.chooseFolder)
                        .keyboardShortcut("o").disabled(!library.canImport)
                    Button("导出") { library.mode = .export }
                        .keyboardShortcut("e").disabled(!library.canExport)
                    Button("添加照片地址…") {
                        library.requestAddress(for: library.addressTargets)
                    }.disabled(!library.hasEditTargets)
                    Button("匹配 GPX 轨迹…") {
                        library.chooseGPXFiles()
                    }.disabled(library.gpxMatchTargets.isEmpty || library.busy || library.inBin || library.importing)
                }
            }
            CommandGroup(after: .toolbar) {
                Divider()
                Toggle("过曝与欠曝警告", isOn: Binding(
                    get: { clippingWarning },
                    set: { value in
                        guard !textFocus.isActive else { return }
                        clippingWarning = value
                    }
                ))
                .keyboardShortcut("j", modifiers: [])
                .disabled(textFocus.isActive)
                Toggle("对焦峰值", isOn: Binding(
                    get: { focusPeaking },
                    set: { value in
                        guard !textFocus.isActive else { return }
                        focusPeaking = value
                    }
                ))
                .keyboardShortcut("k", modifiers: [])
                .disabled(textFocus.isActive)
            }
            if library.mode != .creation && !library.exporting && !library.editingExport {
                CommandGroup(replacing: .undoRedo) {
                    Button("撤销移入回收站") {
                        if let last = library.discarded.first { library.restore(last) }
                    }
                    .keyboardShortcut("z")
                    .disabled(library.discarded.isEmpty || library.busy || library.importing)
                    Button("撤销上次 GPX 匹配写入") {
                        library.undoGPXMatch()
                    }
                    .disabled(!library.canUndoGPX)
                }
                CommandMenu("照片") {
                    Button("选择全部照片") { library.beginSelection(all: true) }
                        .keyboardShortcut("a").disabled(library.items.isEmpty || library.comparing || library.mode == .dashboard)
                    Button("取消多选", action: library.endSelection).disabled(!library.selecting)
                    Divider()
                    Button("复制", systemImage: "doc.on.doc") { library.copySelection() }
                        .keyboardShortcut("c")
                        .disabled(!library.canCopy || textFocus.isActive)
                    Divider()
                    if library.comparing {
                        Button("上一组") { library.advanceComparison(by: -1) }
                            .keyboardShortcut(.leftArrow, modifiers: []).disabled(!library.comparisonCanAdvance)
                        Button("下一组") { library.advanceComparison() }
                            .keyboardShortcut(.rightArrow, modifiers: []).disabled(!library.comparisonCanAdvance)
                        Button("退出对比", action: library.exitComparison).keyboardShortcut(.escape, modifiers: [])
                    } else {
                        Button("上一张") { library.select(library.index - 1) }
                            .keyboardShortcut(.leftArrow, modifiers: []).disabled(library.mode == .dashboard || library.index == 0)
                        Button("下一张") { library.select(library.index + 1) }
                            .keyboardShortcut(.rightArrow, modifiers: []).disabled(library.mode == .dashboard || library.index + 1 >= library.items.count)
                    }
                    Divider()
                    Button("顺时针旋转") { library.transformCurrent(.rotate) }
                        .disabled(!library.canEditSelection)
                    Button("水平翻转") { library.transformCurrent(.horizontal) }
                        .disabled(!library.canEditSelection)
                    Button("竖直翻转") { library.transformCurrent(.vertical) }
                        .disabled(!library.canEditSelection)
                    Divider()
                    ForEach(0...5, id: \.self) { n in
                        Button(n == 0 ? "取消星级" : "评为 \(n) 星") { library.rate(n) }
                            .keyboardShortcut(KeyEquivalent(Character(String(n))), modifiers: [])
                            .disabled(!library.canRate)
                    }
                    Divider()
                    ForEach(PhotoColorLabel.shortcutOrder, id: \.self) { label in
                        Button("标为\(label.title)") { library.toggleLabel(label) }
                            .keyboardShortcut(KeyEquivalent(label.shortcutKey ?? " "), modifiers: [])
                            .disabled(!library.hasEditTargets)
                    }
                    Divider()
                    Button("标为选取") { library.setFlag(.picked, for: library.flagTargets) }
                        .keyboardShortcut("p", modifiers: []).disabled(!library.hasEditTargets)
                    Button("标为排除") { library.setFlag(.rejected, for: library.flagTargets) }
                        .keyboardShortcut("x", modifiers: []).disabled(!library.hasEditTargets)
                    Button("取消旗标") { library.setFlag(.unflagged, for: library.flagTargets) }
                        .keyboardShortcut("u", modifiers: []).disabled(!library.hasEditTargets)
                    Divider()
                    if library.quick && !library.grid && !library.comparing {
                        Button("保留并查看下一张") { library.requestDecision(.keep, animate: true) }
                            .keyboardShortcut(.space, modifiers: []).disabled(!library.canMove)
                    }
                    if library.isCollectionSource && !library.inBin {
                        let targets = library.collectionActionTargets
                        Button("从收藏夹移除", systemImage: "minus.circle") {
                            library.removeSelectionFromCollection()
                        }
                        .keyboardShortcut(.delete, modifiers: [])
                        .disabled(targets.isEmpty || library.busy || library.importing || library.exporting)
                        Button("移入回收站", systemImage: "trash") {
                            library.discardActionTargets()
                        }
                        .keyboardShortcut(.delete, modifiers: [.option])
                        .disabled(targets.isEmpty || library.comparing || !targets.allSatisfy(library.canDiscard))
                    } else {
                        Button("移入回收站") { library.requestDecision(.discard, animate: false) }
                            .keyboardShortcut(.delete, modifiers: []).disabled(library.inBin || library.comparing || !library.canMove)
                    }
                    if library.inBin {
                        Button("恢复所选照片") { library.restoreSelection() }
                            .disabled(!library.canDeletePermanently)
                    }
                    Button("移到系统回收站…", systemImage: "trash", role: .destructive) { library.requestDeletePermanently() }
                        .disabled(!library.canDeletePermanently)
                    Button(library.inBin ? "返回照片" : "查看回收站", action: library.toggleBin)
                        .keyboardShortcut("b").disabled(library.folders.isEmpty || library.busy || library.importing)
                    Toggle("显示照片信息", isOn: inspector).keyboardShortcut("i")
                        .disabled(library.grid || library.comparing || library.mode == .dashboard)
                    Toggle("显示缩略图", isOn: $library.showFilmstrip).keyboardShortcut("t")
                        .disabled(library.grid || library.comparing || library.mode == .dashboard)
                    Toggle("显示叠加信息", isOn: $showOverlay)
                    Toggle("折叠连拍组", isOn: $library.collapseBursts).disabled(library.inBin)
                }
            }
        }
        Settings {
            Preferences(library: library)
                .appAppearance()
        }
    }
}
