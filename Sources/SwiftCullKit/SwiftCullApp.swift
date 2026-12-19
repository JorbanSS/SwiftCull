import SwiftUI

struct SwiftCullApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ViewState private var library = Library()
    @ViewState private var studio = CreationStudio()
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
        Window("SwiftCull", id: AppDelegate.browserWindowID) {
            Browser(library: library, studio: studio, compact: $compact, inspector: inspector)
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
            CommandGroup(replacing: .newItem) {
                if library.mode == .creation {
                    Button("打开工程…", action: studio.open)
                        .keyboardShortcut("o")
                        .disabled(library.exporting || studio.loading || library.slideshowActive)
                } else if !library.exporting {
                    Button("导入文件夹…", action: library.chooseFolder)
                        .keyboardShortcut("o").disabled(!library.canImport || library.slideshowActive)
                    Button("导出…") { library.presentExport() }
                        .keyboardShortcut("e").disabled(!library.canExport || library.slideshowActive)
                    Divider()
                    Button("添加照片地址…") {
                        library.requestAddress(for: library.addressTargets)
                    }.disabled(!library.hasEditTargets || library.slideshowActive)
                    Button("按轨迹补充位置…") {
                        library.chooseGPXFiles()
                    }.disabled(library.gpxMatchTargets.isEmpty || library.busy || library.inBin || library.importing || library.slideshowActive)
                }
            }
            CommandGroup(replacing: .undoRedo) {
                if library.mode == .creation {
                    if studio.editing {
                        Button("撤销", systemImage: "arrow.uturn.backward", action: studio.undo)
                            .keyboardShortcut("z")
                            .disabled(!studio.canUndo || library.exporting)
                        Button("重做", systemImage: "arrow.uturn.forward", action: studio.redo)
                            .keyboardShortcut("z", modifiers: [.command, .shift])
                            .disabled(!studio.canRedo || library.exporting)
                    }
                } else if !library.exporting && !library.editingExport && !library.slideshowActive {
                    Button(library.inBin ? "恢复所选照片" : "撤销移入回收站", action: library.undoDiscard)
                        .keyboardShortcut("z")
                        .disabled(!library.canUndoDiscard || textFocus.isActive)
                    Button("撤销上次位置写入") {
                        library.undoGPXMatch()
                    }
                    .disabled(!library.canUndoGPX || library.busy)
                }
            }
            CommandGroup(after: .pasteboard) {
                if library.mode != .creation && !library.exporting && !library.editingExport && !library.slideshowActive {
                    Divider()
                    Menu("变换") {
                        Button("顺时针旋转") { library.transformCurrent(.rotate) }
                            .disabled(!library.canEditSelection)
                        Button("水平翻转") { library.transformCurrent(.horizontal) }
                            .disabled(!library.canEditSelection)
                        Button("竖直翻转") { library.transformCurrent(.vertical) }
                            .disabled(!library.canEditSelection)
                    }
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
                }
            }
            CommandGroup(after: .toolbar) {
                Divider()
                DisplayMenuContent(library: library, inspector: inspector)
                    .disabled(library.slideshowActive)
            }
            CommandGroup(after: .help) {
                Button("显示所有快捷键…", systemImage: "keyboard") {
                    library.showShortcutReference = true
                }
                .disabled(library.slideshowActive)
            }
            if library.mode != .creation && !library.exporting && !library.editingExport {
                CommandMenu("照片") {
                    if library.slideshowActive, let session = library.slideshow {
                        Button(session.isPlaying ? "暂停" : "播放") { session.togglePlay() }
                            .keyboardShortcut(.space, modifiers: [])
                        Divider()
                        Button("上一张") { session.previous() }
                            .keyboardShortcut(.leftArrow, modifiers: [])
                            .disabled(!session.canGoBack)
                        Button("下一张") { session.next() }
                            .keyboardShortcut(.rightArrow, modifiers: [])
                            .disabled(!session.canGoForward)
                        Divider()
                        Button("退出幻灯片", action: library.endSlideshow)
                            .keyboardShortcut(.escape, modifiers: [])
                    } else {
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
                        Button("播放幻灯片…", systemImage: "play.rectangle") { library.requestSlideshow() }
                            .keyboardShortcut("p", modifiers: [.command, .shift])
                            .disabled(!library.canStartSlideshow)
                        Divider()
                        Button("选择全部照片") { library.beginSelection(all: true) }
                            .keyboardShortcut("a").disabled(!library.canSelectAll || textFocus.isActive)
                        Button("取消多选", action: library.endSelection).disabled(!library.selecting)
                        Button("复制照片", systemImage: "doc.on.doc") { library.copySelection() }
                            .keyboardShortcut("c")
                            .disabled(!library.canCopy || textFocus.isActive)
                        Button(library.inBin ? "返回照片" : "查看回收站", action: library.toggleBin)
                            .keyboardShortcut("b").disabled(library.folders.isEmpty || library.busy || library.importing)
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
                            .disabled(targets.isEmpty || library.exclusiveMove || library.importing || library.exporting)
                            Button("移入回收站", systemImage: "trash") {
                                library.discardActionTargets()
                            }
                            .keyboardShortcut(.delete, modifiers: [.option])
                            .disabled(targets.isEmpty || library.comparing || !targets.allSatisfy(library.canDiscard))
                        } else {
                            Button("移入回收站") { library.requestDecision(.discard, animate: false) }
                                .keyboardShortcut(.delete, modifiers: []).disabled(library.inBin || library.comparing || !library.canMove)
                        }
                        Button("移到系统回收站…", systemImage: "trash", role: .destructive) { library.requestDeletePermanently() }
                            .disabled(!library.canDeletePermanently)
                        Divider()
                        MoreMenuContent(library: library)
                    }
                }
            }
            CommandMenu("创作") {
                CreationMenuContent(studio: studio, library: library)
                    .disabled(library.slideshowActive)
            }
            CommandMenu("看板") {
                if library.mode == .dashboard {
                    Button("返回预览") { library.mode = .preview }
                        .disabled(library.slideshowActive)
                } else {
                    Button("打开看板") { library.mode = .dashboard }
                        .disabled(library.exporting || library.slideshowActive)
                }
                Button("相机快门次数…") { library.showShutterCount = true }
                    .disabled(library.slideshowActive)
                Divider()
                Button("更新看板") { library.refreshAnalytics() }
                    .disabled(library.analyticsProgress != nil || library.slideshowActive)
                Button("导出报告长图…") { library.showReport = true }
                    .disabled(library.analyticsSnapshot == nil || library.slideshowActive)
            }
        }
        Settings {
            Preferences(library: library)
                .appAppearance()
        }
    }
}
